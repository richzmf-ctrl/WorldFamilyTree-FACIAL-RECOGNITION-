import SwiftUI
import PhotosUI
import AVKit
import EarthwatchCore

struct PendingFaces: Identifiable {
    let id = UUID()
    let mediaID: UUID?
    let faces: [DetectedFace]
    let source: ImageSource
}

struct FaceMemoryAppView: View {
    @EnvironmentObject var model: AppModel
    @State private var tab = 0
    @State private var cameraMode: CameraCapture.Mode?
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var pending: PendingFaces?
    @State private var processing = false
    @State private var message: String?
    @State private var collectionFilter: String?
    @State private var exportURLs: IdentifiableURLs?
    @State private var viewerItem: MediaItem?

    var body: some View {
        AppScaffold(app: .faceMemory) {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text("Library").tag(0)
                    Text("Profiles").tag(1)
                    Text("Albums").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(10)
                captureBar
                if processing { ProgressView("Detecting faces on device…").padding(6) }
                if let message { Text(message).font(.caption).foregroundStyle(EW.cyan).padding(.horizontal) }
                switch tab {
                case 0: library
                case 1: FaceProfilesList()
                default: albums
                }
            }
        }
        .fullScreenCover(item: Binding(get: { cameraMode.map { CameraModeBox(mode: $0) } }, set: { cameraMode = $0?.mode })) { box in
            CameraCapture(mode: box.mode, onImage: { img in Task { await ingest(image: img, source: .camera) } },
                          onVideo: { url in Task { await ingest(videoURL: url, source: .video) } })
                .ignoresSafeArea()
        }
        .sheet(item: $pending) { p in FaceAssignmentSheet(pending: p) }
        .sheet(item: $exportURLs) { e in ShareSheet(items: e.urls) { e.urls.forEach { try? FileManager.default.removeItem(at: $0) } } }
        .sheet(item: $viewerItem) { MediaViewer(item: $0) }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await importPicked(items) }
        }
    }

    private var captureBar: some View {
        HStack(spacing: 8) {
            Button { cameraMode = .photo } label: { Label("Photo", systemImage: "camera.fill") }
                .disabled(!CameraCapture.isAvailable)
            Button { cameraMode = .video } label: { Label("Video", systemImage: "video.fill") }
                .disabled(!CameraCapture.isAvailable)
            PhotosPicker(selection: $pickerItems, maxSelectionCount: 20, matching: .any(of: [.images, .videos])) {
                Label("Import", systemImage: "square.and.arrow.down")
            }
        }
        .buttonStyle(.bordered)
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
    }

    // MARK: Library

    private var library: some View {
        ScrollView {
            if model.mediaItems.filter({ $0.kind != .document }).isEmpty {
                EmptyStateView(symbol: "photo.stack", title: "Encrypted photo memory", message: "Take or import family photos and videos. Faces are detected on this iPhone; you assign every name manually.")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 4)], spacing: 4) {
                ForEach(model.mediaItems.filter { $0.kind != .document }) { item in
                    MediaThumb(item: item)
                        .onTapGesture { viewerItem = item }
                        .contextMenu {
                            Button { Task { await redetect(item) } } label: { Label("Detect & assign faces", systemImage: "person.crop.rectangle") }
                            Menu("Add to album") {
                                ForEach(albumNames, id: \.self) { name in Button(name) { var i = item; i.collection = name; model.updateMedia(i) } }
                                Button("New: Historical photos") { var i = item; i.collection = "Historical photos"; model.updateMedia(i) }
                                Button("New: Deceased relatives") { var i = item; i.collection = "In memoriam"; model.updateMedia(i) }
                            }
                            Button(role: .destructive) { model.deleteMedia(item) } label: { Label("Delete permanently", systemImage: "trash") }
                        }
                }
            }
            .padding(4)
            .padding(.bottom, 40)
        }
    }

    private var albumNames: [String] { Array(Set(model.mediaItems.compactMap(\.collection))).sorted() }

    private var albums: some View {
        List {
            Section {
                Text("Exports include only photos whose tagged people are the owner, deceased, or have an active photo-archive consent.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if albumNames.isEmpty {
                Text("Long-press a photo in Library to add it to an album.").foregroundStyle(.secondary)
            }
            ForEach(albumNames, id: \.self) { name in
                let items = model.mediaItems.filter { $0.collection == name }
                HStack {
                    VStack(alignment: .leading) {
                        Text(name).font(.headline)
                        Text("\(items.count) item(s)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Export") { export(items) }.buttonStyle(.bordered)
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func export(_ items: [MediaItem]) {
        let allowed = items.filter { item in
            item.personIDs.allSatisfy { pid in
                guard let p = model.person(pid) else { return true }
                return model.consentDecision(.photoArchive, for: p) == .allowed
            }
        }
        let urls = allowed.compactMap { try? model.media.temporaryFile($0.fileName, ext: $0.kind == .video ? "mov" : "jpg") }
        message = "Exporting \(urls.count) of \(items.count) item(s)" + (urls.count < items.count ? " – others lack consent." : ".")
        if !urls.isEmpty { exportURLs = IdentifiableURLs(urls: urls) }
    }

    // MARK: Ingest

    private func importPicked(_ items: [PhotosPickerItem]) async {
        processing = true
        defer { processing = false; pickerItems = [] }
        for item in items {
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }), let movie = try? await item.loadTransferable(type: PickedMovie.self) {
                await ingest(videoURL: movie.url, source: .photoLibrary)
            } else if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                await ingest(image: img, source: .photoLibrary)
            }
        }
    }

    private func ingest(image: UIImage, source: ImageSource) async {
        processing = true
        defer { processing = false }
        let normalized = image.normalizedUp(maxDimension: 3000)
        let faces = (try? FaceEngine.detectFaces(in: normalized)) ?? []
        guard let data = normalized.jpeg(0.88), let item = model.addMedia(data: data, kind: .photo, source: source, faceCount: faces.count) else { return }
        message = "Saved encrypted photo · \(faces.count) face(s) detected"
        if !faces.isEmpty { pending = PendingFaces(mediaID: item.id, faces: faces, source: source) }
    }

    private func ingest(videoURL: URL, source: ImageSource) async {
        processing = true
        defer { processing = false; try? FileManager.default.removeItem(at: videoURL) }
        guard let data = try? Data(contentsOf: videoURL) else { message = "Could not read video"; return }
        let frames = await FaceEngine.frames(fromVideo: videoURL)
        var faces: [DetectedFace] = []
        for f in frames { faces += (try? FaceEngine.detectFaces(in: f)) ?? [] }
        guard let item = model.addMedia(data: data, kind: .video, source: .video, originalName: videoURL.lastPathComponent, faceCount: faces.count) else { return }
        message = "Saved encrypted video · \(faces.count) face crop(s) from \(frames.count) frames"
        if !faces.isEmpty { pending = PendingFaces(mediaID: item.id, faces: Array(faces.prefix(24)), source: source) }
    }

    private func redetect(_ item: MediaItem) async {
        processing = true
        defer { processing = false }
        var faces: [DetectedFace] = []
        if item.kind == .photo, let img = model.media.image(item.fileName) {
            faces = (try? FaceEngine.detectFaces(in: img)) ?? []
        } else if item.kind == .video, let url = try? model.media.temporaryFile(item.fileName, ext: "mov") {
            for f in await FaceEngine.frames(fromVideo: url) { faces += (try? FaceEngine.detectFaces(in: f)) ?? [] }
            try? FileManager.default.removeItem(at: url)
        }
        if faces.isEmpty { message = "No faces detected" } else { pending = PendingFaces(mediaID: item.id, faces: Array(faces.prefix(24)), source: item.source) }
    }
}

private struct CameraModeBox: Identifiable {
    let mode: CameraCapture.Mode
    var id: String { mode == .photo ? "photo" : "video" }
}

struct MediaThumb: View {
    @EnvironmentObject var model: AppModel
    let item: MediaItem
    @State private var image: UIImage?
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Rectangle().fill(Color.white.opacity(0.06))
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else if item.kind == .video { Image(systemName: "film").font(.title).foregroundStyle(.secondary) }
            HStack(spacing: 3) {
                if item.kind == .video { Image(systemName: "video.fill") }
                if item.faceCount > 0 { Image(systemName: "person.fill"); Text("\(item.faceCount)") }
                if !item.personIDs.isEmpty { Image(systemName: "tag.fill") }
            }
            .font(.system(size: 9, weight: .bold))
            .padding(4).background(.black.opacity(0.6), in: Capsule()).padding(4)
        }
        .frame(height: 104)
        .clipped()
        .task(id: item.id) {
            if item.kind == .photo { image = model.media.image(item.fileName)?.normalizedUp(maxDimension: 300) }
        }
    }
}

