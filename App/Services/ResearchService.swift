import Foundation
import EarthwatchCore

/// Runs JARVIS's eleven-step autonomous research workflow for one family member.
@MainActor
final class ResearchRun: ObservableObject, Identifiable {
    enum StepState: Equatable { case waiting, running, done, skipped, failed }

    struct Step: Identifiable {
        let id: Int
        let title: String
        var state: StepState = .waiting
        var detail: String = ""
    }

    static let stepTitles = [
        "Select family member", "Load family profile", "Analyze known relationships", "Identify missing information",
        "Search accessible records", "Compare possible matches", "Check conflicting evidence", "Calculate confidence estimates",
        "Attach source citations", "Save proposed discoveries for review", "Update approved tree information",
    ]

    let id = UUID()
    let personID: UUID
    @Published var steps: [Step] = ResearchRun.stepTitles.enumerated().map { Step(id: $0.offset + 1, title: $0.element) }
    @Published var plan: ResearchPlan?
    @Published var proposals: [ResearchProposal] = []
    @Published var isRunning = false
    @Published var summary = ""

    init(personID: UUID) { self.personID = personID }

    private func set(_ n: Int, _ state: StepState, _ detail: String = "") {
        steps[n - 1].state = state
        if !detail.isEmpty { steps[n - 1].detail = detail }
    }

    func run(model: AppModel) async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        let tree = model.tree
        guard let person = tree.persons[personID] else { set(1, .failed, "Person not found"); return }

        set(1, .done, person.fullName)
        set(2, .done, "\(person.events.count) events · \(person.notes.count) notes · status: \(person.status.rawValue)")

        let parents = tree.parents(of: person.id), children = tree.children(of: person.id)
        let partners = tree.partners(of: person.id), siblings = tree.siblings(of: person.id)
        set(3, .done, "\(parents.count) parents · \(partners.count) partners · \(children.count) children · \(siblings.count) siblings")

        let plan = ResearchPlanner.plan(for: person.id, in: tree)
        self.plan = plan
        set(4, .done, plan.tasks.isEmpty ? "No gaps detected" : plan.tasks.prefix(4).map(\.reason).joined(separator: "; "))

        var candidates: [CandidateRecord] = []
        if person.status.isProtectedAsLiving {
            set(5, .skipped, "Online record searches are disabled for living or unknown-status people. Only information they share voluntarily, your own documents, GEDCOM data and user-provided DNA matches are used.")
        } else if model.settings.offlineMode {
            set(5, .skipped, "Offline mode is on")
        } else {
            set(5, .running)
            var log: [String] = []
            if let url = PublicEndpoints.wikiTreeSearch(first: person.givenName, last: person.surname, birthYear: person.birthYear) {
                do {
                    let (data, _) = try await HTTP.get(url)
                    let found = try FeedParsers.wikiTreeSearch(data)
                    candidates += found
                    log.append("WikiTree: \(found.count)")
                } catch { log.append("WikiTree: unavailable") }
            }
            let iaQuery = "\"\(person.givenName) \(person.surname)\"" + (person.birthYear.map { " AND (genealogy OR family OR \($0))" } ?? " AND genealogy")
            if let url = PublicEndpoints.internetArchiveSearch(iaQuery) {
                do {
                    let (data, _) = try await HTTP.get(url)
                    let found = try FeedParsers.internetArchive(data).map { r -> CandidateRecord in
                        var r = r; r.givenName = nil; r.surname = person.surname; return r
                    }
                    candidates += found.prefix(5)
                    log.append("Internet Archive: \(found.count)")
                } catch { log.append("Internet Archive: unavailable") }
            }
            if let dy = person.deathYear ?? person.birthYear, dy <= 1963, let url = PublicEndpoints.chroniclingAmerica("\"\(person.givenName) \(person.surname)\"") {
                do {
                    let (data, _) = try await HTTP.get(url)
                    let found = try FeedParsers.chroniclingAmerica(data)
                    candidates += found.prefix(5)
                    log.append("Chronicling America: \(found.count)")
                } catch { log.append("Chronicling America: unavailable") }
            }
            log.append("FamilySearch, Find a Grave & archives: opened in browser only (terms of service)")
            set(5, .done, log.joined(separator: " · "))
        }

        // Local evidence: DNA matches linked to this person.
        for dna in tree.dnaMatches where dna.linkedPersonID == person.id {
            let groups = DNAEstimator.candidates(sharedCM: dna.sharedCentimorgans).prefix(3).map(\.relationships).joined(separator: ", ")
            candidates.append(CandidateRecord(resource: .userDNA, title: "DNA match \(dna.matchName) – \(Int(dna.sharedCentimorgans)) cM", recordType: .biological,
                                              snippet: "Consistent with: \(groups)"))
        }

        set(6, .running)
        let assessed = candidates.map { ($0, EvidenceScorer.assess($0, for: person, tree: tree)) }
        set(6, .done, "\(assessed.count) candidate record(s) compared")

        let treeConflicts = ConflictDetector.conflicts(in: tree).filter { $0.personID == person.id }
        let recordConflicts = assessed.filter { !$0.1.conflicts.isEmpty }.count
        set(7, .done, "\(treeConflicts.count) tree conflict(s) · \(recordConflicts) record(s) with conflicting details")

        let worthKeeping = assessed.filter { $0.1.confidence >= 0.45 || $0.0.resource == .userDNA }.sorted { $0.1.confidence > $1.1.confidence }
        set(8, .done, worthKeeping.isEmpty ? "No candidate reached the 45% review threshold" :
            worthKeeping.prefix(3).map { "\(Int($0.1.confidence * 100))% \($0.0.title)" }.joined(separator: " · "))

        set(9, .done, "\(worthKeeping.filter { $0.0.url != nil }.count) record(s) carry a source URL")

        let existingURLs = Set(model.proposals.filter { $0.personID == person.id }.compactMap(\.record.url))
        var saved: [ResearchProposal] = []
        for (record, assessment) in worthKeeping where record.url == nil || !existingURLs.contains(record.url!) {
            let p = ResearchProposal(personID: person.id, record: record, assessment: assessment)
            model.upsertProposal(p)
            saved.append(p)
        }
        proposals = saved
        set(10, .done, "\(saved.count) proposal(s) saved as PENDING – nothing has been added to the tree")
        set(11, .waiting, "Waiting for your review. Approved proposals add a citation and only fill missing facts.")
        summary = "Research on \(person.fullName): \(saved.count) proposal(s) awaiting review, \(plan.tasks.count) open research task(s)" +
            (plan.blocked.isEmpty ? "." : ", \(plan.blocked.count) category(ies) restricted for privacy.")
        model.notify(.jarvis, "Research complete", summary)
    }
}
