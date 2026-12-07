import SwiftUI
import MapKit
import Combine
import EarthwatchCore

struct MapPin: Identifiable {
    enum Kind { case checkIn(SafetyStatus), camera(CameraHealth), hazard(HazardEvent.Kind), historical, simulated }
    let id: String
    let title: String
    let subtitle: String
    let coordinate: CLLocationCoordinate2D
    let kind: Kind
}

enum GPSMapStyle: String, CaseIterable, Identifiable {
    case standard = "Map", hybrid = "Hybrid", imagery = "Satellite"
    var id: String { rawValue }
}

struct GPSAppView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var observatory: Observatory
    @State private var position: MapCameraPosition = .camera(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: 30, longitude: -40), distance: 25_000_000, heading: 0, pitch: 0))
    @State private var is3D = true
    @State private var style: GPSMapStyle = .hybrid
    @State private var showCheckIns = true
    @State private var showCameras = true
    @State private var showHazards = true
    @State private var showHistorical = true
    @State private var selectedPersonID: UUID?
    @State private var selectedPin: MapPin?
    @State private var sim = SimulationWorld(seed: 2026, count: 6)
    private let simTimer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        AppScaffold(app: .gps, trailing: AnyView(countdownBadge)) {
            ZStack(alignment: .top) {
                map
                SpiderHUDOverlay(simulation: model.simulationMode).allowsHitTesting(false)
                VStack(spacing: 8) {
                    if model.simulationMode { simulationBanner }
                    controls
                    Spacer()
                    if let pin = selectedPin { pinCard(pin) }
                    profileStrip
                }
                .padding(10)
            }
        }
        .onReceive(simTimer) { _ in
            if model.simulationMode { sim.step(dt: 0.5 * 40) }
        }
    }

    // MARK: Map

    private var mapStyle: MapStyle {
        let e: MapStyle.Elevation = is3D ? .realistic : .flat
        switch style {
        case .standard: return .standard(elevation: e, pointsOfInterest: .excludingAll)
        case .hybrid: return .hybrid(elevation: e, pointsOfInterest: .excludingAll)
        case .imagery: return .imagery(elevation: e)
        }
    }

    private var map: some View {
        Map(position: $position) {
            ForEach(pins) { pin in
                Annotation(pin.title, coordinate: pin.coordinate, anchor: .bottom) {
                    PinView(pin: pin, selected: selectedPin?.id == pin.id)
                        .onTapGesture { withAnimation { selectedPin = pin } }
                }
            }
        }
        .mapStyle(mapStyle)
        .mapControls {
            MapCompass()
            MapPitchToggle()
            MapScaleView()
        }
        .ignoresSafeArea(edges: .bottom)
    }

    private var pins: [MapPin] {
        if model.simulationMode {
            return sim.agents.map {
                MapPin(id: "sim-\($0.id)", title: $0.codename, subtitle: "FICTIONAL · synthetic movement",
                       coordinate: CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude), kind: .simulated)
            }
        }
        var out: [MapPin] = []
        let people = model.tree.persons.values.filter { selectedPersonID == nil || $0.id == selectedPersonID }
        if showCheckIns {
            for p in people where p.status != .deceased {
                guard let c = model.latestCheckIn(for: p.id), let lat = c.latitude, let lon = c.longitude else { continue }
                let status = model.safetyStatus(for: p, now: observatory.now)
                out.append(MapPin(id: "ci-\(c.id)", title: p.fullName,
                                  subtitle: "\(status.rawValue) · \(c.placeName) · verified \(SafetyStatusPolicy.ageDescription(c.timestamp, now: observatory.now)) via \(c.method.rawValue)",
                                  coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), kind: .checkIn(status)))
            }
        }
        if showHistorical {
            for p in people where p.status == .deceased {
                for e in p.events where e.hasCoordinate {
                    out.append(MapPin(id: "h-\(e.id)", title: p.fullName, subtitle: "\(e.type.rawValue.capitalized) \(e.date?.raw ?? "") · \(e.place ?? "") — historical record",
                                      coordinate: CLLocationCoordinate2D(latitude: e.latitude!, longitude: e.longitude!), kind: .historical))
                }
            }
        }
        if showCameras && selectedPersonID == nil {
            for cam in model.cameras {
                guard let lat = cam.latitude, let lon = cam.longitude else { continue }
                let health = observatory.cameraHealth[cam.id] ?? .unknown
                out.append(MapPin(id: "cam-\(cam.id)", title: cam.name, subtitle: "\(cam.category.rawValue) · \(health.rawValue)",
                                  coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), kind: .camera(health)))
            }
        }
        if showHazards && selectedPersonID == nil {
            for h in observatory.hazards.prefix(150) {
                guard let lat = h.latitude, let lon = h.longitude else { continue }
                out.append(MapPin(id: h.id, title: h.title, subtitle: "\(h.source) \(h.severity ?? "") · \(h.date.map { SafetyStatusPolicy.ageDescription($0, now: observatory.now) } ?? "")",
                                  coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), kind: .hazard(h.kind)))
            }
        }
        return out
    }

    // MARK: Overlays

    private var countdownBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: observatory.isRefreshing ? "arrow.triangle.2.circlepath" : "timer")
            Text(observatory.scheduler.countdownText(now: observatory.now)).monospacedDigit()
        }
        .font(.caption.weight(.bold))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(EW.red.opacity(0.3), in: Capsule())
        .foregroundStyle(.white)
    }

    private var simulationBanner: some View {
        Text(SimulationWorld.disclaimer)
            .font(.caption.weight(.heavy))
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(EW.gold.opacity(0.9), in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(.black)
    }

    private var controls: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Picker("Style", selection: $style) { ForEach(GPSMapStyle.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                Button { is3D.toggle(); applyPitch() } label: { Text(is3D ? "3D" : "2D").font(.caption.weight(.bold)).frame(width: 36, height: 30) }
                    .buttonStyle(.borderedProminent).tint(is3D ? EW.red : .gray)
                Button {
                    withAnimation { position = .camera(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: 25, longitude: -40), distance: 25_000_000, heading: 0, pitch: 0)) }
                } label: { Image(systemName: "globe").frame(width: 30, height: 30) }
                    .buttonStyle(.bordered)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    LayerChip(title: "Check-ins", symbol: "checkmark.seal", on: $showCheckIns)
                    LayerChip(title: "Cameras", symbol: "video", on: $showCameras)
                    LayerChip(title: "Hazards", symbol: "exclamationmark.triangle", on: $showHazards)
                    LayerChip(title: "Historical", symbol: "leaf", on: $showHistorical)
                    Button { model.simulationMode.toggle(); if model.simulationMode { focusSimulation() } } label: {
                        Label("Simulation", systemImage: "theatermasks").font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(model.simulationMode ? EW.gold.opacity(0.8) : Color.black.opacity(0.5), in: Capsule())
                    }
                    .foregroundStyle(.white)
                }
            }
            HStack {
                Text("Last refresh: \(observatory.log.first.map { SafetyStatusPolicy.ageDescription($0.finishedAt, now: observatory.now) + " · " + $0.outcome.label } ?? "never")")
                    .lineLimit(1)
                Spacer()
            }
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.8))
        }
        .padding(8)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
    }

    private func pinCard(_ pin: MapPin) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(pin.title).font(.headline)
                Text(pin.subtitle).font(.caption).foregroundStyle(.secondary)
                if case .checkIn = pin.kind {
                    Text("Position shown is the last voluntarily shared check-in. Movement between check-ins is never inferred.")
                        .font(.caption2).foregroundStyle(EW.gold)
                }
            }
            Spacer()
            Button { selectedPin = nil } label: { Image(systemName: "xmark.circle.fill") }
        }
        .ewCard(padding: 10)
    }

    private var profileStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { selectedPersonID = nil } label: {
                    Text("All").font(.caption.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 8)
                        .background(selectedPersonID == nil ? EW.cyan.opacity(0.35) : Color.black.opacity(0.5), in: Capsule())
                }
                ForEach(model.tree.sortedPersons.filter { $0.status != .deceased || selectedPersonID == $0.id }) { p in
                    let status = model.safetyStatus(for: p, now: observatory.now)
                    Button { select(p) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.fullName).font(.caption.weight(.semibold)).lineLimit(1)
                            HStack(spacing: 3) {
                                Circle().fill(EW.color(for: status)).frame(width: 6, height: 6)
                                Text(status.rawValue).font(.system(size: 9)).lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(selectedPersonID == p.id ? EW.cyan.opacity(0.35) : Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .foregroundStyle(.white)
        }
        .padding(.bottom, 44)
    }

    private func select(_ p: Person) {
        selectedPersonID = p.id
        if let c = model.latestCheckIn(for: p.id), let lat = c.latitude, let lon = c.longitude {
            withAnimation(.easeInOut(duration: 1.2)) {
                position = .camera(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), distance: 1500, heading: 0, pitch: is3D ? 60 : 0))
            }
        } else {
            selectedPin = MapPin(id: "none-\(p.id)", title: p.fullName, subtitle: "\(model.safetyStatus(for: p).rawValue). No location is shown without a voluntary check-in.",
                                 coordinate: CLLocationCoordinate2D(), kind: .checkIn(.unknown))
        }
    }

    private func applyPitch() {
        guard let cam = position.camera else { return }
        withAnimation { position = .camera(MapCamera(centerCoordinate: cam.centerCoordinate, distance: cam.distance, heading: cam.heading, pitch: is3D ? 60 : 0)) }
    }

    private func focusSimulation() {
        withAnimation(.easeInOut(duration: 1.5)) {
            position = .camera(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: sim.centerLatitude, longitude: sim.centerLongitude), distance: 9000, heading: 30, pitch: is3D ? 55 : 0))
        }
    }
}

