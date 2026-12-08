import SwiftUI
import UniformTypeIdentifiers
import EarthwatchCore

struct SettingsAppView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var observatory: Observatory
    @State private var installingModel = false
    @State private var modelMessage: String?
    @State private var models: [ModelManager.InstalledModel] = []
    @State private var confirmBiometricWipe = false
    @State private var confirmEraseAll = false

    var body: some View {
        AppScaffold(app: .settings) {
            NavigationStack {
                Form {
                    Section("Security") {
                        Toggle("Require \(OwnerAuthentication.biometryName) to unlock", isOn: $model.settings.requireOwnerAuth)
                        LabeledContent("Database", value: "SQLite · AES-256-GCM per record")
                        LabeledContent("Key storage", value: "iOS Keychain (this device only)")
                        LabeledContent("Media files", value: model.media.totalBytes.formatted(.byteCount(style: .file)) + " encrypted")
                        Button("Lock now") { model.lock() }
                    }
                    Section("Appearance") {
                        Picker("Animated wallpaper", selection: $model.settings.wallpaper) { ForEach(WallpaperStyle.allCases) { Text($0.rawValue).tag($0) } }
                        Toggle("Reduce motion", isOn: $model.settings.reduceMotion)
                        NavigationLink("Dock favorites (\(model.settings.dock.count)/4)") { DockEditor() }
                    }
                    Section("J.A.R.V.I.S.") {
                        Toggle("Spoken responses", isOn: $model.settings.jarvisSpeaks)
                        Button("Clear conversation history", role: .destructive) { model.clearChat() }
                        Text("JARVIS uses an on-device rule-based language engine plus Apple's on-device speech recognition. No cloud AI and no paid APIs.").font(.caption2).foregroundStyle(.secondary)
                    }
                    Section("Local AI models") {
                        LabeledContent("Face detection", value: "Apple Vision (built in)")
                        Picker("Face embedding model", selection: $model.settings.activeFaceModelID) {
                            Text("Apple Vision feature print (built in)").tag(String?.none)
                            ForEach(models) { Text($0.id).tag(String?.some($0.id)) }
                        }
                        Toggle("Euclidean metric (dlib / face_recognition models)", isOn: $model.settings.faceMetricEuclidean)
                            .onChange(of: model.settings.faceMetricEuclidean) { _, euclid in
                                model.settings.faceThreshold = euclid ? FaceVerifier.dlibDefault.threshold : FaceVerifier.cosineDefault.threshold
                            }
                        VStack(alignment: .leading) {
                            Text("Verification threshold: \(String(format: "%.2f", model.settings.faceThreshold)) \(model.settings.faceMetricEuclidean ? "(max distance)" : "(min similarity)")")
                            Slider(value: $model.settings.faceThreshold, in: model.settings.faceMetricEuclidean ? 0.3...0.9 : 0.5...0.99)
                        }
                        ForEach(models) { m in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.id).font(.subheadline)
                                Text("In: \(m.inputDescription)").font(.caption2)
                                Text("Out: \(m.outputDescription)").font(.caption2)
                                Text(m.sizeBytes.formatted(.byteCount(style: .file))).font(.caption2).foregroundStyle(.secondary)
                            }
                            .swipeActions { Button("Remove", role: .destructive) { ModelManager.remove(m.id, in: model.modelsDirectory); reloadModels() } }
                        }
                        Button { installingModel = true } label: { Label("Install Core ML model (.mlmodel / .mlpackage)", systemImage: "cpu") }
                        if let modelMessage { Text(modelMessage).font(.caption) }
                        Text("Changing the embedding model requires re-enrolling faces: templates are tied to the model that produced them.").font(.caption2).foregroundStyle(.secondary)
                        NavigationLink("Open-source face model evaluation") { FaceModelEvaluationView() }
                    }
                    Section("Observatory") {
                        Toggle("Request background refresh", isOn: $model.settings.backgroundRefreshEnabled)
                        Toggle("Local notifications", isOn: $model.settings.notificationsEnabled)
                            .onChange(of: model.settings.notificationsEnabled) { _, on in if on { LocalNotifier.requestAuthorization() } }
                        Toggle("Offline mode", isOn: $model.settings.offlineMode)
                        Stepper("Check-in counts as confirmed for \(Int(model.settings.freshWindowHours)) h", value: $model.settings.freshWindowHours, in: 1...72)
                        LabeledContent("Foreground cycle", value: "Every 300 s while open")
                    }
                    Section("Privacy & data") {
                        Button("Delete ALL face profiles and biometric templates", role: .destructive) { confirmBiometricWipe = true }
                        Button("Erase everything", role: .destructive) { confirmEraseAll = true }
                        Text("Living people are privatized in GEDCOM exports by default. Online research never runs for living people. Public camera feeds are never used for identification.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Section("About") {
                        LabeledContent("Version", value: "ZMF EARTHWATCH AI 0.3.0 (Family Intelligence)")
                        NavigationLink("Implementation status") { ImplementationStatusView() }
                        NavigationLink("Open-source licenses") { LicensesView() }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(EW.background)
                .navigationBarHidden(true)
            }
        }
        .onAppear(perform: reloadModels)
        .fileImporter(isPresented: $installingModel, allowedContentTypes: [UTType(filenameExtension: "mlmodel") ?? .data, UTType(filenameExtension: "mlpackage") ?? .package, .data, .package]) { result in
            guard case .success(let url) = result else { return }
            modelMessage = "Compiling on device…"
            Task {
                do {
                    let m = try await ModelManager.install(from: url, into: model.modelsDirectory)
                    modelMessage = "Installed \(m.id)"
                } catch {
                    modelMessage = "Install failed: \(error.localizedDescription)"
                }
                reloadModels()
            }
        }
        .confirmationDialog("Delete all biometric data? This cannot be undone.", isPresented: $confirmBiometricWipe, titleVisibility: .visible) {
            Button("Delete biometric data", role: .destructive) { model.deleteAllBiometricData() }
        }
        .confirmationDialog("Erase the entire encrypted database and media?", isPresented: $confirmEraseAll, titleVisibility: .visible) {
            Button("Erase everything", role: .destructive) { model.eraseEverything() }
        }
    }

    private func reloadModels() { models = ModelManager.list(in: model.modelsDirectory) }
}

