import SwiftUI
import MapKit
import EarthwatchCore

struct SatellitesAppView: View {
    @EnvironmentObject var observatory: Observatory
    @State private var tab = 0
    @State private var layer: SatelliteLayer = .viirsTrueColor
    @State private var showFires = true
    @State private var date = Date().addingTimeInterval(-86400)
    @State private var globe = false

    var body: some View {
        AppScaffold(app: .satellites) {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text("Earth").tag(0); Text("GOES live disk").tag(1); Text("Events").tag(2)
                }
                .pickerStyle(.segmented).padding(10)
                switch tab {
                case 0: earth
                case 1: GOESView()
                default: events
                }
            }
        }
    }

    private var earth: some View {
        ZStack(alignment: .bottom) {
            GIBSMapView(layer: layer, overlayFires: showFires && !layer.isOverlay, date: SatelliteDate.string(for: date), globe: globe)
                .ignoresSafeArea(edges: .bottom)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Picker("Layer", selection: $layer) {
                        ForEach(SatelliteLayer.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Spacer()
                    Toggle("Fires", isOn: $showFires).toggleStyle(.button).font(.caption)
                    Toggle("Globe", isOn: $globe).toggleStyle(.button).font(.caption)
                }
                DatePicker("Capture date (UTC)", selection: $date, in: minimumDate...Date(), displayedComponents: .date).font(.caption)
                Group {
                    Text(globe ? "Globe view: Apple satellite imagery (dates vary by region)." :
                            "\(layer.title) · \(layer.resolution) · image date \(SatelliteDate.string(for: date)) UTC")
                    Text(layer.availability)
                    Text("Source: NASA GIBS (the imagery service behind NASA Worldview). Availability last check: " +
                         ((observatory.satelliteStatus[.viirsTrueColor] ?? false) ? "online" : "not confirmed"))
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(10)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 14))
            .padding(10)
            .padding(.bottom, 34)
        }
    }

    private var minimumDate: Date {
        var c = DateComponents()
        c.year = 2015; c.month = 11; c.day = 24
        return Calendar(identifier: .gregorian).date(from: c) ?? Date(timeIntervalSince1970: 0)
    }

    private var events: some View {
        List {
            Section {
                Text("Open natural events from NASA EONET and significant earthquakes from USGS, refreshed by the observatory every five minutes while the app is open.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let natural = observatory.hazards.filter { $0.kind != .weatherAlert }
            if natural.isEmpty { Text("No events loaded yet – pull to refresh or wait for the next cycle.").foregroundStyle(.secondary) }
            ForEach(natural) { h in
                VStack(alignment: .leading, spacing: 2) {
                    Text(h.title).font(.subheadline.weight(.semibold))
                    Text("\(h.kind.rawValue.capitalized) · \(h.source)\(h.severity.map { " · \($0)" } ?? "") · \(h.date?.formatted(date: .abbreviated, time: .shortened) ?? "date unknown")")
                        .font(.caption2).foregroundStyle(.secondary)
                    if let u = h.url, let url = URL(string: u) { Link("Details", destination: url).font(.caption2) }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .refreshable { await observatory.refresh(trigger: .manual) }
    }
}

/// MKMapView with NASA GIBS WMTS tile overlays.
struct GIBSMapView: UIViewRepresentable {
    let layer: SatelliteLayer
    let overlayFires: Bool
    let date: String
    let globe: Bool

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsCompass = true
        map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 20, longitude: -40), span: MKCoordinateSpan(latitudeDelta: 120, longitudeDelta: 160)), animated: false)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let key = "\(layer.rawValue)|\(overlayFires)|\(date)|\(globe)"
        guard context.coordinator.key != key else { return }
        context.coordinator.key = key
        map.removeOverlays(map.overlays)
        if globe {
            map.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .realistic)
            return
        }
        map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat)
        let base = MKTileOverlay(urlTemplate: PublicEndpoints.gibsTileTemplate(layer: layer, date: date))
        base.maximumZ = layer.maxZoom
        base.canReplaceMapContent = !layer.isOverlay
        map.addOverlay(base, level: .aboveLabels)
        if overlayFires {
            let fires = MKTileOverlay(urlTemplate: PublicEndpoints.gibsTileTemplate(layer: .fires, date: date))
            fires.maximumZ = SatelliteLayer.fires.maxZoom
            fires.canReplaceMapContent = false
            map.addOverlay(fires, level: .aboveLabels)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var key = ""
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tile = overlay as? MKTileOverlay { return MKTileOverlayRenderer(tileOverlay: tile) }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

/// NOAA GOES geostationary imagery with the server's capture timestamp.
struct GOESView: View {
    @State private var selected = GeostationaryImage.catalog[0]
    @State private var image: UIImage?
    @State private var lastModified: String?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Picker("Image", selection: $selected) {
                    ForEach(GeostationaryImage.catalog) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Color.black)
                    if let image { Image(uiImage: image).resizable().scaledToFit() }
                    if loading { ProgressView() }
                    if let error { Text(error).font(.caption).foregroundStyle(EW.red).padding() }
                }
                .aspectRatio(1, contentMode: .fit)
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Image timestamp (server)", value: lastModified ?? "—")
                    LabeledContent("Resolution", value: selected.resolution)
                    LabeledContent("Cadence", value: selected.cadence)
                    Text("Weather-scale imagery from 35,786 km. It cannot show individual people, vehicles or faces.").font(.caption2).foregroundStyle(.secondary)
                }
                .font(.caption)
                .ewCard()
                Button { Task { await load() } } label: { Label("Reload", systemImage: "arrow.clockwise") }.buttonStyle(.bordered)
            }
            .padding(12)
            .padding(.bottom, 40)
        }
        .task(id: selected) { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        error = nil
        guard let url = URL(string: selected.url) else { return }
        do {
            let (data, resp) = try await HTTP.get(url)
            image = UIImage(data: data)
            lastModified = resp.value(forHTTPHeaderField: "Last-Modified") ?? "Not provided by server"
        } catch {
            self.error = "Imagery unavailable: \(error.localizedDescription)"
        }
    }
}
