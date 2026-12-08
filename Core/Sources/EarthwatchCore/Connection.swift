import Foundation

// MARK: - TREE CONNECTION ENGINE
// Grows a *hypothesis* copy of the tree generation by generation – from both the owner's side and a relative's side –
// using public genealogy profiles of DECEASED ancestors, until both sides meet at a common ancestor.
// Nothing touches the real tree until the owner approves the whole evidence chain.

/// A person profile from an online genealogy source.
public struct SourceProfile: Hashable, Codable, Sendable {
    public var key: String
    public var givenName: String
    public var surname: String
    public var sex: Sex
    public var birthDate: String?
    public var deathDate: String?
    public var birthPlace: String?
    public var isLiving: Bool
    public var url: String?

    public init(key: String, givenName: String, surname: String, sex: Sex = .unknown, birthDate: String? = nil, deathDate: String? = nil,
                birthPlace: String? = nil, isLiving: Bool = false, url: String? = nil) {
        self.key = key
        self.givenName = givenName
        self.surname = surname
        self.sex = sex
        self.birthDate = birthDate
        self.deathDate = deathDate
        self.birthPlace = birthPlace
        self.isLiving = isLiving
        self.url = url
    }

    static func year(_ s: String?) -> Int? {
        guard let s, s.count >= 4, let y = Int(s.prefix(4)), y > 0 else { return nil }
        return y
    }

    public var birthYear: Int? { SourceProfile.year(birthDate) }
    public var deathYear: Int? { SourceProfile.year(deathDate) }
    public var fullName: String { "\(givenName) \(surname)".trimmingCharacters(in: .whitespaces) }

    /// "1920-05-03" / "1920-00-00" → GEDCOM-style date.
    static func genealogyDate(_ s: String?) -> GenealogyDate? {
        guard let s, let y = year(s) else { return nil }
        let parts = s.split(separator: "-").compactMap { Int($0) }
        let m = parts.count > 1 && parts[1] > 0 ? parts[1] : nil
        let d = parts.count > 2 && parts[2] > 0 && m != nil ? parts[2] : nil
        return GenealogyDate(year: y, month: m, day: d)
    }

    func asCandidate(resource: ResearchResource) -> CandidateRecord {
        CandidateRecord(resource: resource, title: "\(fullName) (\(key))", url: url, recordType: .relationships,
                        givenName: givenName, surname: surname, birthYear: birthYear, deathYear: deathYear, place: birthPlace)
    }
}

/// An online genealogy source that can find a profile and its parents.
public protocol GenealogySource: Sendable {
    var resource: ResearchResource { get }
    func search(_ person: Person) async throws -> [SourceProfile]
    func parents(ofKey key: String) async throws -> [SourceProfile]
}

public struct HypothesisStep: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: Codable, Hashable, Sendable {
        case matchedProfile(personID: UUID, key: String)
        case addedParent(childID: UUID, parentID: UUID)
        case samePerson(keptID: UUID, mergedName: String)
    }
    public var id = UUID()
    public var kind: Kind
    public var summary: String
    public var confidence: Double
    public var sourceURL: String?
}

public struct ConnectionResult: Sendable {
    public var relationship: RelationshipResult
    public var commonAncestorIDs: [UUID]
    public var ownerPath: [UUID]     // owner → … → common ancestor
    public var relativePath: [UUID]  // relative → … → common ancestor
    public var newPersonIDs: Set<UUID>
    public var supportingSteps: [HypothesisStep]
    /// Product of the confidences of every research step the connection depends on.
    public var confidence: Double
}

public final class ConnectionSearch: @unchecked Sendable {
    public struct Options: Sendable {
        public var maxGenerations: Int
        public var matchThreshold: Double
        public var ambiguityMargin: Double
        public var meetThreshold: Double
        public init(maxGenerations: Int = 10, matchThreshold: Double = 0.72, ambiguityMargin: Double = 0.05, meetThreshold: Double = 0.93) {
            self.maxGenerations = maxGenerations
            self.matchThreshold = matchThreshold
            self.ambiguityMargin = ambiguityMargin
            self.meetThreshold = meetThreshold
        }
    }

    public let ownerID: UUID
    public private(set) var relativeID: UUID
    public let original: FamilyTree
    public private(set) var hypothesis: FamilyTree
    public private(set) var steps: [HypothesisStep] = []
    public private(set) var log: [String] = []
    /// Things only the owner or the living relative can supply.
    public private(set) var questions: [String] = []
    public private(set) var lookups = 0
    public private(set) var result: ConnectionResult?
    public private(set) var searchedPersonIDs: [UUID] = []

