import AVFoundation
import SwiftUI
import Vision
import CoreImage

final class LiveFaceScanner: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    struct LiveFace: Identifiable {
        let id = UUID()
        let box: CGRect
        let match: FaceMatch?
    }

    @Published var faces: [LiveFace] = []
    @Published var imageSize: CGSize = .zero
    @Published var permissionDenied = false

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "worldfamilytree.camera")
    private var known: [KnownFace] = []
    private var lastRun = Date.distantPast
    private var configured = false
    private let ciContext = CIContext()

    func start(samples: [FaceSample]) {
        let prepared = FaceEngine.prepare(samples)
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self else { return }
            guard granted else {
                DispatchQueue.main.async { self.permissionDenied = true }
                return
            }
            self.queue.async {
                self.known = prepared
                self.configureIfNeeded()
                if !self.session.isRunning { self.session.startRunning() }
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func configureIfNeeded() {
        guard !configured else { return }
        session.beginConfiguration()
        session.sessionPreset = .high
        if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
           let input = try? AVCaptureDeviceInput(device: device),
           session.canAddInput(input) {
            session.addInput(input)
        }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        configured = true
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard Date().timeIntervalSince(lastRun) > 0.4,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastRun = Date()
        let image = CIImage(cvPixelBuffer: pixelBuffer).oriented(.right)
        let extent = image.extent
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        try? handler.perform([request])
        var results: [LiveFace] = []
        let faceObservations = request.results ?? []
        let useEncodings = FaceEngine.usesFaceRecognition && known.contains { $0.encoding != nil }
        var frameCG: CGImage?
        if useEncodings && !faceObservations.isEmpty { frameCG = ciContext.createCGImage(image, from: extent) }
        for obs in faceObservations {
            let bb = obs.boundingBox
            var rect = CGRect(x: extent.minX + bb.minX * extent.width,
                              y: extent.minY + bb.minY * extent.height,
                              width: bb.width * extent.width,
                              height: bb.height * extent.height)
            rect = rect.insetBy(dx: -rect.width * 0.25, dy: -rect.height * 0.25).intersection(extent)
            var match: FaceMatch?
            if useEncodings, let frame = frameCG {
                let faceRect = CGRect(x: bb.minX * extent.width, y: (1 - bb.maxY) * extent.height,
                                      width: bb.width * extent.width, height: bb.height * extent.height)
                if let enc = FaceEngine.encoding(for: frame, faceRect: faceRect) {
                    match = FaceEngine.bestMatch(encoding: enc, known: known)
                }
            } else if !known.isEmpty, let cg = ciContext.createCGImage(image, from: rect) {
                let fp = FaceEngine.featurePrintObservation(for: cg)
                if let o = fp.observation { match = FaceEngine.bestMatch(o, revision: fp.revision, known: known) }
            }
            results.append(LiveFace(box: bb, match: match))
        }
        let size = extent.size
        DispatchQueue.main.async {
            self.faces = results
            self.imageSize = size
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}
