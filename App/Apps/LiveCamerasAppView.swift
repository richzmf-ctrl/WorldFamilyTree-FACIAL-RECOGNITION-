import SwiftUI
import AVKit
import MapKit
import UniformTypeIdentifiers
import EarthwatchCore

struct LiveCamerasAppView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var observatory: Observatory
    @State private var tab = 0
    @State private var showAdd = false
    @State private var showImport = false
    @State private var fullScreen: CameraFeed?
    @State private var importMessage: String?

    var body: some View {
        AppScaffold(app: .liveCameras, trailing: AnyView(Button { showAdd = true } label: { Image(systemName: "plus.circle.fill").font(.title3) })) {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text("Browse").tag(0); Text("Map").tag(1); Text("Multi-view").tag(2)
                }
                .pickerStyle(.segmented).padding(10)
                Text("Public & authorized feeds only. Faces are automatically pixelated and never identified. Personal face verification is kept separate in Face Memory.")
                    .font(.caption2).foregroundStyle(.secondary).padding(.horizontal)
                switch tab {
                case 0: browse
                case 1: cameraMap
                default: multiView
                }
            }
        }
        .sheet(isPresented: $showAdd) { AddCameraSheet() }
        .fullScreenCover(item: $fullScreen) { CameraFullScreen(feed: $0) }
        .fileImporter(isPresented: $showImport, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            do {
                let feeds = try JSONDecoder().decode([CameraFeed].self, from: Data(contentsOf: url))
                let valid = feeds.filter { $0.validationError == nil }
                valid.forEach { model.upsertCamera($0) }
                importMessage = "Imported \(valid.count) of \(feeds.count) feeds (invalid or unauthorized entries skipped)."
            } catch { importMessage = "Import failed: \(error.localizedDescription)" }
        }
    }

    private var browse: some View {
        List {
            if let importMessage { Text(importMessage).font(.caption) }
            ForEach(CameraCategory.allCases, id: \.self) { cat in
                let feeds = model.cameras.filter { $0.category == cat }
                if !feeds.isEmpty {
                    Section(cat.rawValue) {
                        ForEach(feeds) { feed in
                            Button { fullScreen = feed } label: {
                                HStack {
                                    Image(systemName: feed.kind == .hls ? "play.rectangle.fill" : "photo.on.rectangle").foregroundStyle(EW.cyan)
                                    VStack(alignment: .leading) {
                                        Text(feed.name).font(.subheadline.weight(.semibold))
                                        Text("\(feed.provider) · \((observatory.cameraHealth[feed.id] ?? .unknown).rawValue)").font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if feed.isFavorite { Image(systemName: "star.fill").foregroundStyle(EW.gold) }
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) { model.deleteCamera(feed) } label: { Label("Delete", systemImage: "trash") }
                                Button { var f = feed; f.isFavorite.toggle(); model.upsertCamera(f) } label: { Label("Favorite", systemImage: "star") }.tint(EW.gold)
                            }
                        }
                    }
                }
            }
            Section {
                Button { showImport = true } label: { Label("Import camera catalog (JSON)", systemImage: "square.and.arrow.down") }
                Button { Task { await observatory.checkCameras() } } label: { Label("Check availability now", systemImage: "stethoscope") }
            } footer: {
                Text("EARTHWATCH ships without third-party camera URLs so nothing unverified is presented as live. Add official DOT, city, park, weather-station or your own authorized cameras.")
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var cameraMap: some View {
        Map {
            ForEach(model.cameras.filter { $0.latitude != nil && $0.longitude != nil }) { feed in
                Annotation(feed.name, coordinate: CLLocationCoordinate2D(latitude: feed.latitude!, longitude: feed.longitude!)) {
                    Button { fullScreen = feed } label: {
                        Image(systemName: "video.circle.fill").font(.title)
                            .foregroundStyle((observatory.cameraHealth[feed.id] ?? .unknown) == .offline ? EW.red : EW.cyan)
                    }
                }
            }
        }
        .mapStyle(.hybrid(elevation: .realistic))
    }

    private var multiView: some View {
        let favorites = Array(model.cameras.filter(\.isFavorite).prefix(4))
        return Group {
            if favorites.isEmpty {
                EmptyStateView(symbol: "square.grid.2x2", title: "No favorites", message: "Swipe a camera left in Browse and tap Favorite to add it to multi-view (up to 4).")
            } else {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                    ForEach(favorites) { feed in
                        CameraTile(feed: feed).frame(height: 200).onTapGesture { fullScreen = feed }
                    }
                }
                .padding(6)
                Spacer()
            }
        }
    }
}

struct CameraTile: View {
    let feed: CameraFeed
    @StateObject private var session: CameraSession
    init(feed: CameraFeed) {
        self.feed = feed
        _session = StateObject(wrappedValue: CameraSession(feed: feed))
    }
    var body: some View {
        CameraSurface(session: session)
            .overlay(alignment: .bottomLeading) {
                Text(feed.name).font(.caption2.weight(.bold)).padding(4).background(.black.opacity(0.6)).padding(4)
            }
            .onAppear { session.start() }
            .onDisappear { session.stop() }
    }
}

/// Renders a session's video or frames with redaction overlay and status.
struct CameraSurface: View {
    @ObservedObject var session: CameraSession
    var body: some View {
        ZStack {
            Color.black
            if let player = session.player {
                VideoPlayer(player: player)
                    .overlay(GeometryReader { geo in
                        ForEach(Array(session.faceBoxes.enumerated()), id: \.offset) { _, box in
                            Rectangle().fill(.ultraThinMaterial)
                                .frame(width: box.width * geo.size.width * 1.3, height: box.height * geo.size.height * 1.3)
                                .position(x: box.midX * geo.size.width, y: (1 - box.midY) * geo.size.height)
                        }
                    }.allowsHitTesting(false))
            } else if let frame = session.frame {
                Image(uiImage: frame).resizable().scaledToFit()
            }
            VStack {
                HStack {
                    statusBadge
                    Spacer()
                    if session.motionDetected {
                        Label("Motion", systemImage: "figure.walk").font(.caption2.weight(.bold)).padding(4).background(EW.gold, in: Capsule()).foregroundStyle(.black)
                    }
                }
                Spacer()
            }
            .padding(6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private var statusBadge: some View {
        switch session.state {
        case .live: Label("LIVE", systemImage: "dot.radiowaves.left.and.right").font(.caption2.weight(.heavy)).padding(4).background(EW.red, in: Capsule())
        case .connecting: Label("Connecting", systemImage: "hourglass").font(.caption2).padding(4).background(.black.opacity(0.6), in: Capsule())
        case .reconnecting(let a, let s): Text("Reconnecting #\(a) in \(s)s").font(.caption2).padding(4).background(.orange.opacity(0.8), in: Capsule())
        case .failed(let m): Label(m, systemImage: "video.slash").font(.caption2).padding(4).background(EW.red.opacity(0.8), in: Capsule())
        case .idle: EmptyView()
        }
    }
}

struct CameraFullScreen: View {
    @EnvironmentObject var model: AppModel
    let feed: CameraFeed
    @StateObject private var session: CameraSession
    @Environment(\.dismiss) private var dismiss
    @State private var redaction = true
    @State private var motion = true

    init(feed: CameraFeed) {
        self.feed = feed
        _session = StateObject(wrappedValue: CameraSession(feed: feed))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(feed.name).font(.headline).lineLimit(1)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
            }
            .padding()
            CameraSurface(session: session).frame(maxHeight: 360)
            List {
                Section("Controls") {
                    Toggle("Privacy redaction (pixelate faces)", isOn: $redaction)
                        .onChange(of: redaction) { _, v in session.redactionEnabled = v }
                        .disabled(feed.category != .privateAuthorized)
                    if feed.category != .privateAuthorized {
                        Text("Redaction is always on for public cameras.").font(.caption2).foregroundStyle(.secondary)
                    }
                    Toggle("Anonymous motion detection", isOn: $motion).onChange(of: motion) { _, v in session.motionEnabled = v }
                    LabeledContent("Motion level", value: String(format: "%.1f%%", session.motionLevel * 100))
                    LabeledContent("Faces redacted (last frame)", value: "\(session.redactedFaces)")
                    LabeledContent("Last frame", value: session.lastFrameAt.map { SafetyStatusPolicy.ageDescription($0) } ?? "—")
                    Button("Reconnect now") { session.start() }
                    Button("Run connection diagnostics") { Task { await session.runDiagnostics() } }
                }
                Section("Feed") {
                    LabeledContent("Provider", value: feed.provider)
                    LabeledContent("Authorization", value: feed.authorizationNote)
                    LabeledContent("Type", value: feed.kind.rawValue)
                    Text(feed.url).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Section("Diagnostics log") {
                    ForEach(session.diagnostics, id: \.self) { Text($0).font(.caption2.monospaced()) }
                }
            }
            .scrollContentBackground(.hidden)
        }
        .background(EW.background.ignoresSafeArea())
        .foregroundStyle(.white)
        .onAppear { session.redactionEnabled = true; session.start() }
        .onDisappear { session.stop() }
    }
}

struct AddCameraSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var feed = CameraFeed(name: "", category: .city, kind: .hls, url: "https://", provider: "", authorizationNote: "")
    @State private var lat = ""
    @State private var lon = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Camera") {
                    TextField("Name", text: $feed.name)
                    Picker("Category", selection: $feed.category) { ForEach(CameraCategory.allCases, id: \.self) { Text($0.rawValue) } }
                    Picker("Stream type", selection: $feed.kind) { ForEach(CameraStreamKind.allCases, id: \.self) { Text($0.rawValue) } }
                    TextField("Stream URL", text: $feed.url).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if feed.kind == .snapshot {
                        Stepper("Refresh every \(Int(feed.snapshotIntervalSeconds)) s", value: $feed.snapshotIntervalSeconds, in: 5...600, step: 5)
                    }
                }
                Section("Authorization") {
                    TextField("Provider / owner (e.g. State DOT)", text: $feed.provider)
                    TextField("Why you may view it (public feed, my own camera…)", text: $feed.authorizationNote)
                }
                Section("Location (optional)") {
                    TextField("Latitude", text: $lat).keyboardType(.numbersAndPunctuation)
                    TextField("Longitude", text: $lon).keyboardType(.numbersAndPunctuation)
                }
                if let e = feed.validationError { Text(e).foregroundStyle(EW.red).font(.caption) }
            }
            .navigationTitle("Add camera")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        feed.latitude = Double(lat)
                        feed.longitude = Double(lon)
                        model.upsertCamera(feed)
                        dismiss()
                    }
                    .disabled(feed.validationError != nil || feed.name.isEmpty)
                }
            }
        }
    }
}
