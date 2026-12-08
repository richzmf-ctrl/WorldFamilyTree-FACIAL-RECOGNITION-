import Foundation

// MARK: - JARVIS CORE: on-device intent understanding (no cloud AI).

public enum JarvisIntent: Equatable, Sendable {
    case openApp(EarthwatchAppID)
    case research(name: String)
    case relationship(personA: String, personB: String)
    case findDuplicates
    case findConflicts
    case famousLeads
    case status
    case refresh
    case checkIn(name: String)
    case connect(name: String)
    /// "It's on the website I was on" – use the page the owner was just looking at as evidence.
    case useWebPage(name: String?)
    case simulation(on: Bool)
    case help
    case search(String)
    case unknown(String)
}

public enum EarthwatchAppID: String, CaseIterable, Codable, Identifiable, Sendable {
    case gps, jarvis, faceMemory, liveCameras, satellites, worldTreeDNA, familyFiles, safetyCenter, settings
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .gps: return "GPS"
        case .jarvis: return "J.A.R.V.I.S."
        case .faceMemory: return "Face Memory"
        case .liveCameras: return "Live Cameras"
        case .satellites: return "Satellites"
        case .worldTreeDNA: return "WorldTreeDNA"
        case .familyFiles: return "Family Files"
        case .safetyCenter: return "Safety Center"
        case .settings: return "Settings"
        }
    }

    public var symbol: String {
        switch self {
        case .gps: return "location.north.circle.fill"
        case .jarvis: return "waveform.circle.fill"
        case .faceMemory: return "person.crop.square.filled.and.at.rectangle"
        case .liveCameras: return "video.circle.fill"
        case .satellites: return "globe.americas.fill"
        case .worldTreeDNA: return "tree.circle.fill"
        case .familyFiles: return "folder.circle.fill"
        case .safetyCenter: return "shield.lefthalf.filled"
        case .settings: return "gearshape.fill"
        }
    }

    public var aliases: [String] {
        switch self {
        case .gps: return ["gps", "map", "family map", "safety map"]
        case .jarvis: return ["jarvis", "assistant"]
        case .faceMemory: return ["face memory", "faces", "face"]
        case .liveCameras: return ["live cameras", "cameras", "camera", "webcams"]
        case .satellites: return ["satellites", "satellite", "earth"]
        case .worldTreeDNA: return ["worldtreedna", "world tree", "family tree", "tree", "dna"]
        case .familyFiles: return ["family files", "files", "archives", "archive"]
        case .safetyCenter: return ["safety center", "safety", "check-ins", "checkins"]
        case .settings: return ["settings", "preferences"]
        }
    }
}