    private let source: GenealogySource
    private let options: Options
    private var keyByPerson: [UUID: String] = [:]
    private var matchConfidence: [UUID: Double] = [:]
    private var expanded = Set<UUID>()
    private var asked = Set<UUID>()
    private let originalIDs: Set<UUID>

    public init(tree: FamilyTree, ownerID: UUID, relativeID: UUID, source: GenealogySource, options: Options = Options()) {
        self.original = tree
        self.hypothesis = tree
        self.ownerID = ownerID
        self.relativeID = relativeID
        self.source = source
        self.options = options
        self.originalIDs = Set(tree.persons.keys)
    }

    public var newPersonIDs: Set<UUID> { Set(hypothesis.persons.keys).subtracting(originalIDs) }

    private func note(_ s: String, _ onLog: ((String) -> Void)?) {
        log.append(s)
        onLog?(s)
    }

    /// Runs until connected, out of leads, or `maxLookups` online lookups have been spent. Can be called again to continue.
    @discardableResult
    public func run(maxLookups: Int = 30, onLog: ((String) -> Void)? = nil) async -> ConnectionResult? {
        let budget = lookups + maxLookups
        while result == nil {
            if let r = checkConnection() { result = r; note("Connected: \(r.relationship.label).", onLog); break }
            if applyMeet(onLog) { continue }
            guard lookups < budget else { note("Lookup budget used – tap Continue to research further.", onLog); break }
            guard let next = frontier().first else { note("No more leads to research right now.", onLog); break }
            await expand(next, onLog)
            if Task.isCancelled { note("Stopped.", onLog); break }
        }
        return result
    }

    // MARK: Connection & meets

    func checkConnection() -> ConnectionResult? {
        let rel = RelationshipCalculator.relationship(of: relativeID, to: ownerID, in: hypothesis)
        guard rel != .unrelated, let ga = rel.generationsFromA, let gb = rel.generationsFromB, ga + gb > 0 else { return nil }
        let cas = rel.commonAncestorIDs.isEmpty ? [ga == 0 ? ownerID : relativeID] : rel.commonAncestorIDs
        let ca = cas[0]
        let ownerPath = path(from: ownerID, to: ca)
        let relPath = path(from: relativeID, to: ca)
        let onPath = Set(ownerPath + relPath)
        let supporting = steps.filter { step in
            switch step.kind {
            case .matchedProfile(let pid, _): return onPath.contains(pid)
            case .addedParent(let c, let p): return onPath.contains(c) && onPath.contains(p)
            case .samePerson(let kept, _): return onPath.contains(kept)
            }
        }
        let confidence = supporting.filter {
            if case .addedParent = $0.kind { return false }   // already reflected by the profile match
            return true
        }.reduce(1.0) { $0 * $1.confidence }
        return ConnectionResult(relationship: rel, commonAncestorIDs: cas, ownerPath: ownerPath, relativePath: relPath,
                                newPersonIDs: newPersonIDs.intersection(onPath), supportingSteps: supporting, confidence: confidence)
    }

    /// Shortest parent-chain from `start` up to `ancestor`.
    public func path(from start: UUID, to ancestor: UUID) -> [UUID] {
        if start == ancestor { return [start] }
        var prev: [UUID: UUID] = [:]
        var queue = [start]
        var seen: Set<UUID> = [start]
        var i = 0
        while i < queue.count {
            let cur = queue[i]; i += 1
            for l in hypothesis.parentLinks(of: cur) where !seen.contains(l.parentID) {
                seen.insert(l.parentID)
                prev[l.parentID] = cur
                if l.parentID == ancestor {
                    var out = [ancestor]
                    var x = ancestor
                    while let p = prev[x] { out.append(p); x = p }
                    return out.reversed()
                }
                queue.append(l.parentID)
            }
        }
        return [start]
    }

    private func side(_ root: UUID) -> [UUID: Int] {
        var m = hypothesis.ancestors(of: root).mapValues(\.generation)
        m[root] = 0
        return m
    }

