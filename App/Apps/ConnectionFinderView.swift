import SwiftUI
import EarthwatchCore

/// Drives a `ConnectionSearch` on the main actor and publishes its progress.
@MainActor
final class ConnectionRun: ObservableObject {
    let relativeID: UUID
    @Published var log: [String] = []
    @Published var isRunning = false
    @Published var result: ConnectionResult?
    @Published var questions: [String] = []
    @Published var proposedPeople = 0
    @Published var lookups = 0
    @Published var committed = false
    /// People JARVIS couldn't resolve by itself, with the reason and any near-miss candidates.
    @Published var stuck: [UUID] = []
    @Published var stuckReasons: [UUID: String] = [:]
    @Published var nearMisses: [UUID: [ScoredProfile]] = [:]
    /// Snapshot of the research tree, safe to read from views while idle.
    @Published var tree = FamilyTree()
    @Published var lastBudget = 30
    private(set) var search: ConnectionSearch
    private var task: Task<Void, Never>?

    init(model: AppModel, relativeID: UUID, maxGenerations: Int) {
        self.relativeID = relativeID
        let source = WikiTreeSource { url in try await HTTP.get(url).0 }
        search = ConnectionSearch(tree: model.tree, ownerID: model.owner?.id ?? relativeID, relativeID: relativeID, source: source,
                                  options: .init(maxGenerations: maxGenerations))
        tree = model.tree
    }

    func start(lookups budget: Int) {
        guard !isRunning else { return }
        isRunning = true
        lastBudget = budget
        let search = self.search
        task = Task {
            let r = await search.run(maxLookups: budget) { line in
                Task { @MainActor [weak self] in self?.log.append(line) }
            }
            self.result = r
            self.isRunning = false
            self.refresh()
        }
    }

    private func refresh() {
        questions = search.questions
        proposedPeople = search.newPersonIDs.count
        lookups = search.lookups
        stuck = search.stuckPersonIDs
        stuckReasons = search.stuckReasons
        nearMisses = search.nearMisses
        tree = search.hypothesis
    }

    /// "This is them" on a near-miss candidate.
    func confirm(personID: UUID, key: String) -> String {
        guard !isRunning else { return "Still researching – try again in a moment." }
        let msg = search.confirmCandidate(personID: personID, key: key)
        log.append(msg)
        refresh()
        start(lookups: lastBudget)
        return msg
    }

    /// The owner approved what JARVIS read from a page.
    func apply(_ evidence: WebEvidence, to personID: UUID) -> String {
        guard !isRunning else { return "Still researching – try again in a moment." }
        let msg = search.applyWebEvidence(evidence, to: personID, confidence: evidence.confidence)
        log.append(msg)
        refresh()
        start(lookups: lastBudget)
        return msg
    }

    func stop() { task?.cancel() }

    /// Writes the hypothesis into the real tree. Refused if the tree was edited while research ran.
    func commit(model: AppModel) -> String {
        guard let result else { return "Nothing to approve yet." }
        guard model.tree.persons == search.original.persons, model.tree.parentLinks == search.original.parentLinks else {
            return "Your tree changed while JARVIS was researching. Run the connection search again so the evidence matches your current tree."
        }
        let hypothesis = search.hypothesis
        model.updateTree { $0 = hypothesis }
        let owner = model.owner?.fullName ?? "You"
        let relative = model.person(relativeID)?.fullName ?? "relative"
        let ca = result.commonAncestorIDs.compactMap { model.person($0)?.fullName }.joined(separator: " & ")
        let body = "\(relative) is \(owner)'s \(result.relationship.label). Common ancestor: \(ca). Evidence confidence \(Int(result.confidence * 100))%.\n" +
            result.supportingSteps.map { "• \($0.summary)\($0.sourceURL.map { " – \($0)" } ?? "")" }.joined(separator: "\n")
        for id in [relativeID, model.owner?.id].compactMap({ $0 }) {
            model.upsertArchive(ArchiveItem(personID: id, section: .notes, title: "Tree connection approved", body: body))
        }
        model.notify(.worldTreeDNA, "Trees connected", "\(relative) is your \(result.relationship.label) through \(ca).", local: false)
        committed = true
        return "Approved. \(result.newPersonIDs.count) researched ancestor(s) added with citations; the trees are now merged at \(ca)."
    }
}

