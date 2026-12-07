import Foundation

// MARK: - FAMILY SAFETY ENGINE
// Locations only ever come from voluntary check-ins. Nothing here infers movement between check-ins.

public enum CheckInMethod: String, Codable, CaseIterable, Sendable {
    case sharedByRelative = "Shared by relative"
    case ownerSelf = "Owner check-in"
    case verifiedStation = "Face-verified check-in station"
    case manualEntry = "Entered by owner on relative's behalf"
}

public struct CheckIn: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var personID: UUID
    public var timestamp: Date
    public var latitude: Double?
    public var longitude: Double?
    public var placeName: String
    public var method: CheckInMethod
    public var faceVerificationScore: Double?
    public var note: String

    public init(id: UUID = UUID(), personID: UUID, timestamp: Date = Date(), latitude: Double? = nil, longitude: Double? = nil,
                placeName: String, method: CheckInMethod, faceVerificationScore: Double? = nil, note: String = "") {
        self.id = id
        self.personID = personID
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.placeName = placeName
        self.method = method
        self.faceVerificationScore = faceVerificationScore
        self.note = note
    }
}

public struct CheckInRequest: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var personID: UUID
    public var requestedAt: Date
    public init(id: UUID = UUID(), personID: UUID, requestedAt: Date = Date()) {
        self.id = id
        self.personID = personID
        self.requestedAt = requestedAt
    }
}

public enum SafetyStatus: String, Codable, CaseIterable, Sendable {
    case confirmed = "Confirmed check-in"
    case awaiting = "Awaiting check-in"
    case outdated = "Information outdated"
    case unknown = "Location unknown"
    case deceased = "Deceased — historical records only"
    case cameraUnavailable = "Camera unavailable"

    public var symbol: String {
        switch self {
        case .confirmed: return "checkmark.seal.fill"
        case .awaiting: return "hourglass"
        case .outdated: return "clock.badge.exclamationmark"
        case .unknown: return "questionmark.circle"
        case .deceased: return "leaf"
        case .cameraUnavailable: return "video.slash"
        }
    }
}

public struct SafetyStatusPolicy: Codable, Hashable, Sendable {
    /// A check-in younger than this is shown as confirmed.
    public var freshWindow: TimeInterval
    public init(freshWindow: TimeInterval = 6 * 3600) { self.freshWindow = freshWindow }

    public func status(for person: Person, lastCheckIn: CheckIn?, openRequest: CheckInRequest?, now: Date = Date()) -> SafetyStatus {
        if person.status == .deceased { return .deceased }
        if let req = openRequest, req.requestedAt > (lastCheckIn?.timestamp ?? .distantPast) { return .awaiting }
        guard let c = lastCheckIn else { return .unknown }
        if c.latitude == nil || c.longitude == nil { return .unknown }
        return now.timeIntervalSince(c.timestamp) <= freshWindow ? .confirmed : .outdated
    }

    public static func ageDescription(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "\(s)s ago" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86400 { return "\(s / 3600)h \((s % 3600) / 60)m ago" }
        return "\(s / 86400)d ago"
    }
}

// MARK: - Consent management

public enum ConsentScope: String, Codable, CaseIterable, Sendable {
    case faceEnrollment = "Face enrollment"
    case stationVerification = "Check-in station verification"
    case checkInSharing = "Check-in sharing"
    case photoArchive = "Photo archive"
}

public enum ConsentGrantor: String, Codable, CaseIterable, Sendable {
    case personThemself = "The person themself"
    case parentOrGuardian = "Parent or legal guardian"
    case ownerForDeceased = "Owner (deceased relative, historical photos)"
}

public struct ConsentRecord: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var personID: UUID
    public var scope: ConsentScope
    public var grantor: ConsentGrantor
    public var grantedAt: Date
    public var revokedAt: Date?
    public var note: String

    public init(id: UUID = UUID(), personID: UUID, scope: ConsentScope, grantor: ConsentGrantor, grantedAt: Date = Date(), revokedAt: Date? = nil, note: String = "") {
        self.id = id
        self.personID = personID
        self.scope = scope
        self.grantor = grantor
        self.grantedAt = grantedAt
        self.revokedAt = revokedAt
        self.note = note
    }

    public var isActive: Bool { revokedAt == nil }
}

public enum ConsentLedger {
    public enum Decision: Equatable, Sendable { case allowed, denied(String) }

    public static func check(_ scope: ConsentScope, for person: Person, records: [ConsentRecord]) -> Decision {
        let active = records.filter { $0.personID == person.id && $0.scope == scope && $0.isActive }
        if person.status == .deceased {
            // Historical photos of deceased relatives may be organised by the owner; station verification is meaningless.
            if scope == .stationVerification || scope == .checkInSharing { return .denied("Not applicable to deceased relatives") }
            return .allowed
        }
        if person.isOwner { return .allowed }
        guard let grant = active.first else { return .denied("No active \(scope.rawValue.lowercased()) consent recorded for \(person.fullName)") }
        if grant.grantor == .ownerForDeceased { return .denied("Owner-for-deceased consent cannot cover a living person") }
        return .allowed
    }
}