    /// Finds one owner-side person and one relative-side person that are the same individual, and merges them.
    private func applyMeet(_ onLog: ((String) -> Void)?) -> Bool {
        let a = side(ownerID), b = side(relativeID)
        let onlyA = Set(a.keys).subtracting(b.keys), onlyB = Set(b.keys).subtracting(a.keys)
        var best: (UUID, UUID, Double, String)?
        for x in onlyA {
            guard let px = hypothesis.persons[x] else { continue }
            for y in onlyB {
                guard let py = hypothesis.persons[y] else { continue }
                if let kx = keyByPerson[x], let ky = keyByPerson[y], kx == ky {
                    let c = min(matchConfidence[x] ?? 0.9, matchConfidence[y] ?? 0.9)
                    if best == nil || c > best!.2 { best = (x, y, c, "both match the same \(source.resource.rawValue) profile \(kx)") }
                    continue
                }
                // Name + date evidence: only for deceased people with known birth years.
                guard px.status == .deceased, py.status == .deceased, let bx = px.birthYear, let by = py.birthYear, abs(bx - by) <= 2,
                      let cand = DuplicateDetector.compare(px, py), cand.score >= options.meetThreshold else { continue }
                let c = cand.score * 0.9
                if best == nil || c > best!.2 { best = (x, y, c, cand.reasons.joined(separator: ", ")) }
            }
        }
        guard let chosen = best, let mergedName = hypothesis.persons[chosen.1]?.fullName else { return false }
        let keep = chosen.0, merge = chosen.1, confidence = chosen.2, reason = chosen.3
        if keyByPerson[keep] == nil, let k = keyByPerson[merge] { keyByPerson[keep] = k }
        keyByPerson[merge] = nil
        hypothesis.merge(duplicate: merge, into: keep)
        steps.append(HypothesisStep(kind: .samePerson(keptID: keep, mergedName: mergedName),
                                    summary: "\(mergedName) on your relative's side is the same person as \(hypothesis.persons[keep]?.fullName ?? "?") in your tree (\(reason))",
                                    confidence: confidence, sourceURL: keyByPerson[keep].flatMap { k in source.resource == .wikiTree ? "https://www.wikitree.com/wiki/\(k)" : nil }))
        note("Trees meet: \(mergedName) appears on both sides (\(reason)).", onLog)
        return true
    }

    // MARK: Frontier & expansion

    func frontier() -> [UUID] {
        let a = side(ownerID), b = side(relativeID)
        var items: [(UUID, Int, Int)] = []
        for (id, g) in b where !expanded.contains(id) && g < options.maxGenerations && hypothesis.parentLinks(of: id).count < 2 { items.append((id, g, 0)) }
        for (id, g) in a where b[id] == nil && !expanded.contains(id) && g < options.maxGenerations && hypothesis.parentLinks(of: id).count < 2 { items.append((id, g, 1)) }
        return items.sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
    }

