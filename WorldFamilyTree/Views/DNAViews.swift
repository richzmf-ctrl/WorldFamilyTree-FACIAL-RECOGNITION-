import SwiftUI
import UniformTypeIdentifiers

struct DNAView: View {
    @EnvironmentObject var store: TreeStore
    @State private var cmText = ""
    @State private var showCSV = false
    @State private var importMessage: String?

    private var treeSurnames: Set<String> {
        Set(store.data.people.values.map { TreeMerger.norm($0.surname) }.filter { !$0.isEmpty })
    }

    var body: some View {
        NavigationStack {
            List {
                estimatorSection
                matchesSection
                if let home = store.homePerson {
                    haplogroupSection(home)
                }
            }
            .navigationTitle("DNA")
            .fileImporter(isPresented: $showCSV, allowedContentTypes: [.commaSeparatedText, .plainText, .data]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url),
                      let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                    importMessage = "Couldn't read that file."
                    return
                }
                let matches = DNATools.parseMatches(csv: text, source: url.deletingPathExtension().lastPathComponent)
                if matches.isEmpty {
                    importMessage = "No matches found. The CSV needs a name column and a shared cM column."
                } else {
                    store.addDNAMatches(matches)
                    importMessage = "Imported \(matches.count) DNA matches."
                }
            }
            .alert("DNA import", isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(importMessage ?? "")
            }
            .appDestinations()
        }
    }

    private var estimatorSection: some View {
        Section {
            TextField("Shared cM (e.g. 850)", text: $cmText)
                .keyboardType(.decimalPad)
            if let cm = Double(cmText.replacingOccurrences(of: ",", with: "")) {
                Text(String(format: "≈ %.2f%% of DNA shared", DNATools.percentShared(cm)))
                    .font(.caption)
                    .foregroundColor(.secondary)
                let estimates = DNATools.estimate(cm)
                if estimates.isEmpty {
                    Text("Outside known ranges — check the number.").foregroundColor(.secondary)
                }
                ForEach(estimates) { e in
                    HStack {
                        Text(e.range.name)
                        Spacer()
                        Text("\(e.likelihood)%").bold().monospacedDigit()
                    }
                }
            }
        } header: {
            Text("Relationship from shared cM")
        } footer: {
            Text("Ranges approximated from the Shared cM Project. Likelihoods are rough guides.")
        }
    }

    private var matchesSection: some View {
        Section {
            Button { showCSV = true } label: {
                Label("Import match list (CSV)", systemImage: "square.and.arrow.down")
            }
            NavigationLink {
                DNAMatchEditView(match: DNAMatch(name: "", sharedCM: 0))
            } label: {
                Label("Add a match manually", systemImage: "plus")
            }
            ForEach(store.data.dnaMatches) { m in
                NavigationLink(value: Route.dnaMatch(m.id)) {
                    matchRow(m)
                }
            }
            .onDelete { idx in
                let ids = idx.map { store.data.dnaMatches[$0].id }
                store.data.dnaMatches.removeAll { ids.contains($0.id) }
            }
        } header: {
            Text("DNA matches (\(store.data.dnaMatches.count))")
        } footer: {
            Text("Works with Family Finder match CSVs from FamilyTreeDNA and similar exports from Ancestry, MyHeritage and 23andMe.")
        }
    }

    private func matchRow(_ m: DNAMatch) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(m.name).font(.headline)
                Spacer()
                Text("\(Int(m.sharedCM)) cM").monospacedDigit().foregroundColor(.secondary)
            }
            if let top = DNATools.estimate(m.sharedCM).first {
                Text("Likely \(top.range.name)").font(.caption)
            }
            if let linked = store.person(m.linkedPersonID) {
                Text("Linked: \(linked.fullName)\(store.relationshipLabel(to: linked.id).map { " · " + $0 } ?? "")")
                    .font(.caption)
                    .foregroundColor(.accentColor)
            }
            let shared = DNATools.sharedSurnames(m, treeSurnames: treeSurnames)
            if !shared.isEmpty {
                Text("Shared surnames: " + shared.map { $0.capitalized }.joined(separator: ", "))
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
    }

    @ViewBuilder
    private func haplogroupSection(_ home: Person) -> some View {
        let paternal = store.paternalLine(from: home.id)
        let maternal = store.maternalLine(from: home.id)
        Section {
            lineView(paternal, haplogroup: paternal.compactMap { $0.yDNAHaplogroup }.first { !$0.isEmpty })
            let ySharers = store.yDNASharers(of: home.id)
            if !ySharers.isEmpty {
                DisclosureGroup("\(ySharers.count) relatives should share this Y-DNA") {
                    ForEach(ySharers.prefix(200)) { p in
                        NavigationLink(value: Route.person(p.id)) { PersonRow(person: p) }
                    }
                }
            }
        } header: {
            Text("Y-DNA · direct paternal line")
        } footer: {
            Text("Y-DNA passes father → son unchanged, so every male on this line carries the same haplogroup. Great for choosing who to test.")
        }
        Section {
            lineView(maternal, haplogroup: maternal.compactMap { $0.mtDNAHaplogroup }.first { !$0.isEmpty })
            let mtSharers = store.mtDNASharers(of: home.id)
            if !mtSharers.isEmpty {
                DisclosureGroup("\(mtSharers.count) relatives should share this mtDNA") {
                    ForEach(mtSharers.prefix(200)) { p in
                        NavigationLink(value: Route.person(p.id)) { PersonRow(person: p) }
                    }
                }
            }
        } header: {
            Text("mtDNA · direct maternal line")
        } footer: {
            Text("mtDNA passes from a mother to all of her children.")
        }
    }

    @ViewBuilder
    private func lineView(_ line: [Person], haplogroup: String?) -> some View {
        if let h = haplogroup {
            Label("Line haplogroup: \(h)", systemImage: "seal.fill").foregroundColor(.green)
        } else {
            Text("No haplogroup recorded yet — add one on any person in this line.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        ForEach(line.prefix(12)) { p in
            NavigationLink(value: Route.person(p.id)) {
                HStack {
                    Text(p.fullName)
                    Spacer()
                    Text(p.lifespan).font(.caption).foregroundColor(.secondary)
                }
            }
        }
    }
}

