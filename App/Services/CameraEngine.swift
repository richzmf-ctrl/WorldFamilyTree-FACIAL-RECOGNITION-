import Foundation
import UIKit
import AVFoundation
import CoreImage
import EarthwatchCore

/// CAMERA ENGINE: one instance per open feed. Handles playback, reconnection, anonymous motion detection
/// and privacy redaction. It never performs identification.
@MainActor
final class CameraSession: NSObject, ObservableObject {
    enum State: Equatable { case idle, connecting, live, reconnecting(attempt: Int, inSeconds: Int), failed(String) }

    let feed: CameraFeed
    @Published var state: State = .idle
    @Published var frame: UIImage?             // snapshot / MJPEG frames (already redacted)
    @Published var faceBoxes: [CGRect] = []    // HLS overlay redaction boxes (normalized, Vision coords)
    @Published var motionLevel: Double = 0
    @Published var motionDetected = false
    @Published var lastFrameAt: Date?
    @Published var redactedFaces = 0
    @Published var diagnostics: [String] = []

    var redactionEnabled = true
    var motionEnabled = true

    private(set) var player: AVPlayer?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var analysisTimer: Timer?
    private var pollTask: Task<Void, Never>?
    private var backoff = ReconnectBackoff()
    private var lastLuma: [UInt8]?
    private var statusObservation: NSKeyValueObservation?
    private var mjpeg: MJPEGStream?
    private let ci = CIContext()

    init(feed: CameraFeed) { self.feed = feed }

    func start() {
        stop()
        state = .connecting
        log("Connecting to \(feed.kind.rawValue)")
        switch feed.kind {
        case .hls: startHLS()
        case .snapshot: startSnapshots()
        case .mjpeg: startMJPEG()
        }
    }

    func stop() {
        pollTask?.cancel(); pollTask = nil
        analysisTimer?.invalidate(); analysisTimer = nil
        statusObservation = nil
        player?.pause(); player = nil
        videoOutput = nil
        mjpeg?.cancel(); mjpeg = nil
        state = .idle
    }

    private func log(_ s: String) {
        diagnostics.insert("\(Date().formatted(date: .omitted, time: .standard))  \(s)", at: 0)
        if diagnostics.count > 50 { diagnostics.removeLast() }
    }

