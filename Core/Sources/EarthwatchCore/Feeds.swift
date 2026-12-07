import Foundation

// MARK: - EARTH OBSERVATION ENGINE + CAMERA ENGINE: models and parsers for public feeds.

public struct HazardEvent: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case earthquake, wildfire, storm, flood, volcano, weatherAlert, ice, drought, other }
    public var id: String
    public var kind: Kind
    public var title: String
    public var latitude: Double?
    public var longitude: Double?
    public var date: Date?
    public var severity: String?
    public var source: String
    public var url: String?
}

public enum FeedParsers {
    static func isoDate(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// USGS earthquake GeoJSON summary feed.
    public static func usgsEarthquakes(_ data: Data) throws -> [HazardEvent] {
        struct FC: Decodable { let features: [F] }
        struct F: Decodable { let id: String; let properties: P; let geometry: G? }
        struct P: Decodable { let mag: Double?; let place: String?; let time: Double?; let url: String?; let title: String? }
        struct G: Decodable { let coordinates: [Double] }
        let fc = try JSONDecoder().decode(FC.self, from: data)
        return fc.features.map { f in
            HazardEvent(id: "usgs-\(f.id)", kind: .earthquake, title: f.properties.title ?? "M\(f.properties.mag ?? 0) \(f.properties.place ?? "")",
                        latitude: f.geometry.flatMap { $0.coordinates.count > 1 ? $0.coordinates[1] : nil },
                        longitude: f.geometry?.coordinates.first,
                        date: f.properties.time.map { Date(timeIntervalSince1970: $0 / 1000) },
                        severity: f.properties.mag.map { String(format: "M%.1f", $0) }, source: "USGS", url: f.properties.url)
        }
    }

    /// NASA EONET v3 events.
    public static func eonetEvents(_ data: Data) throws -> [HazardEvent] {
        struct R: Decodable { let events: [E] }
        struct E: Decodable { let id: String; let title: String; let link: String?; let categories: [C]; let geometry: [Geo] }
        struct C: Decodable { let id: String }
        struct Geo: Decodable { let date: String?; let type: String; let coordinates: Coord }
        enum Coord: Decodable {
            case point([Double]), other
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let p = try? c.decode([Double].self) { self = .point(p) } else { self = .other }
            }
        }
        let r = try JSONDecoder().decode(R.self, from: data)
        return r.events.map { e in
            let kind: HazardEvent.Kind
            switch e.categories.first?.id ?? "" {
            case "wildfires": kind = .wildfire
            case "severeStorms": kind = .storm
            case "floods": kind = .flood
            case "volcanoes": kind = .volcano
            case "earthquakes": kind = .earthquake
            case "seaLakeIce", "snow": kind = .ice
            case "drought": kind = .drought
            default: kind = .other
            }
            let last = e.geometry.last
            var lat: Double?, lon: Double?
            if case .point(let p)? = last?.coordinates, p.count >= 2 { lon = p[0]; lat = p[1] }
            return HazardEvent(id: "eonet-\(e.id)", kind: kind, title: e.title, latitude: lat, longitude: lon,
                               date: isoDate(last?.date), severity: nil, source: "NASA EONET", url: e.link)
        }
    }

    /// U.S. National Weather Service active alerts (GeoJSON). Coordinates are the first polygon vertex when present.
    public static func nwsAlerts(_ data: Data) throws -> [HazardEvent] {
        struct FC: Decodable { let features: [F] }
        struct F: Decodable { let id: String; let properties: P }
        struct P: Decodable { let event: String?; let headline: String?; let severity: String?; let effective: String?; let areaDesc: String? }
        let fc = try JSONDecoder().decode(FC.self, from: data)
        return fc.features.map { f in
            HazardEvent(id: "nws-\(f.id)", kind: .weatherAlert, title: f.properties.headline ?? f.properties.event ?? "Weather alert",
                        latitude: nil, longitude: nil, date: isoDate(f.properties.effective), severity: f.properties.severity,
                        source: "NWS – \(f.properties.areaDesc ?? "")", url: f.id)
        }
    }

