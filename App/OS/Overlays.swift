import SwiftUI
import EarthwatchCore

struct NotificationCenterView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Notification Center").font(.title2.weight(.bold))
                Spacer()
                if !model.notifications.isEmpty { Button("Clear") { model.notifications.removeAll() } }
            }
            if model.notifications.isEmpty {
                EmptyStateView(symbol: "bell.slash", title: "No notifications", message: "Observatory alerts, research results and check-ins appear here.")
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(model.notifications) { n in
                            Button { model.open(n.app) } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    AppIconView(app: n.app, size: 34)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack {
                                            Text(n.title).font(.subheadline.weight(.semibold))
                                            Spacer()
                                            Text(n.date, style: .relative).font(.caption2).foregroundStyle(.secondary)
                                        }
                                        Text(n.body).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                    }
                                }
                                .ewCard(padding: 10)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            Spacer()
            Capsule().fill(.white.opacity(0.6)).frame(width: 60, height: 5)
        }
        .padding()
        .background(.ultraThinMaterial)
        .foregroundStyle(.white)
        .gesture(DragGesture().onEnded { if $0.translation.height < -40 { model.showNotificationCenter = false } })
        .onTapGesture(count: 2) { model.showNotificationCenter = false }
    }
}

struct ControlCenterView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var observatory: Observatory

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.4).ignoresSafeArea().onTapGesture { model.showControlCenter = false }
            VStack(spacing: 14) {
                HStack {
                    Text("Control Center").font(.title3.weight(.bold))
                    Spacer()
                    Button { model.showControlCenter = false } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 12) {
                    ControlTile(symbol: "arrow.clockwise", title: "Refresh now", subtitle: observatory.isRefreshing ? "Running…" : observatory.scheduler.countdownText(now: observatory.now), on: observatory.isRefreshing) {
                        Task { await observatory.refresh(trigger: .manual) }
                    }
                    ControlTile(symbol: "theatermasks.fill", title: "Simulation", subtitle: model.simulationMode ? "Fictional data on" : "Off", on: model.simulationMode) {
                        model.simulationMode.toggle()
                    }
                    ControlTile(symbol: "airplane", title: "Offline mode", subtitle: model.settings.offlineMode ? "Network sources paused" : "Off", on: model.settings.offlineMode) {
                        model.settings.offlineMode.toggle()
                    }
                    ControlTile(symbol: "speaker.wave.2.fill", title: "JARVIS voice", subtitle: model.settings.jarvisSpeaks ? "On" : "Muted", on: model.settings.jarvisSpeaks) {
                        model.settings.jarvisSpeaks.toggle()
                    }
                    ControlTile(symbol: "figure.walk.motion", title: "Reduce motion", subtitle: model.settings.reduceMotion ? "On" : "Off", on: model.settings.reduceMotion) {
                        model.settings.reduceMotion.toggle()
                    }
                    ControlTile(symbol: "lock.fill", title: "Lock", subtitle: "Require \(OwnerAuthentication.biometryName)", on: false) {
                        model.showControlCenter = false
                        model.lock()
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Label(observatory.connectionDescription, systemImage: observatory.isOnline ? "wifi" : "wifi.slash")
                    Label("Thermal & battery policy: \(observatory.lastDecisionText)", systemImage: "thermometer.medium")
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .ewCard(padding: 10)
            }
            .padding()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30))
            .padding(.horizontal, 10)
        }
        .foregroundStyle(.white)
    }
}

struct ControlTile: View {
    let symbol: String
    let title: String
    let subtitle: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack {
                Image(systemName: symbol).font(.title3)
                    .frame(width: 40, height: 40)
                    .background(on ? EW.cyan : Color.white.opacity(0.15), in: Circle())
                    .foregroundStyle(on ? .black : .white)
                VStack(alignment: .leading) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(PressScaleStyle())
    }
}

struct AppSwitcherView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { model.showAppSwitcher = false }
            if model.recentApps.isEmpty {
                Text("No recent apps").foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(model.recentApps) { app in
                            VStack(spacing: 10) {
                                HStack { AppIconView(app: app, size: 26); Text(app.title).font(.subheadline) }
                                Button { model.open(app) } label: {
                                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                                        .fill(EW.gradient(for: app).opacity(0.35))
                                        .frame(width: 220, height: 420)
                                        .overlay(Image(systemName: app.symbol).font(.system(size: 70)).foregroundStyle(.white.opacity(0.7)))
                                        .overlay(RoundedRectangle(cornerRadius: 28).stroke(.white.opacity(0.2)))
                                }
                                .buttonStyle(.plain)
                                .gesture(DragGesture().onEnded { v in
                                    if v.translation.height < -80 { withAnimation { model.recentApps.removeAll { $0 == app } } }
                                })
                            }
                        }
                    }
                    .padding(.horizontal, 60)
                }
            }
            VStack { Spacer(); Text("Tap a card to switch · swipe a card up to close").font(.caption).foregroundStyle(.secondary).padding(.bottom, 30) }
        }
        .foregroundStyle(.white)
    }
}
