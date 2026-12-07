import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import CoreTransferable
import AVFoundation

struct MovieFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return MovieFile(url: dest)
        }
    }
}

struct FaceScanView: View {
    @EnvironmentObject var store: TreeStore
    @EnvironmentObject var jarvis: JarvisEngine
    @State private var pickerItem: PhotosPickerItem?
    @State private var faces: [DetectedFace] = []
    @State private var sourceImage: UIImage?
    @State private var processing = false
    @State private var message: String?
    @State private var showCamera = false
    @State private var showLive = false
    @State private var tagging: DetectedFace?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    PhotosPicker(selection: $pickerItem, matching: .any(of: [.images, .videos])) {
                        Label("Upload a photo or video", systemImage: "photo.on.rectangle.angled")
                    }
                    Button { showCamera = true } label: {
                        Label("Take a photo or video", systemImage: "camera")
                    }
                    Button { showLive = true } label: {
                        Label("Live face scan (real-time %)", systemImage: "viewfinder")
                    }
                } header: {
                    Text("Find relatives in photos")
                } footer: {
                    Text("Engine: \(FaceEngine.engineName). Every face is detected and encoded on your device, then compared with relatives you've tagged in your tree (\(store.taggedPeopleCount) so far). A distance ≤ 0.6 means the same person. Tag a face once and that relative is recognized in future photos, videos and the live camera. Nothing is uploaded.")
                }

                if processing {
                    HStack {
                        ProgressView()
                        Text("Scanning every face…").foregroundColor(.secondary)
                    }
                }
                if let message {
                    Text(message).foregroundColor(.secondary)
                }
                if let sourceImage {
                    Section {
                        Image(uiImage: sourceImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 240)
                            .frame(maxWidth: .infinity)
                    }
                }
                if !faces.isEmpty {
                    Section("\(faces.count) face\(faces.count == 1 ? "" : "s") found") {
                        ForEach(faces) { face in
                            FaceResultRow(face: face) { tagging = face }
                        }
                    }
                }
            }
            .navigationTitle("Face Scan")
            .onAppear { store.upgradeFaceEncodings() }
            .onChange(of: pickerItem) { item in
                guard let item else { return }
                Task { await load(item) }
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker(onPick: { result in
                    switch result {
                    case .image(let img): Task { await process(image: img) }
                    case .video(let url): Task { await process(videoURL: url) }
                    }
                }, onClose: { showCamera = false })
                .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $showLive) {
                LiveScanView()
            }
            .sheet(item: $tagging) { face in
                TagFaceView(face: face) { personID in
                    if let i = faces.firstIndex(where: { $0.id == face.id }) {
                        faces[i].match = FaceMatch(personID: personID, confidence: 100)
                    }
                }
            }
            .appDestinations()
        }
    }

    @MainActor
    private func load(_ item: PhotosPickerItem) async {
        processing = true
        message = nil
        let isVideo = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
        if isVideo, let movie = try? await item.loadTransferable(type: MovieFile.self) {
            await process(videoURL: movie.url)
        } else if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) {
            await process(image: img)
        } else {
            processing = false
            message = "Couldn't load that item."
        }
        pickerItem = nil
    }

    @MainActor
    private func process(image: UIImage) async {
        processing = true
        faces = []
        sourceImage = image
        let samples = store.data.faces
        let result = await Task.detached(priority: .userInitiated) { () -> [DetectedFace] in
            let known = FaceEngine.prepare(samples)
            return FaceEngine.detectFaces(in: image).map { f in
                var face = f
                face.match = FaceEngine.bestMatch(f, known: known)
                return face
            }
        }.value
        faces = result
        processing = false
        message = result.isEmpty ? "No faces detected. Try a clearer, front-facing photo." : nil
    }

    @MainActor
    private func process(videoURL: URL) async {
        processing = true
        faces = []
        sourceImage = nil
        let samples = store.data.faces
        let result = await Task.detached(priority: .userInitiated) { () -> [DetectedFace] in
            let known = FaceEngine.prepare(samples)
            return FaceEngine.detectFaces(inVideo: videoURL).map { f in
                var face = f
                face.match = FaceEngine.bestMatch(f, known: known)
                return face
            }
        }.value
        sourceImage = FaceEngine.frames(from: videoURL, maxFrames: 1).first
        faces = result
        processing = false
        message = result.isEmpty ? "No faces detected in that video." : "Scanned video frames — \(result.count) different faces."
    }
}

