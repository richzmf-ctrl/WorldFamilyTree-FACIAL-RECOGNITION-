import SwiftUI
import UniformTypeIdentifiers
import EarthwatchCore

struct GEDCOMDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    static var writableContentTypes: [UTType] { [UTType(filenameExtension: "ged") ?? .plainText, .plainText] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}

struct WorldTreeDNAAppView: View {
    @EnvironmentObject var model: AppModel
    @State private var tab = 0
    @State private var search = ""
    @State private var showAdd = false
    @State private var showImporter = false
    @State private var exportDoc: GEDCOMDocument?
    @State private var privatize = true
    @State private var importText: String?
    @State private var report: String?

    var body: some View {
        AppScaffold(app: .worldTreeDNA, trailing: AnyView(menu)) {
            NavigationStack {
                VStack(spacing: 0) {
                    Picker("", selection: $tab) {
                        Text("People").tag(0); Text("Tree").tag(1); Text("Tools").tag(2)
                    }
                    .pickerStyle(.segmented).padding(10)
                    if let report { Text(report).font(.caption).foregroundStyle(EW.green).padding(.horizontal) }
                    switch tab {
                    case 0: people
                    case 1: TreeTab()
                    default: ToolsList()
                    }
                }
                .background(EW.background)
                .navigationBarHidden(true)
            }
        }
        .sheet(isPresented: $showAdd) { PersonEditor(person: nil) }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: UTType.gedcomImport) { result in
            guard case .success(let url) = result else { return }
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { report = "Could not read file"; return }
            importText = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        }
        .confirmationDialog("Import GEDCOM", isPresented: Binding(get: { importText != nil }, set: { if !$0 { importText = nil } }), titleVisibility: .visible) {
            Button("Merge into my tree") { runImport(merge: true) }
            Button("Replace tree (keeps owner)", role: .destructive) { runImport(merge: false) }
            Button("Cancel", role: .cancel) { importText = nil }
        }
        .fileExporter(isPresented: Binding(get: { exportDoc != nil }, set: { if !$0 { exportDoc = nil } }), document: exportDoc,
                      contentType: UTType(filenameExtension: "ged") ?? .plainText, defaultFilename: "EarthwatchFamilyTree") { result in
            if case .success = result { report = "GEDCOM exported" + (privatize ? " (living people privatized)" : "") }
        }
    }

    private var menu: some View {
        Menu {
            Button { showAdd = true } label: { Label("Add person", systemImage: "person.badge.plus") }
            Button { showImporter = true } label: { Label("Import GEDCOM", systemImage: "square.and.arrow.down") }
            Button { privatize = true; exportDoc = GEDCOMDocument(text: GEDCOM.export(model.tree, options: .init(privatizeLiving: true))) } label: {
                Label("Export GEDCOM (privatize living)", systemImage: "square.and.arrow.up")
            }
            Button { privatize = false; exportDoc = GEDCOMDocument(text: GEDCOM.export(model.tree, options: .init(privatizeLiving: false))) } label: {
                Label("Export GEDCOM (full, private backup)", systemImage: "lock.doc")
            }
        } label: { Image(systemName: "ellipsis.circle.fill").font(.title3) }
    }

    private func runImport(merge: Bool) {
        guard let text = importText else { return }
        importText = nil
        do {
            let r = try model.importGEDCOM(text, merge: merge)
            report = "Imported \(r.individuals) people, \(r.families) families, \(r.sources) sources" + (r.warnings.isEmpty ? "" : " · \(r.warnings.count) warning(s)")
        } catch {
            report = error.localizedDescription
        }
    }

    private var people: some View {
        List {
            let filtered = model.tree.sortedPersons.filter { search.isEmpty || $0.fullName.localizedCaseInsensitiveContains(search) || $0.previousSurnames.contains { $0.localizedCaseInsensitiveContains(search) } }
            Section {
                ForEach(filtered) { p in
                    NavigationLink { PersonDetail(personID: p.id) } label: { PersonRow(person: p) }
                }
            } header: {
                Text("\(model.tree.persons.count) people · stored locally, encrypted")
            }
            if model.tree.persons.count <= 1 {
                Section {
                    Text("Import a GEDCOM exported from Ancestry, FamilySearch, MyHeritage, Gramps or any genealogy app, or add relatives manually.").font(.caption).foregroundStyle(.secondary)
                    Button { showImporter = true } label: { Label("Import GEDCOM", systemImage: "square.and.arrow.down") }
                }
            }
        }
        .searchable(text: $search, prompt: "Search names & previous surnames")
        .scrollContentBackground(.hidden)
    }
}

