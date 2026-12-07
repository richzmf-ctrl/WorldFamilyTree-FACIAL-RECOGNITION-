import Foundation

// MARK: - Text similarity

public enum NameMatcher {
    public static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let allowed = folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
        return String(String.UnicodeScalarView(allowed)).split(separator: " ").joined(separator: " ")
    }

    /// Jaro-Winkler similarity in 0...1.
    public static func jaroWinkler(_ a: String, _ b: String) -> Double {
        let s1 = Array(normalize(a)), s2 = Array(normalize(b))
        if s1.isEmpty && s2.isEmpty { return 1 }
        if s1.isEmpty || s2.isEmpty { return 0 }
        let window = max(0, max(s1.count, s2.count) / 2 - 1)
        var m1 = [Bool](repeating: false, count: s1.count)
        var m2 = [Bool](repeating: false, count: s2.count)
        var matches = 0
        for i in 0..<s1.count {
            let lo = max(0, i - window), hi = min(s2.count - 1, i + window)
            if lo > hi { continue }
            for j in lo...hi where !m2[j] && s1[i] == s2[j] {
                m1[i] = true; m2[j] = true; matches += 1; break
            }
        }
        guard matches > 0 else { return 0 }
        var t = 0, k = 0
        for i in 0..<s1.count where m1[i] {
            while !m2[k] { k += 1 }
            if s1[i] != s2[k] { t += 1 }
            k += 1
        }
        let m = Double(matches)
        let jaro = (m / Double(s1.count) + m / Double(s2.count) + (m - Double(t) / 2) / m) / 3
        var prefix = 0
        for (c1, c2) in zip(s1, s2).prefix(4) { if c1 == c2 { prefix += 1 } else { break } }
        return jaro + Double(prefix) * 0.1 * (1 - jaro)
    }
}

// MARK: - Duplicate detection

public struct DuplicateCandidate: Identifiable, Hashable, Sendable {
    public var id: String { "\(a)-\(b)" }
    public var a: UUID
    public var b: UUID
    public var score: Double
    public var reasons: [String]
}

public enum DuplicateDetector {
    public static func candidates(in tree: FamilyTree, threshold: Double = 0.86) -> [DuplicateCandidate] {
        let people = tree.sortedPersons
        var result: [DuplicateCandidate] = []
        for i in 0..<people.count {
            for j in (i + 1)..<max(i + 1, people.count) {
                let p = people[i], q = people[j]
                if let c = compare(p, q), c.score >= threshold { result.append(c) }
            }
        }
        return result.sorted { $0.score > $1.score }
    }

    public static func compare(_ p: Person, _ q: Person) -> DuplicateCandidate? {
        if p.sex != .unknown && q.sex != .unknown && p.sex != q.sex { return nil }
        var reasons: [String] = []
        let given = NameMatcher.jaroWinkler(p.givenName, q.givenName)
        let surnamesP = [p.surname] + p.previousSurnames
        let surnamesQ = [q.surname] + q.previousSurnames
        var surname = 0.0
        for s in surnamesP { for t in surnamesQ { surname = max(surname, NameMatcher.jaroWinkler(s, t)) } }
        var score = given * 0.45 + surname * 0.35
        if given > 0.9 { reasons.append("Given names match (\(Int(given * 100))%)") }
        if surname > 0.9 { reasons.append("Surnames match (\(Int(surname * 100))%)") }
        switch (p.birthYear, q.birthYear) {
        case let (x?, y?):
            let d = abs(x - y)
            if d == 0 { score += 0.2; reasons.append("Same birth year") }
            else if d <= 2 { score += 0.12; reasons.append("Birth years within \(d)") }
            else if d > 10 { score -= 0.4 }
        default: score += 0.08
        }
        if let a = p.birth?.place, let b = q.birth?.place, NameMatcher.jaroWinkler(a, b) > 0.9 {
            score += 0.05; reasons.append("Similar birth place")
        }
        return DuplicateCandidate(a: p.id, b: q.id, score: min(1, score), reasons: reasons)
    }
}

// MARK: - Conflict detection

public struct TreeConflict: Identifiable, Hashable, Sendable {
    public enum Severity: String, Sendable { case warning, error }
    public var id: String { "\(personID)-\(message)" }
    public var personID: UUID
    public var severity: Severity
    public var message: String
}

