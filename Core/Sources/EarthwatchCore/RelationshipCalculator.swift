import Foundation

public struct RelationshipResult: Equatable, Sendable {
    /// Describes what B is to A, e.g. "first cousin once removed".
    public var label: String
    public var commonAncestorIDs: [UUID]
    public var generationsFromA: Int?
    public var generationsFromB: Int?
    public var involvesAdoption: Bool
    public var isBloodRelationship: Bool

    public static let unrelated = RelationshipResult(label: "No relationship found in this tree", commonAncestorIDs: [],
                                                      generationsFromA: nil, generationsFromB: nil,
                                                      involvesAdoption: false, isBloodRelationship: false)
}

public enum RelationshipCalculator {
    public static func ordinal(_ n: Int) -> String {
        let words = ["zeroth", "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
        if n < words.count { return words[n] }
        let suffix: String
        switch (n % 10, n % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        return "\(n)\(suffix)"
    }

    static func removed(_ n: Int) -> String {
        switch n {
        case 0: return ""
        case 1: return " once removed"
        case 2: return " twice removed"
        case 3: return " three times removed"
        default: return " \(n) times removed"
        }
    }

    static func greats(_ count: Int) -> String {
        guard count > 0 else { return "" }
        if count == 1 { return "great-" }
        if count == 2 { return "great-great-" }
        return "\(ordinal(count).replacingOccurrences(of: "first", with: "1st"))-great-"
    }

    static func gendered(_ sex: Sex, male: String, female: String, neutral: String) -> String {
        switch sex { case .male: return male; case .female: return female; case .unknown: return neutral }
    }

    /// Pure label for B relative to A given generation distances to the closest common ancestor.
    public static func label(fromA da: Int, fromB db: Int, sexOfB: Sex, halfRelation: Bool = false) -> String {
        let half = halfRelation ? "half-" : ""
        switch (da, db) {
        case (0, 0): return "self"
        case (_, 0): // B is ancestor of A
            if da == 1 { return gendered(sexOfB, male: "father", female: "mother", neutral: "parent") }
            let base = gendered(sexOfB, male: "grandfather", female: "grandmother", neutral: "grandparent")
            return greats(da - 2) + base
        case (0, _): // B is descendant of A
            if db == 1 { return gendered(sexOfB, male: "son", female: "daughter", neutral: "child") }
            let base = gendered(sexOfB, male: "grandson", female: "granddaughter", neutral: "grandchild")
            return greats(db - 2) + base
        case (1, 1):
            return half + gendered(sexOfB, male: "brother", female: "sister", neutral: "sibling")
        case (_, 1): // B is sibling of A's ancestor: aunt/uncle line
            let base = gendered(sexOfB, male: "uncle", female: "aunt", neutral: "aunt/uncle")
            if da == 2 { return half + base }
            return half + greats(da - 3) + "grand" + base
        case (1, _): // B is descendant of A's sibling: niece/nephew line
            let base = gendered(sexOfB, male: "nephew", female: "niece", neutral: "niece/nephew")
            if db == 2 { return half + base }
            return half + greats(db - 3) + "grand" + base
        default:
            let degree = min(da, db) - 1
            return half + "\(ordinal(degree)) cousin" + removed(abs(da - db))
        }
    }

    public static func relationship(of b: UUID, to a: UUID, in tree: FamilyTree, includeAdoptive: Bool = true) -> RelationshipResult {
        guard let personB = tree.persons[b], tree.persons[a] != nil else { return .unrelated }
        if a == b {
            return RelationshipResult(label: "self", commonAncestorIDs: [], generationsFromA: 0, generationsFromB: 0, involvesAdoption: false, isBloodRelationship: true)
        }
        if tree.partnerships.contains(where: { $0.involves(a) && $0.involves(b) }) {
            let label = gendered(personB.sex, male: "husband / partner", female: "wife / partner", neutral: "spouse / partner")
            return RelationshipResult(label: label, commonAncestorIDs: [], generationsFromA: nil, generationsFromB: nil, involvesAdoption: false, isBloodRelationship: false)
        }
        let ancA = tree.ancestors(of: a, includeAdoptive: includeAdoptive)
        let ancB = tree.ancestors(of: b, includeAdoptive: includeAdoptive)
        let lcas = tree.lowestCommonAncestors(a, b, includeAdoptive: includeAdoptive)
        guard let closest = lcas.first else {
            // Step-relationships via a partner of a parent.
            for parent in tree.parents(of: a) where tree.partners(of: parent.id).contains(where: { $0.id == b }) {
                let label = gendered(personB.sex, male: "stepfather", female: "stepmother", neutral: "step-parent")
                return RelationshipResult(label: label, commonAncestorIDs: [], generationsFromA: nil, generationsFromB: nil, involvesAdoption: false, isBloodRelationship: false)
            }
            return .unrelated
        }
        let tier = lcas.filter { $0.fromA == closest.fromA && $0.fromB == closest.fromB }
        // Half relationships: only one shared ancestor at the closest tier (when both A and B are below it).
        let isHalf = closest.fromA > 0 && closest.fromB > 0 && tier.count == 1 && hasTwoKnownParentsAt(closest, tree: tree, a: a, b: b)
        let adoptive = tier.contains { id in
            (ancA[id.id]?.viaAdoptive ?? false) || (ancB[id.id]?.viaAdoptive ?? false)
        }
        var text = label(fromA: closest.fromA, fromB: closest.fromB, sexOfB: personB.sex, halfRelation: isHalf)
        if adoptive { text += " (adoptive)" }
        return RelationshipResult(label: text, commonAncestorIDs: tier.map(\.id), generationsFromA: closest.fromA,
                                  generationsFromB: closest.fromB, involvesAdoption: adoptive, isBloodRelationship: !adoptive)
    }

    /// "Half" is only claimed when the tree knows a second parent on the relevant child that is NOT shared;
    /// otherwise the second ancestor may simply be missing from the tree.
    private static func hasTwoKnownParentsAt(_ ca: (id: UUID, fromA: Int, fromB: Int), tree: FamilyTree, a: UUID, b: UUID) -> Bool {
        // Find the children of the common ancestor on each line.
        func lineChild(from start: UUID, depth: Int) -> UUID? {
            if depth == 1 { return start }
            let anc = tree.ancestors(of: start)
            return tree.childLinks(of: ca.id).map(\.childID).first { anc[$0]?.generation == depth - 1 || $0 == start }
        }
        guard let ca1 = lineChild(from: a, depth: ca.fromA), let cb1 = lineChild(from: b, depth: ca.fromB) else { return false }
        let pa = Set(tree.parentLinks(of: ca1).filter { $0.type == .biological }.map(\.parentID))
        let pb = Set(tree.parentLinks(of: cb1).filter { $0.type == .biological }.map(\.parentID))
        return pa.count >= 2 && pb.count >= 2 && pa != pb
    }
}
