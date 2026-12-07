import SwiftUI
import MapKit
import CoreLocation
import EarthwatchCore

/// One-shot location for the OWNER's own check-in only.
final class OwnerLocationFetcher: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var coordinate: CLLocationCoordinate2D?
    @Published var error: String?
    private let manager = CLLocationManager()

    func request() {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.requestWhenInUseAuthorization()
        manager.requestLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        DispatchQueue.main.async { self.coordinate = locations.last?.coordinate }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        DispatchQueue.main.async { self.error = error.localizedDescription }
    }
}

struct SafetyCenterAppView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var observatory: Observatory
    @State private var tab = 0
    @State private var checkInFor: Person?
    @State private var showStation = false

    var body: some View {
        AppScaffold(app: .safetyCenter) {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text("Family").tag(0); Text("Station").tag(1); Text("Consent").tag(2); Text("Observatory").tag(3)
                }
                .pickerStyle(.segmented).padding(10)
                switch tab {
                case 0: family
                case 1: CheckInStationView()
                case 2: ConsentManagerView()
                default: ObservatoryStatusView()
                }
            }
        }
        .sheet(item: $checkInFor) { RecordCheckInSheet(person: $0) }
    }

    private var family: some View {
        List {
            Section {
                Text("Locations here come only from check-ins your relatives choose to share (or your own). No phone tracking, Find My, Family Sharing or wearables are used, and nothing is inferred between check-ins.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let living = model.tree.sortedPersons.filter { $0.status != .deceased }
            ForEach(living) { p in
                let status = model.safetyStatus(for: p, now: observatory.now)
                let last = model.latestCheckIn(for: p.id)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(p.fullName + (p.isOwner ? " (you)" : "")).font(.headline)
                        Spacer()
                        StatusPill(status: status)
                    }
                    if let last {
                        Text("\(last.placeName) · \(SafetyStatusPolicy.ageDescription(last.timestamp, now: observatory.now)) · \(last.method.rawValue)")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Verified \(last.timestamp.formatted(date: .abbreviated, time: .standard))").font(.caption2).foregroundStyle(.secondary)
                    }
                    if let e = p.emergencyNotes { Label(e, systemImage: "cross.case.fill").font(.caption2).foregroundStyle(EW.red) }
                    let nearby = hazardsNear(last)
                    if !nearby.isEmpty {
                        Label("\(nearby.count) hazard(s) within 150 km of last check-in: \(nearby.prefix(2).map(\.title).joined(separator: "; "))", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2).foregroundStyle(.orange)
                    }
                    HStack {
                        Button("Record check-in") { checkInFor = p }.buttonStyle(.borderedProminent)
                        if !p.isOwner {
                            ShareLink(item: "Hi \(p.givenName), could you send me a quick check-in (where you are and that you're OK)? – sent from my private family safety app",
                                      label: { Text("Request") })
                                .buttonStyle(.bordered)
                                .simultaneousGesture(TapGesture().onEnded { model.requestCheckIn(for: p.id) })
                        }
                    }
                    .font(.caption)
                }
                .padding(.vertical, 4)
            }
            let deceasedCount = model.tree.persons.values.filter { $0.status == .deceased }.count
            if deceasedCount > 0 {
                Section { Label("\(deceasedCount) deceased relatives — historical records only (see GPS → Historical)", systemImage: SafetyStatus.deceased.symbol).font(.caption) }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func hazardsNear(_ c: CheckIn?) -> [HazardEvent] {
        guard let c, let lat = c.latitude, let lon = c.longitude else { return [] }
        let here = CLLocation(latitude: lat, longitude: lon)
        return observatory.hazards.filter { h in
            guard let hl = h.latitude, let ho = h.longitude else { return false }
            return here.distance(from: CLLocation(latitude: hl, longitude: ho)) < 150_000
        }
    }
}

struct RecordCheckInSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let person: Person
    @StateObject private var location = OwnerLocationFetcher()
    @State private var method: CheckInMethod = .sharedByRelative
    @State private var place = ""
    @State private var coordinate: CLLocationCoordinate2D?
    @State private var note = ""
    @State private var confirmed = false
    @State private var camera: MapCameraPosition = .automatic

    var body: some View {
        NavigationStack {
            Form {
                Section("Who") { Text(person.fullName) }
                Section("How was it shared?") {
                    Picker("Method", selection: $method) {
                        ForEach(CheckInMethod.allCases.filter { $0 != .verifiedStation && (person.isOwner || $0 != .ownerSelf) }, id: \.self) { Text($0.rawValue) }
                    }
                    if !person.isOwner {
                        Toggle("\(person.givenName) voluntarily shared this check-in with me", isOn: $confirmed)
                    }
                }
                Section("Where") {
                    TextField("Place name (e.g. Home, School, Grandma's house)", text: $place)
                    if person.isOwner && method == .ownerSelf {
                        Button("Use my current location") { location.request() }
                        if let e = location.error { Text(e).font(.caption).foregroundStyle(EW.red) }
                    }
                    MapReader { proxy in
                        Map(position: $camera) {
                            if let coordinate { Marker(place.isEmpty ? "Check-in" : place, coordinate: coordinate).tint(EW.green) }
                        }
                        .mapStyle(.hybrid)
                        .onTapGesture { pt in if let c = proxy.convert(pt, from: .local) { coordinate = c } }
                    }
                    .frame(height: 220)
                    Text(coordinate.map { String(format: "%.5f, %.5f", $0.latitude, $0.longitude) } ?? "Tap the map to place the shared location (optional).")
                        .font(.caption2).foregroundStyle(.secondary)
                    TextField("Note", text: $note)
                }
            }
            .navigationTitle("Record check-in")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        model.addCheckIn(CheckIn(personID: person.id, latitude: coordinate?.latitude, longitude: coordinate?.longitude,
                                                 placeName: place.isEmpty ? "Unspecified" : place, method: method, note: note))
                        dismiss()
                    }
                    .disabled(!(person.isOwner || confirmed))
                }
            }
            .onAppear { if person.isOwner { method = .ownerSelf } }
            .onChange(of: location.coordinate?.latitude) { _, _ in
                if let c = location.coordinate {
                    coordinate = c
                    camera = .region(MKCoordinateRegion(center: c, latitudinalMeters: 800, longitudinalMeters: 800))
                }
            }
        }
    }
}