struct MediaViewer: View {
    @EnvironmentObject var model: AppModel
    let item: MediaItem
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var tempURL: URL?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack {
                if let image { Image(uiImage: image).resizable().scaledToFit() }
                if let player { VideoPlayer(player: player).frame(height: 360) }
                List {
                    LabeledContent("Source", value: item.source.rawValue)
                    LabeledContent("Added", value: item.createdAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Faces detected", value: "\(item.faceCount)")
                    LabeledContent("Tagged", value: item.personIDs.compactMap { model.person($0)?.fullName }.joined(separator: ", ").ifEmptyDash)
                    if let c = item.collection { LabeledContent("Album", value: c) }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle(item.kind == .video ? "Video" : "Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            if item.kind == .photo { image = model.media.image(item.fileName) }
            else if let url = try? model.media.temporaryFile(item.fileName, ext: "mov") { tempURL = url; player = AVPlayer(url: url) }
        }
        .onDisappear { player?.pause(); if let tempURL { try? FileManager.default.removeItem(at: tempURL) } }
    }
}

extension String {
    var ifEmptyDash: String { isEmpty ? "—" : self }
}

/// Manual assignment of detected faces. Enrollment requires consent for living people.
struct FaceAssignmentSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let pending: PendingFaces
    @State private var assignments: [UUID: UUID] = [:]   // face.id -> person.id
    @State private var results: [String] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Choose who each face is. EARTHWATCH never guesses identities; templates are only created for people with consent (or deceased relatives' historical photos).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(pending.faces) { face in
                    HStack {
                        Image(uiImage: face.crop).resizable().scaledToFill().frame(width: 70, height: 70).clipShape(RoundedRectangle(cornerRadius: 10))
                        Picker("Person", selection: Binding(get: { assignments[face.id] }, set: { assignments[face.id] = $0 })) {
                            Text("Skip").tag(UUID?.none)
                            ForEach(model.tree.sortedPersons) { p in Text(p.fullName).tag(UUID?.some(p.id)) }
                        }
                        .pickerStyle(.menu)
                    }
                    if let pid = assignments[face.id], let p = model.person(pid), model.consentDecision(.faceEnrollment, for: p) != .allowed {
                        Label("No face-enrollment consent for \(p.fullName): the photo will be tagged, but no biometric template is stored.", systemImage: "hand.raised")
                            .font(.caption2).foregroundStyle(EW.gold)
                    }
                }
                if !results.isEmpty { Section("Result") { ForEach(results, id: \.self) { Text($0).font(.caption) } } }
            }
            .navigationTitle("Assign faces")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(assignments.values.isEmpty) }
            }
        }
    }

    private func save() {
        var out: [String] = []
        var tagged = Set<UUID>()
        for face in pending.faces {
            guard let pid = assignments[face.id], let person = model.person(pid) else { continue }
            tagged.insert(pid)
            var profile = model.faceProfiles.first { $0.personID == pid } ?? FaceProfile(
                personID: pid, confirmedName: person.fullName,
                relationship: model.owner.map { RelationshipCalculator.relationship(of: pid, to: $0.id, in: model.tree).label } ?? "")
            if let mid = pending.mediaID, !profile.photoIDs.contains(mid) { profile.photoIDs.append(mid) }
            if !profile.imageSources.contains(pending.source) { profile.imageSources.append(pending.source) }
            if model.consentDecision(.faceEnrollment, for: person) == .allowed {
                do {
                    let e = try FaceEngine.embedding(for: face.crop, settings: model.settings, modelsDirectory: model.modelsDirectory)
                    model.saveTemplate(FaceTemplate(profileID: profile.id, vector: e.vector, modelIdentifier: e.modelID, sourceMediaID: pending.mediaID))
                    if profile.profilePhotoID == nil, let d = face.crop.jpeg(0.9), let crop = model.addMedia(data: d, kind: .photo, source: pending.source, personIDs: [pid], collection: "Face crops") {
                        profile.profilePhotoID = crop.id
                    }
                    out.append("\(person.fullName): enrolled (\(e.modelID))")
                } catch {
                    out.append("\(person.fullName): embedding failed – \(error.localizedDescription)")
                }
            } else {
                out.append("\(person.fullName): tagged only (no consent for templates)")
            }
            model.upsertProfile(profile)
        }
        if let mid = pending.mediaID, var item = model.mediaItems.first(where: { $0.id == mid }) {
            item.personIDs = Array(Set(item.personIDs).union(tagged))
            model.updateMedia(item)
        }
        results = out
    }
}

