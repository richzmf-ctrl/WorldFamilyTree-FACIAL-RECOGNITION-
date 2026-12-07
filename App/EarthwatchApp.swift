import SwiftUI
import EarthwatchCore

@main
struct EarthwatchApp: App {
    @StateObject private var model: AppModel
    @StateObject private var observatory: Observatory
    @StateObject private var voice = JarvisVoice()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let model = AppModel()
        AppModel.shared = model
        let obs = Observatory(model: model)
        ObservatoryHolder.shared = obs
        _model = StateObject(wrappedValue: model)
        _observatory = StateObject(wrappedValue: obs)
        Observatory.registerBackgroundTask()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(observatory)
                .environmentObject(voice)
                .preferredColorScheme(.dark)
                .tint(EW.cyan)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                observatory.startForegroundCycle()
            case .background:
                observatory.stopForegroundCycle()
                if model.settings.requireOwnerAuth { model.lock() }
                Observatory.scheduleBackgroundRefresh()
            default:
                break
            }
        }
    }
}
