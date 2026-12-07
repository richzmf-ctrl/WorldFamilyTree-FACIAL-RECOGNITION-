import Foundation

enum BloodKind: Equatable {
    case same
    case ancestor(Int)          // 1 = parent, 2 = grandparent …
    case descendant(Int)        // 1 = child, 2 = grandchild …
    case sibling(half: Bool)
    case auntUncle(Int)         // 1 = aunt/uncle, 2 = great-aunt …
    case nieceNephew(Int)       // 1 = niece/nephew, 2 = great-niece …
    case cousin(degree: Int, removed: Int, half: Bool)
}

struct Relationship {
    var label: String
    var commonAncestorIDs: [UUID]
    var isBlood: Bool
}

enum RelationshipCalculator {
    /// Every ancestor of `id` (including itself at 0) with its shortest generation distance.
    static func ancestors(of id: UUID, people: [UUID: Person], maxDepth: Int = 80) -> [UUID: Int] {
        var result: [UUID: Int] = [id: 0]
        var frontier = [id]
        var depth = 0
        while !frontier.isEmpty && depth < maxDepth {
            depth += 1
            var next: [UUID] = []
            for pid in frontier {
                guard let p = people[pid] else { continue }
                for parent in [p.fatherID, p.motherID].compactMap({ $0 }) where result[parent] == nil {
                    result[parent] = depth
                    next.append(parent)
                }
            }
            frontier = next
        }
        return result
    }

    /// Blood relationship: "B is A's …".
    static func bloodKind(from a: UUID, to b: UUID, people: [UUID: Person], ancestorsOfA: [UUID: Int]? = nil) -> (kind: BloodKind, commonAncestors: [UUID])? {
        if a == b { return (.same, []) }
        let ancA = ancestorsOfA ?? ancestors(of: a, people: people)
        let ancB = ancestors(of: b, people: people)
        var best = Int.max
        var bestList: [(id: UUID, ga: Int, gb: Int)] = []
        for (id, gb) in ancB {
            guard let ga = ancA[id] else { continue }
            let total = ga + gb
            if total < best {
                best = total
                bestList = [(id, ga, gb)]
            } else if total == best {
                bestList.append((id, ga, gb))
            }
        }
        guard let first = bestList.first else { return nil }
        let ga = first.ga
        let gb = first.gb
        let cas = bestList.filter { $0.ga == ga && $0.gb == gb }.map { $0.id }
        if gb == 0 { return (.ancestor(ga), cas) }
        if ga == 0 { return (.descendant(gb), cas) }
        let half = isHalf(cas: cas, ga: ga, gb: gb, ancA: ancA, ancB: ancB, people: people)
        if ga == 1 && gb == 1 { return (.sibling(half: half), cas) }
        if gb == 1 { return (.auntUncle(ga - 1), cas) }
        if ga == 1 { return (.nieceNephew(gb - 1), cas) }
        return (.cousin(degree: min(ga, gb) - 1, removed: abs(ga - gb), half: half), cas)
    }

    private static func isHalf(cas: [UUID], ga: Int, gb: Int, ancA: [UUID: Int], ancB: [UUID: Int], people: [UUID: Person]) -> Bool {
        guard cas.count == 1, let ca = cas.first else { return false }
        func childOnPath(_ anc: [UUID: Int], _ g: Int) -> UUID? {
            anc.first { entry in
                entry.value == g - 1 && (people[entry.key]?.fatherID == ca || people[entry.key]?.motherID == ca)
            }?.key
        }
        guard let ca1 = childOnPath(ancA, ga), let cb1 = childOnPath(ancB, gb), ca1 != cb1,
              let pa = people[ca1], let pb = people[cb1] else { return false }
        let otherA = pa.fatherID == ca ? pa.motherID : pa.fatherID
        let otherB = pb.fatherID == ca ? pb.motherID : pb.fatherID
        if let oa = otherA, let ob = otherB, oa != ob { return true }
        return false
    }

    static func ordinal(_ n: Int) -> String {
        let mod100 = n % 100
        let suffix: String
        if (11...13).contains(mod100) {
            suffix = "th"
        } else {
            switch n % 10 {
            case 1: suffix = "st"
            case 2: suffix = "nd"
            case 3: suffix = "rd"
            default: suffix = "th"
            }
        }
        return "\(n)\(suffix)"
    }