struct DNAMatchDetailView: View {
    @EnvironmentObject var store: TreeStore
    let matchID: UUID

    var body: some View {
        if let m = store.data.dnaMatches.first(where: { $0.id == matchID }) {
            DNAMatchEditView(match: m)
        } else {
            Text("Match not found").foregroundColor(.secondary)
        }
    }
}

struct DNAMatchEditView: View {
    @EnvironmentObject var store: TreeStore
    @Environment(\.dismiss) private var dismiss
    @State var match: DNAMatch
    @State private var cmText = ""
    @State private var blockText = ""

    var body: some View {
        Form {
            Section("Match") {
                TextField("Name", text: $match.name)
                TextField("Shared cM", text: $cmText).keyboardType(.decimalPad)
                TextField("Longest block (cM)", text: $blockText).keyboardType(.decimalPad)
                TextField("Ancestral surnames", text: $match.ancestralSurnames)
                TextField("Y-DNA haplogroup", text: $match.yHaplogroup.orEmpty)
                TextField("mtDNA haplogroup", text: $match.mtHaplogroup.orEmpty)
            }
            Section("Predicted relationship") {
                let cm = Double(cmText) ?? match.sharedCM
                ForEach(DNATools.estimate(cm).prefix(6)) { e in
                    HStack {
                        Text(e.range.name)
                        Spacer()
                        Text("\(e.likelihood)%").monospacedDigit()
                    }
                }
            }
            Section("Place in your tree") {
                if let linked = store.person(match.linkedPersonID) {
                    PersonRow(person: linked)
                    if let kind = store.bloodKind(to: linked.id) {
                        let expected = DNATools.rangeName(for: kind)
                        let cm = Double(cmText) ?? match.sharedCM
                        let fits = expected.map { name in DNATools.estimate(cm).contains { $0.range.name == name } } ?? false
                        Label(fits ? "DNA is consistent with the tree" : "DNA doesn't fit this tree relationship",
                              systemImage: fits ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .foregroundColor(fits ? .green : .orange)
                    }
                    Button("Unlink", role: .destructive) { match.linkedPersonID = nil }
                }
                NavigationLink("Link to a person in my tree") {
                    PersonPickerView(title: "Who is \(match.name)?") { p in
                        match.linkedPersonID = p.id
                    }
                }
            }
            Section("Notes") {
                TextEditor(text: $match.notes).frame(minHeight: 80)
            }
        }
        .navigationTitle(match.name.isEmpty ? "New match" : match.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Save") {
                if let v = Double(cmText) { match.sharedCM = v }
                match.longestBlock = Double(blockText)
                store.updateDNAMatch(match)
                dismiss()
            }
            .disabled(match.name.isEmpty)
        }
        .onAppear {
            if cmText.isEmpty && match.sharedCM > 0 { cmText = String(format: "%g", match.sharedCM) }
            if blockText.isEmpty, let b = match.longestBlock { blockText = String(format: "%g", b) }
        }
    }
}
