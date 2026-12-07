import SwiftUI

struct JarvisView: View {
    @EnvironmentObject var store: TreeStore
    @EnvironmentObject var jarvis: JarvisEngine
    @AppStorage(JarvisEngine.Keys.autoExtend) private var autoExtend = true
    @AppStorage(JarvisEngine.Keys.autoOnImport) private var autoOnImport = true
    @AppStorage(JarvisEngine.Keys.autoAccept) private var autoAccept = 85.0
    @AppStorage(JarvisEngine.Keys.maxPerRun) private var maxPerRun = 300.0
    @AppStorage(JarvisEngine.Keys.useRecords) private var useRecords = true
    @AppStorage(JarvisEngine.Keys.autoAlways) private var autoAlways = true
    @State private var showImporter = false

    private var pending: [ResearchFinding] {
        store.data.findings.filter { $0.status == .new }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 14) {
                            JarvisOrb(active: jarvis.isRunning)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Jarvis").font(.title2.bold())
                                Text(jarvis.status).font(.callout).foregroundColor(.secondary).lineLimit(3)
                            }
                        }
                        if jarvis.isRunning {
                            ProgressView(value: jarvis.progress)
                            Text("\(jarvis.processedThisRun) researched · \(jarvis.discoveredThisRun) discovered")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Button {
                            if jarvis.isRunning { jarvis.stop() } else { jarvis.start(store: store) }
                        } label: {
                            Label(jarvis.isRunning ? "Stop research" : "Research my whole tree",
                                  systemImage: jarvis.isRunning ? "stop.fill" : "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(jarvis.isRunning ? Color.red : Color.accentColor)
                        .disabled(store.data.people.isEmpty)
                    }
                    .padding(.vertical, 6)
                } footer: {
                    Text("Jarvis researches everyone in your tree automatically — not just famous people. It matches each ancestor to public genealogy records (WikiTree, 30M+ ordinary people) and pulls in their documented parents, grandparents, spouses and children, checks Wikidata for famous connections, merges duplicates, then keeps researching every new person it adds. Living people are never searched. Keep the app open while it works.")
                }

                Section {
                    Button { showImporter = true } label: {
                        Label("Import another family's GEDCOM", systemImage: "arrow.triangle.merge")
                    }
                } header: {
                    Text("Combine trees")
                } footer: {
                    Text("Jarvis finds people who appear in both trees (common ancestors), merges them and continues researching the combined tree.")
                }

                let famous = store.famousPeople
                Section("⭐️ Famous connections (\(famous.count))") {
                    if famous.isEmpty {
                        Text("None yet. Run research after importing your GEDCOM.").foregroundColor(.secondary)
                    }
                    ForEach(famous.prefix(100)) { p in
                        NavigationLink(value: Route.person(p.id)) { PersonRow(person: p) }
                    }
                }

                if !pending.isEmpty {
                    Section("Needs your review (\(pending.count))") {
                        ForEach(pending.prefix(100)) { f in
                            FindingRow(finding: f, showPerson: true)
                        }
                    }
                }

                Section("Settings") {
                    Toggle("Research automatically whenever the app is open", isOn: $autoAlways)
                    Toggle("Research automatically after GEDCOM import", isOn: $autoOnImport)
                    Toggle("Search genealogy records for everyone (WikiTree)", isOn: $useRecords)
                    Toggle("Grow my tree from matches (parents, spouses & children)", isOn: $autoExtend)
                    VStack(alignment: .leading) {
                        Text("Auto-confirm matches at ≥ \(Int(autoAccept))% confidence")
                        Slider(value: $autoAccept, in: 70...99, step: 1)
                    }
                    VStack(alignment: .leading) {
                        Text("Max people per research run: \(Int(maxPerRun))")
                        Slider(value: $maxPerRun, in: 50...2000, step: 50)
                    }
                }

                if !jarvis.log.isEmpty {
                    Section("Activity") {
                        ForEach(Array(jarvis.log.prefix(80).enumerated()), id: \.offset) { _, line in
                            Text(line).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Jarvis")
            .fileImporter(isPresented: $showImporter, allowedContentTypes: GEDCOM.contentTypes) { result in
                if case .success(let url) = result { store.prepareImport(from: url) }
            }
            .appDestinations()
        }
    }
}

struct JarvisOrb: View {
    let active: Bool
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .fill(AngularGradient(colors: [.cyan, .blue, .purple, .cyan], center: .center))
                .frame(width: 54, height: 54)
                .blur(radius: active ? 2 : 0)
                .scaleEffect(pulse ? 1.08 : 0.94)
            Circle().fill(Color(.systemBackground)).frame(width: 30, height: 30)
            Image(systemName: "sparkles").foregroundColor(.cyan)
        }
        .onAppear { animate() }
        .onChange(of: active) { _ in animate() }
    }

    private func animate() {
        if active {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        } else {
            withAnimation(.default) { pulse = false }
        }
    }
}

