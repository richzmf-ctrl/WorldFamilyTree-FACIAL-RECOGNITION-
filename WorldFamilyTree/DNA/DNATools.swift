import Foundation

struct CMRange: Identifiable {
    let name: String
    let average: Double
    let low: Double
    let high: Double
    var id: String { name }
}

struct CMEstimate: Identifiable {
    let range: CMRange
    let likelihood: Int
    var id: String { range.name }
}

/// Autosomal DNA tools: shared-cM relationship prediction (ranges approximated from the
/// Shared cM Project) and match-list CSV import (FamilyTreeDNA Family Finder, Ancestry,
/// MyHeritage, 23andMe style exports).
enum DNATools {
    static let genomeCM = 6950.0

    static let table: [CMRange] = [
        CMRange(name: "Parent / Child", average: 3485, low: 2376, high: 3720),
        CMRange(name: "Full sibling", average: 2613, low: 1613, high: 3488),
        CMRange(name: "Grandparent / Grandchild", average: 1754, low: 984, high: 2462),
        CMRange(name: "Aunt/Uncle / Niece/Nephew", average: 1741, low: 1201, high: 2282),
        CMRange(name: "Half sibling", average: 1759, low: 1160, high: 2436),
        CMRange(name: "Great-grandparent", average: 887, low: 485, high: 1486),
        CMRange(name: "Great-aunt/uncle", average: 850, low: 330, high: 1467),
        CMRange(name: "Half aunt/uncle", average: 871, low: 492, high: 1315),
        CMRange(name: "1st cousin", average: 866, low: 396, high: 1397),
        CMRange(name: "2nd great-grandparent", average: 444, low: 191, high: 769),
        CMRange(name: "Half 1st cousin", average: 449, low: 156, high: 979),
        CMRange(name: "1st cousin once removed", average: 433, low: 102, high: 980),
        CMRange(name: "2nd cousin", average: 229, low: 41, high: 592),
        CMRange(name: "1st cousin twice removed", average: 221, low: 33, high: 471),
        CMRange(name: "Half 2nd cousin", average: 117, low: 9, high: 397),
        CMRange(name: "2nd cousin once removed", average: 122, low: 14, high: 353),
        CMRange(name: "3rd cousin", average: 73, low: 0, high: 234),
        CMRange(name: "3rd cousin once removed", average: 48, low: 0, high: 192),
        CMRange(name: "4th cousin", average: 35, low: 0, high: 139),
        CMRange(name: "5th cousin", average: 25, low: 0, high: 117),
        CMRange(name: "6th cousin", average: 21, low: 0, high: 86),
    ]

    static func percentShared(_ cm: Double) -> Double { min(100, cm / genomeCM * 100) }

    static func estimate(_ cm: Double) -> [CMEstimate] {
        let candidates = table.filter { cm >= $0.low && cm <= $0.high }
        guard !candidates.isEmpty else { return [] }
        let weights = candidates.map { r -> Double in
            let spread = max(1, (r.high - r.low) / 4)
            let z = (cm - r.average) / spread
            return 1 / (1 + z * z)
        }
        let total = weights.reduce(0, +)
        return zip(candidates, weights)
            .map { CMEstimate(range: $0, likelihood: Int(($1 / total * 100).rounded())) }
            .sorted { $0.likelihood > $1.likelihood }
    }

