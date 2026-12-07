import Foundation

// MARK: - FACE MEMORY ENGINE (model-agnostic math; image work lives in the iOS app using Vision / Core ML)

public struct FaceTemplate: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var profileID: UUID
    public var vector: [Float]
    public var modelIdentifier: String
    public var createdAt: Date
    public var sourceMediaID: UUID?

    public init(id: UUID = UUID(), profileID: UUID, vector: [Float], modelIdentifier: String, createdAt: Date = Date(), sourceMediaID: UUID? = nil) {
        self.id = id
        self.profileID = profileID
        self.vector = FaceMath.normalized(vector)
        self.modelIdentifier = modelIdentifier
        self.createdAt = createdAt
        self.sourceMediaID = sourceMediaID
    }
}

public enum ImageSource: String, Codable, CaseIterable, Sendable {
    case camera = "Taken in app"
    case video = "Frame from video"
    case photoLibrary = "Imported photo"
    case historicalScan = "Scanned historical photo"
    case sharedByRelative = "Shared by relative"
}

public struct VerificationEvent: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var date: Date
    public var score: Double
    public var accepted: Bool
    public var context: String
    public init(id: UUID = UUID(), date: Date = Date(), score: Double, accepted: Bool, context: String) {
        self.id = id
        self.date = date
        self.score = score
        self.accepted = accepted
        self.context = context
    }
}

public struct FaceProfile: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var personID: UUID          // family tree connection
    public var confirmedName: String   // manually confirmed by owner
    public var relationship: String
    public var profilePhotoID: UUID?
    public var photoIDs: [UUID]
    public var imageSources: [ImageSource]
    public var verificationHistory: [VerificationEvent]
    public var createdAt: Date

    public init(id: UUID = UUID(), personID: UUID, confirmedName: String, relationship: String, profilePhotoID: UUID? = nil,
                photoIDs: [UUID] = [], imageSources: [ImageSource] = [], verificationHistory: [VerificationEvent] = [], createdAt: Date = Date()) {
        self.id = id
        self.personID = personID
        self.confirmedName = confirmedName
        self.relationship = relationship
        self.profilePhotoID = profilePhotoID
        self.photoIDs = photoIDs
        self.imageSources = imageSources
        self.verificationHistory = verificationHistory
        self.createdAt = createdAt
    }
}

public enum FaceMath {
    public static func normalized(_ v: [Float]) -> [Float] {
        let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
        guard n > 0 else { return v }
        return v.map { $0 / n }
    }

    public static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<a.count { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        guard na > 0, nb > 0 else { return 0 }
        return Double(dot / (sqrt(na) * sqrt(nb)))
    }

    public static func euclidean(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count else { return .infinity }
        var s: Float = 0
        for i in 0..<a.count { let d = a[i] - b[i]; s += d * d }
        return Double(sqrt(s))
    }
}

/// One-to-one verification: "is this probe the enrolled person the station expects?" Never a 1:N search of strangers.
public struct FaceVerifier: Sendable {
    public enum Metric: String, Codable, Sendable { case cosine, euclidean }
    public var metric: Metric
    public var threshold: Double
    public var minimumTemplates: Int

    /// dlib/face_recognition 128-D embeddings use euclidean distance with 0.6 tolerance.
    public static let dlibDefault = FaceVerifier(metric: .euclidean, threshold: 0.6, minimumTemplates: 1)
    /// Conservative default for Vision feature prints / generic Core ML embeddings (cosine similarity).
    public static let cosineDefault = FaceVerifier(metric: .cosine, threshold: 0.82, minimumTemplates: 2)

    public init(metric: Metric, threshold: Double, minimumTemplates: Int) {
        self.metric = metric
        self.threshold = threshold
        self.minimumTemplates = minimumTemplates
    }

    public struct Result: Equatable, Sendable {
        public var score: Double
        public var accepted: Bool
        public var reason: String
    }

    public func verify(probe: [Float], against templates: [FaceTemplate], consent: ConsentLedger.Decision) -> Result {
        guard consent == .allowed else {
            if case .denied(let why) = consent { return Result(score: 0, accepted: false, reason: why) }
            return Result(score: 0, accepted: false, reason: "Consent required")
        }
        guard templates.count >= minimumTemplates else {
            return Result(score: 0, accepted: false, reason: "Enroll at least \(minimumTemplates) photo(s) first")
        }
        let p = FaceMath.normalized(probe)
        switch metric {
        case .cosine:
            let scores = templates.map { FaceMath.cosine(p, $0.vector) }.sorted(by: >)
            // Average of the best two (or one) templates reduces single-photo flukes.
            let top = Array(scores.prefix(2))
            let s = top.reduce(0, +) / Double(top.count)
            return Result(score: s, accepted: s >= threshold, reason: s >= threshold ? "Match above threshold" : "Below threshold")
        case .euclidean:
            let d = templates.map { FaceMath.euclidean(p, $0.vector) }.min() ?? .infinity
            let similarity = max(0, 1 - d)
            return Result(score: similarity, accepted: d <= threshold, reason: d <= threshold ? "Distance within tolerance" : "Distance above tolerance")
        }
    }
}

/// Evaluation notes for the three open-source projects referenced by the assignment.
public enum FaceModelEvaluation {
    public struct Entry: Sendable, Hashable {
        public var project: String
        public var license: String
        public var runtime: String
        public var onDeviceFeasibility: String
        public var decision: String
    }

    public static let entries: [Entry] = [
        .init(project: "ageitgey/face_recognition", license: "MIT (dlib models: Boost / CC0 for the ResNet weights)",
              runtime: "Python + dlib C++", onDeviceFeasibility: "Python cannot ship in an iOS app. The dlib ResNet-34 128-D embedding network can be ported/converted to Core ML.",
              decision: "Adopted its algorithm design: detect → align → 128-D embedding → euclidean distance (0.6 tolerance). Supported through the installable Core ML model slot (FaceVerifier.dlibDefault)."),
        .init(project: "exadel-inc/CompreFace", license: "Apache-2.0",
              runtime: "Docker server (Java/Python, InsightFace/FaceNet models)", onDeviceFeasibility: "Server architecture; not embeddable in iOS.",
              decision: "Not embedded. Can serve as the optional privately-hosted always-on server documented in docs/OBSERVATORY.md – never a third-party data center."),
        .init(project: "cmusatyalab/openface", license: "Apache-2.0",
              runtime: "Lua Torch / Python", onDeviceFeasibility: "nn4.small2 128-D model can be converted to Core ML (≈ 30 MB).",
              decision: "Supported through the installable Core ML model slot. Default build uses Apple Vision on-device feature prints so the IPA ships with zero downloaded weights."),
    ]
}