public enum JarvisParser {
    public static func parse(_ raw: String) -> JarvisIntent {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased().replacingOccurrences(of: "jarvis,", with: "").replacingOccurrences(of: "hey jarvis", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".?!")))
        guard !lower.isEmpty else { return .help }

        if lower == "help" || lower.contains("what can you do") { return .help }
        if let intent = webPageIntent(lower, text) { return intent }
        if lower.contains("duplicate") { return .findDuplicates }
        if lower.contains("conflict") || lower.contains("inconsisten") { return .findConflicts }
        if lower.contains("famous") || lower.contains("royal") || lower.contains("celebrit") { return .famousLeads }
        if lower.hasPrefix("refresh") || lower.contains("update now") { return .refresh }
        if lower.contains("status") || lower.contains("report") { return .status }
        if lower.contains("simulation") {
            return .simulation(on: !(lower.contains("stop") || lower.contains("off") || lower.contains("end")))
        }

        for pattern in ["how am i related to (.+)", "connect (?:my tree |our trees )?(?:with|to) (.+)", "find (?:my |the )?connection (?:to|with) (.+)", "how are (?:me and|i and) (.+) related"] {
            if let m = captures(pattern, in: lower), let name = m.first {
                return .connect(name: original(name, in: text))
            }
        }
        // "how is X related to Y" / "relationship between X and Y"
        for pattern in ["how is (.+) related to (.+)", "relationship between (.+) and (.+)", "what is (.+) to (.+)"] {
            if let m = captures(pattern, in: lower), m.count == 2 {
                return .relationship(personA: original(m[1], in: text), personB: original(m[0], in: text))
            }
        }
        for prefix in ["research ", "investigate ", "look up ", "find records for ", "find records on ", "search records for "] where lower.hasPrefix(prefix) {
            return .research(name: original(String(lower.dropFirst(prefix.count)), in: text))
        }
        for prefix in ["check in ", "check-in ", "record check-in for ", "record a check-in for "] where lower.hasPrefix(prefix) {
            return .checkIn(name: original(String(lower.dropFirst(prefix.count)), in: text))
        }
        for prefix in ["open ", "launch ", "show ", "go to "] where lower.hasPrefix(prefix) {
            let target = String(lower.dropFirst(prefix.count)).replacingOccurrences(of: "the ", with: "")
            if let app = matchApp(target) { return .openApp(app) }
        }
        if let app = matchApp(lower) { return .openApp(app) }
        for prefix in ["search ", "find ", "who is "] where lower.hasPrefix(prefix) {
            return .search(original(String(lower.dropFirst(prefix.count)), in: text))
        }
        return .unknown(text)
    }

    static func matchApp(_ s: String) -> EarthwatchAppID? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " app", with: "")
        for app in EarthwatchAppID.allCases where app.aliases.contains(t) { return app }
        return nil
    }

    static func webPageIntent(_ lower: String, _ text: String) -> JarvisIntent? {
        guard firstCapture("\\b(website|web site|webpage|web page|site|page|link|record)\\b", in: lower) != nil else { return nil }
        let cues = ["i was on", "i was looking at", "i was just on", "i was reading", "i'm on", "i am on", "i'm looking at", "i found", "found him",
                    "found her", "found them", "found it", "use this", "use that", "use the", " is on the", " was on the", " is on that", " was on that",
                    "on this page", "on that page", "on this site", "on that site", "on this website", "on that website", "it's on", "its on", "it is on",
                    "he's on", "she's on", "they're on", "check the page", "check this page", "check that page", "read this page", "read the page"]
        guard cues.contains(where: { lower.contains($0) }) else { return nil }
        let pronouns: Set<String> = ["it", "its", "it's", "he", "she", "they", "him", "her", "them", "he's", "she's", "they're", "this", "that",
                                     "everything", "the person", "this person", "that person", "the record", "i", "we", "my relative"]
        for pattern in ["use (?:this|that|the) (?:page|website|site|web page|webpage|link|record) (?:for|about) (.+)$",
                        "(?:i )?found (.+?) on (?:the|that|this|a) ", "^(?:i think |yes |ok |okay )?(.+?) (?:is|was|are|were) on (?:the|that|this|a) ",
                        " for (.+)$"] {
            if let name = firstCapture(pattern, in: lower)?.trimmingCharacters(in: .whitespaces), !name.isEmpty, !pronouns.contains(name),
               name.split(separator: " ").count <= 5 {
                return .useWebPage(name: original(name, in: text))
            }
        }
        return .useWebPage(name: nil)
    }

    static func firstCapture(_ pattern: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    static func captures(_ pattern: String, in s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: "^" + pattern + "$") else { return nil }
        let range = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, range: range) else { return nil }
        return (1..<m.numberOfRanges).compactMap { Range(m.range(at: $0), in: s).map { String(s[$0]).trimmingCharacters(in: .whitespaces) } }
    }

    /// Recovers original capitalization of a lowercased fragment.
    static func original(_ fragment: String, in text: String) -> String {
        if let r = text.range(of: fragment, options: .caseInsensitive) { return String(text[r]) }
        return fragment
    }

    /// Finds the best matching person for a spoken name.
    public static func resolvePerson(_ name: String, in tree: FamilyTree) -> Person? {
        let lower = name.lowercased()
        if ["me", "myself", "i"].contains(lower) { return tree.owner }
        let scored = tree.persons.values.map { p -> (Person, Double) in
            let full = NameMatcher.jaroWinkler(name, p.fullName)
            let given = NameMatcher.jaroWinkler(name, p.givenName)
            return (p, max(full, given * 0.95))
        }.sorted { $0.1 > $1.1 }
        guard let best = scored.first, best.1 >= 0.85 else { return nil }
        return best.0
    }

    public static let helpText = """
    I run entirely on this iPhone. Try:
    • "Research Mary Smith" – plan and run genealogy research
    • "How is Mary Smith related to John Smith?"
    • "How am I related to Jane Doe?" – research both family lines until they meet
    • "It's on the website I was on" – use the page you found as evidence (you approve it)
    • "Find duplicates" / "Find conflicts"
    • "Famous relatives" – research leads (never claimed connections)
    • "Open satellites" / "Open GPS"
    • "Status" – observatory and refresh report
    • "Start simulation" – fictional cinematic tracking demo
    """
}
