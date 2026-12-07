import SwiftUI
import EarthwatchCore

enum EW {
    static let cyan = Color(red: 0.10, green: 0.85, blue: 1.0)
    static let red = Color(red: 0.95, green: 0.12, blue: 0.22)
    static let blue = Color(red: 0.12, green: 0.30, blue: 0.95)
    static let gold = Color(red: 1.0, green: 0.78, blue: 0.25)
    static let green = Color(red: 0.25, green: 0.95, blue: 0.55)
    static let background = Color(red: 0.02, green: 0.03, blue: 0.07)
    static let panel = Color.white.opacity(0.07)

    static func color(for status: SafetyStatus) -> Color {
        switch status {
        case .confirmed: return green
        case .awaiting: return gold
        case .outdated: return .orange
        case .unknown: return .gray
        case .deceased: return Color(red: 0.7, green: 0.6, blue: 1.0)
        case .cameraUnavailable: return red
        }
    }

    static func gradient(for app: EarthwatchAppID) -> LinearGradient {
        let colors: [Color]
        switch app {
        case .gps: colors = [red, blue]
        case .jarvis: colors = [cyan, Color(red: 0.0, green: 0.3, blue: 0.6)]
        case .faceMemory: colors = [Color.purple, Color(red: 0.25, green: 0.05, blue: 0.4)]
        case .liveCameras: colors = [Color.orange, red]
        case .satellites: colors = [Color(red: 0.0, green: 0.5, blue: 0.9), Color(red: 0.0, green: 0.1, blue: 0.3)]
        case .worldTreeDNA: colors = [green, Color(red: 0.0, green: 0.35, blue: 0.2)]
        case .familyFiles: colors = [gold, Color(red: 0.55, green: 0.3, blue: 0.0)]
        case .safetyCenter: colors = [Color(red: 0.95, green: 0.3, blue: 0.3), Color(red: 0.4, green: 0.0, blue: 0.1)]
        case .settings: colors = [Color.gray, Color(white: 0.2)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct GlassCard: ViewModifier {
    var padding: CGFloat = 14
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(.ultraThinMaterial.opacity(0.85), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(EW.cyan.opacity(0.18), lineWidth: 1))
    }
}

extension View {
    func ewCard(padding: CGFloat = 14) -> some View { modifier(GlassCard(padding: padding)) }
}

struct AppIconView: View {
    let app: EarthwatchAppID
    var size: CGFloat = 62
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(EW.gradient(for: app))
            .frame(width: size, height: size)
            .overlay(Image(systemName: app.symbol).font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(.white))
            .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).stroke(.white.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 6, y: 3)
    }
}

struct StatusPill: View {
    let status: SafetyStatus
    var body: some View {
        Label(status.rawValue, systemImage: status.symbol)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(EW.color(for: status).opacity(0.2), in: Capsule())
            .foregroundStyle(EW.color(for: status))
    }
}

struct SectionHeader: View {
    let title: String
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol) }
            Text(title.uppercased()).font(.caption.weight(.bold)).tracking(1.5)
            Spacer()
        }
        .foregroundStyle(EW.cyan)
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 40)).foregroundStyle(EW.cyan.opacity(0.7))
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(30)
        .frame(maxWidth: .infinity)
    }
}

/// Container used by every internal app: title bar with a home button.
struct AppScaffold<Content: View>: View {
    @EnvironmentObject var model: AppModel
    let app: EarthwatchAppID
    var trailing: AnyView? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { model.goHome() } label: {
                    Image(systemName: "chevron.left.circle.fill").font(.title2).foregroundStyle(EW.cyan)
                }
                .accessibilityLabel("Home")
                AppIconView(app: app, size: 28)
                Text(app.title).font(.headline).foregroundStyle(.white)
                Spacer()
                if let trailing { trailing }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.black.opacity(0.35))
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(EW.background.ignoresSafeArea())
    }
}
