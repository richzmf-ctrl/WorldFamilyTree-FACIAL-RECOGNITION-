import Foundation

// MARK: - Core genealogy models (WORLDTREEDNA / GENEALOGY ENGINE)

public enum LifeStatus: String, Codable, CaseIterable, Sendable {
    case living, deceased, unknown

    /// Unknown status is treated as living for every privacy decision.
    public var isProtectedAsLiving: Bool { self != .deceased }
}

public enum Sex: String, Codable, CaseIterable, Sendable {
    case male = "M", female = "F", unknown = "U"
}

public enum ParentLinkType: String, Codable, CaseIterable, Sendable {
    case biological, adoptive, step, foster, unknown

    public var gedcomPedigree: String? {
        switch self {
        case .biological: return "birth"
        case .adoptive: return "adopted"
        case .foster: return "foster"
        case .step, .unknown: return nil
        }
    }

    public init(gedcomPedigree: String) {
        switch gedcomPedigree.lowercased() {
        case "birth": self = .biological
        case "adopted": self = .adoptive
        case "foster": self = .foster
        case "step": self = .step
        default: self = .unknown
        }
    }
}

public enum EventType: String, Codable, CaseIterable, Sendable {
    case birth, death, burial, marriage, divorce, residence, census, military,
         occupation, immigration, emigration, adoption, education, baptism, obituary, custom

    public var gedcomTag: String {
        switch self {
        case .birth: return "BIRT"
        case .death: return "DEAT"
        case .burial: return "BURI"
        case .marriage: return "MARR"
        case .divorce: return "DIV"
        case .residence: return "RESI"
        case .census: return "CENS"
        case .military: return "_MILT"
        case .occupation: return "OCCU"
        case .immigration: return "IMMI"
        case .emigration: return "EMIG"
        case .adoption: return "ADOP"
        case .education: return "EDUC"
        case .baptism: return "BAPM"
        case .obituary: return "_OBIT"
        case .custom: return "EVEN"
        }
    }

    public init?(gedcomTag: String) {
        switch gedcomTag {
        case "MILI", "_MIL": self = .military
        case "CHR": self = .baptism
        default:
            guard let match = EventType.allCases.first(where: { $0.gedcomTag == gedcomTag }) else { return nil }
            self = match
        }
    }
}

/// A genealogical date as written in records ("12 MAR 1901", "ABT 1880", "BEF 1900").
public struct GenealogyDate: Codable, Hashable, Sendable, CustomStringConvertible {
    public var raw: String
    public var year: Int?
    public var month: Int?
    public var day: Int?
    public var qualifier: Qualifier

    public enum Qualifier: String, Codable, Sendable { case exact, about, before, after, between, estimated, calculated }

    private static let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]

    public init(raw: String) {
        self.raw = raw.trimmingCharacters(in: .whitespaces)
        let tokens = self.raw.uppercased().split(separator: " ").map(String.init)
        var qualifier: Qualifier = .exact
        var year: Int?
        var month: Int?
        var day: Int?
        for token in tokens {
            switch token {
            case "ABT", "ABOUT", "CIRCA", "C.": qualifier = .about
            case "BEF", "BEFORE": qualifier = .before
            case "AFT", "AFTER": qualifier = .after
            case "BET", "FROM": qualifier = .between
            case "EST": qualifier = .estimated
            case "CAL": qualifier = .calculated
            default:
                if let m = GenealogyDate.months.firstIndex(of: String(token.prefix(3))), token.count >= 3, Int(token) == nil {
                    if month == nil { month = m + 1 }
                } else if let n = Int(token.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) {
                    if n > 31 || (token.count == 4) {
                        if year == nil { year = n }
                    } else if day == nil {
                        day = n
                    }
                } else if token.count >= 4, let n = Int(token.prefix(4)) { // e.g. 1750/51
                    if year == nil { year = n }
                }
            }
        }
        self.qualifier = qualifier
        self.year = year
        self.month = month
        self.day = year == nil ? nil : day
    }

    public init(year: Int, month: Int? = nil, day: Int? = nil, qualifier: Qualifier = .exact) {
        var parts: [String] = []
        switch qualifier {
        case .about: parts.append("ABT")
        case .before: parts.append("BEF")
        case .after: parts.append("AFT")
        case .estimated: parts.append("EST")
        case .calculated: parts.append("CAL")
        case .exact, .between: break
        }
        if let day, month != nil { parts.append(String(day)) }
        if let month, (1...12).contains(month) { parts.append(GenealogyDate.months[month - 1]) }
        parts.append(String(year))
        self.raw = parts.joined(separator: " ")
        self.year = year
        self.month = month
        self.day = day
        self.qualifier = qualifier
    }

    public var description: String { raw }

    /// Fractional year used for ordering/conflict checks.
    public var sortValue: Double? {
        guard let year else { return nil }
        return Double(year) + Double((month ?? 1) - 1) / 12.0 + Double((day ?? 1) - 1) / 365.0
    }

    public var isApproximate: Bool { qualifier != .exact }
}

public struct LifeEvent: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var type: EventType
    public var date: GenealogyDate?
    public var place: String?
    public var latitude: Double?
    public var longitude: Double?
    public var detail: String?
    public var citationIDs: [UUID]

    public init(id: UUID = UUID(), type: EventType, date: GenealogyDate? = nil, place: String? = nil,
                latitude: Double? = nil, longitude: Double? = nil, detail: String? = nil, citationIDs: [UUID] = []) {
        self.id = id
        self.type = type
        self.date = date
        self.place = place
        self.latitude = latitude
        self.longitude = longitude
        self.detail = detail
        self.citationIDs = citationIDs
    }

    public var hasCoordinate: Bool { latitude != nil && longitude != nil }
}