struct DockEditor: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        List {
            Section("Choose up to four") {
                ForEach(EarthwatchAppID.allCases) { app in
                    Button {
                        if let i = model.settings.dock.firstIndex(of: app) { model.settings.dock.remove(at: i) }
                        else if model.settings.dock.count < 4 { model.settings.dock.append(app) }
                    } label: {
                        HStack {
                            AppIconView(app: app, size: 30)
                            Text(app.title)
                            Spacer()
                            if model.settings.dock.contains(app) { Image(systemName: "checkmark").foregroundStyle(EW.cyan) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Dock")
    }
}

struct FaceModelEvaluationView: View {
    var body: some View {
        List(FaceModelEvaluation.entries, id: \.project) { e in
            VStack(alignment: .leading, spacing: 4) {
                Text(e.project).font(.headline)
                Text("License: \(e.license)").font(.caption)
                Text("Runtime: \(e.runtime)").font(.caption)
                Text("On-device: \(e.onDeviceFeasibility)").font(.caption)
                Text("Decision: \(e.decision)").font(.caption).foregroundStyle(EW.cyan)
            }
            .padding(.vertical, 4)
        }
        .navigationTitle("Model evaluation")
    }
}

struct LicensesView: View {
    var body: some View {
        ScrollView {
            Text("""
            ZMF EARTHWATCH AI is free, open-source software released under the MIT License (see LICENSE in the repository).

            Algorithms and designs referenced:
            • ageitgey/face_recognition – MIT License
            • exadel-inc/CompreFace – Apache License 2.0
            • cmusatyalab/OpenFace – Apache License 2.0
            No third-party model weights are bundled. Models you install remain under their own licenses.

            Data sources:
            • NASA GIBS / Worldview imagery and NASA EONET – NASA open data
            • NOAA GOES imagery – U.S. Government public domain
            • USGS earthquake feeds – U.S. Government public domain
            • NWS alerts – U.S. Government public domain
            • WikiTree API – used under WikiTree's API terms (public, deceased profiles only)
            • Internet Archive & Library of Congress APIs – used under their terms
            • DNA reference ranges: Shared cM Project (Blaine T. Bettinger), approximations
            FamilySearch, Find a Grave and Ancestry are opened in your browser only; EARTHWATCH does not scrape them.
            """)
            .font(.caption)
            .padding()
        }
        .navigationTitle("Licenses")
    }
}

struct ImplementationStatusView: View {
    private let items: [(String, String, Bool)] = [
        ("EARTHWATCH OS shell", "Lock screen, Face ID, home grid, folder, widgets, dock, search, notification center, control center, app switcher, animated wallpapers and transitions", true),
        ("GPS", "2D/3D maps, satellite/hybrid styles, check-ins, cameras, hazards, historical places, 5-min countdown, statuses, fictional simulation", true),
        ("J.A.R.V.I.S.", "On-device intents, voice in/out, 11-step research workflow, WikiTree/Internet Archive/LoC queries, review queue", true),
        ("Face Memory", "Photo/video capture & import, Vision detection, manual assignment, consent-gated templates, 1:1 verification, albums, deletion", true),
        ("Live Cameras", "HLS/snapshot/MJPEG, reconnect, diagnostics, motion detection, face redaction, multi-view, map, favorites", true),
        ("Satellites", "NASA GIBS layers with dates & resolution, GOES disks with timestamps, EONET/USGS events, globe view", true),
        ("WorldTreeDNA", "GEDCOM import/export, tree, relationships, duplicates, conflicts, DNA, sources, timeline, famous-relative leads", true),
        ("Family Files", "Per-person archives, documents, notes, citations, locations, check-ins, memorial timelines", true),
        ("Safety Center", "Voluntary check-ins, requests, face-verified station, consent ledger, emergency info, refresh log", true),
        ("Local LLM chat", "JARVIS uses a deterministic on-device intent engine; installing a general on-device LLM is not yet supported", false),
        ("Bundled face-recognition weights", "No dlib/OpenFace weights are bundled; Vision feature prints are the default and are less accurate than a dedicated face model. Convert and install a Core ML model for best results", false),
        ("Guaranteed 5-min background refresh", "Impossible on iOS. Background refresh is requested and logged only when it actually runs", false),
        ("FamilySearch / Find a Grave / Ancestry APIs", "Require partner keys or prohibit automated access; opened in the browser instead", false),
        ("Bundled public camera catalog", "Not shipped to avoid presenting unverified URLs as live; add or import authorized feeds", false),
    ]

    var body: some View {
        List(items, id: \.0) { item in
            HStack(alignment: .top) {
                Image(systemName: item.2 ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(item.2 ? EW.green : EW.gold)
                VStack(alignment: .leading) {
                    Text(item.0).font(.subheadline.weight(.semibold))
                    Text(item.1).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Status")
    }
}