struct PersonRow: View {
    let person: Person
    var body: some View {
        HStack {
            Image(systemName: person.status == .deceased ? "leaf.fill" : person.isOwner ? "star.circle.fill" : "person.fill")
                .foregroundStyle(person.status == .deceased ? Color(red: 0.7, green: 0.6, blue: 1.0) : EW.cyan)
                .frame(width: 24)
            VStack(alignment: .leading) {
                Text(person.fullName + (person.isOwner ? " (you)" : "")).font(.subheadline.weight(.semibold))
                Text([person.lifespanText, person.birth?.place].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

// MARK: - Person detail & editing

struct PersonDetail: View {
    @EnvironmentObject var model: AppModel
    let personID: UUID
    @State private var editing = false
    @State private var linkKind: LinkKind?
    @State private var confirmDelete = false

    enum LinkKind: String, Identifiable { case parent, child, partner; var id: String { rawValue } }

    var body: some View {
        if let p = model.person(personID) {
            List {
                Section {
                    PersonRow(person: p)
                    if let owner = model.owner, owner.id != p.id {
                        LabeledContent("Relationship to you", value: RelationshipCalculator.relationship(of: p.id, to: owner.id, in: model.tree).label)
                    }
                    LabeledContent("Status", value: p.status.rawValue.capitalized)
                    if !p.previousSurnames.isEmpty { LabeledContent("Previous surnames", value: p.previousSurnames.joined(separator: ", ")) }
                    if !p.biography.isEmpty { Text(p.biography).font(.callout) }
                }
                Section("Events") {
                    ForEach(p.events.sorted { ($0.date?.sortValue ?? .infinity) < ($1.date?.sortValue ?? .infinity) }) { e in
                        VStack(alignment: .leading) {
                            Text("\(e.type.rawValue.capitalized)\(e.detail.map { ": \($0)" } ?? "")").font(.subheadline)
                            Text([e.date?.raw, e.place].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            if !e.citationIDs.isEmpty { Label("\(e.citationIDs.count) source(s)", systemImage: "doc.text").font(.caption2).foregroundStyle(EW.green) }
                        }
                    }
                }
                Section("Family") {
                    ForEach(model.tree.parentLinks(of: p.id)) { link in
                        if let parent = model.person(link.parentID) { relativeRow(parent, label: "Parent (\(link.type.rawValue))", unlink: { model.updateTree { $0.parentLinks.removeAll { $0.id == link.id } } }) }
                    }
                    ForEach(model.tree.partnerships.filter { $0.involves(p.id) }) { ps in
                        if let other = ps.other(than: p.id).flatMap({ model.person($0) }) { relativeRow(other, label: "Partner", unlink: { model.updateTree { $0.partnerships.removeAll { $0.id == ps.id } } }) }
                    }
                    ForEach(model.tree.childLinks(of: p.id)) { link in
                        if let child = model.person(link.childID) { relativeRow(child, label: "Child (\(link.type.rawValue))", unlink: { model.updateTree { $0.parentLinks.removeAll { $0.id == link.id } } }) }
                    }
                    ForEach(model.tree.siblings(of: p.id)) { s in
                        NavigationLink { PersonDetail(personID: s.id) } label: { HStack { Text(s.fullName); Spacer(); Text("Sibling").font(.caption).foregroundStyle(.secondary) } }
                    }
                    Menu { 
                        Button("Add parent") { linkKind = .parent }
                        Button("Add child") { linkKind = .child }
                        Button("Add partner") { linkKind = .partner }
                    } label: { Label("Link relative", systemImage: "link.badge.plus") }
                }
                Section {
                    Button { model.focusedPersonID = p.id; model.open(.familyFiles) } label: { Label("Open Family Files archive", systemImage: "folder") }
                    Button { model.pendingJarvisQuery = "research \(p.fullName)"; model.open(.jarvis) } label: { Label("Research with JARVIS", systemImage: "sparkle.magnifyingglass") }
                    if !p.isOwner { Button("Delete person", role: .destructive) { confirmDelete = true } }
                }
            }
            .scrollContentBackground(.hidden)
            .background(EW.background)
            .navigationTitle(p.fullName)
            .toolbar { Button("Edit") { editing = true } }
            .sheet(isPresented: $editing) { PersonEditor(person: p) }
            .sheet(item: $linkKind) { kind in LinkRelativeSheet(personID: p.id, kind: kind) }
            .confirmationDialog("Delete \(p.fullName) and their relationships?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { model.updateTree { $0.remove(personID: p.id) } }
            }
        } else {
            Text("Person removed").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func relativeRow(_ r: Person, label: String, unlink: @escaping () -> Void) -> some View {
        NavigationLink { PersonDetail(personID: r.id) } label: {
            HStack { Text(r.fullName); Spacer(); Text(label).font(.caption).foregroundStyle(.secondary) }
        }
        .swipeActions { Button("Unlink", role: .destructive, action: unlink) }
    }
}

struct LinkRelativeSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let personID: UUID
    let kind: PersonDetail.LinkKind
    @State private var otherID: UUID?
    @State private var type: ParentLinkType = .biological
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker("Relative", selection: $otherID) {
                    Text("Choose").tag(UUID?.none)
                    ForEach(model.tree.sortedPersons.filter { $0.id != personID }) { Text($0.fullName).tag(UUID?.some($0.id)) }
                }
                if kind != .partner {
                    Picker("Relationship type", selection: $type) {
                        ForEach(ParentLinkType.allCases, id: \.self) { Text($0.rawValue.capitalized) }
                    }
                }
                if let error { Text(error).foregroundStyle(EW.red) }
            }
            .navigationTitle("Add \(kind.rawValue)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Link") {
                        guard let other = otherID else { return }
                        var ok = true
                        model.updateTree { tree in
                            switch kind {
                            case .parent: ok = tree.link(parent: other, child: personID, type: type) != nil
                            case .child: ok = tree.link(parent: personID, child: other, type: type) != nil
                            case .partner: ok = tree.partner(personID, other) != nil
                            }
                        }
                        if ok { dismiss() } else { error = "That link already exists or would make someone their own ancestor." }
                    }
                    .disabled(otherID == nil)
                }
            }
        }
    }
}

struct PersonEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let original: Person?
    @State private var p: Person
    @State private var birthDate = ""
    @State private var birthPlace = ""
    @State private var deathDate = ""
    @State private var deathPlace = ""
    @State private var previous = ""
    @State private var newEventType: EventType = .residence
    @State private var newEventDate = ""
    @State private var newEventPlace = ""
    @State private var newEventDetail = ""
    @State private var newLat = ""
    @State private var newLon = ""

    init(person: Person?) {
        original = person
        let base = person ?? Person(givenName: "", surname: "", status: .unknown)
        _p = State(initialValue: base)
        _birthDate = State(initialValue: base.birth?.date?.raw ?? "")
        _birthPlace = State(initialValue: base.birth?.place ?? "")
        _deathDate = State(initialValue: base.death?.date?.raw ?? "")
        _deathPlace = State(initialValue: base.death?.place ?? "")
        _previous = State(initialValue: base.previousSurnames.joined(separator: ", "))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Given names", text: $p.givenName)
                    TextField("Surname", text: $p.surname)
                    TextField("Previous surnames (comma separated)", text: $previous)
                    Picker("Sex", selection: $p.sex) { ForEach(Sex.allCases, id: \.self) { Text($0 == .male ? "Male" : $0 == .female ? "Female" : "Unknown") } }
                    Picker("Status", selection: $p.status) { ForEach(LifeStatus.allCases, id: \.self) { Text($0.rawValue.capitalized) } }
                }
                Section("Birth") {
                    TextField("Date (e.g. 12 MAR 1901, ABT 1880)", text: $birthDate)
                    TextField("Place", text: $birthPlace)
                }
                if p.status == .deceased {
                    Section("Death") {
                        TextField("Date", text: $deathDate)
                        TextField("Place", text: $deathPlace)
                    }
                }
                Section("Biography") { TextEditor(text: $p.biography).frame(minHeight: 90) }
                if p.status != .deceased {
                    Section("Emergency information (private)") {
                        TextField("Medical notes, emergency contacts…", text: Binding(get: { p.emergencyNotes ?? "" }, set: { p.emergencyNotes = $0.isEmpty ? nil : $0 }), axis: .vertical)
                    }
                }
                Section("Add event") {
                    Picker("Type", selection: $newEventType) { ForEach(EventType.allCases, id: \.self) { Text($0.rawValue.capitalized) } }
                    TextField("Date", text: $newEventDate)
                    TextField("Place", text: $newEventPlace)
                    TextField("Detail (occupation, unit…)", text: $newEventDetail)
                    HStack {
                        TextField("Latitude", text: $newLat).keyboardType(.numbersAndPunctuation)
                        TextField("Longitude", text: $newLon).keyboardType(.numbersAndPunctuation)
                    }
                    Button("Add event") {
                        p.events.append(LifeEvent(type: newEventType, date: newEventDate.isEmpty ? nil : GenealogyDate(raw: newEventDate),
                                                  place: newEventPlace.isEmpty ? nil : newEventPlace, latitude: Double(newLat), longitude: Double(newLon),
                                                  detail: newEventDetail.isEmpty ? nil : newEventDetail))
                        newEventDate = ""; newEventPlace = ""; newEventDetail = ""; newLat = ""; newLon = ""
                    }
                    ForEach(p.events.filter { $0.type != .birth && $0.type != .death }) { e in
                        Text("\(e.type.rawValue.capitalized) \(e.date?.raw ?? "") \(e.place ?? "")").font(.caption)
                    }
                    .onDelete { idx in
                        let others = p.events.filter { $0.type != .birth && $0.type != .death }
                        let ids = Set(idx.map { others[$0].id })
                        p.events.removeAll { ids.contains($0.id) }
                    }
                }
            }
            .navigationTitle(original == nil ? "New person" : "Edit")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(p.givenName.isEmpty && p.surname.isEmpty) }
            }
        }
    }

    private func setEvent(_ type: EventType, date: String, place: String) {
        if date.isEmpty && place.isEmpty { p.events.removeAll { $0.type == type }; return }
        var e = p.firstEvent(type) ?? LifeEvent(type: type)
        e.date = date.isEmpty ? nil : GenealogyDate(raw: date)
        e.place = place.isEmpty ? nil : place
        p.upsertEvent(e)
    }

    private func save() {
        setEvent(.birth, date: birthDate, place: birthPlace)
        if p.status == .deceased { setEvent(.death, date: deathDate, place: deathPlace) }
        p.previousSurnames = previous.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        p.updatedAt = Date()
        let saved = p
        model.updateTree { $0.persons[saved.id] = saved }
        dismiss()
    }
}

