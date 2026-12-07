import Foundation

/// A public WikiTree profile (WikiTree has 30M+ profiles of ordinary people; living people are private).
struct WTPerson {
    let id: Int
    let key: String
    let firstName: String
    let middleName: String
    let lastNameAtBirth: String
    let lastNameCurrent: String
    let birthDate: String?
    let deathDate: String?
    let birthLocation: String?
    let deathLocation: String?
    let gender: Sex
    let father: Int?
    let mother: Int?
    let isLiving: Bool

    var url: URL { URL(string: "https://www.wikitree.com/wiki/\(key)") ?? URL(string: "https://www.wikitree.com")! }

    var displayName: String {
        [firstName, middleName, lastNameAtBirth.isEmpty ? lastNameCurrent : lastNameAtBirth]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    func asPerson() -> Person {
        var p = Person()
        p.givenName = [firstName, middleName].filter { !$0.isEmpty }.joined(separator: " ")
        p.surname = lastNameAtBirth.isEmpty ? lastNameCurrent : lastNameAtBirth
        p.sex = gender
        p.birthDate = birthDate
        p.deathDate = deathDate
        p.birthPlace = birthLocation
        p.deathPlace = deathLocation
        p.wikiTreeID = key
        p.sourceTree = "Jarvis · WikiTree"
        return p
    }
}

struct WTRelatives {
    var person: WTPerson?
    var parents: [WTPerson] = []
    var children: [WTPerson] = []
    var spouses: [WTPerson] = []
}

/// Client for the public WikiTree API (https://github.com/wikitree/wikitree-api).
final class WikiTreeClient {
    static let fields = "Id,Name,FirstName,MiddleName,LastNameAtBirth,LastNameCurrent,BirthDate,DeathDate,BirthLocation,DeathLocation,Gender,Father,Mother,IsLiving"
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.httpAdditionalHeaders = ["User-Agent": "WorldFamilyTree/1.0 (iOS genealogy app)"]
        config.timeoutIntervalForRequest = 25
        session = URLSession(configuration: config)
    }

    private func get(_ params: [String: String]) async throws -> [[String: Any]] {
        var comps = URLComponents(string: "https://api.wikitree.com/api.php")!
        var items = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        items.append(URLQueryItem(name: "appId", value: "WorldFamilyTree-iOS"))
        comps.queryItems = items
        guard let url = comps.url else { return [] }
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode == 429 {
            try await Task.sleep(nanoseconds: 5_000_000_000)
            return try await get(params)
        }
        return (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
    }

    func search(firstName: String, lastName: String, birthYear: Int?, deathYear: Int?) async throws -> [WTPerson] {
        var params = [
            "action": "searchPerson", "FirstName": firstName, "LastName": lastName,
            "fields": Self.fields, "limit": "25",
        ]
        if let y = birthYear { params["BirthDate"] = "\(y)-01-01" }
        if let y = deathYear { params["DeathDate"] = "\(y)-01-01" }
        if birthYear != nil || deathYear != nil { params["dateSpread"] = "3" }
        var results = try await runSearch(params)
        if results.isEmpty && (birthYear != nil || deathYear != nil) {
            params["BirthDate"] = nil
            params["DeathDate"] = nil
            params["dateSpread"] = nil
            results = try await runSearch(params)
        }
        return results
    }

    private func runSearch(_ params: [String: String]) async throws -> [WTPerson] {
        let json = try await get(params)
        let matches = json.first?["matches"] as? [[String: Any]] ?? []
        return matches.compactMap(Self.parse)
    }

    func ancestors(of key: String, depth: Int) async throws -> [WTPerson] {
        let json = try await get(["action": "getAncestors", "key": key, "depth": String(depth), "fields": Self.fields])
        let list = json.first?["ancestors"] as? [[String: Any]] ?? []
        return list.compactMap(Self.parse)
    }

    func relatives(of key: String) async throws -> WTRelatives {
        let json = try await get([
            "action": "getRelatives", "keys": key, "fields": Self.fields,
            "getParents": "1", "getChildren": "1", "getSpouses": "1",
        ])
        guard let item = (json.first?["items"] as? [[String: Any]])?.first,
              let person = item["person"] as? [String: Any] else { return WTRelatives() }
        func group(_ name: String) -> [WTPerson] {
            guard let dict = person[name] as? [String: Any] else { return [] }
            return dict.values.compactMap { ($0 as? [String: Any]).flatMap(Self.parse) }
        }
        return WTRelatives(person: Self.parse(person), parents: group("Parents"), children: group("Children"), spouses: group("Spouses"))
    }

    // MARK: - Parsing

    private static func int(_ any: Any?) -> Int? {
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s) }
        return nil
    }

    private static func string(_ any: Any?) -> String {
        (any as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    private static let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]

    /// "1816-02-16" -> "16 FEB 1816", "1850-00-00" -> "1850", "0000-00-00" -> nil
    static func gedcomDate(_ s: String) -> String? {
        let parts = s.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, parts[0] > 0 else { return nil }
        var out = "\(parts[0])"
        if (1...12).contains(parts[1]) {
            out = months[parts[1] - 1] + " " + out
            if parts[2] > 0 { out = "\(parts[2]) " + out }
        }
        return out
    }

    static func parse(_ d: [String: Any]) -> WTPerson? {
        guard let id = int(d["Id"]) else { return nil }
        let key = string(d["Name"])
        guard !key.isEmpty else { return nil }
        let gender = string(d["Gender"]).lowercased()
        let father = int(d["Father"]).flatMap { $0 > 0 ? $0 : nil }
        let mother = int(d["Mother"]).flatMap { $0 > 0 ? $0 : nil }
        let birthLoc = string(d["BirthLocation"])
        let deathLoc = string(d["DeathLocation"])
        return WTPerson(
            id: id,
            key: key,
            firstName: string(d["FirstName"]),
            middleName: string(d["MiddleName"]),
            lastNameAtBirth: string(d["LastNameAtBirth"]),
            lastNameCurrent: string(d["LastNameCurrent"]),
            birthDate: gedcomDate(string(d["BirthDate"])),
            deathDate: gedcomDate(string(d["DeathDate"])),
            birthLocation: birthLoc.isEmpty ? nil : birthLoc,
            deathLocation: deathLoc.isEmpty ? nil : deathLoc,
            gender: gender == "male" ? .male : (gender == "female" ? .female : .unknown),
            father: father,
            mother: mother,
            isLiving: int(d["IsLiving"]) == 1
        )
    }
}