struct ConnectionFinderView: View {
    @EnvironmentObject var model: AppModel
    @Binding var relativeID: UUID?
    private var run: ConnectionRun? { model.connectionRun }
    @State private var maxGenerations = 8
    @State private var budget = 30
    @State private var showAdd = false
    @State private var message: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                setup
                if let run { ConnectionRunView(run: run, budget: budget, message: $message) }
            }
            .padding(12)
            .padding(.bottom, 40)
        }
        .sheet(isPresented: $showAdd) { AddSharedRelativeSheet { relativeID = $0 } }
        .onAppear {
            if relativeID == nil { relativeID = model.connectionRun?.relativeID }
            if model.autoStartConnection {
                model.autoStartConnection = false
                startNew()
            }
        }
    }

    private func startNew() {
        guard let id = relativeID, model.owner != nil, !model.settings.offlineMode else { return }
        message = nil
        let r = ConnectionRun(model: model, relativeID: id, maxGenerations: maxGenerations)
        model.connectionRun = r
        r.start(lookups: budget)
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Find how we're related", symbol: "point.3.filled.connected.trianglepath.dotted")
            Text("JARVIS climbs your relative's family line and yours one generation at a time, matching public records of deceased ancestors, until both lines reach the same person – your common ancestor. Living people are never searched online: start from what your relative shares with you.")
                .font(.caption).foregroundStyle(.secondary)
            if model.owner == nil {
                Text("Create your owner profile first (unlock screen).").foregroundStyle(EW.red).font(.caption)
            }
            Picker("Relative", selection: $relativeID) {
                Text("Choose a relative").tag(UUID?.none)
                ForEach(model.tree.sortedPersons.filter { !$0.isOwner }) { p in Text("\(p.fullName) \(p.lifespanText)").tag(UUID?.some(p.id)) }
            }
            .pickerStyle(.menu)
            Button { showAdd = true } label: { Label("Add a relative from what they shared", systemImage: "person.badge.plus") }
                .buttonStyle(.bordered)
            if let id = relativeID, let owner = model.owner {
                let current = RelationshipCalculator.relationship(of: id, to: owner.id, in: model.tree)
                if current.generationsFromA != nil {
                    Label("Already connected in your tree: \(current.label)", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(EW.green)
                }
            }
            Stepper("Search up to \(maxGenerations) generations", value: $maxGenerations, in: 3...15)
            Stepper("Up to \(budget) record lookups per round", value: $budget, in: 10...120, step: 10)
            Button { startNew() } label: {
                Label(run == nil ? "Start connection research" : "Start over", systemImage: "play.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(relativeID == nil || model.owner == nil || run?.isRunning == true || model.settings.offlineMode)
            if model.settings.offlineMode { Text("Offline mode is on – turn it off in Control Center.").font(.caption2).foregroundStyle(EW.gold) }
        }
        .ewCard()
        .font(.subheadline)
    }
}

struct BrowseTarget: Identifiable {
    let id = UUID()
    let personID: UUID?
    let url: URL?
}

struct ConnectionRunView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var run: ConnectionRun
    let budget: Int
    @Binding var message: String?
    @State private var browsing: BrowseTarget?

    private func stuckCard(_ p: Person) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "person.fill.questionmark").foregroundStyle(EW.gold)
                Text(p.fullName).font(.subheadline.weight(.semibold))
                Text(p.lifespanText).font(.caption).foregroundStyle(.secondary)
            }
            if let reason = run.stuckReasons[p.id] { Text(reason).font(.caption2).foregroundStyle(.secondary) }
            if let misses = run.nearMisses[p.id], !misses.isEmpty {
                Text("Possible matches – is it one of these?").font(.caption.weight(.semibold))
                ForEach(misses) { m in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(m.profile.fullName)  \(m.profile.birthYear.map(String.init) ?? "?")–\(m.profile.deathYear.map(String.init) ?? "?")").font(.caption)
                            if let place = m.profile.birthPlace { Text(place).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                            Text("\(Int(m.confidence * 100))% · " + (m.conflicts.first ?? m.supporting.prefix(2).joined(separator: ", "))).font(.caption2)
                                .foregroundStyle(m.conflicts.isEmpty ? EW.cyan : EW.gold)
                        }
                        Spacer()
                        if let u = m.profile.url, let url = URL(string: u) {
                            Button { browsing = BrowseTarget(personID: p.id, url: url) } label: { Image(systemName: "safari") }.buttonStyle(.borderless)
                        }
                        Button("This is them") { message = run.confirm(personID: p.id, key: m.profile.key) }
                            .font(.caption2).buttonStyle(.bordered).tint(EW.green)
                    }
                }
            }
            HStack {
                Button { browsing = BrowseTarget(personID: p.id, url: nil) } label: { Label("Search the web", systemImage: "globe") }
                    .buttonStyle(.bordered).font(.caption)
                if let page = model.lastWebPage {
                    Button { model.webEvidenceRequest = WebEvidenceRequest(page: page, personID: p.id) } label: {
                        Label("Use the page I was on", systemImage: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(.borderedProminent).font(.caption)
                }
            }
        }
        .ewCard()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    SectionHeader(title: run.isRunning ? "Researching…" : "Research log", symbol: "list.bullet.rectangle")
                    if run.isRunning { ProgressView().controlSize(.small); Button("Stop") { run.stop() }.font(.caption) }
                }
                ForEach(Array(run.log.suffix(40).enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption2.monospaced()).foregroundStyle(line.hasPrefix("  +") ? EW.green : .secondary)
                }
                if !run.isRunning {
                    Text("\(run.lookups) lookups · \(run.proposedPeople) ancestor(s) found so far (not yet in your tree)").font(.caption2)
                }
            }
            .ewCard()

            if let result = run.result { resultCard(result) }
            else if !run.isRunning {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(title: "Not connected yet", symbol: "magnifyingglass")
                    Text("JARVIS got stuck on the people below. You can search other sites yourself and then say \"It's on the website I was on\", or confirm one of the possible matches.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let relative = model.person(run.relativeID), !relative.isOwner {
                        ShareLink(item: "Hi \(relative.givenName)! I'm working out how we're related. Could you send me your parents' and grandparents' full names (and maiden names), with birth years and places? A GEDCOM export of your tree would be even better.") {
                            Label("Ask \(relative.givenName) for more family details", systemImage: "paperplane")
                        }
                        .font(.caption)
                    }
                    HStack {
                        Button("Continue research (\(budget) more lookups)") { run.start(lookups: budget) }.buttonStyle(.bordered)
                        PasteButton(payloadType: URL.self) { urls in
                            guard let u = urls.first else { return }
                            Task { @MainActor in browsing = BrowseTarget(personID: run.stuck.first, url: u) }
                        }
                        .labelStyle(.titleAndIcon)
                        .buttonBorderShape(.capsule)
                    }
                    Text("Found them in Safari? Copy the page link, then tap Paste.").font(.caption2).foregroundStyle(.secondary)
                }
                .ewCard()
                ForEach(run.stuck, id: \.self) { id in
                    if let p = run.tree.persons[id] { stuckCard(p) }
                }
                if !run.questions.isEmpty {
                    DisclosureGroup("Questions to answer (\(run.questions.count))") {
                        ForEach(run.questions, id: \.self) { q in Label(q, systemImage: "questionmark.bubble").font(.caption) }
                    }
                    .font(.caption)
                    .ewCard()
                }
            }
            if let message { Text(message).font(.caption).foregroundStyle(EW.cyan).ewCard() }
        }
        .sheet(item: $browsing) { target in
            ResearchBrowserView(person: target.personID.flatMap { run.tree.persons[$0] }, startURL: target.url) { page in
                browsing = nil
                let pid = target.personID ?? run.stuck.first
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 650_000_000)
                    model.webEvidenceRequest = WebEvidenceRequest(page: page, personID: pid)
                }
            }
        }
    }

    private func resultCard(_ r: ConnectionResult) -> some View {
        let h = run.tree
        let relative = h.persons[run.relativeID]
        let dna = model.tree.dnaMatches.first { $0.linkedPersonID == run.relativeID }
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Connection found", symbol: "link")
            Text("\(relative?.fullName ?? "Your relative") is your **\(r.relationship.label)**").font(.title3)
            Text("Common ancestor: \(r.commonAncestorIDs.compactMap { h.persons[$0]?.fullName }.joined(separator: " & "))").font(.subheadline)
            Text("Evidence confidence: \(Int(r.confidence * 100))% (product of every record match the link depends on)").font(.caption)
            if let dna, let ok = DNAEstimator.isConsistent(label: r.relationship.label, sharedCM: dna.sharedCentimorgans) {
                Label("DNA: \(Int(dna.sharedCentimorgans)) cM is \(ok ? "consistent" : "NOT consistent") with \(r.relationship.label)", systemImage: ok ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(ok ? EW.green : EW.red)
            }
            HStack(alignment: .top, spacing: 10) {
                pathColumn("You", r.ownerPath, h, newIDs: r.newPersonIDs)
                pathColumn(relative?.givenName ?? "Relative", r.relativePath, h, newIDs: r.newPersonIDs)
            }
            DisclosureGroup("Evidence chain (\(r.supportingSteps.count))") {
                ForEach(r.supportingSteps) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.summary).font(.caption2)
                        HStack {
                            Text("\(Int(s.confidence * 100))%").font(.caption2.monospacedDigit()).foregroundStyle(EW.cyan)
                            if let u = s.sourceURL, let url = URL(string: u) { Link("Source", destination: url).font(.caption2) }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .font(.caption)
            Text("Researched ancestors are proposals from public family trees. Check the sources before approving.").font(.caption2).foregroundStyle(EW.gold)
            if run.committed {
                Label("Merged into your tree", systemImage: "checkmark.seal.fill").foregroundStyle(EW.green)
            } else {
                HStack {
                    Button("Approve & merge trees") { message = run.commit(model: model) }.buttonStyle(.borderedProminent).tint(EW.green)
                    Button("Discard", role: .destructive) { message = "Discarded – your tree was not changed." ; run.result = nil }.buttonStyle(.bordered)
                }
            }
        }
        .ewCard()
    }

    private func pathColumn(_ title: String, _ ids: [UUID], _ h: FamilyTree, newIDs: Set<UUID>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(EW.cyan)
            ForEach(Array(ids.enumerated()), id: \.offset) { i, id in
                if let p = h.persons[id] {
                    VStack(alignment: .leading, spacing: 0) {
                        if i > 0 { Image(systemName: "arrow.up").font(.caption2).foregroundStyle(.secondary) }
                        Text(p.fullName).font(.caption.weight(i == ids.count - 1 ? .bold : .regular))
                        Text(p.lifespanText + (newIDs.contains(id) ? " · researched" : "")).font(.caption2)
                            .foregroundStyle(newIDs.contains(id) ? EW.gold : .secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Records only what a living relative chose to share: themselves, parents, optional grandparents.
struct AddSharedRelativeSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let onAdded: (UUID) -> Void

    struct Row { var given = ""; var surname = ""; var born = ""; var died = ""; var deceased = false }
    @State private var relative = Row()
    @State private var father = Row()
    @State private var mother = Row()
    @State private var grand = [Row(), Row(), Row(), Row()]
    @State private var dnaMatchID: UUID?
    @State private var consent = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Enter only what your relative shared with you. Parents and grandparents who have died are what JARVIS researches in public records.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !model.tree.dnaMatches.isEmpty {
                        Picker("Start from a DNA match", selection: $dnaMatchID) {
                            Text("None").tag(UUID?.none)
                            ForEach(model.tree.dnaMatches.filter { $0.linkedPersonID == nil }) { Text("\($0.matchName) · \(Int($0.sharedCentimorgans)) cM").tag(UUID?.some($0.id)) }
                        }
                        .onChange(of: dnaMatchID) { _, id in
                            if let m = model.tree.dnaMatches.first(where: { $0.id == id }) {
                                let n = GEDCOM.parseName(m.matchName); relative.given = n.given; relative.surname = n.surname
                            }
                        }
                    }
                }
                rowSection("Relative (living)", $relative, allowDeceased: false)
                rowSection("Their father", $father)
                rowSection("Their mother (maiden name)", $mother)
                DisclosureGroup("Grandparents (optional)") {
                    ForEach(0..<4, id: \.self) { i in
                        let label = ["Father's father", "Father's mother", "Mother's father", "Mother's mother"][i]
                        TextField("\(label): given name", text: $grand[i].given)
                        TextField("Surname", text: $grand[i].surname)
                        HStack {
                            TextField("Born (year)", text: $grand[i].born).keyboardType(.numberPad)
                            TextField("Died (year)", text: $grand[i].died).keyboardType(.numberPad)
                        }
                        Toggle("Deceased", isOn: $grand[i].deceased)
                    }
                }
                Section {
                    Toggle("My relative shared these details with me", isOn: $consent)
                }
            }
            .navigationTitle("Add shared relative")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { save() }.disabled(!consent || relative.given.isEmpty || relative.surname.isEmpty)
                }
            }
        }
    }

    private func rowSection(_ title: String, _ row: Binding<Row>, allowDeceased: Bool = true) -> some View {
        Section(title) {
            TextField("Given names", text: row.given)
            TextField("Surname", text: row.surname)
            HStack {
                TextField("Born (year)", text: row.born).keyboardType(.numberPad)
                if allowDeceased && row.wrappedValue.deceased { TextField("Died (year)", text: row.died).keyboardType(.numberPad) }
            }
            if allowDeceased { Toggle("Deceased", isOn: row.deceased) }
        }
    }

    private func entry(_ r: Row, sex: Sex = .unknown, livingOnly: Bool = false) -> SharedFamilyInfo.Entry? {
        let e = SharedFamilyInfo.Entry(givenName: r.given.trimmingCharacters(in: .whitespaces), surname: r.surname.trimmingCharacters(in: .whitespaces),
                                       birthYear: Int(r.born), deathYear: Int(r.died), isDeceased: !livingOnly && r.deceased, sex: sex)
        return e.givenName.isEmpty && e.surname.isEmpty ? nil : e
    }

    private func save() {
        guard let rel = entry(relative, livingOnly: true) else { return }
        var newID: UUID?
        let grandEntries: [SharedFamilyInfo.Entry?] = [entry(grand[0], sex: .male), entry(grand[1], sex: .female), entry(grand[2], sex: .male), entry(grand[3], sex: .female)]
        let matchID = dnaMatchID
        model.updateTree { tree in
            let id = SharedFamilyInfo.add(relative: rel, father: entry(father, sex: .male), mother: entry(mother, sex: .female), grandparents: grandEntries, to: &tree)
            newID = id
            if let matchID, let i = tree.dnaMatches.firstIndex(where: { $0.id == matchID }) { tree.dnaMatches[i].linkedPersonID = id }
        }
        if let newID { onAdded(newID) }
        dismiss()
    }
}
