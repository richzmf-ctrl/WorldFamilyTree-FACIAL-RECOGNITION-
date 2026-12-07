import SwiftUI
import EarthwatchCore

struct ToolsList: View {
    var body: some View {
        List {
            Section("Analysis") {
                NavigationLink { RelationshipCalculatorView() } label: { Label("Relationship calculator", systemImage: "point.3.connected.trianglepath.dotted") }
                NavigationLink { CommonAncestorView() } label: { Label("Common ancestor discovery", systemImage: "person.2.crop.square.stack") }
                NavigationLink { DuplicatesView() } label: { Label("Duplicate detection", systemImage: "person.2.fill") }
                NavigationLink { ConflictsView() } label: { Label("Conflicting relationships & dates", systemImage: "exclamationmark.triangle") }
                NavigationLink { FamilyTimelineView() } label: { Label("Historical timeline", systemImage: "calendar") }
            }
            Section("Evidence") {
                NavigationLink { DNAEvidenceView() } label: { Label("DNA evidence", systemImage: "allergens") }
                NavigationLink { SourcesView() } label: { Label("Sources & citations", systemImage: "doc.text.magnifyingglass") }
                NavigationLink { BranchesView() } label: { Label("Maternal, paternal & adoptive branches", systemImage: "arrow.triangle.branch") }
            }
            Section("Research") {
                NavigationLink { FamousResearchView() } label: { Label("Famous & royal relative research", systemImage: "crown") }
            }
        }
        .scrollContentBackground(.hidden)
    }
}

struct PersonPicker: View {
    @EnvironmentObject var model: AppModel
    let title: String
    @Binding var selection: UUID?
    var body: some View {
        Picker(title, selection: $selection) {
            Text("Choose").tag(UUID?.none)
            ForEach(model.tree.sortedPersons) { Text($0.fullName).tag(UUID?.some($0.id)) }
        }
    }
}

struct RelationshipCalculatorView: View {
    @EnvironmentObject var model: AppModel
    @State private var a: UUID?
    @State private var b: UUID?
    @State private var includeAdoptive = true

