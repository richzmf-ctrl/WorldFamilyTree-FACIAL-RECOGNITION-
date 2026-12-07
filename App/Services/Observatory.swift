import Foundation
import UIKit
import Network
import BackgroundTasks
import UserNotifications
import EarthwatchCore

enum HTTP {
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 60
        c.waitsForConnectivity = false
        c.httpAdditionalHeaders = ["User-Agent": "ZMF-Earthwatch/0.3 (open-source family app; iOS)"]
        return URLSession(configuration: c)
    }()

    static func get(_ url: URL, method: String = "GET") async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = method
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<400).contains(http.statusCode) else { throw URLError(.badServerResponse, userInfo: ["status": http.statusCode]) }
        return (data, http)
    }
}

enum LocalNotifier {
    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func post(title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

/// 24/7 OBSERVATORY: five-minute foreground refresh, best-effort background refresh, honest logging.
@MainActor
final class Observatory: ObservableObject {
    static let backgroundTaskID = "com.zmf.earthwatch.refresh"

    @Published private(set) var scheduler = RefreshScheduler()
    @Published private(set) var log: [RefreshLogEntry] = []
    @Published private(set) var hazards: [HazardEvent] = []
    @Published private(set) var cameraHealth: [UUID: CameraHealth] = [:]
    @Published private(set) var satelliteStatus: [SatelliteLayer: Bool] = [:]
    @Published private(set) var isOnline = true
    @Published private(set) var connectionDescription = "Checking…"
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastDecisionText = "Not run yet"
    @Published var now = Date()

    private var timer: Timer?
    private let monitor = NWPathMonitor()
    private var previousStatuses: [UUID: SafetyStatus] = [:]
    weak var model: AppModel?

    init(model: AppModel?) {
        self.model = model
        if let store = model?.store, let entries = try? store.all(RefreshLogEntry.self, in: .refreshLog) {
            log = entries.sorted { $0.finishedAt > $1.finishedAt }
            if let lastOK = log.first(where: { $0.outcome.didRefresh }) { scheduler.record(lastOK) }
            if let latest = log.first, latest.id != log.first(where: { $0.outcome.didRefresh })?.id { scheduler.record(latest) }
        }
        UIDevice.current.isBatteryMonitoringEnabled = true
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.isOnline = path.status == .satisfied
                var parts: [String] = []
                if path.usesInterfaceType(.wifi) { parts.append("Wi-Fi") }
                if path.usesInterfaceType(.cellular) { parts.append("Cellular") }
                if path.usesInterfaceType(.wiredEthernet) { parts.append("Ethernet") }
                if path.isExpensive { parts.append("metered") }
                if path.isConstrained { parts.append("Low Data Mode") }
                self?.connectionDescription = path.status == .satisfied ? "Online · " + (parts.isEmpty ? "network" : parts.joined(separator: ", ")) : "Offline"
            }
        }
        monitor.start(queue: DispatchQueue(label: "earthwatch.network"))
    }

    // MARK: Foreground cycle