    /// Maps a tree relationship to the matching row of the cM table.
    static func rangeName(for kind: BloodKind) -> String? {
        switch kind {
        case .ancestor(1), .descendant(1): return "Parent / Child"
        case .sibling(half: false): return "Full sibling"
        case .sibling(half: true): return "Half sibling"
        case .ancestor(2), .descendant(2): return "Grandparent / Grandchild"
        case .auntUncle(1), .nieceNephew(1): return "Aunt/Uncle / Niece/Nephew"
        case .ancestor(3), .descendant(3): return "Great-grandparent"
        case .ancestor(4), .descendant(4): return "2nd great-grandparent"
        case .auntUncle(2), .nieceNephew(2): return "Great-aunt/uncle"
        case .cousin(1, 0, false): return "1st cousin"
        case .cousin(1, 0, true): return "Half 1st cousin"
        case .cousin(1, 1, _): return "1st cousin once removed"
        case .cousin(1, 2, _): return "1st cousin twice removed"
        case .cousin(2, 0, false): return "2nd cousin"
        case .cousin(2, 0, true): return "Half 2nd cousin"
        case .cousin(2, 1, _): return "2nd cousin once removed"
        case .cousin(3, 0, _): return "3rd cousin"
        case .cousin(3, 1, _): return "3rd cousin once removed"
        case .cousin(4, 0, _): return "4th cousin"
        case .cousin(5, 0, _): return "5th cousin"
        case .cousin(6, 0, _): return "6th cousin"
        default: return nil
        }
    }

    // MARK: - CSV

    static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(c)
                }
            } else if c == "\"" {
                inQuotes = true
            } else if c == "," {
                row.append(field)
                field = ""
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                row.append(field)
                field = ""
                rows.append(row)
                row = []
            } else {
                field.append(c)
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows.filter { !($0.count == 1 && $0[0].trimmingCharacters(in: .whitespaces).isEmpty) }
    }

    private static func number(_ s: String) -> Double? {
        let cleaned = s.lowercased()
            .replacingOccurrences(of: "cm", with: "")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        return Double(cleaned)
    }

    static func parseMatches(csv text: String, source: String) -> [DNAMatch] {
        let rows = parseCSV(text)
        guard let header = rows.first?.map({ $0.lowercased().trimmingCharacters(in: .whitespaces) }) else { return [] }
        func col(_ pred: (String) -> Bool) -> Int? { header.firstIndex(where: pred) }
        let first = col { $0 == "first name" }
        let middle = col { $0 == "middle name" }
        let last = col { $0 == "last name" }
        let full = col { $0 == "full name" || $0 == "name" || $0 == "match name" || $0 == "display name" }
            ?? col { $0.contains("name") && !$0.contains("surname") && !$0.contains("first") && !$0.contains("last") && !$0.contains("middle") }
        let cm = col { ($0.contains("shared") && ($0.contains("cm") || $0.contains("dna") || $0.contains("centimorgan"))) || $0 == "cm" || $0 == "total cm" }
        let longest = col { $0.contains("longest") }
        let surnames = col { $0.contains("surname") }
        let yHap = col { $0.contains("y-dna") || $0.contains("ydna") || $0.contains("y haplogroup") }
        let mtHap = col { $0.contains("mtdna") || $0.contains("mt haplogroup") }
        guard let cmIndex = cm else { return [] }

        var out: [DNAMatch] = []
        for r in rows.dropFirst() {
            func v(_ i: Int?) -> String {
                guard let i, i < r.count else { return "" }
                return r[i].trimmingCharacters(in: .whitespaces)
            }
            var name = v(full)
            if name.isEmpty {
                name = [v(first), v(middle), v(last)].filter { !$0.isEmpty }.joined(separator: " ")
            }
            guard !name.isEmpty, let shared = number(v(cmIndex)) else { continue }
            var m = DNAMatch(name: name, sharedCM: shared)
            m.longestBlock = number(v(longest))
            m.ancestralSurnames = v(surnames)
            let y = v(yHap), mt = v(mtHap)
            m.yHaplogroup = y.isEmpty ? nil : y
            m.mtHaplogroup = mt.isEmpty ? nil : mt
            m.source = source
            out.append(m)
        }
        return out
    }

    /// Surnames from your tree that appear in a match's ancestral surname list.
    static func sharedSurnames(_ match: DNAMatch, treeSurnames: Set<String>) -> [String] {
        let theirs = match.ancestralSurnames
            .components(separatedBy: CharacterSet(charactersIn: ",;/()"))
            .map { TreeMerger.norm($0) }
            .filter { $0.count > 1 }
        return Array(Set(theirs.filter { treeSurnames.contains($0) })).sorted()
    }
}