    var body: some View {
        Form {
            PersonPicker(title: "Person A", selection: $a)
            PersonPicker(title: "Person B", selection: $b)
            Toggle("Include adoptive links", isOn: $includeAdoptive)
            if let a, let b, let pa = model.person(a), let pb = model.person(b) {
                let r = RelationshipCalculator.relationship(of: b, to: a, in: model.tree, includeAdoptive: includeAdoptive)
                Section("Result") {
                    Text("\(pb.fullName) is \(pa.fullName)'s **\(r.label)**")
                    if let ga = r.generationsFromA, let gb = r.generationsFromB {
                        Text("Generations to common ancestor: \(ga) / \(gb)").font(.caption)
                    }
                    ForEach(r.commonAncestorIDs, id: \.self) { id in Text("Common ancestor: \(model.person(id)?.fullName ?? "?")").font(.caption) }
                    Text(r.isBloodRelationship ? "Blood relationship (biological links only)" : "Not a blood relationship, or involves adoption / marriage").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Relationship calculator")
    }
}

struct CommonAncestorView: View {
    @EnvironmentObject var model: AppModel
    @State private var a: UUID?
    @State private var b: UUID?
    var body: some View {
        Form {
            PersonPicker(title: "Person A", selection: $a)
            PersonPicker(title: "Person B", selection: $b)
            if let a, let b {
                let list = model.tree.commonAncestors(a, b)
                Section("Common ancestors (\(list.count))") {
                    if list.isEmpty { Text("None recorded in this tree").foregroundStyle(.secondary) }
                    ForEach(list, id: \.id) { c in
                        HStack {
                            Text(model.person(c.id)?.fullName ?? "?")
                            Spacer()
                            Text("\(c.fromA) / \(c.fromB) gen.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Common ancestors")
    }
}

struct DuplicatesView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let candidates = DuplicateDetector.candidates(in: model.tree)
        List {
            if candidates.isEmpty { Text("No likely duplicates.").foregroundStyle(.secondary) }
            ForEach(candidates) { c in
                if let pa = model.person(c.a), let pb = model.person(c.b) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(pa.fullName) (\(pa.lifespanText)) ↔ \(pb.fullName) (\(pb.lifespanText))").font(.subheadline)
                        Text("\(Int(c.score * 100))% · " + c.reasons.joined(separator: ", ")).font(.caption2).foregroundStyle(.secondary)
                        HStack {
                            Button("Keep left, merge right") { model.updateTree { $0.merge(duplicate: c.b, into: c.a) } }
                            Button("Keep right, merge left") { model.updateTree { $0.merge(duplicate: c.a, into: c.b) } }
                        }
                        .buttonStyle(.bordered).font(.caption)
                    }
                }
            }
        }
        .navigationTitle("Duplicates")
    }
}

struct ConflictsView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let conflicts = ConflictDetector.conflicts(in: model.tree)
        List {
            if conflicts.isEmpty { Text("No conflicts detected.").foregroundStyle(.secondary) }
            ForEach(conflicts) { c in
                NavigationLink { PersonDetail(personID: c.personID) } label: {
                    HStack {
                        Image(systemName: c.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill").foregroundStyle(c.severity == .error ? EW.red : EW.gold)
                        VStack(alignment: .leading) {
                            Text(model.person(c.personID)?.fullName ?? "?").font(.subheadline)
                            Text(c.message).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Conflicts")
    }
}

struct FamilyTimelineView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let entries = model.tree.persons.values.flatMap { p in
            p.events.compactMap { e -> (Double, String, String)? in
                guard let s = e.date?.sortValue else { return nil }
                return (s, e.date!.raw, "\(p.fullName): \(e.type.rawValue) \(e.place.map { "· \($0)" } ?? "")")
            }
        }.sorted { $0.0 < $1.0 }
        List(Array(entries.enumerated()), id: \.offset) { _, e in
            HStack(alignment: .top) {
                Text(e.1).font(.caption.monospacedDigit()).frame(width: 90, alignment: .leading).foregroundStyle(EW.cyan)
                Text(e.2).font(.caption)
            }
        }
        .navigationTitle("Timeline")
    }
}

struct DNAEvidenceView: View {
    @EnvironmentObject var model: AppModel
    @State private var name = ""
    @State private var cM = ""
    @State private var segments = ""
    @State private var company = "AncestryDNA"
    @State private var linked: UUID?

    var body: some View {
        Form {
            Section("Add a DNA match you received (user provided)") {
                TextField("Match name", text: $name)
                TextField("Shared cM", text: $cM).keyboardType(.decimalPad)
                TextField("Segments (optional)", text: $segments).keyboardType(.numberPad)
                TextField("Testing company", text: $company)
                PersonPicker(title: "Linked tree person (optional)", selection: $linked)
                Button("Save match") {
                    guard let v = Double(cM) else { return }
                    let m = DNAMatch(matchName: name, sharedCentimorgans: v, segments: Int(segments), testingCompany: company, linkedPersonID: linked)
                    model.updateTree { $0.dnaMatches.append(m) }
                    name = ""; cM = ""; segments = ""; linked = nil
                }
                .disabled(name.isEmpty || Double(cM) == nil)
            }
            Section("Matches") {
                if model.tree.dnaMatches.isEmpty { Text("No matches yet").foregroundStyle(.secondary) }
                ForEach(model.tree.dnaMatches) { m in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(m.matchName) · \(Int(m.sharedCentimorgans)) cM · \(m.testingCompany)").font(.subheadline)
                        Text("Statistically consistent with: " + DNAEstimator.candidates(sharedCM: m.sharedCentimorgans).prefix(4).map(\.relationships).joined(separator: ", "))
                            .font(.caption2).foregroundStyle(.secondary)
                        if let pid = m.linkedPersonID, let owner = model.owner, let p = model.person(pid) {
                            let label = RelationshipCalculator.relationship(of: pid, to: owner.id, in: model.tree, includeAdoptive: false).label
                            let consistent = DNAEstimator.isConsistent(label: label, sharedCM: m.sharedCentimorgans)
                            Text("Tree says \(p.fullName) is your \(label): " + (consistent == nil ? "no reference range" : consistent! ? "consistent ✓" : "INCONSISTENT – review the tree"))
                                .font(.caption2).foregroundStyle(consistent == false ? EW.red : EW.green)
                        }
                    }
                }
                .onDelete { idx in
                    let ids = Set(idx.map { model.tree.dnaMatches[$0].id })
                    model.updateTree { $0.dnaMatches.removeAll { ids.contains($0.id) } }
                }
            }
            Section("Reference") {
                Text("Ranges are approximate, from the public Shared cM Project (v4). DNA amounts suggest possible relationships; they never prove one on their own.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("DNA evidence")
    }
}

struct SourcesView: View {
    @EnvironmentObject var model: AppModel
    @State private var title = ""
    @State private var url = ""
    @State private var quality: EvidenceQuality = .secondary
    var body: some View {
        Form {
            Section("Add source") {
                TextField("Title", text: $title)
                TextField("URL (optional)", text: $url).textInputAutocapitalization(.never).keyboardType(.URL)
                Picker("Quality", selection: $quality) { ForEach(EvidenceQuality.allCases, id: \.self) { Text($0.label) } }
                Button("Add") {
                    let s = SourceCitation(title: title, url: url.isEmpty ? nil : url, quality: quality)
                    model.updateTree { $0.sources[s.id] = s }
                    title = ""; url = ""
                }
                .disabled(title.isEmpty)
            }
            Section("\(model.tree.sources.count) sources") {
                ForEach(model.tree.sources.values.sorted { $0.title < $1.title }) { s in
                    VStack(alignment: .leading) {
                        Text(s.title).font(.subheadline)
                        Text([s.repository, s.quality.label, s.url].compactMap { $0 }.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Sources")
    }
}

struct BranchesView: View {
    @EnvironmentObject var model: AppModel
    @State private var root: UUID?
    var body: some View {
        Form {
            PersonPicker(title: "Root person", selection: $root)
            if let id = root ?? model.owner?.id {
                let parents = model.tree.parents(of: id, types: [.biological, .unknown])
                let father = parents.first { $0.sex == .male }, mother = parents.first { $0.sex == .female }
                branch("Paternal branch", father?.id)
                branch("Maternal branch", mother?.id)
                Section("Adoptive / step / foster parents") {
                    let others = model.tree.parentLinks(of: id).filter { $0.type != .biological && $0.type != .unknown }
                    if others.isEmpty { Text("None recorded").foregroundStyle(.secondary) }
                    ForEach(others) { l in Text("\(model.person(l.parentID)?.fullName ?? "?") (\(l.type.rawValue))") }
                }
            }
        }
        .navigationTitle("Branches")
    }

    @ViewBuilder private func branch(_ title: String, _ start: UUID?) -> some View {
        Section(title) {
            if let start, let p = model.person(start) {
                let anc = model.tree.ancestors(of: start, includeAdoptive: false)
                Text("\(p.fullName) + \(anc.count) recorded ancestor(s)")
                ForEach(anc.sorted { $0.value.generation < $1.value.generation }.prefix(20), id: \.key) { id, info in
                    Text("Gen \(info.generation + 1): \(model.person(id)?.fullName ?? "?")").font(.caption)
                }
            } else {
                Text("Not recorded").foregroundStyle(.secondary)
            }
        }
    }
}

struct FamousResearchView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        List {
            Section {
                Text("These are research leads, not connections. EARTHWATCH never claims a famous or royal relationship unless a sourced chain of approved records exists in your tree.")
                    .font(.caption).foregroundStyle(EW.gold)
            }
            if let owner = model.owner {
                let leads = FamousResearch.leads(for: owner.id, tree: model.tree)
                ForEach(FamousCategory.allCases, id: \.self) { cat in
                    Section("\(cat.priority). \(cat.rawValue)") {
                        let l = leads.filter { $0.category == cat }
                        if l.isEmpty { Text("Add documented deceased ancestors to begin.").font(.caption).foregroundStyle(.secondary) }
                        ForEach(l) { lead in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(lead.rationale).font(.caption)
                                HStack {
                                    if let p = model.person(lead.ancestorID), let u = ResearchResource.wikiTree.searchURL(given: p.givenName, surname: p.surname, birthYear: p.birthYear, deathYear: p.deathYear) {
                                        Link("Search WikiTree", destination: u)
                                    }
                                    if let start = cat.wikiTreeStartingPoint { Link("Notable trees", destination: start) }
                                    Button("Research") { model.pendingJarvisQuery = "research \(model.person(lead.ancestorID)?.fullName ?? "")"; model.open(.jarvis) }
                                }
                                .font(.caption2)
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            } else {
                Text("Create your owner profile first.")
            }
        }
        .navigationTitle("Famous relatives")
    }
}
