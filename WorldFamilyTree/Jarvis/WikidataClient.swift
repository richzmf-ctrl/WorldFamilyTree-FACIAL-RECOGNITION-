import Foundation

struct WDDate {
    let year: Int
    let gedcom: String
}

struct WDEntity {
    let id: String
    let label: String
    let description: String?
    let isHuman: Bool
    let birth: WDDate?
    let death: WDDate?
    let sex: Sex
    let fathers: [String]
    let mothers: [String]
    let children: [String]
    let birthPlaces: [String]
    let deathPlaces: [String]

    var url: URL { URL(string: "https://www.wikidata.org/wiki/\(id)") ?? URL(string: "https://www.wikidata.org")! }
}

/// Minimal client for the public Wikidata API (no key required).
final class WikidataClient {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.httpAdditionalHeaders = ["User-Agent": "WorldFamilyTree/1.0 (iOS genealogy app)"]
        config.timeoutIntervalForRequest = 25
        session = URLSession(configuration: config)
    }

    private func get(_ params: [String: String]) async throws -> [String: Any] {
        var comps = URLComponents(string: "https://www.wikidata.org/w/api.php")!
        var items = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        items.append(URLQueryItem(name: "format", value: "json"))
        comps.queryItems = items
        guard let url = comps.url else { return [:] }
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode == 429 {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            return try await get(params)
        }
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    func search(_ name: String, limit: Int = 8) async throws -> [String] {
        let json = try await get([
            "action": "wbsearchentities", "search": name, "language": "en",
            "type": "item", "limit": String(limit),
        ])
        let results = json["search"] as? [[String: Any]] ?? []
        return results.compactMap { $0["id"] as? String }
    }

    func entities(_ ids: [String]) async throws -> [String: WDEntity] {
        var out: [String: WDEntity] = [:]
        var unique: [String] = []
        for id in ids where !unique.contains(id) { unique.append(id) }
        var i = 0
        while i < unique.count {
            let chunk = Array(unique[i..<min(i + 50, unique.count)])
            i += 50
            let json = try await get([
                "action": "wbgetentities", "ids": chunk.joined(separator: "|"),
                "props": "labels|descriptions|claims", "languages": "en", "languagefallback": "1",
            ])
            guard let ents = json["entities"] as? [String: Any] else { continue }
            for (id, raw) in ents {
                if let dict = raw as? [String: Any], let e = Self.parse(id: id, dict) { out[id] = e }
            }
        }
        return out
    }

    func labels(_ ids: [String]) async throws -> [String: String] {
        var out: [String: String] = [:]
        var unique: [String] = []
        for id in ids where !unique.contains(id) { unique.append(id) }
        var i = 0
        while i < unique.count {
            let chunk = Array(unique[i..<min(i + 50, unique.count)])
            i += 50
            let json = try await get([
                "action": "wbgetentities", "ids": chunk.joined(separator: "|"),
                "props": "labels", "languages": "en", "languagefallback": "1",
            ])
            guard let ents = json["entities"] as? [String: Any] else { continue }
            for (id, raw) in ents {
                if let dict = raw as? [String: Any], let label = Self.englishText(dict["labels"]) { out[id] = label }
            }
        }
        return out
    }

    private static func englishText(_ any: Any?) -> String? {
        guard let dict = any as? [String: Any] else { return nil }
        if let en = dict["en"] as? [String: Any], let v = en["value"] as? String { return v }
        for (_, v) in dict {
            if let d = v as? [String: Any], let s = d["value"] as? String { return s }
        }
        return nil
    }

    private static func parse(id: String, _ d: [String: Any]) -> WDEntity? {
        if d["missing"] != nil { return nil }
        let claims = d["claims"] as? [String: Any] ?? [:]
        let sexID = ids(claims, "P21").first
        let sex: Sex = sexID == "Q6581097" ? .male : (sexID == "Q6581072" ? .female : .unknown)
        return WDEntity(
            id: id,
            label: englishText(d["labels"]) ?? id,
            description: englishText(d["descriptions"]),
            isHuman: ids(claims, "P31").contains("Q5"),
            birth: date(claims, "P569"),
            death: date(claims, "P570"),
            sex: sex,
            fathers: ids(claims, "P22"),
            mothers: ids(claims, "P25"),
            children: ids(claims, "P40"),
            birthPlaces: ids(claims, "P19"),
            deathPlaces: ids(claims, "P20")
        )
    }

    private static func values(_ claims: [String: Any], _ prop: String) -> [[String: Any]] {
        guard let arr = claims[prop] as? [[String: Any]] else { return [] }
        return arr.compactMap { claim in
            let snak = claim["mainsnak"] as? [String: Any]
            let dv = snak?["datavalue"] as? [String: Any]
            return dv?["value"] as? [String: Any]
        }
    }

    private static func ids(_ claims: [String: Any], _ prop: String) -> [String] {
        values(claims, prop).compactMap { $0["id"] as? String }
    }

    private static let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]

    private static func date(_ claims: [String: Any], _ prop: String) -> WDDate? {
        guard let v = values(claims, prop).first, let time = v["time"] as? String, time.count > 5 else { return nil }
        let precision = (v["precision"] as? Int) ?? 9
        let negative = time.hasPrefix("-")
        let body = time.dropFirst()
        let datePart = body.split(separator: "T").first ?? body
        let parts = datePart.split(separator: "-")
        guard parts.count >= 3, var year = Int(parts[0]) else { return nil }
        if negative { year = -year }
        let month = Int(parts[1]) ?? 0
        let day = Int(parts[2]) ?? 0
        var ged = negative ? "\(abs(year)) B.C." : "\(year)"
        if precision >= 10 && (1...12).contains(month) {
            ged = months[month - 1] + " " + ged
            if precision >= 11 && day > 0 { ged = "\(day) " + ged }
        }
        return WDDate(year: year, gedcom: ged)
    }
}
