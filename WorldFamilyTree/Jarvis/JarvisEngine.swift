import Foundation
import SwiftUI

/// "Jarvis": an autonomous research agent that walks your tree, finds notable / famous
/// matches in Wikidata, extends the tree with their documented ancestors and relatives,
/// combines duplicates, and keeps researching the new people it adds.
@MainActor
final class JarvisEngine: ObservableObject {
    enum Keys {
        static let autoExtend = "jarvis.autoExtend"
        static let autoAccept = "jarvis.autoAccept"
        static let autoOnImport = "jarvis.autoOnImport"
        static let maxPerRun = "jarvis.maxPerRun"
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

    private var autoExtend: Bool { UserDefaults.standard.object(forKey: Keys.autoExtend) as? Bool ?? true }
    private var autoAccept: Int { Int(UserDefaults.standard.object(forKey: Keys.autoAccept) as? Double ?? 85) }
    private var maxPerRun: Int { Int(UserDefaults.standard.object(forKey: Keys.maxPerRun) as? Double ?? 300) }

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
        if let q = finding.wikidataID {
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
            if !focused && person.wikidataID == nil && person.birthYear == nil && person.deathYear == nil { continue }
            if person.surname.count < 2 || person.givenName.isEmpty { continue }

            processedThisRun += 1
            progress = Double(processedThisRun) / Double(max(1, min(limit, processedThisRun + queue.count)))
            status = "Researching \(person.fullName)…"
            do {
                var newIDs: [UUID] = []
                if let qid = person.wikidataID {
                    if autoExtend { newIDs = try await expand(personID: id, qid: qid, store: store) }
                } else if let match = try await findMatch(for: person, store: store), match.confidence >= 60 {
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
                        if autoExtend { newIDs = try await expand(personID: id, qid: match.entity.id, store: store) }
                    } else {
                        say("🔎 Possible match: \(person.fullName) ↔ \(match.entity.label) (\(match.confidence)%) — review in Findings")
                    }
                    store.addFinding(finding)
                }
                if !newIDs.isEmpty { queue.insert(contentsOf: newIDs, at: 0) }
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