struct LayerChip: View {
    let title: String
    let symbol: String
    @Binding var on: Bool
    var body: some View {
        Button { on.toggle() } label: {
            Label(title, systemImage: symbol).font(.caption2.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(on ? EW.blue.opacity(0.7) : Color.black.opacity(0.5), in: Capsule())
        }
        .foregroundStyle(.white)
    }
}

struct PinView: View {
    let pin: MapPin
    let selected: Bool
    private var style: (Color, String) {
            switch pin.kind {
            case .checkIn(let s): return (EW.color(for: s), "person.fill")
            case .camera(let h): return (h == .offline ? EW.red : EW.cyan, "video.fill")
            case .hazard(let k):
                switch k {
                case .earthquake: return (.orange, "waveform.path.ecg")
                case .wildfire: return (EW.red, "flame.fill")
                case .storm: return (.purple, "hurricane")
                case .flood: return (.blue, "drop.fill")
                case .volcano: return (EW.red, "mountain.2.fill")
                default: return (.yellow, "exclamationmark.triangle.fill")
                }
            case .historical: return (Color(red: 0.7, green: 0.6, blue: 1.0), "leaf.fill")
            case .simulated: return (EW.gold, "figure.run")
            }
    }

    var body: some View {
        let color = style.0
        let symbol = style.1
        return ZStack {
            Circle().fill(color.opacity(0.25)).frame(width: selected ? 46 : 34, height: selected ? 46 : 34)
            Circle().fill(color).frame(width: 24, height: 24)
            Image(systemName: symbol).font(.system(size: 12, weight: .bold)).foregroundStyle(.black)
        }
        .shadow(color: color, radius: selected ? 10 : 4)
    }
}

/// Futuristic red/blue web HUD drawn over the map.
struct SpiderHUDOverlay: View {
    var simulation: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, size in
                let corner: CGFloat = 28
                let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(12, 12, 1, 1), (size.width - 12, 12, -1, 1), (12, size.height - 12, 1, -1), (size.width - 12, size.height - 12, -1, -1)]
                for (x, y, dx, dy) in corners {
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: y + dy * corner)); p.addLine(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x + dx * corner, y: y))
                    g.stroke(p, with: .color(EW.red.opacity(0.9)), lineWidth: 2)
                }
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                for i in 0..<3 {
                    let r = (Double(i) * 70 + (t * 40).truncatingRemainder(dividingBy: 70)) + 20
                    g.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                             with: .color((simulation ? EW.gold : EW.blue).opacity(0.25 * (1 - r / 230))), lineWidth: 1)
                }
                var cross = Path()
                cross.move(to: CGPoint(x: c.x - 10, y: c.y)); cross.addLine(to: CGPoint(x: c.x + 10, y: c.y))
                cross.move(to: CGPoint(x: c.x, y: c.y - 10)); cross.addLine(to: CGPoint(x: c.x, y: c.y + 10))
                g.stroke(cross, with: .color(EW.red.opacity(0.7)), lineWidth: 1)
            }
        }
    }
}
