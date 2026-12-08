import Foundation

// MARK: - 24/7 OBSERVATORY: five-minute refresh engine, battery & thermal policy, honest logs.

public enum RefreshTrigger: String, Codable, Sendable { case foregroundTimer, manual, backgroundTask, appLaunch }

public enum RefreshOutcome: Codable, Hashable, Sendable {
    case succeeded(itemsUpdated: Int)
    case partial(succeeded: [String], failed: [String])
    case failed(String)
    case skipped(String)

    public var label: String {
        switch self {
        case .succeeded(let n): return "Succeeded (\(n) sources)"
        case .partial(let ok, let bad): return "Partial: \(ok.count) ok, \(bad.count) failed (\(bad.joined(separator: ", ")))"
        case .failed(let r): return "Failed: \(r)"
        case .skipped(let r): return "Skipped: \(r)"
        }
    }

    public var didRefresh: Bool {
        switch self {
        case .succeeded: return true
        case .partial(let ok, _): return !ok.isEmpty
        case .failed, .skipped: return false
        }
    }
}

public struct RefreshLogEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var startedAt: Date
    public var finishedAt: Date
    public var trigger: RefreshTrigger
    public var outcome: RefreshOutcome

    public init(id: UUID = UUID(), startedAt: Date, finishedAt: Date, trigger: RefreshTrigger, outcome: RefreshOutcome) {
        self.id = id
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.trigger = trigger
        self.outcome = outcome
    }
}

public struct RefreshScheduler: Sendable {
    public static let defaultInterval: TimeInterval = 300
    public var interval: TimeInterval
    public private(set) var lastSuccessfulRefresh: Date?
    public private(set) var lastAttempt: Date?
    public private(set) var nextDue: Date

    public init(interval: TimeInterval = RefreshScheduler.defaultInterval, now: Date = Date()) {
        self.interval = interval
        self.nextDue = now
    }

    public func secondsRemaining(now: Date = Date()) -> Int { max(0, Int(ceil(nextDue.timeIntervalSince(now)))) }

    public func countdownText(now: Date = Date()) -> String {
        let s = secondsRemaining(now: now)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    public func isDue(now: Date = Date()) -> Bool { now >= nextDue }

    /// Records an attempt. The "last successful refresh" only moves when data was actually refreshed.
    public mutating func record(_ entry: RefreshLogEntry) {
        lastAttempt = entry.finishedAt
        if entry.outcome.didRefresh { lastSuccessfulRefresh = entry.finishedAt }
        nextDue = entry.finishedAt.addingTimeInterval(interval)
    }

    public mutating func deferBy(_ seconds: TimeInterval, now: Date = Date()) { nextDue = now.addingTimeInterval(seconds) }

    public func freshness(now: Date = Date()) -> DataFreshness {
        guard let last = lastSuccessfulRefresh else { return .never }
        let age = now.timeIntervalSince(last)
        if age <= interval * 1.2 { return .fresh }
        if age <= interval * 6 { return .aging }
        return .stale
    }
}

public enum DataFreshness: String, Sendable {
    case fresh = "Fresh", aging = "Aging", stale = "Stale", never = "Never refreshed"
}

public enum ThermalLevel: Int, Comparable, Sendable {
    case nominal, fair, serious, critical
    public static func < (l: Self, r: Self) -> Bool { l.rawValue < r.rawValue }
}

public struct DeviceConditions: Sendable {
    public var thermal: ThermalLevel
    public var batteryLevel: Double? // 0...1, nil if unknown
    public var isCharging: Bool
    public var lowPowerMode: Bool
    public var isOnline: Bool

    public init(thermal: ThermalLevel = .nominal, batteryLevel: Double? = nil, isCharging: Bool = false, lowPowerMode: Bool = false, isOnline: Bool = true) {
        self.thermal = thermal
        self.batteryLevel = batteryLevel
        self.isCharging = isCharging
        self.lowPowerMode = lowPowerMode
        self.isOnline = isOnline
    }
}

public enum RefreshDecision: Equatable, Sendable {
    case proceed
    case reduced(String)   // refresh lightweight sources only
    case postpone(String, retryAfter: TimeInterval)
}

public enum RefreshPolicy {
    public static func evaluate(_ c: DeviceConditions) -> RefreshDecision {
        if !c.isOnline { return .postpone("Offline – showing cached data", retryAfter: 60) }
        if c.thermal >= .critical { return .postpone("Device is critically hot – thermal protection", retryAfter: 900) }
        if c.thermal == .serious { return .reduced("Device is hot – imagery refresh paused") }
        if let b = c.batteryLevel, !c.isCharging {
            if b < 0.10 { return .postpone("Battery below 10% – battery protection", retryAfter: 900) }
            if b < 0.20 || c.lowPowerMode { return .reduced("Battery protection – lightweight refresh only") }
        } else if c.lowPowerMode {
            return .reduced("Low Power Mode – lightweight refresh only")
        }
        return .proceed
    }
}

// MARK: - Fictional simulation mode (synthetic people & movement only)

public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

public struct SyntheticAgent: Identifiable, Hashable, Sendable {
    public var id: Int
    public var codename: String
    public var latitude: Double
    public var longitude: Double
    public var heading: Double
    public var speed: Double // degrees per second (synthetic)
    public let isSynthetic = true
}

/// Generates fictional agents moving around a fictional operations area. Never uses real people or real positions.
public struct SimulationWorld: Sendable {
    public static let disclaimer = "SIMULATION — fictional synthetic people and movement. Not real locations."
    public private(set) var agents: [SyntheticAgent]
    public private(set) var elapsed: TimeInterval = 0
    private var rng: SplitMix64
    public let centerLatitude: Double
    public let centerLongitude: Double

    public init(seed: UInt64 = 42, count: Int = 6, centerLatitude: Double = 40.7128, centerLongitude: Double = -74.0060) {
        var rng = SplitMix64(seed: seed)
        self.centerLatitude = centerLatitude
        self.centerLongitude = centerLongitude
        let names = ["SIM-AURORA", "SIM-BEACON", "SIM-COMET", "SIM-DELTA", "SIM-ECHO", "SIM-FALCON", "SIM-GLACIER", "SIM-HALO"]
        var list: [SyntheticAgent] = []
        for i in 0..<max(0, count) {
            list.append(SyntheticAgent(id: i, codename: names[i % names.count] + (i >= names.count ? "-\(i)" : ""),
                                       latitude: centerLatitude + Double.random(in: -0.03...0.03, using: &rng),
                                       longitude: centerLongitude + Double.random(in: -0.03...0.03, using: &rng),
                                       heading: Double.random(in: 0..<(2 * .pi), using: &rng),
                                       speed: Double.random(in: 0.00002...0.00008, using: &rng)))
        }
        agents = list
        self.rng = rng
    }

    public mutating func step(dt: TimeInterval) {
        elapsed += dt
        for i in agents.indices {
            agents[i].heading += Double.random(in: -0.35...0.35, using: &rng)
            agents[i].latitude += cos(agents[i].heading) * agents[i].speed * dt
            agents[i].longitude += sin(agents[i].heading) * agents[i].speed * dt
            // Keep agents inside the fictional operations area.
            if abs(agents[i].latitude - centerLatitude) > 0.05 || abs(agents[i].longitude - centerLongitude) > 0.05 {
                agents[i].heading += .pi
            }
        }
    }
}
