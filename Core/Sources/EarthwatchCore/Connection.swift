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

    func asCandidate(resource: ResearchResource, relatives: [String] = []) -> CandidateRecord {
        CandidateRecord(resource: resource, title: "\(fullName) (\(key))", url: url, recordType: .relationships,
                        givenName: givenName, surname: surname, birthYear: birthYear, deathYear: deathYear, place: birthPlace,
                        relativeNames: relatives)
    }
}

/// A profile's immediate family as published by the source.
public struct SourceFamily: Sendable {
    public var person: SourceProfile?
    public var parents: [SourceProfile]
    public var children: [SourceProfile]
    public var spouses: [SourceProfile]
    public init(person: SourceProfile? = nil, parents: [SourceProfile] = [], children: [SourceProfile] = [], spouses: [SourceProfile] = []) {
        self.person = person; self.parents = parents; self.children = children; self.spouses = spouses
    }
    public var relativeNames: [String] { (parents + children + spouses).map(\.fullName).filter { !$0.isEmpty } }
}

/// A candidate profile JARVIS found but could not accept on its own.
public struct ScoredProfile: Hashable, Sendable, Identifiable {
    public var id: String { profile.key }
    public var profile: SourceProfile
    public var confidence: Double
    public var supporting: [String]
    public var conflicts: [String]

    public init(profile: SourceProfile, confidence: Double, supporting: [String] = [], conflicts: [String] = []) {
        self.profile = profile; self.confidence = confidence; self.supporting = supporting; self.conflicts = conflicts
    }

    init(profile: SourceProfile, assessment: EvidenceAssessment) {
        self.init(profile: profile, confidence: assessment.confidence, supporting: assessment.supporting, conflicts: assessment.conflicts)
    }
}

/// An online genealogy source that can find a profile and its parents.
public protocol GenealogySource: Sendable {
    var resource: ResearchResource { get }
    func search(_ person: Person) async throws -> [SourceProfile]
    /// Search with an estimated birth-year window for people whose own dates are unknown.
    func search(_ person: Person, birthWindow: ClosedRange<Int>?) async throws -> [SourceProfile]
    func parents(ofKey key: String) async throws -> [SourceProfile]
    /// Parents, children and spouses of a profile (used to confirm a match through the family).
    func family(ofKey key: String) async throws -> SourceFamily
}

public extension GenealogySource {
    func search(_ person: Person, birthWindow: ClosedRange<Int>?) async throws -> [SourceProfile] { try await search(person) }
    func family(ofKey key: String) async throws -> SourceFamily { SourceFamily(parents: try await parents(ofKey: key)) }
}

public struct HypothesisStep: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: Codable, Hashable, Sendable {
        case matchedProfile(personID: UUID, key: String)
        case addedParent(childID: UUID, parentID: UUID)
        case samePerson(keptID: UUID, mergedName: String)
        /// The owner found this person on a web page and approved it as evidence.
        case webEvidence(personID: UUID, url: String)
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
    /// People JARVIS could not resolve on its own, in the order it got stuck on them. The owner can help with
    /// a web page they found, or by confirming one of the near-miss candidates.
    public private(set) var stuckPersonIDs: [UUID] = []
    /// Why JARVIS got stuck on each person.
    public private(set) var stuckReasons: [UUID: String] = [:]
    /// Best candidates JARVIS saw for a stuck person but could not accept by itself.
    public private(set) var nearMisses: [UUID: [ScoredProfile]] = [:]

    private let source: GenealogySource
    private let options: Options
    private var keyByPerson: [UUID: String] = [:]
    private var matchConfidence: [UUID: Double] = [:]
    private var expanded = Set<UUID>()
    private var asked = Set<UUID>()
    private var familyCache: [String: SourceFamily] = [:]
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
            case .webEvidence(let pid, _): return onPath.contains(pid)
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

    // MARK: Help from the owner

    /// The owner looked at a near-miss candidate and says it is the right person.
    @discardableResult
    public func confirmCandidate(personID: UUID, key: String) -> String {
        guard let p = hypothesis.persons[personID] else { return "That person is no longer in the research tree." }
        let candidate = nearMisses[personID]?.first { $0.profile.key == key }
        let confidence = max(candidate?.confidence ?? 0.6, 0.8)
        keyByPerson[personID] = key
        matchConfidence[personID] = confidence
        steps.append(HypothesisStep(kind: .matchedProfile(personID: personID, key: key),
                                    summary: "You confirmed \(p.fullName) is profile \(key)" + (candidate.map { ": " + $0.supporting.joined(separator: "; ") } ?? ""),
                                    confidence: confidence, sourceURL: candidate?.profile.url ?? (source.resource == .wikiTree ? "https://www.wikitree.com/wiki/\(key)" : nil)))
        unstick(personID)
        expanded.remove(personID)
        result = nil
        return "Got it – \(p.fullName) is \(key). Continuing from there."
    }