// MARK: - Interactive tree

struct TreeTab: View {
    @EnvironmentObject var model: AppModel
    @State private var rootID: UUID?
    @State private var includeAdoptive = true

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Picker("Root", selection: $rootID) {
                    ForEach(model.tree.sortedPersons) { Text($0.fullName).tag(UUID?.some($0.id)) }
                }
                .pickerStyle(.menu)
                Spacer()
                Toggle("Adoptive", isOn: $includeAdoptive).toggleStyle(.button).font(.caption)
            }
            .padding(.horizontal)
            if let id = rootID ?? model.owner?.id ?? model.tree.sortedPersons.first?.id {
                ScrollView([.horizontal, .vertical]) {
                    PedigreeChart(rootID: id, includeAdoptive: includeAdoptive) { rootID = $0 }
                        .padding(20)
                }
                DescendantsStrip(rootID: id) { rootID = $0 }
            } else {
                EmptyStateView(symbol: "tree", title: "Empty tree", message: "Add people or import a GEDCOM file.")
            }
        }
    }
}

struct PedigreeChart: View {
    @EnvironmentObject var model: AppModel
    let rootID: UUID
    let includeAdoptive: Bool
    let onSelect: (UUID) -> Void
    private let generations = 5

    var body: some View {
        HStack(alignment: .center, spacing: 28) {
            ForEach(0..<generations, id: \.self) { gen in
                VStack(spacing: 10) {
                    ForEach(Array(slots(for: gen).enumerated()), id: \.offset) { _, id in
                        node(id, generation: gen)
                    }
                }
            }
        }
    }