public struct Person: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var gedcomID: String?
    public var givenName: String
    public var surname: String
    public var previousSurnames: [String]
    public var nickname: String?
    public var sex: Sex
    public var status: LifeStatus
    public var events: [LifeEvent]
    public var biography: String
    public var notes: [String]
    public var isOwner: Bool
    public var researchTags: [String]
    public var emergencyNotes: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), gedcomID: String? = nil, givenName: String, surname: String,
                previousSurnames: [String] = [], nickname: String? = nil, sex: Sex = .unknown,
                status: LifeStatus = .unknown, events: [LifeEvent] = [], biography: String = "",
                notes: [String] = [], isOwner: Bool = false, researchTags: [String] = [],
                emergencyNotes: String? = nil, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.gedcomID = gedcomID
        self.givenName = givenName
        self.surname = surname
        self.previousSurnames = previousSurnames
        self.nickname = nickname
        self.sex = sex
        self.status = status
        self.events = events
        self.biography = biography
        self.notes = notes
        self.isOwner = isOwner
        self.researchTags = researchTags
        self.emergencyNotes = emergencyNotes
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var fullName: String {
        [givenName, surname].filter { !$0.isEmpty }.joined(separator: " ").ifEmpty("Unnamed")
    }

    public func firstEvent(_ type: EventType) -> LifeEvent? { events.first { $0.type == type } }
    public var birth: LifeEvent? { firstEvent(.birth) }
    public var death: LifeEvent? { firstEvent(.death) }
    public var birthYear: Int? { birth?.date?.year }
    public var deathYear: Int? { death?.date?.year }

    public var lifespanText: String {
        let b = birthYear.map(String.init) ?? "?"
        switch status {
        case .deceased: return "\(b) – \(deathYear.map(String.init) ?? "?")"
        case .living: return "b. \(b)"
        case .unknown: return birthYear == nil ? "" : "b. \(b)"
        }
    }

    public mutating func upsertEvent(_ event: LifeEvent) {
        if let i = events.firstIndex(where: { $0.id == event.id }) { events[i] = event } else { events.append(event) }
        updatedAt = Date()
    }
}

public struct ParentLink: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var parentID: UUID
    public var childID: UUID
    public var type: ParentLinkType
    public var citationIDs: [UUID]

    public init(id: UUID = UUID(), parentID: UUID, childID: UUID, type: ParentLinkType = .biological, citationIDs: [UUID] = []) {
        self.id = id
        self.parentID = parentID
        self.childID = childID
        self.type = type
        self.citationIDs = citationIDs
    }
}

public struct Partnership: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var partnerA: UUID
    public var partnerB: UUID
    public var marriage: LifeEvent?
    public var divorced: Bool
    public var gedcomID: String?

    public init(id: UUID = UUID(), partnerA: UUID, partnerB: UUID, marriage: LifeEvent? = nil, divorced: Bool = false, gedcomID: String? = nil) {
        self.id = id
        self.partnerA = partnerA
        self.partnerB = partnerB
        self.marriage = marriage
        self.divorced = divorced
        self.gedcomID = gedcomID
    }

    public func involves(_ id: UUID) -> Bool { partnerA == id || partnerB == id }
    public func other(than id: UUID) -> UUID? { partnerA == id ? partnerB : (partnerB == id ? partnerA : nil) }
}

/// GEDCOM QUAY scale.
public enum EvidenceQuality: Int, Codable, CaseIterable, Comparable, Sendable {
    case unreliable = 0, questionable = 1, secondary = 2, primary = 3
    public static func < (l: Self, r: Self) -> Bool { l.rawValue < r.rawValue }
    public var label: String {
        switch self {
        case .unreliable: return "Unreliable"
        case .questionable: return "Questionable"
        case .secondary: return "Secondary"
        case .primary: return "Primary / direct"
        }
    }
}

public struct SourceCitation: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var gedcomID: String?
    public var title: String
    public var author: String?
    public var repository: String?
    public var url: String?
    public var page: String?
    public var quality: EvidenceQuality
    public var accessed: Date
    public var note: String?

    public init(id: UUID = UUID(), gedcomID: String? = nil, title: String, author: String? = nil, repository: String? = nil,
                url: String? = nil, page: String? = nil, quality: EvidenceQuality = .secondary, accessed: Date = Date(), note: String? = nil) {
        self.id = id
        self.gedcomID = gedcomID
        self.title = title
        self.author = author
        self.repository = repository
        self.url = url
        self.page = page
        self.quality = quality
        self.accessed = accessed
        self.note = note
    }
}

public struct DNAMatch: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var matchName: String
    public var sharedCentimorgans: Double
    public var segments: Int?
    public var longestSegment: Double?
    public var testingCompany: String
    public var linkedPersonID: UUID?
    public var note: String

    public init(id: UUID = UUID(), matchName: String, sharedCentimorgans: Double, segments: Int? = nil,
                longestSegment: Double? = nil, testingCompany: String = "User provided", linkedPersonID: UUID? = nil, note: String = "") {
        self.id = id
        self.matchName = matchName
        self.sharedCentimorgans = sharedCentimorgans
        self.segments = segments
        self.longestSegment = longestSegment
        self.testingCompany = testingCompany
        self.linkedPersonID = linkedPersonID
        self.note = note
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