struct CheckInStationView: View {
    @EnvironmentObject var model: AppModel
    @State private var personID: UUID?
    @State private var stationName = "Home check-in station"
    @State private var latText = ""
    @State private var lonText = ""
    @State private var camera = false
    @State private var result: String?

    var body: some View {
        Form {
            Section {
                Text("A private, voluntary check-in station: the relative looks at this iPhone and is compared ONE-TO-ONE with their own enrolled profile. Requires their check-in-station consent. Never used on strangers or camera feeds.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Station") {
                TextField("Station name", text: $stationName)
                HStack {
                    TextField("Latitude", text: $latText).keyboardType(.numbersAndPunctuation)
                    TextField("Longitude", text: $lonText).keyboardType(.numbersAndPunctuation)
                }
            }
            Section("Who is checking in?") {
                Picker("Person", selection: $personID) {
                    Text("Choose").tag(UUID?.none)
                    ForEach(model.faceProfiles) { prof in Text(prof.confirmedName).tag(UUID?.some(prof.id)) }
                }
                if let pid = personID, let prof = model.faceProfiles.first(where: { $0.id == pid }), let p = model.person(prof.personID) {
                    let consent = model.consentDecision(.stationVerification, for: p)
                    Text(consent == .allowed ? "Station consent: granted" : "Station consent: NOT granted – verification disabled")
                        .font(.caption).foregroundStyle(consent == .allowed ? EW.green : EW.red)
                    Text("\(model.templates(for: prof.id).count) template(s) enrolled with the active model").font(.caption2).foregroundStyle(.secondary)
                    Button("Start face verification") { camera = true }
                        .disabled(consent != .allowed || !CameraCapture.isAvailable)
                }
                if let result { Text(result).font(.callout) }
            }
        }
        .scrollContentBackground(.hidden)
        .fullScreenCover(isPresented: $camera) {
            CameraCapture(mode: .photo, front: true, onImage: { img in verify(img) }, onVideo: { _ in }).ignoresSafeArea()
        }
    }

    private func verify(_ image: UIImage) {
        guard let pid = personID, let prof = model.faceProfiles.first(where: { $0.id == pid }) else { return }
        let text = StationVerifier.verify(image: image, profileID: pid, model: model, context: stationName)
        result = text
        if text.hasPrefix("✅"), let updated = model.faceProfiles.first(where: { $0.id == pid }), let last = updated.verificationHistory.last {
            model.addCheckIn(CheckIn(personID: prof.personID, latitude: Double(latText), longitude: Double(lonText), placeName: stationName,
                                     method: .verifiedStation, faceVerificationScore: last.score))
        }
    }
}

struct ConsentManagerView: View {
    @EnvironmentObject var model: AppModel
    @State private var personID: UUID?
    @State private var scope: ConsentScope = .faceEnrollment
    @State private var grantor: ConsentGrantor = .personThemself
    @State private var note = ""

