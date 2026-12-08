import SwiftUI
import EarthwatchCore

enum HomeItem: Identifiable, Hashable {
    case app(EarthwatchAppID)
    case folder(String, [EarthwatchAppID])
    var id: String {
        switch self {
        case .app(let a): return a.rawValue
        case .folder(let n, _): return "folder-\(n)"
        }
    }
}

struct HomeScreenView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var observatory: Observatory
    @State private var query = ""
    @State private var openFolder: (name: String, apps: [EarthwatchAppID])?
    @FocusState private var searchFocused: Bool

    private var gridItems: [HomeItem] {
        let docked = Set(model.settings.dock)
        var items: [HomeItem] = EarthwatchAppID.allCases
            .filter { !docked.contains($0) && $0 != .liveCameras && $0 != .satellites }
            .map { .app($0) }
        items.append(.folder("Observatory", [.satellites, .liveCameras]))
        return items
    }

    var body: some View {
        VStack(spacing: 14) {
            searchBar
            if query.isEmpty {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 18) {
                        widgets
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 20) {
                            ForEach(gridItems) { item in
                                switch item {
                                case .app(let app):
                                    HomeIcon(app: app) { model.open(app) }
                                case .folder(let name, let apps):
                                    FolderIcon(name: name, apps: apps) {
                                        withAnimation(.spring) { openFolder = (name, apps) }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                    .padding(.top, 4)
                }
            } else {
                SearchResultsView(query: query) { query = ""; searchFocused = false }
            }
            Spacer(minLength: 0)
            dock
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .overlay {
            if let folder = openFolder {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { withAnimation { openFolder = nil } }
                    VStack(spacing: 14) {
                        Text(folder.name).font(.title2.weight(.semibold))
                        HStack(spacing: 22) {
                            ForEach(folder.apps) { app in
                                HomeIcon(app: app) { openFolder = nil; model.open(app) }
                            }
                        }
                    }
                    .padding(28)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 34))
                    .transition(.scale.combined(with: .opacity))
                }
            }
        }
    }

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search apps, family, or ask JARVIS", text: $query)
                .focused($searchFocused)
                .submitLabel(.search)
                .onSubmit {
                    guard !query.isEmpty else { return }
                    model.pendingJarvisQuery = query
                    query = ""
                    model.open(.jarvis)
                }
            if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.foregroundStyle(.secondary) }
            Button { model.showControlCenter = true } label: { Image(systemName: "switch.2") }
            Button { model.showNotificationCenter = true } label: {
                Image(systemName: model.notifications.isEmpty ? "bell" : "bell.badge.fill")
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var widgets: some View {
        HStack(spacing: 12) {
            // Observatory widget
            VStack(alignment: .leading, spacing: 6) {
                Label("OBSERVATORY", systemImage: "dot.radiowaves.left.and.right").font(.caption2.weight(.bold)).foregroundStyle(EW.cyan)
                Text(observatory.scheduler.countdownText(now: observatory.now)).font(.system(size: 34, weight: .light, design: .rounded).monospacedDigit())
                Text("Data: \(observatory.scheduler.freshness(now: observatory.now).rawValue)").font(.caption2)
                Text(observatory.connectionDescription).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                if observatory.isRefreshing { ProgressView().controlSize(.mini) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .ewCard(padding: 12)
            .onTapGesture { model.open(.safetyCenter) }

            // Family widget
            VStack(alignment: .leading, spacing: 6) {
                Label("FAMILY", systemImage: "person.3.fill").font(.caption2.weight(.bold)).foregroundStyle(EW.red)
                let living = model.tree.persons.values.filter { $0.status != .deceased }
                let counts = Dictionary(grouping: living, by: { model.safetyStatus(for: $0) }).mapValues(\.count)
                ForEach([SafetyStatus.confirmed, .awaiting, .outdated, .unknown], id: \.self) { s in
                    HStack(spacing: 4) {
                        Circle().fill(EW.color(for: s)).frame(width: 7, height: 7)
                        Text("\(counts[s] ?? 0) \(s == .confirmed ? "confirmed" : s == .awaiting ? "awaiting" : s == .outdated ? "outdated" : "unknown")").font(.caption2)
                    }
                }
                Text("\(model.tree.persons.count) in tree").font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .ewCard(padding: 12)
            .onTapGesture { model.open(.gps) }
        }
        .foregroundStyle(.white)
    }

    private var dock: some View {
        HStack {
            ForEach(model.settings.dock.prefix(4)) { app in
                Spacer()
                Button { model.open(app) } label: { AppIconView(app: app, size: 60) }
                    .accessibilityLabel(app.title)
                Spacer()
            }
        }
        .padding(.vertical, 14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .padding(.bottom, 6)
    }
}

struct HomeIcon: View {
    let app: EarthwatchAppID
    let action: () -> Void
    @State private var pressed = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                AppIconView(app: app)
                Text(app.title).font(.caption2).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(app.title)
    }
}

struct FolderIcon: View {
    let name: String
    let apps: [EarthwatchAppID]
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .frame(width: 62, height: 62)
                    .overlay(
                        LazyVGrid(columns: [GridItem(.fixed(22)), GridItem(.fixed(22))], spacing: 4) {
                            ForEach(apps) { AppIconView(app: $0, size: 22) }
                        }
                    )
                Text(name).font(.caption2).foregroundStyle(.white).lineLimit(1)
            }
        }
        .buttonStyle(PressScaleStyle())
    }
}

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct SearchResultsView: View {
    @EnvironmentObject var model: AppModel
    let query: String
    let dismiss: () -> Void

    var body: some View {
        let q = query.lowercased()
        let apps = EarthwatchAppID.allCases.filter { $0.title.lowercased().contains(q) || $0.aliases.contains { $0.contains(q) } }
        let people = model.tree.sortedPersons.filter { $0.fullName.lowercased().contains(q) || $0.previousSurnames.contains { $0.lowercased().contains(q) } }
        List {
            if !apps.isEmpty {
                Section("Apps") {
                    ForEach(apps) { app in
                        Button { dismiss(); model.open(app) } label: {
                            HStack { AppIconView(app: app, size: 30); Text(app.title) }
                        }
                    }
                }
            }
            if !people.isEmpty {
                Section("Family") {
                    ForEach(people.prefix(30)) { p in
                        Button { dismiss(); model.focusedPersonID = p.id; model.open(.familyFiles) } label: {
                            VStack(alignment: .leading) { Text(p.fullName); Text(p.lifespanText).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            Section("J.A.R.V.I.S.") {
                Button { model.pendingJarvisQuery = query; dismiss(); model.open(.jarvis) } label: {
                    Label("Ask JARVIS: \"\(query)\"", systemImage: "waveform")
                }
            }
        }
        .scrollContentBackground(.hidden)
    }
}
