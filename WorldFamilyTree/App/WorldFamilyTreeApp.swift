import SwiftUI

@main
struct WorldFamilyTreeApp: App {
    @StateObject private var store = TreeStore()
    @StateObject private var jarvis = JarvisEngine()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(jarvis)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: TreeStore
    @EnvironmentObject var jarvis: JarvisEngine
    @State private var tab = 0
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $tab) {
            TreeHomeView()
                .tabItem { Label("Tree", systemImage: "person.3.fill") }
                .tag(0)
            FaceScanView()
                .tabItem { Label("Face Scan", systemImage: "faceid") }
                .tag(1)
            JarvisView()
                .tabItem { Label("Jarvis", systemImage: "sparkles") }
                .tag(2)
            DNAView()
                .tabItem { Label("DNA", systemImage: "testtube.2") }
                .tag(3)
            MoreView()
                .tabItem { Label("More", systemImage: "ellipsis.circle") }
                .tag(4)
        }
        .onAppear { jarvis.autoStartIfNeeded(store: store) }
        .onChange(of: scenePhase) { phase in
            if phase == .active { jarvis.autoStartIfNeeded(store: store) }
        }
        .onOpenURL { url in
            store.prepareImport(from: url)
        }
        .sheet(item: $store.pendingImport) { pending in
            ImportReviewView(pending: pending)
        }
        .alert("Import problem", isPresented: Binding(
            get: { store.importError != nil },
            set: { if !$0 { store.importError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.importError ?? "")
        }
    }
}

extension View {
    func appDestinations() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .person(let id): PersonDetailView(personID: id)
            case .pedigree(let id): PedigreeView(rootID: id)
            case .dnaMatch(let id): DNAMatchDetailView(matchID: id)
            }
        }
    }
}