    /// Internet Archive advancedsearch JSON → candidate records.
    public static func internetArchive(_ data: Data) throws -> [CandidateRecord] {
        struct R: Decodable { let response: Resp }
        struct Resp: Decodable { let docs: [Doc] }
        struct Doc: Decodable {
            let identifier: String
            let title: Flex?
            let year: Flex?
            let description: Flex?
        }
        let r = try JSONDecoder().decode(R.self, from: data)
        return r.response.docs.map { d in
            CandidateRecord(resource: .internetArchive, title: d.title?.text ?? d.identifier,
                            url: "https://archive.org/details/\(d.identifier)", recordType: .newspapers,
                            snippet: d.description?.text.map { String($0.prefix(240)) })
        }
    }

    /// WikiTree API searchPerson response → candidate records. Living/private profiles are excluded.
    public static func wikiTreeSearch(_ data: Data) throws -> [CandidateRecord] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any], let first = root.first as? [String: Any] else { return [] }
        let matches = (first["matches"] as? [[String: Any]]) ?? []
        return matches.compactMap { m in
            let privacy = (m["Privacy"] as? Int) ?? Int((m["Privacy"] as? String) ?? "") ?? 60
            let isLiving = (m["IsLiving"] as? Int ?? Int((m["IsLiving"] as? String) ?? "0") ?? 0) == 1
            if isLiving || privacy < 50 { return nil } // only public/open deceased profiles
            let name = m["Name"] as? String ?? ""
            func year(_ k: String) -> Int? { (m[k] as? String).flatMap { Int($0.prefix(4)) }.flatMap { $0 == 0 ? nil : $0 } }
            let parents = [m["FatherName"], m["MotherName"]].compactMap { $0 as? String }
            return CandidateRecord(resource: .wikiTree,
                                   title: "\(m["RealName"] as? String ?? m["FirstName"] as? String ?? "") \(m["LastNameAtBirth"] as? String ?? "") (\(name))",
                                   url: name.isEmpty ? nil : "https://www.wikitree.com/wiki/\(name)", recordType: .relationships,
                                   givenName: m["FirstName"] as? String ?? m["RealName"] as? String,
                                   surname: m["LastNameAtBirth"] as? String,
                                   birthYear: year("BirthDate"), deathYear: year("DeathDate"),
                                   place: m["BirthLocation"] as? String, relativeNames: parents)
        }
    }

    /// Library of Congress loc.gov JSON (Chronicling America collection).
    public static func chroniclingAmerica(_ data: Data) throws -> [CandidateRecord] {
        struct R: Decodable { let results: [Item] }
        struct Item: Decodable { let title: String?; let url: String?; let date: String?; let description: Flex? }
        let r = try JSONDecoder().decode(R.self, from: data)
        return r.results.map {
            CandidateRecord(resource: .chroniclingAmerica, title: [$0.title, $0.date].compactMap { $0 }.joined(separator: " – "),
                            url: $0.url, recordType: .newspapers, isPrimarySource: true, snippet: $0.description?.text.map { String($0.prefix(240)) })
        }
    }
}

/// Decodes a JSON value that may be a string, number or array of strings.
public struct Flex: Decodable, Sendable {
    public let text: String?
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { text = s }
        else if let a = try? c.decode([String].self) { text = a.joined(separator: " ") }
        else if let i = try? c.decode(Int.self) { text = String(i) }
        else if let d = try? c.decode(Double.self) { text = String(d) }
        else { text = nil }
    }
}

public enum PublicEndpoints {
    public static let usgsSignificantDay = URL(string: "https://earthquake.usgs.gov/earthquakes/feed/v1.0/summary/4.5_day.geojson")!
    public static let eonetOpen = URL(string: "https://eonet.gsfc.nasa.gov/api/v3/events?status=open&limit=60")!
    public static let nwsActive = URL(string: "https://api.weather.gov/alerts/active?status=actual&severity=Severe,Extreme")!

