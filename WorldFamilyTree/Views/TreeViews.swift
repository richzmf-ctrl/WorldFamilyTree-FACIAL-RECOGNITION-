import SwiftUI

struct TreeHomeView: View {
    @EnvironmentObject var store: TreeStore
    @EnvironmentObject var jarvis: JarvisEngine
    @State private var search = ""
    @State private var showImporter = false
    @State private var showNewPerson = false
    @State private var export: ExportFile?

    var body: some View {
        NavigationStack {
            Group {
                if store.data.people.isEmpty {
                    emptyState
                } else {
                    peopleList
                }
            }
            .navigationTitle("World Family Tree")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { showImporter = true } label: { Label("Import GEDCOM", systemImage: "square.and.arrow.down") }
                        Button { showNewPerson = true } label: { Label("Add person", systemImage: "person.badge.plus") }
                        if !store.data.people.isEmpty {
                            Button { export = store.exportGEDCOMFile() } label: { Label("Export GEDCOM", systemImage: "square.and.arrow.up") }
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill").font(.title3)
                    }
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: GEDCOM.contentTypes) { result in
                if case .success(let url) = result { store.prepareImport(from: url) }
            }
            .sheet(isPresented: $showNewPerson) {
                PersonEditView(person: Person(), isNew: true)
            }
            .sheet(item: $export) { file in
                ShareSheet(items: [file.url])
            }
            .appDestinations()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            Image(systemName: "tree.fill")
                .font(.system(size: 72))
                .foregroundStyle(Color.green.gradient)
            Text("Start your World Family Tree")
                .font(.title2.bold())
            Text("Import a GEDCOM (.ged) file from Ancestry, FamilySearch, MyHeritage, FamilyTreeDNA or any genealogy app. Jarvis will start researching famous connections automatically.")
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
                .padding(.horizontal)
            Button { showImporter = true } label: {
                Label("Import GEDCOM", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Button { showNewPerson = true } label: {
                Label("Start with yourself", systemImage: "person.crop.circle.badge.plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .padding(32)
    }

    private var peopleList: some View {
        List {
            if search.isEmpty {
                if let home = store.homePerson {
                    Section("You") {
                        NavigationLink(value: Route.person(home.id)) { PersonRow(person: home, showRelationship: false) }
                        NavigationLink(value: Route.pedigree(home.id)) {
                            Label("Pedigree chart", systemImage: "point.3.connected.trianglepath.dotted")
                        }
                    }
                }
                let famous = store.famousPeople
                if !famous.isEmpty {
                    Section("⭐️ Famous connections") {
                        ForEach(famous.prefix(5)) { p in
                            NavigationLink(value: Route.person(p.id)) { PersonRow(person: p) }
                        }
                    }
                }
            }
            let results = store.search(search)
            Section("\(results.count) people · \(store.surnameCount) surnames") {
                ForEach(results) { p in
                    NavigationLink(value: Route.person(p.id)) { PersonRow(person: p) }
                }
            }
        }
        .searchable(text: $search, prompt: "Search names, places, years")
    }
}

// MARK: - Person detail

struct PersonDetailView: View {
    @EnvironmentObject var store: TreeStore
    @EnvironmentObject var jarvis: JarvisEngine
    let personID: UUID
    @State private var editing = false
    @State private var addRole: LinkRole?
    @State private var confirmDelete = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let p = store.person(personID) {
            content(p)
        } else {
            Text("This person is no longer in your tree.").foregroundColor(.secondary)
        }
    }

    private func content(_ p: Person) -> some View {
        List {
            header(p)
            factsSection(p)
            familySection(p)
            photosSection(p)
            dnaSection(p)
            researchSection(p)
            Section {
                if store.data.homePersonID != p.id {
                    Button { store.setHome(p.id) } label: { Label("Set as home person (me)", systemImage: "house") }
                }
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete from tree", systemImage: "trash") }
            }
        }
        .navigationTitle(p.fullName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Edit") { editing = true } }
        .sheet(isPresented: $editing) { PersonEditView(person: p, isNew: false) }
        .sheet(item: $addRole) { role in AddRelativeView(anchorID: p.id, role: role) }
        .confirmationDialog("Delete \(p.fullName)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                dismiss()
                store.delete(p.id)
            }
        }
    }

    private func header(_ p: Person) -> some View {
        Section {
            VStack(spacing: 10) {
                Avatar(person: p, size: 96)
                Text(p.fullName).font(.title2.bold()).multilineTextAlignment(.center)
                if !p.lifespan.isEmpty { Text(p.lifespan).foregroundColor(.secondary) }
                if let rel = store.relationship(to: p.id) {
                    Text(rel.label == "Self" ? "You (home person)" : "Your " + rel.label)
                        .font(.headline)
                        .foregroundColor(.accentColor)
                    let cas = rel.commonAncestorIDs.compactMap { store.person($0)?.fullName }
                    if !cas.isEmpty && rel.label != "Self" {
                        Text("Common ancestor: " + cas.joined(separator: " & "))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                } else if store.data.homePersonID != nil {
                    Text("No connection to you found yet").font(.caption).foregroundColor(.secondary)
                }
                if p.isFamous {
                    Label(p.famousDescription ?? "Notable person", systemImage: "star.fill")
                        .font(.subheadline)
                        .foregroundColor(.orange)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }

    private func factsSection(_ p: Person) -> some View {
        Section("Facts") {
            fact("Sex", p.sex.label)
            fact("Born", [p.birthDate, p.birthPlace].compactMap { $0 }.joined(separator: " · "))
            fact("Died", [p.deathDate, p.deathPlace].compactMap { $0 }.joined(separator: " · "))
            fact("Occupation", p.occupation ?? "")
            fact("Source", p.sourceTree)
            if !p.notes.isEmpty {
                Text(p.notes).font(.callout).foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder
    private func fact(_ title: String, _ value: String) -> some View {
        if !value.isEmpty {
            HStack(alignment: .top) {
                Text(title).foregroundColor(.secondary)
                Spacer()
                Text(value).multilineTextAlignment(.trailing)
            }
        }
    }

    private func familySection(_ p: Person) -> some View {
        Section("Family") {
            relativeLink(p.fatherID, title: "Father", role: .father)
            relativeLink(p.motherID, title: "Mother", role: .mother)
            ForEach(store.spouses(of: p.id)) { s in
                NavigationLink(value: Route.person(s.id)) { PersonRow(person: s) }
            }
            ForEach(store.children(of: p.id)) { c in
                NavigationLink(value: Route.person(c.id)) { PersonRow(person: c) }
            }
            let sibs = store.siblings(of: p.id)
            if !sibs.isEmpty {
                DisclosureGroup("\(sibs.count) siblings") {
                    ForEach(sibs) { s in
                        NavigationLink(value: Route.person(s.id)) { PersonRow(person: s) }
                    }
                }
            }
            Menu {
                ForEach(LinkRole.allCases) { role in
                    Button("Add \(role.title.lowercased())") { addRole = role }
                }
            } label: {
                Label("Add relative", systemImage: "plus")
            }
            NavigationLink(value: Route.pedigree(p.id)) {
                Label("Pedigree chart", systemImage: "point.3.connected.trianglepath.dotted")
            }
        }
    }

    @ViewBuilder
    private func relativeLink(_ id: UUID?, title: String, role: LinkRole) -> some View {
        if let rel = store.person(id) {
            NavigationLink(value: Route.person(rel.id)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.caption).foregroundColor(.secondary)
                    PersonRow(person: rel)
                }
            }
        } else {
            Button { addRole = role } label: {
                Label("Add \(title.lowercased())", systemImage: "person.badge.plus")
            }
        }
    }

    @ViewBuilder
    private func photosSection(_ p: Person) -> some View {
        let faces = store.faces(for: p.id)
        if !faces.isEmpty {
            Section("Tagged faces (\(faces.count))") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(faces) { f in
                            if let img = store.image(for: f) {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 72, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                    .contextMenu {
                                        Button(role: .destructive) { store.removeFace(f) } label: { Label("Remove face", systemImage: "trash") }
                                    }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func dnaSection(_ p: Person) -> some View {
        if p.yDNAHaplogroup != nil || p.mtDNAHaplogroup != nil {
            Section("DNA") {
                fact("Y-DNA haplogroup", p.yDNAHaplogroup ?? "")
                fact("mtDNA haplogroup", p.mtDNAHaplogroup ?? "")
            }
        }
    }

    private func researchSection(_ p: Person) -> some View {
        Section("Jarvis research") {
            Button {
                jarvis.start(store: store, focus: [p.id])
            } label: {
                Label(jarvis.isRunning ? "Queued for Jarvis" : "Research \(p.givenName.isEmpty ? "this person" : p.givenName) with Jarvis", systemImage: "sparkles")
            }
            ForEach(store.findings(for: p.id)) { f in
                FindingRow(finding: f, showPerson: false)
            }
            ForEach(ResearchLinks.links(for: p)) { item in
                Link(destination: item.url) {
                    Label(item.title, systemImage: item.icon)
                }
            }
        }
    }
}

// MARK: - Edit

struct PersonEditView: View {
    @EnvironmentObject var store: TreeStore
    @Environment(\.dismiss) private var dismiss
    @State var person: Person
    let isNew: Bool
    var onSave: ((UUID) -> Void)? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Given name(s)", text: $person.givenName)
                        .textContentType(.givenName)
                    TextField("Surname / last name", text: $person.surname)
                        .textContentType(.familyName)
                    Picker("Sex", selection: $person.sex) {
                        ForEach(Sex.allCases) { Text($0.label).tag($0) }
                    }
                }
                Section("Birth") {
                    TextField("Date (e.g. 12 MAR 1850 or ABT 1850)", text: $person.birthDate.orEmpty)
                    TextField("Place", text: $person.birthPlace.orEmpty)
                }
                Section("Death") {
                    TextField("Date", text: $person.deathDate.orEmpty)
                    TextField("Place", text: $person.deathPlace.orEmpty)
                }
                Section("Details") {
                    TextField("Occupation", text: $person.occupation.orEmpty)
                    TextField("Y-DNA haplogroup (e.g. R-M269)", text: $person.yDNAHaplogroup.orEmpty)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                    TextField("mtDNA haplogroup (e.g. H1a)", text: $person.mtDNAHaplogroup.orEmpty)
                        .autocorrectionDisabled()
                    Toggle("Famous / notable person", isOn: $person.isFamous)
                    if person.isFamous {
                        TextField("Known for…", text: $person.famousDescription.orEmpty)
                    }
                }
                Section("Notes") {
                    TextEditor(text: $person.notes).frame(minHeight: 100)
                }
            }
            .navigationTitle(isNew ? "New person" : "Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.upsert(person)
                        onSave?(person.id)
                        dismiss()
                    }
                    .disabled(person.givenName.trimmingCharacters(in: .whitespaces).isEmpty && person.surname.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

// MARK: - Add relative

struct AddRelativeView: View {
    @EnvironmentObject var store: TreeStore
    @Environment(\.dismiss) private var dismiss
    let anchorID: UUID
    let role: LinkRole
    @State private var mode = 0
    @State private var draft = Person()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $mode) {
                    Text("New person").tag(0)
                    Text("Already in tree").tag(1)
                }
                .pickerStyle(.segmented)
                .padding()
                if mode == 0 {
                    Form {
                        TextField("Given name(s)", text: $draft.givenName)
                        TextField("Surname", text: $draft.surname)
                        Picker("Sex", selection: $draft.sex) {
                            ForEach(Sex.allCases) { Text($0.label).tag($0) }
                        }
                        TextField("Birth date", text: $draft.birthDate.orEmpty)
                        TextField("Birth place", text: $draft.birthPlace.orEmpty)
                        TextField("Death date", text: $draft.deathDate.orEmpty)
                    }
                } else {
                    PersonPickerView(title: "Choose \(role.title.lowercased())", exclude: [anchorID]) { picked in
                        store.link(picked.id, as: role, to: anchorID)
                        dismiss()
                    }
                }
            }
            .navigationTitle("Add \(role.title.lowercased())")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if mode == 0 {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add") {
                            var p = draft
                            if p.sex == .unknown {
                                if role == .father { p.sex = .male }
                                if role == .mother { p.sex = .female }
                            }
                            if p.surname.isEmpty, role == .father || role == .child, let a = store.person(anchorID), a.sex != .female || role == .father {
                                p.surname = a.surname
                            }
                            p.sourceTree = store.person(anchorID)?.sourceTree ?? "My Tree"
                            store.upsert(p)
                            store.link(p.id, as: role, to: anchorID)
                            dismiss()
                        }
                        .disabled(draft.givenName.isEmpty && draft.surname.isEmpty)
                    }
                }
            }
            .onAppear {
                if role == .father { draft.sex = .male }
                if role == .mother { draft.sex = .female }
            }
        }
    }
}

// MARK: - Pedigree

struct PedigreeView: View {
    @EnvironmentObject var store: TreeStore
    @State var rootID: UUID
    private let generations = 5
    private let slotHeight: CGFloat = 70

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(0..<generations, id: \.self) { g in
                    VStack(spacing: 0) {
                        Text(generationTitle(g))
                            .font(.caption.bold())
                            .foregroundColor(.secondary)
                            .frame(height: 24)
                        ForEach(0..<(1 << g), id: \.self) { slot in
                            card(slotID(g, slot))
                                .frame(height: totalHeight / CGFloat(1 << g))
                        }
                    }
                    .frame(width: 180)
                }
            }
            .padding()
        }
        .navigationTitle("Pedigree · \(store.person(rootID)?.givenName ?? "")")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var totalHeight: CGFloat { CGFloat(1 << (generations - 1)) * slotHeight }

    private func generationTitle(_ g: Int) -> String {
        switch g {
        case 0: return "Person"
        case 1: return "Parents"
        case 2: return "Grandparents"
        case 3: return "Great-grandparents"
        default: return "2nd great-grandparents"
        }
    }

    private func slotID(_ g: Int, _ slot: Int) -> UUID? {
        var id: UUID? = rootID
        var level = g - 1
        while level >= 0 {
            guard let cur = id, let p = store.person(cur) else { return nil }
            id = ((slot >> level) & 1) == 0 ? p.fatherID : p.motherID
            level -= 1
        }
        return id
    }

    @ViewBuilder
    private func card(_ id: UUID?) -> some View {
        if let id, let p = store.person(id) {
            HStack(spacing: 6) {
                NavigationLink(value: Route.person(id)) {
                    HStack(spacing: 8) {
                        Avatar(person: p, size: 34)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.fullName).font(.caption.bold()).lineLimit(2)
                            if !p.lifespan.isEmpty { Text(p.lifespan).font(.caption2).foregroundColor(.secondary) }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { rootID = id } label: {
                    Image(systemName: "arrow.right.circle")
                }
                .buttonStyle(.borderless)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(p.sex == .female ? Color.pink.opacity(0.12) : (p.sex == .male ? Color.blue.opacity(0.12) : Color.gray.opacity(0.12)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(p.isFamous ? Color.yellow : Color.clear, lineWidth: 2)
            )
            .padding(.vertical, 3)
        } else {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                .foregroundColor(Color.secondary.opacity(0.5))
                .overlay(Text("Unknown").font(.caption2).foregroundColor(.secondary))
                .padding(.vertical, 3)
        }
    }
}