    private func scheduleReconnect(_ reason: String) {
        let delay = backoff.nextDelay()
        state = .reconnecting(attempt: backoff.attempts, inSeconds: Int(delay))
        log("Lost connection (\(reason)); retry in \(Int(delay))s")
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            if self.backoff.attempts > 8 { self.state = .failed("Camera unavailable after \(self.backoff.attempts) attempts"); return }
            self.start()
        }
    }

    // MARK: HLS

    private func startHLS() {
        guard let url = URL(string: feed.url) else { state = .failed("Bad URL"); return }
        let item = AVPlayerItem(url: url)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        videoOutput = output
        let p = AVPlayer(playerItem: item)
        p.isMuted = true
        player = p
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                switch item.status {
                case .readyToPlay:
                    self.state = .live
                    self.backoff.reset()
                    self.log("Live")
                case .failed:
                    self.scheduleReconnect(item.error?.localizedDescription ?? "failed")
                default: break
                }
            }
        }
        NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.scheduleReconnect("stalled") }
        }
        p.play()
        analysisTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.analyzeHLSFrame() }
        }
    }

    private func analyzeHLSFrame() {
        guard let output = videoOutput, let item = player?.currentItem else { return }
        let time = item.currentTime()
        guard output.hasNewPixelBuffer(forItemTime: time), let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        lastFrameAt = Date()
        if redactionEnabled {
            faceBoxes = FaceEngine.faceBoxes(in: buffer)
            redactedFaces = faceBoxes.count
        }
        if motionEnabled, let cg = ci.createCGImage(CIImage(cvPixelBuffer: buffer), from: CIImage(cvPixelBuffer: buffer).extent) {
            updateMotion(FaceEngine.luminance(cg))
        }
    }

    // MARK: Snapshot

    private func startSnapshots() {
        guard let url = URL(string: feed.url) else { state = .failed("Bad URL"); return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let started = Date()
                do {
                    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
                    req.timeoutInterval = 15
                    let (data, resp) = try await HTTP.session.data(for: req)
                    guard let http = resp as? HTTPURLResponse, http.statusCode < 400, let img = UIImage(data: data) else { throw URLError(.cannotDecodeContentData) }
                    self.handle(image: img, latency: Date().timeIntervalSince(started))
                } catch {
                    self.scheduleReconnect(error.localizedDescription)
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(max(2, self.feed.snapshotIntervalSeconds) * 1_000_000_000))
            }
        }
    }

    private func handle(image: UIImage, latency: TimeInterval?) {
        if state != .live { state = .live; backoff.reset(); log("Live" + (latency.map { String(format: " · %.0f ms", $0 * 1000) } ?? "")) }
        lastFrameAt = Date()
        if redactionEnabled {
            let (redacted, n) = FaceEngine.redactFaces(in: image)
            frame = redacted
            redactedFaces = n
        } else {
            frame = image
        }
        if motionEnabled, let cg = (frame ?? image).cgImage { updateMotion(FaceEngine.luminance(cg)) }
    }

    // MARK: MJPEG

    private func startMJPEG() {
        guard let url = URL(string: feed.url) else { state = .failed("Bad URL"); return }
        let stream = MJPEGStream(url: url)
        stream.onFrame = { [weak self] data in
            Task { @MainActor in if let img = UIImage(data: data) { self?.handle(image: img, latency: nil) } }
        }
        stream.onEnd = { [weak self] error in
            Task { @MainActor in self?.scheduleReconnect(error?.localizedDescription ?? "stream ended") }
        }
        mjpeg = stream
        stream.start()
    }

    private func updateMotion(_ luma: [UInt8]) {
        if let last = lastLuma {
            motionLevel = MotionDetector.changedFraction(previous: last, current: luma)
            motionDetected = motionLevel >= 0.02
        }
        lastLuma = luma
    }

    /// One-shot connection diagnostics (DNS/TLS/HTTP status/latency/content type).
    func runDiagnostics() async {
        guard let url = URL(string: feed.url) else { log("Invalid URL"); return }
        log("Diagnostics: host \(url.host ?? "?") scheme \(url.scheme ?? "?")")
        let start = Date()
        do {
            var req = URLRequest(url: url)
            req.httpMethod = feed.kind == .mjpeg ? "HEAD" : "GET"
            req.timeoutInterval = 15
            let (data, resp) = try await HTTP.session.data(for: req)
            let http = resp as? HTTPURLResponse
            log(String(format: "HTTP %d · %.0f ms · %@ · %d bytes", http?.statusCode ?? 0, Date().timeIntervalSince(start) * 1000,
                       http?.value(forHTTPHeaderField: "Content-Type") ?? "?", data.count))
            if feed.kind == .hls, let text = String(data: data.prefix(200), encoding: .utf8) {
                log(text.hasPrefix("#EXTM3U") ? "Valid HLS playlist" : "Response is not an HLS playlist")
            }
        } catch {
            log("Failed: \(error.localizedDescription)")
        }
    }
}

/// Minimal multipart MJPEG reader: extracts JPEG frames by SOI/EOI markers.
final class MJPEGStream: NSObject, URLSessionDataDelegate {
    let url: URL
    var onFrame: ((Data) -> Void)?
    var onEnd: ((Error?) -> Void)?
    private var buffer = Data()
    private var session: URLSession?

    init(url: URL) { self.url = url }

    func start() {
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        session = s
        s.dataTask(with: url).resume()
    }

    func cancel() {
        session?.invalidateAndCancel()
        session = nil
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        while let start = buffer.range(of: Data([0xFF, 0xD8])), let end = buffer.range(of: Data([0xFF, 0xD9]), in: start.upperBound..<buffer.endIndex) {
            let frame = buffer.subdata(in: start.lowerBound..<end.upperBound)
            buffer.removeSubrange(buffer.startIndex..<end.upperBound)
            onFrame?(frame)
        }
        if buffer.count > 8_000_000 { buffer.removeAll() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if (error as? URLError)?.code == .cancelled { return }
        onEnd?(error)
    }
}