    public static func internetArchiveSearch(_ query: String, rows: Int = 15) -> URL? {
        var c = URLComponents(string: "https://archive.org/advancedsearch.php")!
        c.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "fl[]", value: "identifier"),
                        URLQueryItem(name: "fl[]", value: "title"), URLQueryItem(name: "fl[]", value: "year"),
                        URLQueryItem(name: "fl[]", value: "description"),
                        URLQueryItem(name: "rows", value: String(rows)), URLQueryItem(name: "output", value: "json")]
        return c.url
    }

    public static func wikiTreeSearch(first: String, last: String, birthYear: Int?) -> URL? {
        var c = URLComponents(string: "https://api.wikitree.com/api.php")!
        var items = [URLQueryItem(name: "action", value: "searchPerson"), URLQueryItem(name: "FirstName", value: first),
                     URLQueryItem(name: "LastName", value: last), URLQueryItem(name: "limit", value: "15"),
                     URLQueryItem(name: "fields", value: "Name,FirstName,RealName,LastNameAtBirth,BirthDate,DeathDate,BirthLocation,Privacy,IsLiving,FatherName,MotherName"),
                     URLQueryItem(name: "appId", value: "ZMFEarthwatch")]
        if let b = birthYear { items.append(URLQueryItem(name: "BirthDate", value: "\(b)")) }
        c.queryItems = items
        return c.url
    }

    public static func chroniclingAmerica(_ query: String) -> URL? {
        var c = URLComponents(string: "https://www.loc.gov/collections/chronicling-america/")!
        c.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "fo", value: "json"), URLQueryItem(name: "c", value: "15")]
        return c.url
    }

    /// NASA GIBS (the imagery service behind NASA Worldview) WMTS tile template for MapKit.
    public static func gibsTileTemplate(layer: SatelliteLayer, date: String) -> String {
        "https://gibs.earthdata.nasa.gov/wmts/epsg3857/best/\(layer.gibsIdentifier)/default/\(date)/GoogleMapsCompatible_Level\(layer.maxZoom)/{z}/{y}/{x}.\(layer.fileExtension)"
    }
}

public enum SatelliteLayer: String, CaseIterable, Identifiable, Codable, Sendable {
    case viirsTrueColor, modisTerraTrueColor, modisAquaTrueColor, nightLights, fires, cloudTop

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .viirsTrueColor: return "VIIRS SNPP True Color"
        case .modisTerraTrueColor: return "MODIS Terra True Color"
        case .modisAquaTrueColor: return "MODIS Aqua True Color"
        case .nightLights: return "Night: VIIRS Day/Night Band"
        case .fires: return "Fires & thermal anomalies (VIIRS)"
        case .cloudTop: return "Cloud top temperature (MODIS)"
        }
    }

    public var gibsIdentifier: String {
        switch self {
        case .viirsTrueColor: return "VIIRS_SNPP_CorrectedReflectance_TrueColor"
        case .modisTerraTrueColor: return "MODIS_Terra_CorrectedReflectance_TrueColor"
        case .modisAquaTrueColor: return "MODIS_Aqua_CorrectedReflectance_TrueColor"
        case .nightLights: return "VIIRS_SNPP_DayNightBand_ENCC"
        case .fires: return "VIIRS_SNPP_Thermal_Anomalies_375m_All"
        case .cloudTop: return "MODIS_Terra_Cloud_Top_Temp_Day"
        }
    }

    /// Native resolution as published by NASA GIBS.
    public var resolution: String {
        switch self {
        case .viirsTrueColor: return "250 m per pixel"
        case .modisTerraTrueColor, .modisAquaTrueColor: return "250 m per pixel"
        case .nightLights: return "500 m per pixel"
        case .fires: return "375 m (point detections)"
        case .cloudTop: return "2 km per pixel"
        }
    }

    public var maxZoom: Int {
        switch self {
        case .viirsTrueColor, .modisTerraTrueColor, .modisAquaTrueColor: return 9
        case .nightLights: return 8
        case .fires: return 8
        case .cloudTop: return 6
        }
    }

    public var fileExtension: String {
        switch self {
        case .fires, .cloudTop: return "png"
        default: return "jpg"
        }
    }

    public var isOverlay: Bool { self == .fires }

    public var availability: String {
        "Daily global composite. Typically available ~3–5 hours after satellite overpass; not live video. Cannot resolve people or faces."
    }
}

public struct GeostationaryImage: Identifiable, Hashable, Sendable {
    public var id: String { url }
    public var title: String
    public var url: String
    public var resolution: String
    public var cadence: String

