import Foundation
import UIKit
import Vision
import CoreML
import CoreImage
import CoreImage.CIFilterBuiltins
import AVFoundation
import EarthwatchCore

struct DetectedFace: Identifiable {
    let id = UUID()
    let crop: UIImage
    /// Normalized Vision bounding box (origin bottom-left).
    let boundingBox: CGRect
    let confidence: Float
}

/// FACE MEMORY ENGINE: on-device detection (Vision) and embeddings (Vision feature print or an installed Core ML model).
enum FaceEngine {
    static let visionModelID = "apple-vision-featureprint"

    static func activeModelIdentifier(settings: OSSettings, modelsDirectory: URL) -> String {
        if let id = settings.activeFaceModelID, ModelManager.exists(id, in: modelsDirectory) { return "coreml:\(id)" }
        return visionModelID
    }

    static func detectFaces(in source: UIImage) throws -> [DetectedFace] {
        let image = source.normalizedUp()
        guard let cg = image.cgImage else { return [] }
        let request = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        let W = CGFloat(cg.width), H = CGFloat(cg.height)
        return (request.results ?? []).compactMap { obs in
            let bb = obs.boundingBox
            var rect = CGRect(x: bb.minX * W, y: (1 - bb.maxY) * H, width: bb.width * W, height: bb.height * H)
            rect = rect.insetBy(dx: -rect.width * 0.2, dy: -rect.height * 0.25).intersection(CGRect(x: 0, y: 0, width: W, height: H))
            guard rect.width > 20, rect.height > 20, let crop = cg.cropping(to: rect.integral) else { return nil }
            return DetectedFace(crop: UIImage(cgImage: crop), boundingBox: bb, confidence: obs.confidence)
        }
    }

    enum EmbeddingError: LocalizedError {
        case noImage, noOutput, modelLoad(String)
        var errorDescription: String? {
            switch self {
            case .noImage: return "Image could not be read"
            case .noOutput: return "The model produced no embedding"
            case .modelLoad(let m): return "Model failed to load: \(m)"
            }
        }
    }

    static func embedding(for face: UIImage, settings: OSSettings, modelsDirectory: URL) throws -> (vector: [Float], modelID: String) {
        guard let cg = face.normalizedUp(maxDimension: 512).cgImage else { throw EmbeddingError.noImage }
        if let id = settings.activeFaceModelID, ModelManager.exists(id, in: modelsDirectory) {
            let vector = try coreMLEmbedding(cg, modelURL: ModelManager.url(for: id, in: modelsDirectory))
            return (vector, "coreml:\(id)")
        }
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFill
        try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        guard let obs = request.results?.first else { throw EmbeddingError.noOutput }
        return (floats(from: obs), visionModelID)
    }

    private static func floats(from obs: VNFeaturePrintObservation) -> [Float] {
        let data = obs.data
        switch obs.elementType {
        case .float:
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        case .double:
            return data.withUnsafeBytes { Array($0.bindMemory(to: Double.self)).map(Float.init) }
        default:
            return []
        }
    }

    private static var modelCache: [URL: VNCoreMLModel] = [:]

    private static func coreMLEmbedding(_ cg: CGImage, modelURL: URL) throws -> [Float] {
        let vnModel: VNCoreMLModel
        if let cached = modelCache[modelURL] {
            vnModel = cached
        } else {
            do {
                let config = MLModelConfiguration()
                config.computeUnits = .all
                vnModel = try VNCoreMLModel(for: try MLModel(contentsOf: modelURL, configuration: config))
                modelCache[modelURL] = vnModel
            } catch { throw EmbeddingError.modelLoad(error.localizedDescription) }
        }
        let request = VNCoreMLRequest(model: vnModel)
        request.imageCropAndScaleOption = .scaleFill
        try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        guard let obs = request.results?.first as? VNCoreMLFeatureValueObservation, let array = obs.featureValue.multiArrayValue else {
            throw EmbeddingError.noOutput
        }
        var out = [Float](repeating: 0, count: array.count)
        for i in 0..<array.count { out[i] = array[i].floatValue }
        return out
    }

    static func verifier(settings: OSSettings) -> FaceVerifier {
        settings.faceMetricEuclidean
            ? FaceVerifier(metric: .euclidean, threshold: settings.faceThreshold, minimumTemplates: 1)
            : FaceVerifier(metric: .cosine, threshold: settings.faceThreshold, minimumTemplates: 2)
    }

    // MARK: Privacy redaction (public cameras): pixelate every detected face. No identification is ever performed.

    static let ciContext = CIContext()