    func startForegroundCycle() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stopForegroundCycle() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        now = Date()
        if scheduler.isDue(now: now) && !isRefreshing {
            Task { await refresh(trigger: .foregroundTimer) }
        }
    }

    func conditions() -> DeviceConditions {
        let thermal: ThermalLevel
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = .nominal
        case .fair: thermal = .fair
        case .serious: thermal = .serious
        case .critical: thermal = .critical
        @unknown default: thermal = .fair
        }
        let level = UIDevice.current.batteryLevel
        let state = UIDevice.current.batteryState
        return DeviceConditions(thermal: thermal, batteryLevel: level < 0 ? nil : Double(level),
                                isCharging: state == .charging || state == .full,
                                lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                isOnline: isOnline && !(model?.settings.offlineMode ?? false))
    }

    @discardableResult
    func refresh(trigger: RefreshTrigger) async -> RefreshOutcome {
        guard !isRefreshing else { return .skipped("A refresh is already running") }
        isRefreshing = true
        defer { isRefreshing = false }
        let started = Date()
        let decision = RefreshPolicy.evaluate(conditions())
        var outcome: RefreshOutcome
        switch decision {
        case .postpone(let reason, let retry):
            lastDecisionText = reason
            // Local-only status evaluation still runs; network sources are not touched.
            evaluateFamilyStatuses()
            outcome = .skipped(reason)
            record(RefreshLogEntry(startedAt: started, finishedAt: Date(), trigger: trigger, outcome: outcome))
            scheduler.deferBy(retry)
            return outcome
        case .reduced(let reason):
            lastDecisionText = reason
            outcome = await performRefresh(lightweight: true)
        case .proceed:
            lastDecisionText = "Full refresh"
            outcome = await performRefresh(lightweight: false)
        }
        record(RefreshLogEntry(startedAt: started, finishedAt: Date(), trigger: trigger, outcome: outcome))
        return outcome
    }

    private func record(_ entry: RefreshLogEntry) {
        scheduler.record(entry)
        log.insert(entry, at: 0)
        if log.count > 500 { log.removeLast(log.count - 500) }
        try? model?.store?.put(entry, in: .refreshLog)
    }

    private func performRefresh(lightweight: Bool) async -> RefreshOutcome {
        var ok: [String] = []
        var failed: [String] = []

        // 1. Voluntary check-ins (local) → status transitions & notifications.
        evaluateFamilyStatuses()
        ok.append("Check-ins")

        // 2. Environmental alerts.
        var newHazards: [HazardEvent] = []
        async let quakes = fetch(PublicEndpoints.usgsSignificantDay, FeedParsers.usgsEarthquakes)
        async let eonet = fetch(PublicEndpoints.eonetOpen, FeedParsers.eonetEvents)
        async let nws = fetch(PublicEndpoints.nwsActive, FeedParsers.nwsAlerts, skip: lightweight)
        let results: [(String, Result<[HazardEvent], Error>)] = [("USGS earthquakes", await quakes), ("NASA EONET", await eonet), ("NWS alerts", await nws)]
        for (name, result) in results {
            switch result {
            case .success(let events): newHazards += events; if !(lightweight && name == "NWS alerts") { ok.append(name) }
            case .failure: failed.append(name)
            }
        }
        if !newHazards.isEmpty || failed.count < 3 {
            let previousIDs = Set(hazards.map(\.id))
            hazards = newHazards.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            let fresh = hazards.filter { !previousIDs.contains($0.id) && $0.kind != .weatherAlert }
            if !previousIDs.isEmpty, !fresh.isEmpty {
                model?.notify(.gps, "Environmental alerts", "\(fresh.count) new hazard event(s): \(fresh.prefix(2).map(\.title).joined(separator: "; "))", local: true)
            }
        }

        // 3. Camera availability and 4. satellite imagery availability (skipped in battery/thermal protection).
        if !lightweight {
            await checkCameras()
            ok.append("Camera availability")
            if await checkSatelliteAvailability() { ok.append("Satellite imagery") } else { failed.append("Satellite imagery") }
        }

        // 5. Connection status is maintained continuously by NWPathMonitor.
        ok.append("Connection status")
        if failed.isEmpty { return .succeeded(itemsUpdated: ok.count) }
        return .partial(succeeded: ok, failed: failed)
    }

    private func fetch(_ url: URL, _ parse: @escaping (Data) throws -> [HazardEvent], skip: Bool = false) async -> Result<[HazardEvent], Error> {
        if skip { return .success([]) }
        do {
            let (data, _) = try await HTTP.get(url)
            return .success(try parse(data))
        } catch {
            return .failure(error)
        }
    }

    func checkCameras() async {
        guard let cams = model?.cameras else { return }
        await withTaskGroup(of: (UUID, CameraHealth).self) { group in
            for cam in cams {
                group.addTask {
                    guard let url = URL(string: cam.url) else { return (cam.id, .offline) }
                    let start = Date()
                    do {
                        _ = try await HTTP.get(url, method: cam.kind == .mjpeg ? "HEAD" : "GET")
                        return (cam.id, Date().timeIntervalSince(start) > 5 ? .degraded : .online)
                    } catch {
                        return (cam.id, .offline)
                    }
                }
            }
            for await (id, health) in group { cameraHealth[id] = health }
        }
        let offline = cams.filter { cameraHealth[$0.id] == .offline && $0.isFavorite }
        if !offline.isEmpty { model?.notify(.liveCameras, "Camera unavailable", offline.map(\.name).joined(separator: ", ")) }
    }

    /// Requests one low-zoom GIBS tile per layer for the most recent complete UTC day.
    func checkSatelliteAvailability() async -> Bool {
        let date = SatelliteDate.latestComplete
        var anyOK = false
        for layer in [SatelliteLayer.viirsTrueColor, .modisTerraTrueColor] {
            let template = PublicEndpoints.gibsTileTemplate(layer: layer, date: date)
            let urlString = template.replacingOccurrences(of: "{z}", with: "1").replacingOccurrences(of: "{y}", with: "0").replacingOccurrences(of: "{x}", with: "0")
            if let url = URL(string: urlString), (try? await HTTP.get(url)) != nil {
                satelliteStatus[layer] = true
                anyOK = true
            } else {
                satelliteStatus[layer] = false
            }
        }
        return anyOK
    }

    func evaluateFamilyStatuses() {
        guard let model else { return }
        for p in model.tree.persons.values where p.status != .deceased {
            let s = model.safetyStatus(for: p)
            if let old = previousStatuses[p.id], old != s, s == .outdated {
                model.notify(.safetyCenter, "Check-in outdated", "\(p.fullName)'s last voluntary check-in is now older than \(Int(model.settings.freshWindowHours)) h.", local: true)
            }
            previousStatuses[p.id] = s
        }
    }

    // MARK: Background refresh (best effort — iOS decides when, or whether, it runs)

    nonisolated static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: backgroundTaskID, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            Task { @MainActor in
                scheduleBackgroundRefresh()
                guard let obs = ObservatoryHolder.shared else { task.setTaskCompleted(success: false); return }
                let work = Task { await obs.refresh(trigger: .backgroundTask) }
                task.expirationHandler = { work.cancel() }
                let outcome = await work.value
                task.setTaskCompleted(success: outcome.didRefresh)
            }
        }
    }

    static func scheduleBackgroundRefresh() {
        guard AppModel.shared?.settings.backgroundRefreshEnabled ?? true else { return }
        let req = BGAppRefreshTaskRequest(identifier: backgroundTaskID)
        req.earliestBeginDate = Date(timeIntervalSinceNow: RefreshScheduler.defaultInterval)
        try? BGTaskScheduler.shared.submit(req)
    }

    var backgroundRuns: [RefreshLogEntry] { log.filter { $0.trigger == .backgroundTask } }
}

@MainActor
enum ObservatoryHolder {
    static var shared: Observatory?
}

enum SatelliteDate {
    /// Yesterday (UTC): today's global composite is usually incomplete.
    static var latestComplete: String { string(for: Date().addingTimeInterval(-86400)) }

    static func string(for date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "UTC")
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