    private func expand(_ id: UUID, _ onLog: ((String) -> Void)?) async {
        expanded.insert(id)
        guard let p = hypothesis.persons[id] else { return }
        if p.status.isProtectedAsLiving {
            if asked.insert(id).inserted {
                let rel = id == ownerID ? "you" : p.fullName
                questions.append("\(p.fullName) is living\(p.status == .unknown ? " (or of unknown status – mark them deceased if they are)" : ""): add the parents' names and birth years \(rel == "you" ? "you know" : "they are willing to share"), or import a GEDCOM they send you.")
                note("\(p.fullName): living – not searched online. Waiting for shared information.", onLog)
            }
            return
        }
        var key = keyByPerson[id]
        if key == nil {
            guard !p.givenName.isEmpty, !p.surname.isEmpty, p.birthYear != nil || p.deathYear != nil else {
                questions.append("\(p.fullName): add a birth or death year so records can be matched reliably.")
                note("\(p.fullName): not enough detail to search safely.", onLog)
                return
            }
            searchedPersonIDs.append(id)
            lookups += 1
            note("Searching \(source.resource.rawValue) for \(p.fullName) \(p.lifespanText)…", onLog)
            let found: [SourceProfile]
            do { found = try await source.search(p).filter { !$0.isLiving } } catch {
                note("  \(source.resource.rawValue) unavailable: \(error.localizedDescription)", onLog); return
            }
            let scored = found.map { ($0, EvidenceScorer.assess($0.asCandidate(resource: source.resource), for: p, tree: hypothesis)) }
                .sorted { $0.1.confidence > $1.1.confidence }
            guard let top = scored.first, top.1.confidence >= options.matchThreshold, top.1.conflicts.isEmpty else {
                note("  No confident match (\(found.count) candidate(s)).", onLog); return
            }
            if scored.count > 1, top.1.confidence - scored[1].1.confidence < options.ambiguityMargin {
                note("  Ambiguous: \(top.0.key) and \(scored[1].0.key) fit equally well – skipped to avoid guessing.", onLog)
                questions.append("\(p.fullName): several public profiles match. Add a birthplace, spouse or exact date to tell them apart.")
                return
            }
            key = top.0.key
            keyByPerson[id] = top.0.key
            matchConfidence[id] = top.1.confidence
            steps.append(HypothesisStep(kind: .matchedProfile(personID: id, key: top.0.key),
                                        summary: "\(p.fullName) matched to profile \(top.0.key): " + top.1.supporting.joined(separator: "; "),
                                        confidence: top.1.confidence, sourceURL: top.0.url))
            note("  Matched \(top.0.key) (\(Int(top.1.confidence * 100))%).", onLog)
        }
        guard let key else { return }
        lookups += 1
        let parents: [SourceProfile]
        do { parents = try await source.parents(ofKey: key) } catch {
            note("  Parent lookup failed: \(error.localizedDescription)", onLog); return
        }
        let confidence = matchConfidence[id] ?? 0.9
        for parent in parents {
            if parent.isLiving { note("  A parent profile is marked living – skipped.", onLog); continue }
            // Already known in the hypothesis by key?
            if let existing = keyByPerson.first(where: { $0.value == parent.key })?.key {
                if hypothesis.link(parent: existing, child: id) != nil {
                    steps.append(HypothesisStep(kind: .addedParent(childID: id, parentID: existing),
                                                summary: "\(hypothesis.persons[existing]?.fullName ?? "?") is a parent of \(p.fullName) per \(key)",
                                                confidence: confidence, sourceURL: parent.url))
                }
                continue
            }
            // Already recorded as this person's parent (same name)?
            if let known = hypothesis.parents(of: id).first(where: { NameMatcher.jaroWinkler($0.fullName, parent.fullName) > 0.9 }) {
                keyByPerson[known.id] = parent.key
                matchConfidence[known.id] = confidence
                continue
            }
            let citation = SourceCitation(title: "\(source.resource.rawValue) profile \(parent.key)", repository: source.resource.rawValue, url: parent.url,
                                          quality: .secondary, note: "Found by JARVIS connection research via \(key). Match confidence \(Int(confidence * 100))%.")
            hypothesis.sources[citation.id] = citation
            var events: [LifeEvent] = []
            if let d = SourceProfile.genealogyDate(parent.birthDate) { events.append(LifeEvent(type: .birth, date: d, place: parent.birthPlace, citationIDs: [citation.id])) }
            if let d = SourceProfile.genealogyDate(parent.deathDate) { events.append(LifeEvent(type: .death, date: d, citationIDs: [citation.id])) }
            let person = Person(givenName: parent.givenName, surname: parent.surname, sex: parent.sex, status: .deceased, events: events,
                                notes: ["Added from \(source.resource.rawValue) \(parent.key) during connection research."])
            hypothesis.add(person)
            guard let link = hypothesis.link(parent: person.id, child: id) else { hypothesis.remove(personID: person.id); continue }
            if let i = hypothesis.parentLinks.firstIndex(of: link) { hypothesis.parentLinks[i].citationIDs = [citation.id] }
            keyByPerson[person.id] = parent.key
            matchConfidence[person.id] = confidence
            steps.append(HypothesisStep(kind: .addedParent(childID: id, parentID: person.id),
                                        summary: "\(parent.fullName) \(person.lifespanText) is a parent of \(p.fullName) per \(key)",
                                        confidence: confidence, sourceURL: parent.url))
            note("  + \(parent.fullName) \(person.lifespanText)", onLog)
        }
    }
}

// MARK: - WikiTree implementation (public API, deceased/open profiles only)

public struct WikiTreeSource: GenealogySource {
    public let resource: ResearchResource = .wikiTree
    let fetch: @Sendable (URL) async throws -> Data

    public init(fetch: @escaping @Sendable (URL) async throws -> Data) { self.fetch = fetch }

    static let fields = "Name,FirstName,RealName,LastNameAtBirth,BirthDate,DeathDate,BirthLocation,Gender,IsLiving,Privacy"

    public func search(_ person: Person) async throws -> [SourceProfile] {
        guard let url = PublicEndpoints.wikiTreeSearch(first: person.givenName.split(separator: " ").first.map(String.init) ?? person.givenName,
                                                        last: person.surname, birthYear: person.birthYear) else { return [] }
        return try WikiTreeSource.parseSearch(try await fetch(url))
    }