    static func redactFaces(in source: UIImage) -> (UIImage, Int) {
        let image = source.normalizedUp(maxDimension: 1600)
        guard let cg = image.cgImage else { return (source, 0) }
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        let faces = request.results ?? []
        guard !faces.isEmpty else { return (image, 0) }
        let ci = CIImage(cgImage: cg)
        let pixellate = CIFilter.pixellate()
        pixellate.inputImage = ci
        pixellate.scale = Float(max(ci.extent.width, ci.extent.height) / 40)
        guard let pix = pixellate.outputImage?.cropped(to: ci.extent) else { return (image, 0) }
        var output = ci
        for f in faces {
            let r = VNImageRectForNormalizedRect(f.boundingBox, Int(ci.extent.width), Int(ci.extent.height)).insetBy(dx: -12, dy: -12)
            output = pix.cropped(to: r).composited(over: output)
        }
        guard let result = ciContext.createCGImage(output, from: ci.extent) else { return (image, faces.count) }
        return (UIImage(cgImage: result), faces.count)
    }

    /// Normalized face boxes for overlay redaction on live video.
    static func faceBoxes(in pixelBuffer: CVPixelBuffer) -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:]).perform([request])
        return (request.results ?? []).map(\.boundingBox)
    }

    /// Downscaled grayscale luminance for anonymous motion detection.
    static func luminance(_ cg: CGImage, size: Int = 64) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: size * size)
        let space = CGColorSpaceCreateDeviceGray()
        pixels.withUnsafeMutableBytes { buf in
            if let ctx = CGContext(data: buf.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size, space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                ctx.interpolationQuality = .low
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))
            }
        }
        return pixels
    }

    // MARK: Video

    static func frames(fromVideo url: URL, maxFrames: Int = 8) async -> [UIImage] {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1600, height: 1600)
        guard let duration = try? await asset.load(.duration) else { return [] }
        let seconds = max(0.1, CMTimeGetSeconds(duration))
        let count = max(1, min(maxFrames, Int(seconds / 1.5) + 1))
        var images: [UIImage] = []
        for i in 0..<count {
            let t = CMTime(seconds: seconds * Double(i) / Double(count), preferredTimescale: 600)
            if let cg = try? await generator.image(at: t).image { images.append(UIImage(cgImage: cg)) }
        }
        return images
    }
}

/// Owner-installed local Core ML models (e.g. converted OpenFace nn4.small2 or dlib ResNet face embedders).
enum ModelManager {
    struct InstalledModel: Identifiable, Hashable {
        var id: String
        var url: URL
        var sizeBytes: Int64
        var inputDescription: String
        var outputDescription: String
    }

    static func url(for id: String, in dir: URL) -> URL { dir.appendingPathComponent(id).appendingPathExtension("mlmodelc") }
    static func exists(_ id: String, in dir: URL) -> Bool { FileManager.default.fileExists(atPath: url(for: id, in: dir).path) }

    /// Compiles a .mlmodel (or .mlpackage) on-device and stores the compiled model locally.
    static func install(from source: URL, into dir: URL) async throws -> InstalledModel {
        let accessing = source.startAccessingSecurityScopedResource()
        defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(source.lastPathComponent)
        try? FileManager.default.removeItem(at: tmp)
        try FileManager.default.copyItem(at: source, to: tmp)
        let compiled = try await MLModel.compileModel(at: tmp)
        let id = source.deletingPathExtension().lastPathComponent.replacingOccurrences(of: " ", with: "_")
        let dest = url(for: id, in: dir)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: compiled, to: dest)
        try? FileManager.default.removeItem(at: tmp)
        guard let m = list(in: dir).first(where: { $0.id == id }) else { throw FaceEngine.EmbeddingError.modelLoad("Install failed") }
        return m
    }

    static func list(in dir: URL) -> [InstalledModel] {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.pathExtension == "mlmodelc" }.map { url in
            let id = url.deletingPathExtension().lastPathComponent
            var input = "?", output = "?"
            if let m = try? MLModel(contentsOf: url) {
                input = m.modelDescription.inputDescriptionsByName.map { "\($0.key): \(describe($0.value))" }.joined(separator: ", ")
                output = m.modelDescription.outputDescriptionsByName.map { "\($0.key): \(describe($0.value))" }.joined(separator: ", ")
            }
            return InstalledModel(id: id, url: url, sizeBytes: directorySize(url), inputDescription: input, outputDescription: output)
        }
    }

    static func remove(_ id: String, in dir: URL) { try? FileManager.default.removeItem(at: url(for: id, in: dir)) }

    private static func describe(_ f: MLFeatureDescription) -> String {
        switch f.type {
        case .image: return "image \(f.imageConstraint.map { "\($0.pixelsWide)×\($0.pixelsHigh)" } ?? "")"
        case .multiArray: return "array \(f.multiArrayConstraint?.shape.map(\.stringValue).joined(separator: "×") ?? "")"
        default: return "other"
        }
    }

    private static func directorySize(_ url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e { total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }
}
