import Foundation

/// In-memory family graph. Persisted by `EarthwatchStore`.
public struct FamilyTree: Codable, Sendable {
    public var persons: [UUID: Person]
    public var parentLinks: [ParentLink]
    public var partnerships: [Partnership]
    public var sources: [UUID: SourceCitation]
    public var dnaMatches: [DNAMatch]

    public init(persons: [Person] = [], parentLinks: [ParentLink] = [], partnerships: [Partnership] = [],
                sources: [SourceCitation] = [], dnaMatches: [DNAMatch] = []) {
        self.persons = Dictionary(persons.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.parentLinks = parentLinks
        self.partnerships = partnerships
        self.sources = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.dnaMatches = dnaMatches
    }

    public var sortedPersons: [Person] {
        persons.values.sorted { ($0.surname, $0.givenName, $0.birthYear ?? 0) < ($1.surname, $1.givenName, $1.birthYear ?? 0) }
    }

    public var owner: Person? { persons.values.first { $0.isOwner } }

    // MARK: Mutation

    public mutating func add(_ person: Person) { persons[person.id] = person }

    public mutating func remove(personID: UUID) {
        persons[personID] = nil
        parentLinks.removeAll { $0.parentID == personID || $0.childID == personID }
        partnerships.removeAll { $0.involves(personID) }
        for i in dnaMatches.indices where dnaMatches[i].linkedPersonID == personID { dnaMatches[i].linkedPersonID = nil }
    }

    @discardableResult
    public mutating func link(parent: UUID, child: UUID, type: ParentLinkType = .biological) -> ParentLink? {
        guard parent != child, persons[parent] != nil, persons[child] != nil else { return nil }
        if parentLinks.contains(where: { $0.parentID == parent && $0.childID == child }) { return nil }
        // Refuse links that would make someone their own ancestor.
        if ancestors(of: parent, includeAdoptive: true).keys.contains(child) { return nil }
        let link = ParentLink(parentID: parent, childID: child, type: type)
        parentLinks.append(link)
        return link
    }

    @discardableResult
    public mutating func partner(_ a: UUID, _ b: UUID, marriage: LifeEvent? = nil) -> Partnership? {
        guard a != b, persons[a] != nil, persons[b] != nil else { return nil }
        if let existing = partnerships.first(where: { $0.involves(a) && $0.involves(b) }) { return existing }
        let p = Partnership(partnerA: a, partnerB: b, marriage: marriage)
        partnerships.append(p)
        return p
    }

    /// Merge `duplicate` into `keep`, moving all relationships and events.
    public mutating func merge(duplicate: UUID, into keep: UUID) {
        guard duplicate != keep, let dup = persons[duplicate], var kept = persons[keep] else { return }
        for e in dup.events where !kept.events.contains(where: { $0.type == e.type && $0.date == e.date && $0.place == e.place }) {
            kept.events.append(e)
        }
        kept.notes += dup.notes
        kept.previousSurnames = Array(Set(kept.previousSurnames + dup.previousSurnames + (dup.surname != kept.surname && !dup.surname.isEmpty ? [dup.surname] : [])))
        if kept.biography.isEmpty { kept.biography = dup.biography }
        if kept.sex == .unknown { kept.sex = dup.sex }
        if kept.status == .unknown { kept.status = dup.status }
        persons[keep] = kept
        for i in parentLinks.indices {
            if parentLinks[i].parentID == duplicate { parentLinks[i].parentID = keep }
            if parentLinks[i].childID == duplicate { parentLinks[i].childID = keep }
        }
        for i in partnerships.indices {
            if partnerships[i].partnerA == duplicate { partnerships[i].partnerA = keep }
            if partnerships[i].partnerB == duplicate { partnerships[i].partnerB = keep }
        }
        for i in dnaMatches.indices where dnaMatches[i].linkedPersonID == duplicate { dnaMatches[i].linkedPersonID = keep }
        // Deduplicate links created by the merge.
        var seen = Set<String>()
        parentLinks = parentLinks.filter { l in
            guard l.parentID != l.childID else { return false }
            return seen.insert("\(l.parentID)-\(l.childID)").inserted
        }
        partnerships.removeAll { $0.partnerA == $0.partnerB }
        persons[duplicate] = nil
    }

    // MARK: Queries

    public func parentLinks(of child: UUID) -> [ParentLink] { parentLinks.filter { $0.childID == child } }
    public func childLinks(of parent: UUID) -> [ParentLink] { parentLinks.filter { $0.parentID == parent } }

    public func parents(of id: UUID, types: Set<ParentLinkType> = Set(ParentLinkType.allCases)) -> [Person] {
        parentLinks(of: id).filter { types.contains($0.type) }.compactMap { persons[$0.parentID] }
    }

    public func children(of id: UUID) -> [Person] {
        childLinks(of: id).compactMap { persons[$0.childID] }
    }

    public func partners(of id: UUID) -> [Person] {
        partnerships.filter { $0.involves(id) }.compactMap { $0.other(than: id) }.compactMap { persons[$0] }
    }

    public func siblings(of id: UUID) -> [Person] {
        let parentIDs = Set(parentLinks(of: id).map(\.parentID))
        let sibIDs = Set(parentLinks.filter { parentIDs.contains($0.parentID) && $0.childID != id }.map(\.childID))
        return sibIDs.compactMap { persons[$0] }.sorted { ($0.birthYear ?? 0) < ($1.birthYear ?? 0) }
    }

    public struct AncestorInfo: Hashable, Sendable {
        public var generation: Int
        public var viaAdoptive: Bool
    }

    /// Breadth-first ancestors with shortest generation distance.
    public func ancestors(of id: UUID, includeAdoptive: Bool = true) -> [UUID: AncestorInfo] {
        var result: [UUID: AncestorInfo] = [:]
        var queue: [(UUID, Int, Bool)] = [(id, 0, false)]
        var index = 0
        while index < queue.count {
            let (current, gen, adopt) = queue[index]
            index += 1
            for link in parentLinks(of: current) {
                let isAdoptiveish = link.type != .biological && link.type != .unknown
                if isAdoptiveish && !includeAdoptive { continue }
                let viaAdopt = adopt || isAdoptiveish
                if let existing = result[link.parentID], existing.generation <= gen + 1 { continue }
                if link.parentID == id { continue }
                result[link.parentID] = AncestorInfo(generation: gen + 1, viaAdoptive: viaAdopt)
                queue.append((link.parentID, gen + 1, viaAdopt))
            }
        }
        return result
    }

    public func descendants(of id: UUID) -> Set<UUID> {
        var result = Set<UUID>()
        var stack = [id]
        while let current = stack.popLast() {
            for link in childLinks(of: current) where !result.contains(link.childID) && link.childID != id {
                result.insert(link.childID)
                stack.append(link.childID)
            }
        }
        return result
    }

    /// Common ancestors ordered by combined distance (closest first).
    public func commonAncestors(_ a: UUID, _ b: UUID, includeAdoptive: Bool = true) -> [(id: UUID, fromA: Int, fromB: Int)] {
        var ancA = ancestors(of: a, includeAdoptive: includeAdoptive).mapValues(\.generation)
        var ancB = ancestors(of: b, includeAdoptive: includeAdoptive).mapValues(\.generation)
        ancA[a] = 0
        ancB[b] = 0
        return Set(ancA.keys).intersection(ancB.keys)
            .map { (id: $0, fromA: ancA[$0]!, fromB: ancB[$0]!) }
            .sorted { ($0.fromA + $0.fromB, $0.fromA) < ($1.fromA + $1.fromB, $1.fromA) }
    }

    /// Ancestors that have no closer common ancestor below them (the "lowest" common ancestors).
    public func lowestCommonAncestors(_ a: UUID, _ b: UUID, includeAdoptive: Bool = true) -> [(id: UUID, fromA: Int, fromB: Int)] {
        let all = commonAncestors(a, b, includeAdoptive: includeAdoptive)
        let ids = Set(all.map(\.id))
        return all.filter { candidate in
            // Exclude if one of its descendants is also a common ancestor.
            descendants(of: candidate.id).isDisjoint(with: ids)
        }
    }
}