struct FaceProfilesList: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        List {
            if model.faceProfiles.isEmpty {
                EmptyStateView(symbol: "person.crop.square", title: "No face profiles", message: "Assign faces in a photo to create a profile.")
                    .listRowBackground(Color.clear)
            }
            ForEach(model.faceProfiles) { profile in
                NavigationLink {
                    FaceProfileDetail(profileID: profile.id)
                } label: {
                    HStack {
                        ProfilePhoto(mediaID: profile.profilePhotoID, size: 48)
                        VStack(alignment: .leading) {
                            Text(profile.confirmedName).font(.headline)
                            Text("\(profile.relationship.ifEmptyDash) · \(model.templates(for: profile.id).count) template(s) · \(profile.photoIDs.count) photo(s)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("Engine") {
                Text("Detection: Apple Vision (on-device). Embedding: \(FaceEngine.activeModelIdentifier(settings: model.settings, modelsDirectory: model.modelsDirectory)). Matching is one-to-one only.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .wrapInNavigation()
    }
}

extension View {
    func wrapInNavigation() -> some View { NavigationStack { self.background(EW.background) } }
}

struct ProfilePhoto: View {
    @EnvironmentObject var model: AppModel
    let mediaID: UUID?
    var size: CGFloat = 48
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary) }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: mediaID) {
            if let id = mediaID, let item = model.mediaItems.first(where: { $0.id == id }) { image = model.media.image(item.fileName) }
        }
    }
}

struct FaceProfileDetail: View {
    @EnvironmentObject var model: AppModel
    let profileID: UUID
    @State private var verifyCamera = false
    @State private var verifyResult: String?
    @State private var confirmDelete = false

