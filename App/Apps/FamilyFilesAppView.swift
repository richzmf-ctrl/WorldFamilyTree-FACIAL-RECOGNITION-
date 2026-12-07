import SwiftUI
import UniformTypeIdentifiers
import QuickLook
import EarthwatchCore

struct FamilyFilesAppView: View {
    @EnvironmentObject var model: AppModel
    @State private var path: [UUID] = []
    @State private var search = ""

    var body: some View {
        AppScaffold(app: .familyFiles) {
            NavigationStack(path: $path) {
                List {
                    ForEach(model.tree.sortedPersons.filter { search.isEmpty || $0.fullName.localizedCaseInsensitiveContains(search) }) { p in
                        NavigationLink(value: p.id) {
                            HStack {
                                Image(systemName: p.status == .deceased ? "books.vertical.fill" : "folder.fill").foregroundStyle(EW.gold)
                                PersonRow(person: p)
                                Spacer()
                                Text("\(model.archiveItems.filter { $0.personID == p.id }.count)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .searchable(text: $search)
                .scrollContentBackground(.hidden)
                .background(EW.background)
                .navigationTitle("Archives")
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: UUID.self) { PersonArchiveView(personID: $0) }
            }
        }
        .onAppear {
            if let id = model.focusedPersonID { path = [id]; model.focusedPersonID = nil }
        }
    }
}

struct PersonArchiveView: View {
    @EnvironmentObject var model: AppModel
    let personID: UUID
    @State private var addSection: ArchiveSection?
    @State private var importingDocument = false
    @State private var preview: IdentifiableURL?

    var body: some View {
        if let p = model.person(personID) {
            let items = model.archiveItems.filter { $0.personID == personID }
            List {
                Section("Biography") {
                    Text(p.biography.isEmpty ? "No biography yet." : p.biography).font(.callout)
                    ForEach(items.filter { $0.section == .biography }) { archiveRow($0) }
                    Button { addSection = .biography } label: { Label("Add biography note", systemImage: "plus") }
                }
                if p.status == .deceased {
                    Section("Memorial timeline") {
                        let timeline = MemorialTimeline.build(for: p, tree: model.tree, archive: items)
                        if timeline.isEmpty { Text("No documented events yet.").foregroundStyle(.secondary) }
                        ForEach(timeline) { t in
                            HStack(alignment: .top, spacing: 10) {
                                VStack { Circle().fill(t.isDocumented ? EW.green : EW.gold).frame(width: 9, height: 9); Rectangle().fill(.white.opacity(0.15)).frame(width: 1) }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.dateText).font(.caption.monospacedDigit()).foregroundStyle(EW.cyan)
                                    Text(t.title).font(.subheadline)
                                    if let d = t.detail { Text(d).font(.caption).foregroundStyle(.secondary) }
                                    if !t.isDocumented { Text("No source attached").font(.caption2).foregroundStyle(EW.gold) }
                                }
                            }
                        }
                    }
                }
                Section("Family relationships") {
                    let rels = model.tree.parents(of: p.id).map { ($0, "Parent") } + model.tree.partners(of: p.id).map { ($0, "Partner") }
                        + model.tree.children(of: p.id).map { ($0, "Child") } + model.tree.siblings(of: p.id).map { ($0, "Sibling") }
                    if rels.isEmpty { Text("None recorded").foregroundStyle(.secondary) }
                    ForEach(Array(rels.enumerated()), id: \.offset) { _, r in
                        NavigationLink(value: r.0.id) { HStack { Text(r.0.fullName); Spacer(); Text(r.1).font(.caption).foregroundStyle(.secondary) } }
                    }
                }
                Section("Photographs & videos") {
                    let media = model.mediaItems.filter { $0.personIDs.contains(p.id) }
                    if media.isEmpty { Text("Tag faces in Face Memory to add photos here.").font(.caption).foregroundStyle(.secondary) }
                    ScrollView(.horizontal) {
                        HStack { ForEach(media) { MediaThumb(item: $0).frame(width: 104) } }
                    }
                }
                Section("Historical documents") {
                    ForEach(items.filter { $0.section == .documents }) { archiveRow($0) }
                    Button { importingDocument = true } label: { Label("Import document (PDF, image, text)", systemImage: "doc.badge.plus") }
                }
                Section("Genealogy records") {
                    ForEach(p.events) { e in
                        Text("\(e.type.rawValue.capitalized) · \(e.date?.raw ?? "undated") · \(e.place ?? "")").font(.caption)
                    }
                    ForEach(items.filter { $0.section == .records }) { archiveRow($0) }
                    Button { addSection = .records } label: { Label("Add record transcription", systemImage: "plus") }
                }
                Section("Research notes") {
                    ForEach(p.notes, id: \.self) { Text($0).font(.caption) }
                    ForEach(items.filter { $0.section == .notes }) { archiveRow($0) }
                    Button { addSection = .notes } label: { Label("Add research note", systemImage: "plus") }
                }
                Section("Source citations") {
                    let ids = Set(p.events.flatMap(\.citationIDs))
                    let sources = model.tree.sources.values.filter { ids.contains($0.id) }
                    if sources.isEmpty { Text("No citations attached").foregroundStyle(.secondary) }
                    ForEach(sources) { s in
                        VStack(alignment: .leading) {
                            Text(s.title).font(.caption)
                            if let u = s.url, let url = URL(string: u) { Link(u, destination: url).font(.caption2) }
                        }
                    }
                }
                Section("Confirmed historical locations") {
                    let places = p.events.filter { $0.place != nil }
                    if places.isEmpty { Text("None").foregroundStyle(.secondary) }
                    ForEach(places) { e in
                        Label("\(e.place!) (\(e.type.rawValue), \(e.date?.raw ?? "undated"))\(e.hasCoordinate ? " 📍" : "")", systemImage: "mappin").font(.caption)
                    }
                    ForEach(items.filter { $0.section == .locations }) { archiveRow($0) }
                    Button { addSection = .locations } label: { Label("Add confirmed location", systemImage: "plus") }
                }
                if p.status != .deceased {
                    Section("Voluntary safety check-ins") {
                        let cis = model.checkIns.filter { $0.personID == p.id }
                        if cis.isEmpty { Text("No check-ins shared").foregroundStyle(.secondary) }
                        ForEach(cis.prefix(20)) { c in
                            VStack(alignment: .leading) {
                                Text(c.placeName).font(.caption)
                                Text("\(c.timestamp.formatted()) · \(c.method.rawValue)").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(EW.background)
            .navigationTitle(p.fullName)
            .sheet(item: $addSection) { section in ArchiveNoteEditor(personID: p.id, section: section) }
            .fileImporter(isPresented: $importingDocument, allowedContentTypes: [.pdf, .image, .plainText, .rtf]) { result in
                guard case .success(let url) = result else { return }
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url),
                      let m = model.addMedia(data: data, kind: .document, source: .historicalScan, originalName: url.lastPathComponent, personIDs: [p.id]) else { return }
                model.upsertArchive(ArchiveItem(personID: p.id, section: .documents, title: url.lastPathComponent, mediaID: m.id))
            }
            .sheet(item: $preview, onDismiss: nil) { u in QuickLookPreview(url: u.url) }
        } else {
            Text("Archive unavailable").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func archiveRow(_ a: ArchiveItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(a.title).font(.subheadline)
                if let d = a.date { Spacer(); Text(d.raw).font(.caption2).foregroundStyle(.secondary) }
            }
            if !a.body.isEmpty { Text(a.body).font(.caption).foregroundStyle(.secondary) }
            if let mid = a.mediaID, let item = model.mediaItems.first(where: { $0.id == mid }) {
                Button("Open \(item.originalFileName ?? "document")") {
                    let ext = (item.originalFileName as NSString?)?.pathExtension ?? "dat"
                    if let url = try? model.media.temporaryFile(item.fileName, ext: ext.isEmpty ? "dat" : ext) { preview = IdentifiableURL(url: url) }
                }
                .font(.caption)
            }
        }
        .swipeActions { Button("Delete", role: .destructive) { model.deleteArchive(a) } }
    }
}

extension ArchiveSection: Identifiable { public var id: String { rawValue } }

struct ArchiveNoteEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let personID: UUID
    let section: ArchiveSection
    @State private var title = ""
    @State private var text = ""
    @State private var date = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $title)
                TextField("Date (optional, e.g. 1921 or 3 JUN 1944)", text: $date)
                TextEditor(text: $text).frame(minHeight: 160)
            }
            .navigationTitle(section.rawValue)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        model.upsertArchive(ArchiveItem(personID: personID, section: section, title: title, body: text, date: date.isEmpty ? nil : GenealogyDate(raw: date)))
                        dismiss()
                    }
                    .disabled(title.isEmpty)
                }
            }
        }
    }
}

struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        return c
    }
    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        deinit { try? FileManager.default.removeItem(at: url) }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}
