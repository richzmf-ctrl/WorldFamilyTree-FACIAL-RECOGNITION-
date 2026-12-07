import Foundation
import SwiftUI

/// "Jarvis": an autonomous research agent. For everyone in your tree it
///  1. searches public genealogy records (WikiTree, 30M+ ordinary people) and pulls in the
///     documented parents, grandparents, spouses and children of each confirmed match,
///  2. checks Wikidata for famous / notable people and their relatives,
///  3. merges anyone already in the tree (combining trees through common ancestors),
/// and then keeps researching every new person it adds. Living people are never searched.
@MainActor
final class JarvisEngine: ObservableObject {
    enum Keys {
        static let autoExtend = "jarvis.autoExtend"
        static let autoAccept = "jarvis.autoAccept"
        static let autoOnImport = "jarvis.autoOnImport"
        static let maxPerRun = "jarvis.maxPerRun"
        static let useRecords = "jarvis.useRecords"
        static let autoAlways = "jarvis.autoAlways"
    }

    struct WTMatch {
        let profile: WTPerson
        let confidence: Int
        let reasons: [String]
    }

    struct WDMatch {
        let entity: WDEntity
        let confidence: Int
        let reasons: [String]
    }

    @Published private(set) var isRunning = false
    @Published private(set) var status = "Ready. Import a GEDCOM and I'll start researching."
    @Published private(set) var progress: Double = 0
    @Published private(set) var log: [String] = []
    @Published private(set) var processedThisRun = 0
    @Published private(set) var discoveredThisRun = 0

    private var task: Task<Void, Never>?
    private var queue: [UUID] = []
    private let wd = WikidataClient()
    private let wt = WikiTreeClient()

    private var autoExtend: Bool { UserDefaults.standard.object(forKey: Keys.autoExtend) as? Bool ?? true }
    private var autoAccept: Int { Int(UserDefaults.standard.object(forKey: Keys.autoAccept) as? Double ?? 85) }
    private var maxPerRun: Int { Int(UserDefaults.standard.object(forKey: Keys.maxPerRun) as? Double ?? 300) }
    private var useRecords: Bool { UserDefaults.standard.object(forKey: Keys.useRecords) as? Bool ?? true }
    var autoAlways: Bool { UserDefaults.standard.object(forKey: Keys.autoAlways) as? Bool ?? true }

    /// Called when the app opens: researches anyone not researched in the last week.
    func autoStartIfNeeded(store: TreeStore) {
        guard autoAlways, !isRunning, !store.data.people.isEmpty else { return }
        if store.researchOrder(skipRecent: true).isEmpty { return }
        start(store: store)
    }