    /// The owner found this person on a web page and approved what JARVIS read from it.
    @discardableResult
    public func applyWebEvidence(_ e: WebEvidence, to personID: UUID, confidence: Double) -> String {
        guard var p = hypothesis.persons[personID] else { return "That person is no longer in the research tree." }
        let citation = SourceCitation(title: e.title.isEmpty ? e.site : e.title, repository: e.site, url: e.url, quality: .secondary,
                                      note: "Found by the owner on \(e.site) and approved in JARVIS connection research.")
        hypothesis.sources[citation.id] = citation
        var added: [String] = []
        if p.birthYear == nil, let y = e.subject.birthYear {
            p.upsertEvent(LifeEvent(type: .birth, date: GenealogyDate(year: y), place: e.subject.birthPlace, citationIDs: [citation.id])); added.append("born \(y)")
        }
        if p.deathYear == nil, let y = e.subject.deathYear {
            p.upsertEvent(LifeEvent(type: .death, date: GenealogyDate(year: y), citationIDs: [citation.id])); added.append("died \(y)")
            if p.status == .unknown { p.status = .deceased }
        }
        hypothesis.persons[personID] = p
        steps.append(HypothesisStep(kind: .webEvidence(personID: personID, url: e.url),
                                    summary: "You found \(p.fullName) on \(e.site)" + (e.checks.isEmpty ? "" : ": " + e.checks.joined(separator: "; ")),
                                    confidence: confidence, sourceURL: e.url))
        if let k = e.wikiTreeKey, keyByPerson[personID] == nil {
            keyByPerson[personID] = k
            matchConfidence[personID] = confidence
        }
        for (facts, sex) in [(e.father, Sex.male), (e.mother, Sex.female)] {
            guard let f = facts, !f.givenName.isEmpty || !f.surname.isEmpty else { continue }
            let current = hypothesis.parents(of: personID)
            if current.count >= 2 || current.contains(where: { NameMatcher.jaroWinkler($0.fullName, f.fullName) > 0.9 || $0.sex == sex }) { continue }
            var events: [LifeEvent] = []
            if let y = f.birthYear { events.append(LifeEvent(type: .birth, date: GenealogyDate(year: y), place: f.birthPlace, citationIDs: [citation.id])) }
            if let y = f.deathYear { events.append(LifeEvent(type: .death, date: GenealogyDate(year: y), citationIDs: [citation.id])) }
            let parent = Person(givenName: f.givenName, surname: f.surname, sex: sex,
                                status: f.isDeceased || f.deathYear != nil ? .deceased : .unknown, events: events,
                                notes: ["Added from \(e.url) – found and approved by the owner."])
            hypothesis.add(parent)
            guard let link = hypothesis.link(parent: parent.id, child: personID) else { hypothesis.remove(personID: parent.id); continue }
            if let i = hypothesis.parentLinks.firstIndex(of: link) { hypothesis.parentLinks[i].citationIDs = [citation.id] }
            steps.append(HypothesisStep(kind: .addedParent(childID: personID, parentID: parent.id),
                                        summary: "\(f.fullName) is a parent of \(p.fullName) per \(e.site)", confidence: confidence, sourceURL: e.url))
            added.append("parent \(f.fullName)")
        }
        unstick(personID)
        expanded.remove(personID)
        result = nil
        log.append("You added evidence for \(p.fullName) from \(e.site)\(added.isEmpty ? "" : ": " + added.joined(separator: ", ")).")
        return added.isEmpty && e.wikiTreeKey == nil
            ? "Saved the page as a source for \(p.fullName). It didn't give new dates or parents, so I'll search again with what we have."
            : "Added from \(e.site): \(added.isEmpty ? "WikiTree profile \(e.wikiTreeKey!)" : added.joined(separator: ", ")). Continuing the search."
    }

    // MARK: Frontier & expansion