struct FaceResultRow: View {
    @EnvironmentObject var store: TreeStore
    let face: DetectedFace
    let onTag: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(uiImage: face.crop)
                .resizable()
                .scaledToFill()
                .frame(width: 68, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                if let m = face.match, m.confidence >= 50, let p = store.person(m.personID) {
                    NavigationLink(value: Route.person(p.id)) {
                        Text(p.fullName).font(.headline)
                    }
                    ConfidenceBar(value: m.confidence)
                    if let d = m.distance {
                        Text(String(format: "face distance %.2f · %@", d, d <= FaceEngine.tolerance ? "match" : "no match"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    if let rel = store.relationshipLabel(to: p.id) {
                        Text(rel).font(.caption).foregroundColor(.accentColor)
                    }
                } else {
                    Text("Unknown face").font(.headline)
                    Text(store.data.faces.isEmpty ? "Tag it to start recognizing relatives" : "No match among tagged relatives")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button(face.match == nil ? "Tag" : "Tag / fix", action: onTag)
                .buttonStyle(.bordered)
                .font(.caption)
        }
    }
}

struct TagFaceView: View {
    @EnvironmentObject var store: TreeStore
    @EnvironmentObject var jarvis: JarvisEngine
    @Environment(\.dismiss) private var dismiss
    let face: DetectedFace
    var onTagged: (UUID) -> Void
    @State private var search = ""
    @State private var showNew = false
    @State private var research = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Spacer()
                        Image(uiImage: face.crop)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 140, height: 140)
                            .clipShape(RoundedRectangle(cornerRadius: 20))
                        Spacer()
                    }
                    Toggle("Have Jarvis research this person", isOn: $research)
                }
                if let m = face.match, let p = store.person(m.personID) {
                    Section("Suggested match") {
                        Button { tag(p.id) } label: {
                            HStack {
                                PersonRow(person: p)
                                Spacer()
                                Text("\(m.confidence)%").bold().foregroundColor(.green)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                Section {
                    Button { showNew = true } label: {
                        Label("This is someone new — add to tree", systemImage: "person.badge.plus")
                    }
                }
                Section("Who is this?") {
                    ForEach(store.search(search).prefix(300)) { p in
                        Button { tag(p.id) } label: { PersonRow(person: p) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .searchable(text: $search, prompt: "Search your tree")
            .navigationTitle("Tag face")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .sheet(isPresented: $showNew) {
                PersonEditView(person: Person(), isNew: true) { id in
                    tag(id)
                }
            }
        }
    }

    private func tag(_ personID: UUID) {
        store.addFace(personID: personID, image: face.crop, featurePrint: face.featurePrint, revision: face.revision, encoding: face.encoding)
        onTagged(personID)
        if research { jarvis.start(store: store, focus: [personID]) }
        dismiss()
    }
}

struct LiveScanView: View {
    @EnvironmentObject var store: TreeStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var scanner = LiveFaceScanner()

    var body: some View {
        ZStack {
            CameraPreview(session: scanner.session)
                .ignoresSafeArea()
            GeometryReader { geo in
                ForEach(scanner.faces) { face in
                    faceOverlay(face, in: geo.size)
                }
            }
            .ignoresSafeArea()
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.largeTitle)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.black.opacity(0.5))
                    }
                    .padding()
                }
                Spacer()
                Text(store.data.faces.isEmpty
                     ? "Tag relatives' faces from photos first — then Live Scan recognizes them in real time."
                     : "Recognizing \(store.taggedPeopleCount) tagged relatives · \(scanner.faces.count) face\(scanner.faces.count == 1 ? "" : "s") in view")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding()
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding()
            }
        }
        .onAppear { scanner.start(samples: store.data.faces) }
        .onDisappear { scanner.stop() }
        .alert("Camera access needed", isPresented: $scanner.permissionDenied) {
            Button("OK") { dismiss() }
        } message: {
            Text("Allow camera access in Settings to use Live Scan.")
        }
    }

    private func faceOverlay(_ face: LiveFaceScanner.LiveFace, in size: CGSize) -> some View {
        let r = viewRect(face.box, imageSize: scanner.imageSize, viewSize: size)
        let title = label(for: face)
        let color: Color = (face.match?.confidence ?? 0) >= 70 ? .green : ((face.match?.confidence ?? 0) >= 50 ? .yellow : .white)
        return ZStack {
            RoundedRectangle(cornerRadius: 10)
                .stroke(color, lineWidth: 3)
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
            Text(title)
                .font(.caption.bold())
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.65))
                .foregroundColor(color)
                .cornerRadius(6)
                .position(x: r.midX, y: max(14, r.minY - 14))
        }
    }

    private func label(for face: LiveFaceScanner.LiveFace) -> String {
        guard let m = face.match, m.confidence >= 50, let p = store.person(m.personID) else { return "Unknown" }
        return "\(p.fullName) · \(m.confidence)%"
    }

    private func viewRect(_ box: CGRect, imageSize: CGSize, viewSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = max(viewSize.width / imageSize.width, viewSize.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        let ox = (viewSize.width - w) / 2
        let oy = (viewSize.height - h) / 2
        return CGRect(x: ox + box.minX * w, y: oy + (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    enum Result {
        case image(UIImage)
        case video(URL)
    }

    var onPick: (Result) -> Void
    var onClose: () -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoMaximumDuration = 30
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker

        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let url = info[.mediaURL] as? URL {
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
                let finalURL = (try? FileManager.default.copyItem(at: url, to: dest)) != nil ? dest : url
                parent.onPick(.video(finalURL))
            } else if let img = info[.originalImage] as? UIImage {
                parent.onPick(.image(img))
            }
            parent.onClose()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onClose()
        }
    }
}