    var body: some View {
        Form {
            Section("Record consent") {
                PersonPicker(title: "Person", selection: $personID)
                Picker("Scope", selection: $scope) { ForEach(ConsentScope.allCases, id: \.self) { Text($0.rawValue) } }
                Picker("Given by", selection: $grantor) { ForEach(ConsentGrantor.allCases, id: \.self) { Text($0.rawValue) } }
                TextField("Note (how/when consent was given)", text: $note)
                Button("Record consent") {
                    guard let pid = personID else { return }
                    model.grantConsent(ConsentRecord(personID: pid, scope: scope, grantor: grantor, note: note))
                    note = ""
                }
                .disabled(personID == nil)
            }
            Section("Active & past consent") {
                if model.consents.isEmpty { Text("No consent records").foregroundStyle(.secondary) }
                ForEach(model.consents.sorted { $0.grantedAt > $1.grantedAt }) { c in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(model.person(c.personID)?.fullName ?? "?") · \(c.scope.rawValue)").font(.subheadline)
                        Text("\(c.grantor.rawValue) · \(c.grantedAt.formatted(date: .abbreviated, time: .omitted))" + (c.revokedAt.map { " · revoked \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""))
                            .font(.caption2).foregroundStyle(c.isActive ? EW.green : .secondary)
                    }
                    .swipeActions {
                        if c.isActive { Button("Revoke", role: .destructive) { model.revokeConsent(c) } }
                    }
                }
            }
            Section {
                Text("Revoking face-enrollment consent immediately deletes that person's biometric templates.").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
    }
}

struct ObservatoryStatusView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var observatory: Observatory

    var body: some View {
        List {
            Section("Five-minute refresh") {
                LabeledContent("Next refresh", value: observatory.scheduler.countdownText(now: observatory.now))
                LabeledContent("Data freshness", value: observatory.scheduler.freshness(now: observatory.now).rawValue)
                LabeledContent("Last successful", value: observatory.scheduler.lastSuccessfulRefresh.map { SafetyStatusPolicy.ageDescription($0, now: observatory.now) } ?? "never")
                LabeledContent("Policy", value: observatory.lastDecisionText)
                LabeledContent("Connection", value: observatory.connectionDescription)
                Button("Refresh now") { Task { await observatory.refresh(trigger: .manual) } }.disabled(observatory.isRefreshing)
            }
            Section("Background refresh – honest status") {
                Text("iOS decides if and when background refresh runs. EARTHWATCH requests one every ~5 minutes, but iOS typically runs it far less often (or not at all in Low Power Mode or after the app is force-quit). Only refreshes that actually ran are listed.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Background runs recorded", value: "\(observatory.backgroundRuns.count)")
                if let last = observatory.backgroundRuns.first {
                    LabeledContent("Last background run", value: "\(last.finishedAt.formatted()) · \(last.outcome.label)")
                }
            }
            Section("Refresh log") {
                ForEach(observatory.log.prefix(60)) { e in
                    VStack(alignment: .leading) {
                        Text(e.outcome.label).font(.caption).foregroundStyle(e.outcome.didRefresh ? EW.green : .orange)
                        Text("\(e.finishedAt.formatted(date: .omitted, time: .standard)) · \(e.trigger.rawValue) · \(String(format: "%.1f s", e.finishedAt.timeIntervalSince(e.startedAt)))")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }
}
