import UIKit
import Vision
import AVFoundation

struct DetectedFace: Identifiable {
    let id = UUID()
    let crop: UIImage
    let featurePrint: Data?
    let revision: Int
    var match: FaceMatch?
}

struct FaceMatch: Equatable {
    let personID: UUID
    let confidence: Int
}

struct KnownFace {
    let personID: UUID
    let observation: VNFeaturePrintObservation
    let revision: Int
}

/// On-device face detection (Apple Vision) and matching against faces you have tagged in your own tree.
enum FaceEngine {
    static func upright(_ image: UIImage, maxDimension: CGFloat = 2000) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let scale = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    static func detectFaces(in image: UIImage) -> [DetectedFace] {
        let img = upright(image)
        guard let cg = img.cgImage else { return [] }
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do { try handler.perform([request]) } catch { return [] }
        let observations = request.results ?? []
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        var faces: [DetectedFace] = []
        for obs in observations {
            let bb = obs.boundingBox
            var rect = CGRect(x: bb.minX * w, y: (1 - bb.maxY) * h, width: bb.width * w, height: bb.height * h)
            rect = rect.insetBy(dx: -rect.width * 0.25, dy: -rect.height * 0.25).intersection(bounds).integral
            guard rect.width > 24, rect.height > 24, let cropCG = cg.cropping(to: rect) else { continue }
            let fp = featurePrintData(for: cropCG)
            faces.append(DetectedFace(crop: UIImage(cgImage: cropCG), featurePrint: fp.data, revision: fp.revision))
        }
        return faces
    }

    static func featurePrintObservation(for cg: CGImage) -> (observation: VNFeaturePrintObservation?, revision: Int) {
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFill
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([request])
            return (request.results?.first, request.revision)
        } catch {
            return (nil, request.revision)
        }
    }

    static func featurePrintData(for cg: CGImage) -> (data: Data?, revision: Int) {
        let r = featurePrintObservation(for: cg)
        guard let obs = r.observation else { return (nil, r.revision) }
        let data = try? NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true)
        return (data, r.revision)
    }

    static func observation(_ data: Data) -> VNFeaturePrintObservation? {
        try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data)
    }

    /// 0…1 similarity estimate between two face feature prints of the same revision.
    static func similarity(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation, revision: Int) -> Double? {
        var distance: Float = 0
        do { try a.computeDistance(&distance, to: b) } catch { return nil }
        let scale: Double = revision >= 2 ? 1.1 : 22
        return max(0, min(1, 1 - Double(distance) / scale))
    }

    static func prepare(_ samples: [FaceSample]) -> [KnownFace] {
        samples.compactMap { s in
            guard let d = s.featurePrint, let o = observation(d) else { return nil }
            return KnownFace(personID: s.personID, observation: o, revision: s.revision)
        }
    }

    static func bestMatch(_ obs: VNFeaturePrintObservation, revision: Int, known: [KnownFace]) -> FaceMatch? {
        var best: [UUID: Double] = [:]
        for k in known where k.revision == revision {
            guard let sim = similarity(obs, k.observation, revision: revision) else { continue }
            best[k.personID] = max(best[k.personID] ?? 0, sim)
        }
        guard let top = best.max(by: { $0.value < $1.value }) else { return nil }
        return FaceMatch(personID: top.key, confidence: Int((top.value * 100).rounded()))
    }

    static func bestMatch(_ face: DetectedFace, known: [KnownFace]) -> FaceMatch? {
        guard let d = face.featurePrint, let o = observation(d) else { return nil }
        return bestMatch(o, revision: face.revision, known: known)
    }

    static func frames(from url: URL, maxFrames: Int = 24) -> [UIImage] {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1600, height: 1600)
        let duration = CMTimeGetSeconds(asset.duration)
        guard duration.isFinite, duration > 0 else { return [] }
        let step = max(0.75, duration / Double(maxFrames))
        var images: [UIImage] = []
        var t = 0.0
        while t < duration && images.count < maxFrames {
            if let cg = try? generator.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) {
                images.append(UIImage(cgImage: cg))
            }
            t += step
        }
        return images
    }

    /// Detects faces across a video and removes repeats of the same face.
    static func detectFaces(inVideo url: URL) -> [DetectedFace] {
        var unique: [(face: DetectedFace, obs: VNFeaturePrintObservation?)] = []
        for frame in frames(from: url) {
            for f in detectFaces(in: frame) {
                let obs = f.featurePrint.flatMap { observation($0) }
                var duplicate = false
                if let obs {
                    for u in unique {
                        guard let uo = u.obs, let sim = similarity(obs, uo, revision: f.revision) else { continue }
                        if sim > 0.72 { duplicate = true; break }
                    }
                }
                if !duplicate { unique.append((f, obs)) }
                if unique.count >= 40 { break }
            }
        }
        return unique.map { $0.face }
    }
}