    /// Slot list for a generation: 2^gen entries, paternal-first ordering where sex is known.
    private func slots(for gen: Int) -> [UUID?] {
        var level: [UUID?] = [rootID]
        for _ in 0..<gen {
            level = level.flatMap { id -> [UUID?] in
                guard let id else { return [nil, nil] }
                let types: Set<ParentLinkType> = includeAdoptive ? Set(ParentLinkType.allCases) : [.biological, .unknown]
                let parents = model.tree.parents(of: id, types: types).sorted { ($0.sex == .male ? 0 : 1) < ($1.sex == .male ? 0 : 1) }
                return [parents.first?.id, parents.dropFirst().first?.id]
            }
        }
        return level
    }

    @ViewBuilder private func node(_ id: UUID?, generation: Int) -> some View {
        let height: CGFloat = 52
        if let id, let p = model.person(id) {
            let adoptive = model.tree.parentLinks.contains { $0.parentID == id && $0.type == .adoptive }
            Button { onSelect(id) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.fullName).font(.caption.weight(.semibold)).lineLimit(1)
                    Text(p.lifespanText).font(.caption2).foregroundStyle(.secondary)
                }
                .frame(width: 140, height: height, alignment: .leading)
                .padding(.horizontal, 8)
                .background(generation == 0 ? EW.cyan.opacity(0.25) : Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(adoptive ? EW.gold : (p.sex == .female ? EW.red : EW.blue).opacity(0.6), lineWidth: 1))
            }
            .buttonStyle(.plain)
        } else {
            RoundedRectangle(cornerRadius: 10).stroke(style: StrokeStyle(lineWidth: 1, dash: [4]))
                .foregroundStyle(.white.opacity(0.15))
                .frame(width: 156, height: height)
                .overlay(Text("Unknown").font(.caption2).foregroundStyle(.white.opacity(0.25)))
        }
    }
}

struct DescendantsStrip: View {
    @EnvironmentObject var model: AppModel
    let rootID: UUID
    let onSelect: (UUID) -> Void
    var body: some View {
        let kids = model.tree.children(of: rootID)
        if !kids.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("CHILDREN").font(.caption2.weight(.bold)).foregroundStyle(EW.cyan)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(kids) { k in
                            Button(k.fullName) { onSelect(k.id) }.buttonStyle(.bordered).font(.caption)
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 40)
        }
    }
}
