import SwiftUI
import EarthwatchCore

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var observatory: Observatory

    var body: some View {
        ZStack {
            AnimatedWallpaper(style: model.settings.wallpaper, reduceMotion: model.settings.reduceMotion)

            if model.isLocked {
                LockScreenView()
                    .transition(.asymmetric(insertion: .opacity, removal: .move(edge: .top).combined(with: .opacity)))
            } else {
                HomeScreenView()
                    .transition(.opacity)
                    .scaleEffect(model.openApp == nil ? 1 : 0.92)
                    .blur(radius: model.openApp == nil ? 0 : 8)

                if let app = model.openApp {
                    AppHost(app: app)
                        .id(app)
                        .transition(.asymmetric(insertion: .scale(scale: 0.3).combined(with: .opacity),
                                                removal: .scale(scale: 0.5).combined(with: .opacity)))
                        .zIndex(2)
                }

                EdgeGestureLayer().zIndex(3)

                if model.showNotificationCenter {
                    NotificationCenterView().transition(.move(edge: .top)).zIndex(4)
                }
                if model.showControlCenter {
                    ControlCenterView().transition(.move(edge: .top).combined(with: .opacity)).zIndex(4)
                }
                if model.showAppSwitcher {
                    AppSwitcherView().transition(.opacity).zIndex(5)
                }
            }
            if let error = model.storageError {
                VStack {
                    Text(error).font(.caption).padding(8).background(EW.red.opacity(0.85), in: Capsule())
                        .onTapGesture { model.storageError = nil }
                    Spacer()
                }.zIndex(10)
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: model.isLocked)
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: model.openApp)
        .animation(.easeInOut(duration: 0.25), value: model.showNotificationCenter)
        .animation(.easeInOut(duration: 0.25), value: model.showControlCenter)
        .animation(.easeInOut(duration: 0.25), value: model.showAppSwitcher)
        .onAppear {
            if !model.settings.requireOwnerAuth { model.isLocked = false }
            if model.settings.notificationsEnabled { LocalNotifier.requestAuthorization() }
        }
    }
}

/// Hosts an internal app plus the virtual home indicator (swipe up = home, long swipe = app switcher).
struct AppHost: View {
    @EnvironmentObject var model: AppModel
    let app: EarthwatchAppID
    @State private var drag: CGFloat = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch app {
                case .gps: GPSAppView()
                case .jarvis: JarvisAppView()
                case .faceMemory: FaceMemoryAppView()
                case .liveCameras: LiveCamerasAppView()
                case .satellites: SatellitesAppView()
                case .worldTreeDNA: WorldTreeDNAAppView()
                case .familyFiles: FamilyFilesAppView()
                case .safetyCenter: SafetyCenterAppView()
                case .settings: SettingsAppView()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: drag < 0 ? 36 : 0, style: .continuous))
            .scaleEffect(1 + max(-0.25, drag / 1200))
            .offset(y: min(0, drag / 3))

            Capsule()
                .fill(.white.opacity(0.75))
                .frame(width: 120, height: 5)
                .padding(.vertical, 10).padding(.horizontal, 40)
                .contentShape(Rectangle())
                .padding(.bottom, 18)
                .gesture(DragGesture(minimumDistance: 8)
                    .onChanged { drag = min(0, $0.translation.height) }
                    .onEnded { v in
                        if v.translation.height < -220 { model.showAppSwitcher = true; model.openApp = nil }
                        else if v.translation.height < -50 { model.goHome() }
                        withAnimation(.spring) { drag = 0 }
                    })
                .accessibilityLabel("Home indicator. Swipe up to go home.")
        }
    }
}

/// Pull down from the top-left for Notification Center, from the top-right for Control Center.
struct EdgeGestureLayer: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack {
            HStack(spacing: 0) {
                Color.clear.frame(height: 48).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 15).onEnded { v in
                        if v.translation.height > 40 { model.showNotificationCenter = true }
                    })
                Color.clear.frame(height: 48).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 15).onEnded { v in
                        if v.translation.height > 40 { model.showControlCenter = true }
                    })
            }
            Spacer()
        }
        .ignoresSafeArea()
    }
}