    public func parents(ofKey key: String) async throws -> [SourceProfile] {
        var c = URLComponents(string: "https://api.wikitree.com/api.php")!
        c.queryItems = [URLQueryItem(name: "action", value: "getRelatives"), URLQueryItem(name: "keys", value: key),
                        URLQueryItem(name: "getParents", value: "1"), URLQueryItem(name: "fields", value: WikiTreeSource.fields),
                        URLQueryItem(name: "appId", value: "ZMFEarthwatch")]
        guard let url = c.url else { return [] }
        try? await Task.sleep(nanoseconds: 400_000_000) // be polite to the public API
        return try WikiTreeSource.parseRelatives(try await fetch(url))
    }

    static func profile(_ m: [String: Any]) -> SourceProfile? {
        guard let key = m["Name"] as? String, !key.isEmpty else { return nil }
        func int(_ k: String) -> Int? { (m[k] as? Int) ?? (m[k] as? String).flatMap(Int.init) }
        let privacy = int("Privacy") ?? 60
        let living = (int("IsLiving") ?? 0) == 1 || privacy < 50
        let gender = (m["Gender"] as? String)?.lowercased()
        return SourceProfile(key: key, givenName: (m["FirstName"] as? String) ?? (m["RealName"] as? String) ?? "",
                             surname: (m["LastNameAtBirth"] as? String) ?? "",
                             sex: gender == "male" ? .male : gender == "female" ? .female : .unknown,
                             birthDate: m["BirthDate"] as? String, deathDate: m["DeathDate"] as? String,
                             birthPlace: m["BirthLocation"] as? String, isLiving: living,
                             url: "https://www.wikitree.com/wiki/\(key)")
    }

    public static func parseSearch(_ data: Data) throws -> [SourceProfile] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any], let first = root.first as? [String: Any] else { return [] }
        return ((first["matches"] as? [[String: Any]]) ?? []).compactMap(profile)
    }

    public static func parseRelatives(_ data: Data) throws -> [SourceProfile] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any], let first = root.first as? [String: Any] else { return [] }
        let items = (first["items"] as? [[String: Any]]) ?? []
        var out: [SourceProfile] = []
        for item in items {
            guard let person = item["person"] as? [String: Any] else { continue }
            if let dict = person["Parents"] as? [String: Any] {
                out += dict.values.compactMap { ($0 as? [String: Any]).flatMap(profile) }
            } else if let arr = person["Parents"] as? [[String: Any]] {
                out += arr.compactMap(profile)
            }
        }
        return out.sorted { $0.sex == .male && $1.sex != .male }
    }
}

/// Builds the living relative's starting branch from what they voluntarily shared.
public enum SharedFamilyInfo {
    public struct Entry: Sendable {
        public var givenName: String, surname: String, birthYear: Int?, deathYear: Int?, isDeceased: Bool, sex: Sex
        public init(givenName: String, surname: String, birthYear: Int? = nil, deathYear: Int? = nil, isDeceased: Bool, sex: Sex = .unknown) {
            self.givenName = givenName; self.surname = surname; self.birthYear = birthYear; self.deathYear = deathYear; self.isDeceased = isDeceased; self.sex = sex
        }
        func person(note: String) -> Person {
            var events: [LifeEvent] = []
            if let b = birthYear { events.append(LifeEvent(type: .birth, date: GenealogyDate(year: b))) }
            if isDeceased, let d = deathYear { events.append(LifeEvent(type: .death, date: GenealogyDate(year: d))) }
            return Person(givenName: givenName, surname: surname, sex: sex, status: isDeceased ? .deceased : .living, events: events, notes: [note])
        }
        var isEmpty: Bool { givenName.trimmingCharacters(in: .whitespaces).isEmpty && surname.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Adds relative + optional parents + optional grandparents (father's parents, mother's parents). Returns the relative's ID.
    @discardableResult
    public static func add(relative: Entry, father: Entry?, mother: Entry?, grandparents: [Entry?] = [], to tree: inout FamilyTree) -> UUID {
        let note = "Shared voluntarily by the relative."
        let r = relative.person(note: note)
        tree.add(r)
        var parentIDs: [UUID?] = [nil, nil]
        for (i, e) in [father, mother].enumerated() {
            guard let e, !e.isEmpty else { continue }
            let p = e.person(note: note)
            tree.add(p)
            tree.link(parent: p.id, child: r.id)
            parentIDs[i] = p.id
        }
        if let f = parentIDs[0], let m = parentIDs[1] { tree.partner(f, m) }
        for (i, g) in grandparents.enumerated() {
            guard let g, !g.isEmpty, let child = parentIDs[i / 2] else { continue }
            let p = g.person(note: note)
            tree.add(p)
            tree.link(parent: p.id, child: child)
        }
        return r.id
    }
}