    var body: some View {
        if let profile = model.faceProfiles.first(where: { $0.id == profileID }) {
            let person = model.person(profile.personID)
            List {
                Section {
                    HStack { Spacer(); ProfilePhoto(mediaID: profile.profilePhotoID, size: 110); Spacer() }
                }
                Section("Profile") {
                    LabeledContent("Profile ID", value: String(profile.id.uuidString.prefix(8)))
                    LabeledContent("Confirmed name", value: profile.confirmedName)
                    LabeledContent("Relationship", value: profile.relationship.ifEmptyDash)
                    LabeledContent("Born", value: person?.birth?.date?.raw ?? "Unknown")
                    if person?.status == .deceased { LabeledContent("Died", value: person?.death?.date?.raw ?? "Unknown") }
                    LabeledContent("Status", value: person?.status.rawValue.capitalized ?? "?")
                    LabeledContent("Family tree", value: person == nil ? "Not linked" : "Linked")
                    LabeledContent("Photos", value: "\(profile.photoIDs.count)")
                    LabeledContent("Image sources", value: profile.imageSources.map(\.rawValue).joined(separator: ", ").ifEmptyDash)
                }
                if let person {
                    Section("Enrollment permissions") {
                        ForEach([ConsentScope.faceEnrollment, .stationVerification, .photoArchive], id: \.self) { scope in
                            let d = model.consentDecision(scope, for: person)
                            HStack {
                                Text(scope.rawValue)
                                Spacer()
                                Text(d == .allowed ? "Allowed" : "Not granted").foregroundStyle(d == .allowed ? EW.green : .secondary)
                            }
                            .font(.caption)
                        }
                        Text("Manage consent in Safety Center → Consent.").font(.caption2).foregroundStyle(.secondary)
                    }
                    Section("One-to-one verification test") {
                        Button("Verify a new photo against \(profile.confirmedName)") { verifyCamera = true }
                            .disabled(!CameraCapture.isAvailable)
                        if let verifyResult { Text(verifyResult).font(.caption) }
                    }
                }
                Section("Verification history") {
                    if profile.verificationHistory.isEmpty { Text("None").foregroundStyle(.secondary) }
                    ForEach(profile.verificationHistory.reversed()) { v in
                        HStack {
                            Image(systemName: v.accepted ? "checkmark.seal.fill" : "xmark.seal").foregroundStyle(v.accepted ? EW.green : EW.red)
                            VStack(alignment: .leading) {
                                Text("\(v.context) · score \(String(format: "%.2f", v.score))").font(.caption)
                                Text(v.date.formatted()).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    Button("Delete face templates only", role: .destructive) { model.deleteTemplates(for: profile.id) }
                    Button("Delete profile and all face data", role: .destructive) { confirmDelete = true }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle(profile.confirmedName)
            .confirmationDialog("Permanently delete this face profile?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { model.deleteProfile(profile) }
            }
            .fullScreenCover(isPresented: $verifyCamera) {
                CameraCapture(mode: .photo, front: true, onImage: { img in verifyResult = StationVerifier.verify(image: img, profileID: profile.id, model: model, context: "Profile test") }, onVideo: { _ in })
                    .ignoresSafeArea()
            }
        } else {
            Text("Profile deleted").foregroundStyle(.secondary)
        }
    }
}

/// Shared 1:1 verification used by the profile test and Safety Center check-in stations.
@MainActor
enum StationVerifier {
    static func verify(image: UIImage, profileID: UUID, model: AppModel, context: String) -> String {
        guard var profile = model.faceProfiles.first(where: { $0.id == profileID }), let person = model.person(profile.personID) else { return "Profile not found" }
        let consent = model.consentDecision(.stationVerification, for: person)
        guard let face = (try? FaceEngine.detectFaces(in: image))?.max(by: { $0.boundingBox.width < $1.boundingBox.width }) else {
            return "No face detected – try better lighting."
        }
        guard let e = try? FaceEngine.embedding(for: face.crop, settings: model.settings, modelsDirectory: model.modelsDirectory) else { return "Embedding failed" }
        let templates = model.templates(for: profileID)
        let result = FaceEngine.verifier(settings: model.settings).verify(probe: e.vector, against: templates, consent: consent)
        profile.verificationHistory.append(VerificationEvent(score: result.score, accepted: result.accepted, context: context))
        model.upsertProfile(profile)
        return (result.accepted ? "✅ Verified as \(person.fullName)" : "❌ Not verified") + " · score \(String(format: "%.2f", result.score)) · \(result.reason)"
    }
}