    func frontier() -> [UUID] {
        let a = side(ownerID), b = side(relativeID)
        var items: [(UUID, Int, Int)] = []
        for (id, g) in b where !expanded.contains(id) && g < options.maxGenerations && hypothesis.parentLinks(of: id).count < 2 { items.append((id, g, 0)) }
        for (id, g) in a where b[id] == nil && !expanded.contains(id) && g < options.maxGenerations && hypothesis.parentLinks(of: id).count < 2 { items.append((id, g, 1)) }
        return items.sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
    }

    private func markStuck(_ id: UUID, _ reason: String) {
        if !stuckPersonIDs.contains(id) { stuckPersonIDs.append(id) }
        stuckReasons[id] = reason
    }

    private func unstick(_ id: UUID) {
        stuckPersonIDs.removeAll { $0 == id }
        stuckReasons[id] = nil
        nearMisses[id] = nil
    }

    /// Names of the relatives already known for a person in the hypothesis tree.
    private func knownRelativeNames(_ id: UUID) -> [String] {
        (hypothesis.parents(of: id) + hypothesis.partners(of: id) + hypothesis.children(of: id) + hypothesis.siblings(of: id)).map(\.fullName)
    }

    private func familyHits(_ fam: SourceFamily, _ known: [String]) -> [String] {
        fam.relativeNames.filter { n in known.contains { NameMatcher.jaroWinkler($0, n) > 0.9 } }
    }