    func start(store: TreeStore, focus: [UUID]? = nil) {
        if isRunning {
            if let focus { queue.insert(contentsOf: focus, at: 0) }
            return
        }
        isRunning = true
        processedThisRun = 0
        discoveredThisRun = 0
        queue = focus ?? store.researchOrder(skipRecent: true)
        let isFocused = focus != nil
        task = Task { [weak self] in
            await self?.run(store: store, focused: isFocused)
            self?.isRunning = false
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
        status = "Stopped."
    }

    func accept(_ finding: ResearchFinding, store: TreeStore) {
        store.setFindingStatus(finding.id, .accepted)
        if finding.kind == .recordMatch, let key = finding.externalKey {
            store.applyWikiTree(key: key, to: finding.personID)
            say("✅ You confirmed the WikiTree record for \(store.person(finding.personID)?.fullName ?? "a person"). Researching their family…")
            start(store: store, focus: [finding.personID])
        } else if let q = finding.wikidataID {
            let desc = finding.detail.components(separatedBy: "\n").first
            store.applyWikidata(id: q, description: desc, to: finding.personID)
            say("✅ You confirmed \(store.person(finding.personID)?.fullName ?? "a match"). Extending that line…")
            start(store: store, focus: [finding.personID])
        }
    }

    private func say(_ line: String) {
        log.insert(line, at: 0)
        if log.count > 400 { log.removeLast(log.count - 400) }
    }

    private func run(store: TreeStore, focused: Bool) async {
        var done = Set<UUID>()
        let limit = maxPerRun
        say("🤖 Jarvis online — \(queue.count) people queued.")
        while !queue.isEmpty, processedThisRun < limit, !Task.isCancelled {
            let id = queue.removeFirst()
            if done.contains(id) { continue }
            done.insert(id)
            guard let person = store.person(id) else { continue }
            if person.surname.count < 2 || person.givenName.isEmpty { continue }
            let living = store.isLikelyLiving(id)
            if !focused && living && person.wikidataID == nil { continue }

            processedThisRun += 1
            progress = Double(processedThisRun) / Double(max(1, min(limit, processedThisRun + queue.count)))
            status = "Researching \(person.fullName)…"
            do {
                var front: [UUID] = []
                var back: [UUID] = []

                // 1. Genealogy records for anyone (never for living people).
                if useRecords && !living {
                    if let key = store.person(id)?.wikiTreeID {
                        if autoExtend {
                            let r = try await expandWikiTree(personID: id, key: key, store: store)
                            front += r.parents
                            back += r.children
                        }
                    } else if let match = try await findWikiTreeMatch(for: person, store: store), match.confidence >= 60 {
                        var finding = ResearchFinding(
                            personID: id,
                            kind: .recordMatch,
                            title: "\(person.fullName) ↔ WikiTree \(match.profile.key)",
                            detail: [
                                [match.profile.displayName, match.profile.birthDate.map { "b. " + $0 }, match.profile.birthLocation, match.profile.deathDate.map { "d. " + $0 }]
                                    .compactMap { $0 }.joined(separator: " · "),
                                match.reasons.joined(separator: " · "),
                            ].joined(separator: "\n"),
                            confidence: match.confidence,
                            url: match.profile.url.absoluteString,
                            externalKey: match.profile.key
                        )
                        if match.confidence >= max(autoAccept, 90) {
                            finding.status = .accepted
                            store.applyWikiTree(key: match.profile.key, to: id)
                            say("📜 Found records for \(person.fullName) on WikiTree (\(match.confidence)%)")
                            if autoExtend {
                                let r = try await expandWikiTree(personID: id, key: match.profile.key, store: store)
                                front += r.parents
                                back += r.children
                            }
                        } else {
                            say("🔎 Possible record: \(person.fullName) ↔ \(match.profile.key) (\(match.confidence)%) — review in Findings")
                        }
                        store.addFinding(finding)
                    }
                }

                // 2. Famous / notable people (Wikidata).
                if let qid = store.person(id)?.wikidataID {
                    if autoExtend { front += try await expand(personID: id, qid: qid, store: store) }
                } else if let current = store.person(id), let match = try await findMatch(for: current, store: store), match.confidence >= 60 {
                    var finding = ResearchFinding(
                        personID: id,
                        kind: .famousMatch,
                        title: "\(person.fullName) ↔ \(match.entity.label)",
                        detail: [match.entity.description ?? "Documented in Wikidata", match.reasons.joined(separator: " · ")].joined(separator: "\n"),
                        confidence: match.confidence,
                        wikidataID: match.entity.id,
                        url: match.entity.url.absoluteString
                    )
                    if match.confidence >= autoAccept {
                        finding.status = .accepted
                        store.applyWikidata(id: match.entity.id, description: match.entity.description, to: id)
                        discoveredThisRun += 1
                        say("⭐️ \(person.fullName) is \(match.entity.label) — \(match.entity.description ?? "") (\(match.confidence)%)")
                        if autoExtend { front += try await expand(personID: id, qid: match.entity.id, store: store) }
                    } else {
                        say("🔎 Possible famous match: \(person.fullName) ↔ \(match.entity.label) (\(match.confidence)%) — review in Findings")
                    }
                    store.addFinding(finding)
                }

                if !front.isEmpty { queue.insert(contentsOf: front, at: 0) }
                if !back.isEmpty { queue.append(contentsOf: back) }
                store.markResearched(id)
            } catch {
                if Task.isCancelled { break }
                say("⚠️ \(person.fullName): \(error.localizedDescription)")
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        progress = 1
        status = Task.isCancelled
            ? "Stopped."
            : "Done — researched \(processedThisRun) people, \(discoveredThisRun) new famous connections."
        say("🤖 " + status)
    }

    // MARK: - Genealogy records (WikiTree)

    private func findWikiTreeMatch(for person: Person, store: TreeStore) async throws -> WTMatch? {
        let first = TreeMerger.firstGiven(person)
        guard !first.isEmpty else { return nil }
        let firstName = person.givenName.split(separator: " ").first.map(String.init) ?? person.givenName
        let candidates = try await wt.search(firstName: firstName, lastName: person.surname,
                                             birthYear: person.birthYear, deathYear: person.deathYear)
            .filter { !$0.isLiving }
        var scored: [WTMatch] = []
        for c in candidates {
            let r = TreeMerger.score(person, c.asPerson(), people: store.data.people, otherPeople: [:])
            if r.score >= 55 { scored.append(WTMatch(profile: c, confidence: r.score, reasons: r.reasons)) }
        }
        scored.sort { $0.confidence > $1.confidence }
        guard var best = scored.first else { return nil }
        // Ambiguity penalty: two equally good profiles means we can't be sure.
        if scored.count > 1, scored[1].confidence >= best.confidence - 3 {
            best = WTMatch(profile: best.profile, confidence: best.confidence - 15, reasons: best.reasons + ["Several similar profiles"])
        }
        // Verify parents' names against the tree.
        let father = store.person(person.fatherID)
        let mother = store.person(person.motherID)
        if father != nil || mother != nil {
            let rel = try await wt.relatives(of: best.profile.key)
            var bonus = 0
            var reasons = best.reasons
            for (treeParent, label) in [(father, "Father"), (mother, "Mother")] {
                guard let tp = treeParent else { continue }
                let given = TreeMerger.firstGiven(tp)
                guard !given.isEmpty, !rel.parents.isEmpty else { continue }
                if rel.parents.contains(where: { TreeMerger.firstGiven($0.asPerson()) == given }) {
                    bonus += 10
                    reasons.append("\(label) matches")
                } else {
                    bonus -= 10
                }
            }
            best = WTMatch(profile: best.profile, confidence: max(0, min(99, best.confidence + bonus)), reasons: reasons)
        }
        return best
    }

    /// Pulls a matched person's documented ancestors (3 generations), spouses and children from WikiTree.
    private func expandWikiTree(personID: UUID, key: String, store: TreeStore) async throws -> (parents: [UUID], children: [UUID]) {
        let anchorName = store.person(personID)?.fullName ?? "this person"
        var parents: [UUID] = []
        var children: [UUID] = []

        let ancestors = try await wt.ancestors(of: key, depth: 3)
        var byID: [Int: WTPerson] = [:]
        for a in ancestors { byID[a.id] = a }
        var treeID: [Int: UUID] = [:]
        if let root = ancestors.first(where: { $0.key == key }) { treeID[root.id] = personID }
        var progressMade = true
        while progressMade {
            progressMade = false
            for (wtID, uuid) in treeID {
                guard let node = byID[wtID] else { continue }
                let specs: [(Int?, TreeStore.WikidataRole)] = [(node.father, .father), (node.mother, .mother)]
                for (pid, role) in specs {
                    guard let pid, treeID[pid] == nil, let parent = byID[pid], !parent.isLiving else { continue }
                    guard let result = store.linkExternalRelative(parent.asPerson(), role: role, of: uuid, isSameRecord: { $0.wikiTreeID == parent.key }) else { continue }
                    treeID[pid] = result.id
                    parents.append(result.id)
                    progressMade = true
                    if result.created {
                        discoveredThisRun += 1
                        say("🌳 Added \(parent.displayName) (\(parent.birthDate ?? "?")) — \(store.relationshipLabel(to: result.id) ?? "new ancestor")")
                    }
                }
            }
        }

        let rel = try await wt.relatives(of: key)
        for s in rel.spouses where !s.isLiving {
            if let r = store.linkExternalRelative(s.asPerson(), role: .spouse, of: personID, isSameRecord: { $0.wikiTreeID == s.key }), r.created {
                discoveredThisRun += 1
                say("💍 Added \(s.displayName) as spouse of \(anchorName)")
            }
        }
        for c in rel.children where !c.isLiving {
            guard let r = store.linkExternalRelative(c.asPerson(), role: .child, of: personID, isSameRecord: { $0.wikiTreeID == c.key }) else { continue }
            children.append(r.id)
            if r.created {
                discoveredThisRun += 1
                say("👶 Added \(c.displayName) as child of \(anchorName)")
            }
        }
        return (parents, children)
    }

    // MARK: - Matching

    private func findMatch(for person: Person, store: TreeStore) async throws -> WDMatch? {
        let ids = try await wd.search(person.fullName)
        guard !ids.isEmpty else { return nil }
        let ents = try await wd.entities(ids)
        let humans = ents.values.filter { $0.isHuman }
        guard !humans.isEmpty else { return nil }
        let parentIDs = humans.flatMap { $0.fathers + $0.mothers }
        var parentLabels: [String: String] = [:]
        if !parentIDs.isEmpty { parentLabels = try await wd.labels(parentIDs) }
        var best: WDMatch?
        for e in humans {
            guard let r = Self.score(person: person, entity: e, father: store.person(person.fatherID), mother: store.person(person.motherID), parentLabels: parentLabels) else { continue }
            if r.score > (best?.confidence ?? -1) {
                best = WDMatch(entity: e, confidence: r.score, reasons: r.reasons)
            }
        }
        return best
    }

    nonisolated static func score(person: Person, entity e: WDEntity, father: Person?, mother: Person?, parentLabels: [String: String]) -> (score: Int, reasons: [String])? {
        let label = TreeMerger.norm(e.label)
        let full = TreeMerger.norm(person.fullName)
        let given = TreeMerger.firstGiven(person)
        let sur = TreeMerger.norm(person.surname)
        guard !given.isEmpty, !sur.isEmpty else { return nil }
        let words = Set(label.split(separator: " ").map(String.init))
        var s = 0
        var why: [String] = []
        if label == full {
            s += 35; why.append("Exact name")
        } else if words.contains(given) && label.contains(sur) {
            s += 25; why.append("Name matches")
        } else {
            return nil
        }
        if person.sex != .unknown && e.sex != .unknown {
            if person.sex != e.sex { return nil }
            s += 5
        }
        if let py = person.birthYear, let ey = e.birth?.year {
            switch abs(py - ey) {
            case 0: s += 35; why.append("Born \(ey)")
            case 1: s += 28; why.append("Born ~\(ey)")
            case 2: s += 18; why.append("Born ~\(ey)")
            default: return nil
            }
        } else if person.birthYear == nil {
            s -= 15
        } else {
            s -= 5
        }
        if let pd = person.deathYear, let ed = e.death?.year {
            let d = abs(pd - ed)
            if d <= 1 { s += 15; why.append("Died \(ed)") } else if d > 3 { return nil }
        }
        if let f = father, let fid = e.fathers.first, let fl = parentLabels[fid] {
            let fg = TreeMerger.firstGiven(f)
            if !fg.isEmpty && TreeMerger.norm(fl).split(separator: " ").contains(Substring(fg)) {
                s += 15; why.append("Father \(fl)")
            } else {
                s -= 10
            }
        }
        if let m = mother, let mid = e.mothers.first, let ml = parentLabels[mid] {
            let mg = TreeMerger.firstGiven(m)
            if !mg.isEmpty && TreeMerger.norm(ml).split(separator: " ").contains(Substring(mg)) {
                s += 10; why.append("Mother \(ml)")
            } else {
                s -= 5
            }
        }
        return (max(0, min(99, s)), why)
    }

    // MARK: - Tree extension

    /// Pulls the documented parents and children of a matched person into the tree.
    /// Returns the parent ids so research keeps climbing that line.
    private func expand(personID: UUID, qid: String, store: TreeStore) async throws -> [UUID] {
        let ents = try await wd.entities([qid])
        guard let e = ents[qid] else { return [] }
        var relIDs: [String] = []
        relIDs.append(contentsOf: e.fathers.prefix(1))
        relIDs.append(contentsOf: e.mothers.prefix(1))
        relIDs.append(contentsOf: e.children.prefix(15))
        guard !relIDs.isEmpty else { return [] }
        let rels = try await wd.entities(relIDs)
        var placeIDs: [String] = []
        for r in rels.values {
            placeIDs.append(contentsOf: r.birthPlaces.prefix(1))
            placeIDs.append(contentsOf: r.deathPlaces.prefix(1))
        }
        var places: [String: String] = [:]
        if !placeIDs.isEmpty { places = (try? await wd.labels(placeIDs)) ?? [:] }

        let anchorName = store.person(personID)?.fullName ?? "this person"
        var parents: [UUID] = []
        let parentSpecs: [(String?, TreeStore.WikidataRole)] = [(e.fathers.first, .father), (e.mothers.first, .mother)]
        for (pid, role) in parentSpecs {
            guard let pid, let pe = rels[pid],
                  let result = store.linkWikidataRelative(pe, places: places, role: role, of: personID) else { continue }
            parents.append(result.id)
            if result.created {
                discoveredThisRun += 1
                say("🌳 Added \(pe.label) as \(role == .father ? "father" : "mother") of \(anchorName)")
            }
        }
        for cid in e.children.prefix(15) {
            guard let ce = rels[cid],
                  let result = store.linkWikidataRelative(ce, places: places, role: .child, of: personID) else { continue }
            if result.created {
                discoveredThisRun += 1
                store.addFinding(ResearchFinding(
                    personID: result.id,
                    kind: .famousRelative,
                    title: "Famous relative: \(ce.label)",
                    detail: (ce.description ?? "Documented in Wikidata") + "\nChild of \(anchorName)",
                    confidence: 95,
                    wikidataID: ce.id,
                    url: ce.url.absoluteString,
                    status: .accepted
                ))
                say("👑 Found famous relative \(ce.label) — \(ce.description ?? "")")
            }
        }
        return parents
    }
}