struct FindingRow: View {
    @EnvironmentObject var store: TreeStore
    @EnvironmentObject var jarvis: JarvisEngine
    let finding: ResearchFinding
    var showPerson = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: icon).foregroundColor(.orange)
                Text(finding.title).font(.subheadline.bold())
            }
            Text(finding.detail).font(.caption).foregroundColor(.secondary)
            if finding.kind != .treeMerge {
                ConfidenceBar(value: finding.confidence)
            }
            if showPerson, let rel = store.relationshipLabel(to: finding.personID) {
                Text(rel).font(.caption).foregroundColor(.accentColor)
            }
            HStack {
                if finding.status == .new {
                    Button("Confirm") { jarvis.accept(finding, store: store) }
                        .buttonStyle(.borderedProminent)
                    Button("Not them") { store.setFindingStatus(finding.id, .dismissed) }
                        .buttonStyle(.bordered)
                } else if finding.status == .accepted {
                    Label("Confirmed", systemImage: "checkmark.seal.fill").font(.caption).foregroundColor(.green)
                }
                Spacer()
                if let s = finding.url, let url = URL(string: s) {
                    Link(destination: url) { Image(systemName: "safari") }
                }
            }
            .font(.caption)
        }
        .padding(.vertical, 4)
    }

    private var icon: String {
        switch finding.kind {
        case .recordMatch: return "doc.text.magnifyingglass"
        case .famousMatch: return "star.circle"
        case .famousRelative: return "crown"
        case .treeMerge: return "arrow.triangle.merge"
        }
    }
}

struct ImportReviewView: View {
    @EnvironmentObject var store: TreeStore
    @EnvironmentObject var jarvis: JarvisEngine
    @Environment(\.dismiss) private var dismiss
    @AppStorage(JarvisEngine.Keys.autoOnImport) private var autoOnImport = true
    let pending: PendingImport
    @State private var minScore = 80.0

    private var sortedMatches: [MergeCandidate] {
        pending.matches.sorted { a, b in
            let aa = store.isAncestorOfHome(a.existingID), ba = store.isAncestorOfHome(b.existingID)
            if aa != ba { return aa }
            return a.score > b.score
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("\(pending.people.count) people in “\(pending.treeName)”", systemImage: "doc.text")
                    if store.data.people.isEmpty {
                        Text("This becomes your tree. The first person in the file is set as you (home person) — change it anytime.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                if !pending.matches.isEmpty {
                    let count = pending.matches.filter { $0.score >= Int(minScore) }.count
                    Section {
                        VStack(alignment: .leading) {
                            Text("Merge people matching at ≥ \(Int(minScore))% (\(count))")
                            Slider(value: $minScore, in: 60...99, step: 1)
                        }
                    } header: {
                        Text("Jarvis found \(pending.matches.count) people in both trees")
                    }
                    Section("Common people & ancestors") {
                        ForEach(sortedMatches.prefix(300)) { m in
                            matchRow(m)
                        }
                    }
                }
                Section {
                    Button {
                        commit(combine: true)
                    } label: {
                        Label(store.data.people.isEmpty ? "Import tree" : "Combine trees", systemImage: "arrow.triangle.merge")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    if !store.data.people.isEmpty {
                        Button("Add without merging") { commit(combine: false) }
                    }
                    Toggle("Start Jarvis research afterwards", isOn: $autoOnImport)
                }
            }
            .navigationTitle("Import GEDCOM")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        store.pendingImport = nil
                        dismiss()
                    }
                }
            }
        }
    }

    private func matchRow(_ m: MergeCandidate) -> some View {
        let existing = store.person(m.existingID)
        let incoming = pending.people[m.incomingID]
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(existing?.fullName ?? "?").bold()
                Text(existing?.lifespan ?? "").font(.caption).foregroundColor(.secondary)
                Spacer()
                if m.score >= Int(minScore) {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                }
            }
            HStack {
                Image(systemName: "arrow.left.arrow.right").font(.caption)
                Text(incoming?.fullName ?? "?")
                Text(incoming?.lifespan ?? "").font(.caption).foregroundColor(.secondary)
            }
            ConfidenceBar(value: m.score)
            Text(m.reasons.joined(separator: " · ")).font(.caption2).foregroundColor(.secondary)
            if let rel = store.relationshipLabel(to: m.existingID), store.isAncestorOfHome(m.existingID) {
                Text("Common ancestor — \(rel)").font(.caption).foregroundColor(.orange)
            }
        }
    }

    private func commit(combine: Bool) {
        store.commitImport(pending, combine: combine, minScore: Int(minScore))
        if autoOnImport { jarvis.start(store: store) }
        dismiss()
    }
}