    public static let catalog: [GeostationaryImage] = [
        .init(title: "GOES-East Full Disk GeoColor (NOAA)", url: "https://cdn.star.nesdis.noaa.gov/GOES19/ABI/FD/GEOCOLOR/1808x1808.jpg",
              resolution: "≈ 6 km/pixel at this size (sensor 0.5–2 km)", cadence: "New image every 10 minutes"),
        .init(title: "GOES-West Full Disk GeoColor (NOAA)", url: "https://cdn.star.nesdis.noaa.gov/GOES18/ABI/FD/GEOCOLOR/1808x1808.jpg",
              resolution: "≈ 6 km/pixel at this size (sensor 0.5–2 km)", cadence: "New image every 10 minutes"),
        .init(title: "GOES-East CONUS GeoColor (NOAA)", url: "https://cdn.star.nesdis.noaa.gov/GOES19/ABI/CONUS/GEOCOLOR/1250x750.jpg",
              resolution: "≈ 4 km/pixel at this size", cadence: "New image every 5 minutes"),
    ]
}

// MARK: - Live camera catalog

public enum CameraCategory: String, Codable, CaseIterable, Sendable {
    case city = "Cities", town = "Towns", weather = "Weather stations", scenic = "Scenic", highway = "Highway conditions",
         beach = "Beaches", mountain = "Mountains", landmark = "Landmarks", privateAuthorized = "Authorized private"
}

public enum CameraStreamKind: String, Codable, CaseIterable, Sendable {
    case hls = "HLS video (.m3u8)"
    case snapshot = "Refreshing still image (JPEG)"
    case mjpeg = "MJPEG stream"
}

public struct CameraFeed: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var category: CameraCategory
    public var kind: CameraStreamKind
    public var url: String
    public var latitude: Double?
    public var longitude: Double?
    public var provider: String
    public var authorizationNote: String
    public var isFavorite: Bool
    public var snapshotIntervalSeconds: Double

    public init(id: UUID = UUID(), name: String, category: CameraCategory, kind: CameraStreamKind, url: String,
                latitude: Double? = nil, longitude: Double? = nil, provider: String, authorizationNote: String,
                isFavorite: Bool = false, snapshotIntervalSeconds: Double = 30) {
        self.id = id
        self.name = name
        self.category = category
        self.kind = kind
        self.url = url
        self.latitude = latitude
        self.longitude = longitude
        self.provider = provider
        self.authorizationNote = authorizationNote
        self.isFavorite = isFavorite
        self.snapshotIntervalSeconds = snapshotIntervalSeconds
    }

    /// Only http(s) streams with a provider and an authorization note may be added.
    public var validationError: String? {
        guard let u = URL(string: url), let scheme = u.scheme?.lowercased(), scheme == "https" || scheme == "http", u.host != nil else {
            return "Enter a valid http(s) stream URL"
        }
        if provider.trimmingCharacters(in: .whitespaces).isEmpty { return "Name the camera's provider/owner" }
        if authorizationNote.trimmingCharacters(in: .whitespaces).isEmpty { return "Note why you are authorized to view this feed" }
        return nil
    }
}

public enum CameraHealth: String, Codable, Sendable { case online = "Online", degraded = "Degraded", offline = "Camera unavailable", unknown = "Not checked" }

/// Anonymous motion detection on downscaled grayscale frames (no identities, no faces).
public enum MotionDetector {
    /// Fraction of pixels whose luminance changed by more than `pixelThreshold` (0–255).
    public static func changedFraction(previous: [UInt8], current: [UInt8], pixelThreshold: UInt8 = 25) -> Double {
        guard previous.count == current.count, !current.isEmpty else { return 0 }
        var changed = 0
        for i in 0..<current.count where abs(Int(current[i]) - Int(previous[i])) > Int(pixelThreshold) { changed += 1 }
        return Double(changed) / Double(current.count)
    }

    public static func isMotion(previous: [UInt8], current: [UInt8], sensitivity: Double = 0.02) -> Bool {
        changedFraction(previous: previous, current: current) >= sensitivity
    }
}

/// Exponential backoff for automatic reconnection.
public struct ReconnectBackoff: Sendable {
    public var base: TimeInterval
    public var maxDelay: TimeInterval
    public private(set) var attempts = 0
    public init(base: TimeInterval = 2, maxDelay: TimeInterval = 120) { self.base = base; self.maxDelay = maxDelay }
    public mutating func nextDelay() -> TimeInterval {
        defer { attempts += 1 }
        return min(maxDelay, base * pow(2, Double(attempts)))
    }
    public mutating func reset() { attempts = 0 }
}