public enum ConflictDetector {
    public static func conflicts(in tree: FamilyTree, currentYear: Int = Calendar(identifier: .gregorian).component(.year, from: Date())) -> [TreeConflict] {
        var out: [TreeConflict] = []
        for p in tree.persons.values {
            let b = p.birth?.date?.sortValue, d = p.death?.date?.sortValue
            if let b, let d, d < b { out.append(.init(personID: p.id, severity: .error, message: "Death date is before birth date")) }
            if let b, let d, d - b > 122 { out.append(.init(personID: p.id, severity: .warning, message: "Lifespan exceeds 122 years")) }
            if p.status == .living, let by = p.birthYear, currentYear - by > 115 {
                out.append(.init(personID: p.id, severity: .warning, message: "Marked living but born \(currentYear - by) years ago"))
            }
            if p.status == .living, p.death != nil {
                out.append(.init(personID: p.id, severity: .error, message: "Marked living but has a death record"))
            }
            if let bur = p.firstEvent(.burial)?.date?.sortValue, let d, bur < d {
                out.append(.init(personID: p.id, severity: .error, message: "Burial is before death"))
            }
            let bioParents = tree.parentLinks(of: p.id).filter { $0.type == .biological }
            if bioParents.count > 2 {
                out.append(.init(personID: p.id, severity: .error, message: "More than two biological parents (\(bioParents.count))"))
            }
            for link in tree.parentLinks(of: p.id) {
                guard let parent = tree.persons[link.parentID] else { continue }
                if let cb = b, let pb = parent.birth?.date?.sortValue {
                    let age = cb - pb
                    if age < 0 { out.append(.init(personID: p.id, severity: .error, message: "Born before parent \(parent.fullName)")) }
                    else if link.type == .biological && age < 12 { out.append(.init(personID: p.id, severity: .error, message: "Parent \(parent.fullName) would have been \(Int(age)) at birth")) }
                    else if link.type == .biological && parent.sex == .female && age > 55 { out.append(.init(personID: p.id, severity: .warning, message: "Mother \(parent.fullName) would have been \(Int(age)) at birth")) }
                    else if link.type == .biological && age > 80 { out.append(.init(personID: p.id, severity: .warning, message: "Parent \(parent.fullName) would have been \(Int(age)) at birth")) }
                }
                if link.type == .biological, let cb = b, let pd = parent.death?.date?.sortValue {
                    let allowance = parent.sex == .male ? 1.0 : 0.0
                    if cb - pd > allowance { out.append(.init(personID: p.id, severity: .error, message: "Born after biological parent \(parent.fullName) died")) }
                }
            }
            if tree.ancestors(of: p.id).keys.contains(p.id) {
                out.append(.init(personID: p.id, severity: .error, message: "Person is recorded as their own ancestor"))
            }
        }
        for partnership in tree.partnerships {
            guard let m = partnership.marriage?.date?.sortValue else { continue }
            for id in [partnership.partnerA, partnership.partnerB] {
                if let pb = tree.persons[id]?.birth?.date?.sortValue, m - pb < 12 {
                    out.append(.init(personID: id, severity: .error, message: "Marriage recorded before age 12"))
                }
                if let pd = tree.persons[id]?.death?.date?.sortValue, m > pd {
                    out.append(.init(personID: id, severity: .error, message: "Marriage recorded after death"))
                }
            }
        }
        return out.sorted { ($0.severity == .error ? 0 : 1, $0.message) < ($1.severity == .error ? 0 : 1, $1.message) }
    }
}

// MARK: - DNA evidence

/// Approximate shared-cM ranges from the publicly published Shared cM Project (Bettinger, v4, 2020).
/// These are statistical ranges, not proof of a relationship.
public enum DNAEstimator {
    public struct Range: Sendable, Hashable {
        public var relationships: String
        public var low: Double
        public var average: Double
        public var high: Double
    }

    public static let table: [Range] = [
        .init(relationships: "Parent / child", low: 2376, average: 3485, high: 3720),
        .init(relationships: "Full sibling", low: 1613, average: 2613, high: 3488),
        .init(relationships: "Grandparent / grandchild", low: 984, average: 1754, high: 2462),
        .init(relationships: "Aunt / uncle / niece / nephew", low: 1201, average: 1741, high: 2282),
        .init(relationships: "Half sibling", low: 1160, average: 1759, high: 2436),
        .init(relationships: "Great-grandparent", low: 485, average: 887, high: 1486),
        .init(relationships: "Great-aunt / great-uncle", low: 330, average: 850, high: 1467),
        .init(relationships: "Half aunt / uncle", low: 492, average: 871, high: 1315),
        .init(relationships: "First cousin", low: 396, average: 866, high: 1397),
        .init(relationships: "Half first cousin", low: 156, average: 449, high: 939),
        .init(relationships: "First cousin once removed", low: 102, average: 433, high: 980),
        .init(relationships: "Second cousin", low: 41, average: 229, high: 592),
        .init(relationships: "Second cousin once removed", low: 14, average: 122, high: 353),
        .init(relationships: "Third cousin", low: 0, average: 73, high: 234),
        .init(relationships: "Fourth cousin", low: 0, average: 35, high: 139),
    ]

    /// Relationship groups whose observed range contains `cM`, closest average first.
    public static func candidates(sharedCM cM: Double) -> [Range] {
        table.filter { cM >= $0.low && cM <= $0.high }.sorted { abs($0.average - cM) < abs($1.average - cM) }
    }

    /// Whether a documented tree relationship is consistent with a DNA match amount.
    public static func isConsistent(label: String, sharedCM: Double) -> Bool? {
        let l = label.lowercased()
        let key: String?
        switch true {
        case l.contains("half") && (l.contains("brother") || l.contains("sister") || l.contains("sibling")): key = "Half sibling"
        case l.contains("father") || l.contains("mother") || l == "parent" || l.contains("son") || l.contains("daughter") || l == "child":
            key = l.contains("grand") ? (l.contains("great") ? "Great-grandparent" : "Grandparent / grandchild") : "Parent / child"
        case l.contains("brother") || l.contains("sister") || l.contains("sibling"): key = "Full sibling"
        case l.hasPrefix("first cousin once"): key = "First cousin once removed"
        case l.hasPrefix("first cousin"): key = "First cousin"
        case l.hasPrefix("second cousin once"): key = "Second cousin once removed"
        case l.hasPrefix("second cousin"): key = "Second cousin"
        case l.hasPrefix("third cousin"): key = "Third cousin"
        case l.hasPrefix("fourth cousin"): key = "Fourth cousin"
        case l.contains("great") && (l.contains("aunt") || l.contains("uncle")): key = "Great-aunt / great-uncle"
        case l.contains("aunt") || l.contains("uncle") || l.contains("niece") || l.contains("nephew"): key = "Aunt / uncle / niece / nephew"
        default: key = nil
        }
        guard let key, let r = table.first(where: { $0.relationships == key }) else { return nil }
        return sharedCM >= r.low && sharedCM <= r.high
    }
}