    private func expand(_ id: UUID, _ onLog: ((String) -> Void)?) async {
        expanded.insert(id)
        guard let p = hypothesis.persons[id] else { return }
        if p.status.isProtectedAsLiving {
            if asked.insert(id).inserted {
                let rel = id == ownerID ? "you" : p.fullName
                questions.append("\(p.fullName) is living\(p.status == .unknown ? " (or of unknown status – mark them deceased if they are)" : ""): add the parents' names and birth years \(rel == "you" ? "you know" : "they are willing to share"), or import a GEDCOM they send you.")
                note("\(p.fullName): living – not searched online. Waiting for shared information.", onLog)
                markStuck(id, "Living – JARVIS won't search for them. Add their parents, or show JARVIS a page you found (e.g. an obituary of a parent).")
            }
            return
        }
        var key = keyByPerson[id]
        if key == nil {
            let known = knownRelativeNames(id)
            let window = BirthEstimator.window(for: id, in: hypothesis)
            let hasYears = p.birthYear != nil || p.deathYear != nil
            guard !p.givenName.isEmpty, !p.surname.isEmpty, hasYears || window != nil || !known.isEmpty else {
                questions.append("\(p.fullName): add a first name, surname and a birth or death year so records can be matched reliably.")
                note("\(p.fullName): not enough detail to search safely.", onLog)
                markStuck(id, "Not enough detail to search – add a year, or look them up yourself and show JARVIS the page.")
                return
            }
            searchedPersonIDs.append(id)
            lookups += 1
            note("Searching \(source.resource.rawValue) for \(p.fullName) \(p.lifespanText)\(hasYears ? "" : window.map { " (born about \($0.lowerBound)–\($0.upperBound))" } ?? "")…", onLog)
            let found: [SourceProfile]
            do { found = try await source.search(p, birthWindow: hasYears ? nil : window).filter { !$0.isLiving } } catch {
                note("  \(source.resource.rawValue) unavailable: \(error.localizedDescription)", onLog)
                expanded.remove(id)   // try again on the next round
                return
            }
            var scored = found.map { ScoredProfile(profile: $0, assessment: EvidenceScorer.assess($0.asCandidate(resource: source.resource), for: p, tree: hypothesis)) }
                .sorted { $0.confidence > $1.confidence }
            // Confirm the leading candidates through their families: a matching child, spouse or parent is far
            // stronger evidence than a name and a year, and it separates people who share a common name.
            var hits: [String: [String]] = [:]
            for c in scored.prefix(3) where c.confidence >= 0.45 && c.conflicts.count <= 1 && !known.isEmpty {
                let fam: SourceFamily
                if let cached = familyCache[c.profile.key] { fam = cached } else {
                    lookups += 1
                    guard let f = try? await source.family(ofKey: c.profile.key) else { continue }
                    familyCache[c.profile.key] = f; fam = f
                }
                hits[c.profile.key] = familyHits(fam, known)
                if let i = scored.firstIndex(where: { $0.profile.key == c.profile.key }) {
                    scored[i] = ScoredProfile(profile: c.profile, assessment: EvidenceScorer.assess(
                        c.profile.asCandidate(resource: source.resource, relatives: fam.relativeNames), for: p, tree: hypothesis))
                }
            }
            scored.sort { ($0.confidence, hits[$0.profile.key]?.count ?? 0) > ($1.confidence, hits[$1.profile.key]?.count ?? 0) }
            let plausible = Array(scored.filter { $0.confidence >= 0.4 }.prefix(5))
            guard let top = scored.first, top.confidence >= options.matchThreshold, top.conflicts.isEmpty,
                  hasYears || !(hits[top.profile.key] ?? []).isEmpty else {
                note("  No confident match (\(found.count) candidate(s)\(plausible.isEmpty ? "" : ", \(plausible.count) worth checking")).", onLog)
                nearMisses[id] = plausible
                markStuck(id, plausible.isEmpty ? "Not found in \(source.resource.rawValue). Search other sites and show JARVIS the page."
                                                : "Possible matches found – check them, or show JARVIS a page you found.")
                return
            }
            if scored.count > 1, top.confidence - scored[1].confidence < options.ambiguityMargin,
               (hits[top.profile.key]?.count ?? 0) <= (hits[scored[1].profile.key]?.count ?? 0) {
                note("  Ambiguous: \(top.profile.key) and \(scored[1].profile.key) fit equally well – skipped to avoid guessing.", onLog)
                questions.append("\(p.fullName): several public profiles match. Pick the right one, or add a birthplace, spouse or exact date.")
                nearMisses[id] = plausible
                markStuck(id, "Several profiles fit – tell JARVIS which one is right.")
                return
            }
            let familyNote = (hits[top.profile.key] ?? []).isEmpty ? "" : "; family confirms: \(hits[top.profile.key]!.joined(separator: ", "))"
            key = top.profile.key
            keyByPerson[id] = top.profile.key
            matchConfidence[id] = top.confidence
            steps.append(HypothesisStep(kind: .matchedProfile(personID: id, key: top.profile.key),
                                        summary: "\(p.fullName) matched to profile \(top.profile.key): " + top.supporting.joined(separator: "; ") + familyNote,
                                        confidence: top.confidence, sourceURL: top.profile.url))
            note("  Matched \(top.profile.key) (\(Int(top.confidence * 100))%\(familyNote.isEmpty ? "" : ", family confirmed")).", onLog)
        }
        guard let key else { return }
        let parents: [SourceProfile]
        if let cached = familyCache[key] { parents = cached.parents } else {
            lookups += 1
            do { let f = try await source.family(ofKey: key); familyCache[key] = f; parents = f.parents } catch {
                note("  Parent lookup failed: \(error.localizedDescription)", onLog); expanded.remove(id); return
            }
        }
        if parents.isEmpty {
            note("  \(key) has no parents recorded online.", onLog)
            markStuck(id, "Found online (\(key)) but no parents are recorded there. Look for a birth, marriage or death record that names the parents.")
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

    public func search(_ person: Person) async throws -> [SourceProfile] { try await search(person, birthWindow: nil) }

    /// Several query strategies, most specific first, until one turns up a strong name + date hit:
    /// birth (or death) year ±2 under each known surname, nickname/formal variants, an estimated birth window, and the birthplace.
    public func search(_ person: Person, birthWindow: ClosedRange<Int>?) async throws -> [SourceProfile] {
        let queries = WikiTreeSource.queries(for: person, birthWindow: birthWindow)
        var out: [String: SourceProfile] = [:]
        var order: [String] = []
        for (i, q) in queries.enumerated() {
            if i > 0 { try? await Task.sleep(nanoseconds: 300_000_000) }
            let found: [SourceProfile]
            do { found = try WikiTreeSource.parseSearch(try await fetch(q)) } catch { if i == 0 { throw error } else { continue } }
            for f in found where out[f.key] == nil { out[f.key] = f; order.append(f.key) }
            if found.contains(where: { WikiTreeSource.isStrongHit($0, for: person, window: birthWindow) }) { break }
        }
        return order.compactMap { out[$0] }
    }

    static func isStrongHit(_ f: SourceProfile, for p: Person, window: ClosedRange<Int>?) -> Bool {
        guard GivenNames.similarity(f.givenName, p.givenName) >= 0.9,
              ([p.surname] + p.previousSurnames).contains(where: { NameMatcher.jaroWinkler($0, f.surname) >= 0.9 }) else { return false }
        if let b = p.birthYear, let fb = f.birthYear { return abs(b - fb) <= 2 }
        if let d = p.deathYear, let fd = f.deathYear { return abs(d - fd) <= 2 }
        if let w = window, let fb = f.birthYear { return w.contains(fb) }
        return false
    }

    static func queries(for p: Person, birthWindow: ClosedRange<Int>?) -> [URL] {
        let first = p.givenName.split(separator: " ").first.map(String.init) ?? p.givenName
        var surnames: [String] = []
        for s in [p.surname] + p.previousSurnames where !s.isEmpty && !surnames.contains(s) { surnames.append(s) }
        var urls: [URL] = []
        func add(_ given: String, _ last: String, _ extra: [URLQueryItem], limit: Int = 25) {
            var c = URLComponents(string: "https://api.wikitree.com/api.php")!
            c.queryItems = [URLQueryItem(name: "action", value: "searchPerson"), URLQueryItem(name: "FirstName", value: given),
                            URLQueryItem(name: "LastName", value: last), URLQueryItem(name: "limit", value: "\(limit)"),
                            URLQueryItem(name: "fields", value: fields), URLQueryItem(name: "appId", value: "ZMFEarthwatch")] + extra
            if let u = c.url, !urls.contains(u) { urls.append(u) }
        }
        let dated: [URLQueryItem]? = {
            if let b = p.birthYear { return [URLQueryItem(name: "BirthDate", value: "\(b)"), URLQueryItem(name: "dateSpread", value: "2")] }
            if let d = p.deathYear { return [URLQueryItem(name: "DeathDate", value: "\(d)"), URLQueryItem(name: "dateSpread", value: "2")] }
            if let w = birthWindow {
                let mid = (w.lowerBound + w.upperBound) / 2
                return [URLQueryItem(name: "BirthDate", value: "\(mid)"), URLQueryItem(name: "dateSpread", value: "\(min(20, max(2, (w.upperBound - w.lowerBound + 1) / 2)))")]
            }
            return nil
        }()
        let place = p.birth?.place.flatMap { $0.split(separator: ",").last.map { $0.trimmingCharacters(in: .whitespaces) } }
        if let dated { for s in surnames { add(first, s, dated) } }
        if let dated { for v in GivenNames.variants(first).prefix(2) { add(v.capitalized, p.surname, dated) } }
        if let place, !place.isEmpty { add(first, p.surname, [URLQueryItem(name: "BirthLocation", value: place)]) }
        if dated == nil { add(first, p.surname, [], limit: 50) }
        return Array(urls.prefix(5))
    }

    public func parents(ofKey key: String) async throws -> [SourceProfile] { try await family(ofKey: key).parents }

    public func family(ofKey key: String) async throws -> SourceFamily {
        var c = URLComponents(string: "https://api.wikitree.com/api.php")!
        c.queryItems = [URLQueryItem(name: "action", value: "getRelatives"), URLQueryItem(name: "keys", value: key),
                        URLQueryItem(name: "getParents", value: "1"), URLQueryItem(name: "getChildren", value: "1"),
                        URLQueryItem(name: "getSpouses", value: "1"), URLQueryItem(name: "fields", value: WikiTreeSource.fields),
                        URLQueryItem(name: "appId", value: "ZMFEarthwatch")]
        guard let url = c.url else { return SourceFamily() }
        try? await Task.sleep(nanoseconds: 300_000_000) // be polite to the public API
        return try WikiTreeSource.parseFamily(try await fetch(url))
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

    public static func parseRelatives(_ data: Data) throws -> [SourceProfile] { try parseFamily(data).parents }

    public static func parseFamily(_ data: Data) throws -> SourceFamily {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any], let first = root.first as? [String: Any] else { return SourceFamily() }
        let items = (first["items"] as? [[String: Any]]) ?? []
        func group(_ v: Any?) -> [SourceProfile] {
            if let dict = v as? [String: Any] { return dict.values.compactMap { ($0 as? [String: Any]).flatMap(profile) } }
            if let arr = v as? [[String: Any]] { return arr.compactMap(profile) }
            return []
        }
        var fam = SourceFamily()
        for item in items {
            guard let person = item["person"] as? [String: Any] else { continue }
            fam.person = fam.person ?? profile(person)
            fam.parents += group(person["Parents"])
            fam.children += group(person["Children"])
            fam.spouses += group(person["Spouses"])
        }
        fam.parents.sort { $0.sex == .male && $1.sex != .male }
        fam.children.sort { ($0.birthYear ?? 0) < ($1.birthYear ?? 0) }
        return fam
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