    private static func greatPrefix(_ n: Int) -> String {
        if n <= 0 { return "" }
        if n == 1 { return "great-" }
        return "\(ordinal(n)) great-"
    }

    private static func removedText(_ r: Int) -> String {
        switch r {
        case 0: return ""
        case 1: return " once removed"
        case 2: return " twice removed"
        default: return " \(r)x removed"
        }
    }

    static func label(_ kind: BloodKind, sex: Sex) -> String {
        func g(_ male: String, _ female: String, _ neutral: String) -> String {
            switch sex {
            case .male: return male
            case .female: return female
            case .unknown: return neutral
            }
        }
        switch kind {
        case .same:
            return "Self"
        case .ancestor(let n):
            if n == 1 { return g("father", "mother", "parent") }
            return greatPrefix(n - 2) + g("grandfather", "grandmother", "grandparent")
        case .descendant(let n):
            if n == 1 { return g("son", "daughter", "child") }
            return greatPrefix(n - 2) + g("grandson", "granddaughter", "grandchild")
        case .sibling(let half):
            return (half ? "half-" : "") + g("brother", "sister", "sibling")
        case .auntUncle(let n):
            return greatPrefix(n - 1) + g("uncle", "aunt", "aunt/uncle")
        case .nieceNephew(let n):
            return greatPrefix(n - 1) + g("nephew", "niece", "niece/nephew")
        case .cousin(let degree, let removed, let half):
            return (half ? "half " : "") + "\(ordinal(degree)) cousin" + removedText(removed)
        }
    }

    static func relationship(from a: UUID, to b: UUID, people: [UUID: Person], ancestorsOfA: [UUID: Int]? = nil) -> Relationship? {
        guard let pa = people[a], let pb = people[b] else { return nil }
        if let blood = bloodKind(from: a, to: b, people: people, ancestorsOfA: ancestorsOfA) {
            return Relationship(label: label(blood.kind, sex: pb.sex), commonAncestorIDs: blood.commonAncestors, isBlood: true)
        }
        func g(_ s: Sex, _ male: String, _ female: String, _ neutral: String) -> String {
            switch s {
            case .male: return male
            case .female: return female
            case .unknown: return neutral
            }
        }
        if pa.spouseIDs.contains(b) || pb.spouseIDs.contains(a) {
            return Relationship(label: g(pb.sex, "husband", "wife", "spouse"), commonAncestorIDs: [], isBlood: false)
        }
        // B is a blood relative of A's spouse.
        for s in pa.spouseIDs {
            guard let blood = bloodKind(from: s, to: b, people: people) else { continue }
            let text: String
            switch blood.kind {
            case .ancestor(1): text = g(pb.sex, "father-in-law", "mother-in-law", "parent-in-law")
            case .sibling: text = g(pb.sex, "brother-in-law", "sister-in-law", "sibling-in-law")
            case .descendant(1): text = g(pb.sex, "stepson", "stepdaughter", "stepchild")
            case .same: continue
            default: text = "spouse's " + label(blood.kind, sex: pb.sex)
            }
            return Relationship(label: text, commonAncestorIDs: blood.commonAncestors, isBlood: false)
        }
        // B is the spouse of A's blood relative.
        for s in pb.spouseIDs {
            guard let blood = bloodKind(from: a, to: s, people: people, ancestorsOfA: ancestorsOfA),
                  let spouse = people[s] else { continue }
            let text: String
            switch blood.kind {
            case .sibling: text = g(pb.sex, "brother-in-law", "sister-in-law", "sibling-in-law")
            case .descendant(1): text = g(pb.sex, "son-in-law", "daughter-in-law", "child-in-law")
            case .ancestor(1): text = g(pb.sex, "stepfather", "stepmother", "step-parent")
            case .same: continue
            default: text = g(pb.sex, "husband", "wife", "spouse") + " of your " + label(blood.kind, sex: spouse.sex)
            }
            return Relationship(label: text, commonAncestorIDs: blood.commonAncestors, isBlood: false)
        }
        return nil
    }
}
