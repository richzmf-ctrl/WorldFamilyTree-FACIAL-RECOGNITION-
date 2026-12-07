import Foundation

enum Sex: String, Codable, CaseIterable, Identifiable {
    case male = "M"
    case female = "F"
    case unknown = "U"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .male: return "Male"
        case .female: return "Female"
        case .unknown: return "Unknown"
        }
    }
}

struct Person: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var givenName: String = ""
    var surname: String = ""
    var sex: Sex = .unknown
    var birthDate: String?
    var birthPlace: String?
    var deathDate: String?
    var deathPlace: String?
    var occupation: String?
    var fatherID: UUID?
    var motherID: UUID?
    var spouseIDs: [UUID] = []
    var notes: String = ""
    var yDNAHaplogroup: String?
    var mtDNAHaplogroup: String?
    var sourceTree: String = "My Tree"
    var gedcomID: String?
    var wikidataID: String?
    var wikiTreeID: String?
    var isFamous: Bool = false
    var famousDescription: String?
    var lastResearched: Date?

    var fullName: String {
        let name = [givenName, surname]
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return name.isEmpty ? "Unnamed" : name
    }

    var birthYear: Int? { DateText.year(from: birthDate) }
    var deathYear: Int? { DateText.year(from: deathDate) }

    var lifespan: String {
        switch (birthYear, deathYear) {
        case let (b?, d?): return "\(b) – \(d)"
        case let (b?, nil): return "b. \(b)"
        case let (nil, d?): return "d. \(d)"
        default: return ""
        }
    }

    var initials: String {
        let a = givenName.first.map(String.init) ?? ""
        let b = surname.first.map(String.init) ?? ""
        let s = (a + b).uppercased()
        return s.isEmpty ? "?" : s
    }
}

enum DateText {
    /// Pulls the first 4-digit year out of a free-form / GEDCOM date such as "ABT 12 MAR 1850".
    static func year(from text: String?) -> Int? {
        guard let text else { return nil }
        var digits = ""
        for ch in text {
            if ch.isASCII && ch.isNumber {
                digits.append(ch)
                if digits.count == 4 {
                    return Int(digits)
                }
            } else {
                digits = ""
            }
        }
        return nil
    }
}

struct FaceSample: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var personID: UUID
    var imageFileName: String
    var featurePrint: Data?
    var revision: Int
    var createdAt: Date = Date()
    /// face_recognition 128-d encoding (Float32 x 128).
    var encoding: Data?
}

struct DNAMatch: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var sharedCM: Double
    var longestBlock: Double?
    var ancestralSurnames: String = ""
    var yHaplogroup: String?
    var mtHaplogroup: String?
    var linkedPersonID: UUID?
    var notes: String = ""
    var source: String = "Manual"
}

enum FindingKind: String, Codable {
    case recordMatch
    case famousMatch
    case famousRelative
    case treeMerge
}

enum FindingStatus: String, Codable {
    case new
    case accepted
    case dismissed
}

struct ResearchFinding: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var personID: UUID
    var kind: FindingKind
    var title: String
    var detail: String
    var confidence: Int
    var wikidataID: String?
    var url: String?
    var status: FindingStatus = .new
    var date: Date = Date()
    /// WikiTree profile key for record matches.
    var externalKey: String?
}

struct TreeData: Codable {
    var people: [UUID: Person] = [:]
    var faces: [FaceSample] = []
    var dnaMatches: [DNAMatch] = []
    var findings: [ResearchFinding] = []
    var homePersonID: UUID?
}

enum Route: Hashable {
    case person(UUID)
    case pedigree(UUID)
    case dnaMatch(UUID)
}
