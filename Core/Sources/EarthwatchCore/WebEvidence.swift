import Foundation

// MARK: - "It's on the website I was on"
// The owner browses genealogy sites themselves, then tells JARVIS the person is on that page. JARVIS reads the page
// locally (structured data first, then common labels such as Birth / Death / Parents / "Son of … and …"), compares it with
// the person it was stuck on, and shows the owner what it read. Nothing is used until the owner approves it.

/// What the in-app browser captured from a page. Only the owner's own browsing; kept in memory, not uploaded anywhere.
public struct WebPageSnapshot: Codable, Hashable, Sendable {
    public var url: String
    public var title: String
    public var text: String
    public var jsonLD: [String]
    public var capturedAt: Date
    public init(url: String, title: String, text: String, jsonLD: [String] = [], capturedAt: Date = Date()) {
        self.url = url; self.title = title; self.text = text; self.jsonLD = jsonLD; self.capturedAt = capturedAt
    }
    public var site: String {
        let host = URL(string: url)?.host ?? url
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// Facts about one person read from a page. Editable by the owner before approval.
public struct PersonFacts: Codable, Hashable, Sendable {
    public var givenName: String
    public var surname: String
    public var birthYear: Int?
    public var deathYear: Int?
    public var birthPlace: String?
    public var isDeceased: Bool
    public init(givenName: String = "", surname: String = "", birthYear: Int? = nil, deathYear: Int? = nil, birthPlace: String? = nil, isDeceased: Bool = true) {
        self.givenName = givenName; self.surname = surname; self.birthYear = birthYear; self.deathYear = deathYear
        self.birthPlace = birthPlace; self.isDeceased = isDeceased
    }
    public var fullName: String { [givenName, surname].filter { !$0.isEmpty }.joined(separator: " ") }
    public var isEmpty: Bool { givenName.isEmpty && surname.isEmpty }
}

public struct WebEvidence: Codable, Hashable, Sendable {
    public var url: String
    public var title: String
    public var site: String
    public var wikiTreeKey: String?
    public var subject: PersonFacts
    public var father: PersonFacts?
    public var mother: PersonFacts?
    public var spouseNames: [String]
    public var childNames: [String]
    /// What agrees with the person JARVIS was researching.
    public var checks: [String]
    /// What disagrees or had to be guessed.
    public var warnings: [String]
    /// 0…1 – how well the page fits the person.
    public var confidence: Double
}

public enum WebEvidenceExtractor {

    // MARK: Search links the owner can open in the in-app browser

    public static func searchLinks(for p: Person) -> [(title: String, url: URL)] {
        let first = p.givenName.split(separator: " ").first.map(String.init) ?? p.givenName
        let last = p.surname
        let b = p.birthYear, d = p.deathYear
        func url(_ base: String, _ items: [(String, String?)]) -> URL? {
            var c = URLComponents(string: base)!
            c.queryItems = items.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }
            return c.url
        }
        let quoted = "\"\(first) \(last)\""
        let years = [b.map { "\($0)" }, d.map { "\($0)" }].compactMap { $0 }.joined(separator: " ")
        let list: [(String, URL?)] = [
            ("FamilySearch records", url("https://www.familysearch.org/search/record/results", [("q.givenName", first), ("q.surname", last),
                ("q.birthLikeDate.from", b.map { "\($0 - 2)" }), ("q.birthLikeDate.to", b.map { "\($0 + 2)" }),
                ("q.deathLikeDate.from", d.map { "\($0 - 2)" }), ("q.deathLikeDate.to", d.map { "\($0 + 2)" })])),
            ("FamilySearch tree", url("https://www.familysearch.org/search/tree/results", [("q.givenName", first), ("q.surname", last),
                ("q.birthLikeDate.from", b.map { "\($0 - 2)" }), ("q.birthLikeDate.to", b.map { "\($0 + 2)" })])),
            ("Find a Grave", url("https://www.findagrave.com/memorial/search", [("firstname", first), ("lastname", last),
                ("birthyear", b.map(String.init)), ("birthyearfilter", b == nil ? nil : "2"),
                ("deathyear", d.map(String.init)), ("deathyearfilter", d == nil ? nil : "2")])),
            ("WikiTree", url("https://www.wikitree.com/index.php", [("title", "Special:SearchPerson"), ("wpFirst", first), ("wpLast", last)])),
            ("BillionGraves", url("https://billiongraves.com/search/results", [("given_names", first), ("family_names", last),
                ("birth_year", b.map(String.init)), ("death_year", d.map(String.init)), ("year_range", "2")])),
            ("Ancestry (free index)", url("https://www.ancestry.com/search/", [("name", "\(first)_\(last)"), ("birth", b.map(String.init)), ("death", d.map(String.init))])),
            ("Newspapers (Chronicling America)", url("https://www.loc.gov/collections/chronicling-america/", [("q", quoted)])),
            ("Obituaries & web", url("https://www.google.com/search", [("q", "\(quoted) \(years) obituary OR genealogy OR grave")])),
        ]
        return list.compactMap { t, u in u.map { (title: t, url: $0) } }
    }

    // MARK: Extraction

    public static func wikiTreeKey(from url: String) -> String? {
        guard url.lowercased().contains("wikitree.com/wiki/") else { return nil }
        let tail = url.components(separatedBy: "/wiki/").last ?? ""
        let key = (tail.split(whereSeparator: { "?#/".contains($0) }).first.map(String.init) ?? "").removingPercentEncoding ?? ""
        guard let dash = key.lastIndex(of: "-"), !key[key.index(after: dash)...].isEmpty,
              key[key.index(after: dash)...].allSatisfy(\.isNumber), !key.hasPrefix("Special:"), !key.hasPrefix("Space:") else { return nil }
        return key
    }

    public static func extract(_ page: WebPageSnapshot, about person: Person?, knownParents: [Person] = []) -> WebEvidence {
        var subject = PersonFacts()
        var father: PersonFacts?, mother: PersonFacts?
        var spouses: [String] = [], children: [String] = []
        var warnings: [String] = []

        // 1. Structured data (schema.org Person) when the site publishes it.
        if let ld = jsonLDPerson(page.jsonLD) {
            subject = ld.subject; father = ld.father; mother = ld.mother; spouses = ld.spouses; children = ld.children
        }
        // 2. Title like "Henry Walker (1920-1990) - Find a Grave Memorial" / "… | WikiTree FREE Family Tree".
        let t = parseTitle(page.title)
        if subject.isEmpty, let name = t.name { subject = splitName(name) }
        subject.birthYear = subject.birthYear ?? t.birth
        subject.deathYear = subject.deathYear ?? t.death

        // 3. Labelled facts and prose in the page text.
        let lines = page.text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let born = labelled(lines, ["birth", "born", "birth date", "date of birth", "birth date and place", "b."])
        let died = labelled(lines, ["death", "died", "death date", "date of death", "death date and place", "d.", "burial"])
        subject.birthYear = subject.birthYear ?? born.flatMap { year(in: $0.value) } ?? proseYear(page.text, ["born", "was born"])
        subject.deathYear = subject.deathYear ?? died.flatMap { year(in: $0.value) } ?? proseYear(page.text, ["died", "passed away", "departed this life"])
        if subject.birthPlace == nil, let b = born, let place = b.place { subject.birthPlace = place }

        if father == nil || mother == nil {
            if let pr = proseParents(page.text) {
                father = father ?? pr.0; mother = mother ?? pr.1
            }
        }
        if father == nil, let f = labelled(lines, ["father", "father's name", "father name"]), !f.value.isEmpty {
            father = facts(f.value)
        }
        if mother == nil, let m = labelled(lines, ["mother", "mother's name", "mother name"]), !m.value.isEmpty {
            mother = facts(m.value)
        }
        if father == nil && mother == nil {
            let ps = section(lines, ["parents"])
            if ps.count >= 1 {
                // Find a Grave style list. Order is usually father first; prefer whoever carries the subject's surname.
                var a = ps[0], b = ps.count > 1 ? ps[1] : nil
                if let bb = b, !subject.surname.isEmpty, NameMatcher.jaroWinkler(bb.surname, subject.surname) > 0.9,
                   NameMatcher.jaroWinkler(a.surname, subject.surname) < 0.9 { b = a; a = bb }
                father = a; mother = b
                warnings.append("Parent roles were guessed from a list (father first) – check them.")
            }
        }
        // "Rose Lee Walker" listed as a mother whose surname is the father's: Lee is most likely her maiden name.
        if var m = mother, let f = father, !f.surname.isEmpty, NameMatcher.jaroWinkler(m.surname, f.surname) > 0.9 {
            var given = m.givenName.split(separator: " ").map(String.init)
            if given.count >= 2 {
                m.surname = given.removeLast(); m.givenName = given.joined(separator: " ")
                mother = m
                warnings.append("Took \(m.surname) as \(m.givenName)'s maiden name – check it.")
            }
        }
        if spouses.isEmpty { spouses = section(lines, ["spouse", "spouses", "husband", "wife"]).map(\.fullName) }
        if children.isEmpty { children = section(lines, ["children", "child"]).map(\.fullName) }
        // Mother listed with her married name, e.g. "Rose (Lee) Walker" was already split; strip the subject's surname if it's the only info.
        if subject.isEmpty, let person {
            if page.text.range(of: person.surname, options: .caseInsensitive) != nil {
                subject = PersonFacts(givenName: person.givenName, surname: person.surname)
                warnings.append("Couldn't find a clear name heading – assumed the page is about \(person.fullName).")
            }
        }
        var e = WebEvidence(url: page.url, title: page.title, site: page.site, wikiTreeKey: wikiTreeKey(from: page.url), subject: subject,
                            father: father, mother: mother, spouseNames: spouses, childNames: children, checks: [], warnings: warnings, confidence: 0.5)
        if let person { score(&e, page: page, for: person, knownParents: knownParents) }
        return e
    }

    /// Compares what was read with the person JARVIS was researching.
    public static func score(_ e: inout WebEvidence, page: WebPageSnapshot, for p: Person, knownParents: [Person] = []) {
        var c = 0.45
        var checks: [String] = [], warnings = e.warnings.filter { !$0.hasPrefix("Name ") && !$0.hasPrefix("Birth year") && !$0.hasPrefix("Death year") }
        let text = NameMatcher.normalize(page.title + " " + page.text)
        let given = GivenNames.similarity(e.subject.givenName, p.givenName)
        let surnames = [p.surname] + p.previousSurnames
        var sur = surnames.map { NameMatcher.jaroWinkler($0, e.subject.surname) }.max() ?? 0
        // Married women are often listed as "Mary Walker Doe": maiden name shown as a middle name.
        let middle = GivenNames.tokens(e.subject.givenName).dropFirst()
        var maidenAsMiddle = false
        if sur < 0.9, surnames.contains(where: { s in middle.contains(NameMatcher.normalize(s)) }) { sur = 1; maidenAsMiddle = true }
        if !e.subject.isEmpty, given >= 0.9, sur >= 0.9 {
            c += 0.2; checks.append("Name matches (\(e.subject.fullName))" + (maidenAsMiddle ? " – \(p.surname) shown as maiden/middle name" : ""))
        }
        else if !e.subject.isEmpty { c -= 0.25; warnings.append("Name on the page is \(e.subject.fullName), not \(p.fullName)") }
        else if text.contains(NameMatcher.normalize(p.surname)), text.contains(NameMatcher.normalize(p.givenName.split(separator: " ").first.map(String.init) ?? "")) {
            c += 0.1; checks.append("\(p.fullName) is mentioned on the page")
        }
        if let a = e.subject.birthYear, let b = p.birthYear {
            if abs(a - b) <= 2 { c += 0.15; checks.append("Birth year \(a) fits") } else { c -= 0.25; warnings.append("Birth year \(a) on the page vs \(b) in your tree") }
        } else if e.subject.birthYear != nil { checks.append("Page gives a birth year (\(e.subject.birthYear!))") }
        if let a = e.subject.deathYear, let b = p.deathYear {
            if abs(a - b) <= 1 { c += 0.1; checks.append("Death year \(a) fits") } else { c -= 0.2; warnings.append("Death year \(a) on the page vs \(b) in your tree") }
        }
        if let a = e.subject.deathYear, p.status == .living { c -= 0.3; warnings.append("The page shows a death in \(a), but this person is marked living") }
        let pageParents = [e.father, e.mother].compactMap { $0 }.map(\.fullName)
        let parentHits = pageParents.filter { n in knownParents.contains { NameMatcher.jaroWinkler($0.fullName, n) > 0.9 } }
        if !parentHits.isEmpty { c += 0.1; checks.append("Parents match your tree: \(parentHits.joined(separator: ", "))") }
        if !pageParents.isEmpty && parentHits.isEmpty { checks.append("New parents found: \(pageParents.joined(separator: " & "))") }
        if e.wikiTreeKey != nil { checks.append("WikiTree profile \(e.wikiTreeKey!) – JARVIS can keep climbing from it") }
        e.checks = checks
        e.warnings = warnings
        e.confidence = max(0.2, min(0.95, c))
    }

    // MARK: Parsing helpers

    static let yearPattern = try! NSRegularExpression(pattern: "\\b(1[4-9]\\d\\d|20[0-2]\\d)\\b")

    static func year(in s: String) -> Int? {
        let r = NSRange(s.startIndex..., in: s)
        guard let m = yearPattern.firstMatch(in: s, range: r), let rr = Range(m.range(at: 1), in: s) else { return nil }
        return Int(s[rr])
    }

    static func years(in s: String) -> [Int] {
        yearPattern.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range(at: 1), in: s).flatMap { Int(s[$0]) } }
    }

    static func parseTitle(_ title: String) -> (name: String?, birth: Int?, death: Int?) {
        // Cut at the first " | " / " - " separator that is not inside parentheses ("Henry Walker (1920 - 1990) | WikiTree").
        var t = title
        var depth = 0
        let chars = Array(title)
        cut: for i in chars.indices {
            if chars[i] == "(" { depth += 1 } else if chars[i] == ")" { depth = max(0, depth - 1) }
            guard depth == 0, chars[i] == " ", i + 2 < chars.count, chars[i + 2] == " ", "|-–—".contains(chars[i + 1]) else { continue }
            t = String(chars[..<i]); break cut
        }
        t = t.trimmingCharacters(in: .whitespaces)
        var birth: Int?, death: Int?
        if let open = t.lastIndex(of: "("), let close = t[open...].firstIndex(of: ")") {
            let inside = String(t[t.index(after: open)..<close])
            let ys = years(in: inside)
            if inside.contains("-") || inside.contains("–") {
                let parts = inside.components(separatedBy: CharacterSet(charactersIn: "-–"))
                birth = parts.first.flatMap(year(in:)); death = parts.count > 1 ? year(in: parts[1]) : nil
            } else if ys.count == 1 { birth = ys[0] }
            if !ys.isEmpty { t = String(t[..<open]).trimmingCharacters(in: .whitespaces) }
        }
        let lowered = t.lowercased()
        let generic = ["search", "results", "find a grave", "familysearch", "wikitree", "ancestry", "google", "memorial search", "home"]
        guard !t.isEmpty, t.split(separator: " ").count >= 2, t.split(separator: " ").count <= 6,
              !generic.contains(where: { lowered.contains($0) }), year(in: t) == nil else { return (nil, birth, death) }
        return (t, birth, death)
    }

    static let titles: Set<String> = ["mr", "mrs", "ms", "miss", "dr", "rev", "sgt", "capt", "col", "lt", "pvt", "cpl", "gen", "maj", "hon", "sir"]
    static let suffixes: Set<String> = ["jr", "sr", "ii", "iii", "iv", "esq"]

    /// "Rose (Lee) Walker" → Rose / Lee (birth surname). "Walker, Henry James" → Henry James / Walker.
    public static func splitName(_ raw: String) -> PersonFacts {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.;:")))
        let years = Self.years(in: s)
        if let open = s.firstIndex(of: "("), let close = s[open...].firstIndex(of: ")") {
            let inside = String(s[s.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
            let before = String(s[..<open]).trimmingCharacters(in: .whitespaces)
            if year(in: inside) == nil, !inside.isEmpty, !before.isEmpty {
                // maiden name in parentheses
                return PersonFacts(givenName: cleanTokens(before).joined(separator: " "), surname: inside.capitalizedIfShouting)
            }
            s = before
        }
        if s.contains(",") {
            let parts = s.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[1].isEmpty, year(in: parts[1]) == nil {
                return PersonFacts(givenName: cleanTokens(parts[1]).joined(separator: " "), surname: parts[0].capitalizedIfShouting,
                                   birthYear: years.first, deathYear: years.count > 1 ? years[1] : nil)
            }
            s = parts[0]
        }
        var tokens = cleanTokens(s)
        guard !tokens.isEmpty else { return PersonFacts() }
        let last = tokens.removeLast()
        return PersonFacts(givenName: tokens.joined(separator: " "), surname: last, birthYear: years.first, deathYear: years.count > 1 ? years[1] : nil)
    }

    static func cleanTokens(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ",.\"'")) }
            .filter { !$0.isEmpty && !titles.contains($0.lowercased()) && !suffixes.contains($0.lowercased()) && year(in: $0) == nil
                && !$0.contains("–") && $0 != "-" && $0 != "?" }
            .map { $0.capitalizedIfShouting }
    }

    static func facts(_ s: String) -> PersonFacts {
        var f = splitName(s)
        let ys = years(in: s)
        if f.birthYear == nil { f.birthYear = ys.first }
        if f.deathYear == nil, ys.count > 1 { f.deathYear = ys[1] }
        return f
    }

    static let sectionLabels: Set<String> = ["parents", "parent", "spouse", "spouses", "siblings", "half siblings", "half-siblings", "children", "child",
                                             "family members", "see more", "flowers", "photos", "gravesite details", "memorial", "inscription",
                                             "birth", "death", "burial", "plot", "sources", "biography", "research notes", "husband", "wife",
                                             "father", "mother", "born", "died", "residence", "events", "family", "sponsored by"]

    static func isLabel(_ line: String) -> Bool {
        sectionLabels.contains(line.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ": ")))
    }

    static func looksLikeName(_ line: String) -> Bool {
        let words = line.split(separator: " ")
        guard words.count >= 2, words.count <= 7, line.count <= 60, !isLabel(line), year(in: line) == nil || line.contains("(") else { return false }
        guard let f = line.first, f.isUppercase else { return false }
        let lower = line.lowercased()
        return !["click", "add ", "see ", "view", "memorial", "cemetery", "flowers", "photo", "search", "sign in", "share"].contains { lower.hasPrefix($0) || lower.contains(" " + $0) }
    }

    /// "Birth\n3 May 1920\nSpringfield, Illinois" or "Born: 3 May 1920 in Springfield".
    static func labelled(_ lines: [String], _ labels: [String]) -> (value: String, place: String?)? {
        for (i, line) in lines.enumerated() {
            let lower = line.lowercased()
            for label in labels {
                if lower == label || lower == label + ":" {
                    guard i + 1 < lines.count, !isLabel(lines[i + 1]) else { continue }
                    let value = lines[i + 1]
                    var place: String?
                    if i + 2 < lines.count, !isLabel(lines[i + 2]), year(in: lines[i + 2]) == nil, lines[i + 2].contains(",") { place = lines[i + 2] }
                    if place == nil, let r = value.range(of: " in ") { place = String(value[r.upperBound...]) }
                    return (value, place)
                }
                for sep in [":", "\t"] where lower.hasPrefix(label + sep) {
                    let value = String(line.dropFirst(label.count + 1)).trimmingCharacters(in: .whitespaces)
                    guard !value.isEmpty else { continue }
                    var place: String?
                    if let r = value.range(of: " in ") { place = String(value[r.upperBound...]).trimmingCharacters(in: .whitespaces) }
                    else if value.contains(","), let y = year(in: value), let r = value.range(of: "\(y)") {
                        let rest = value[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: ", "))
                        if !rest.isEmpty { place = rest }
                    }
                    return (value, place)
                }
            }
        }
        return nil
    }

    /// Names listed under a heading such as "Parents" (Find a Grave style), each optionally followed by a "1890–1960" line.
    static func section(_ lines: [String], _ headings: Set<String>) -> [PersonFacts] {
        guard let start = lines.firstIndex(where: { headings.contains($0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ": "))) }) else { return [] }
        var out: [PersonFacts] = []
        var i = start + 1
        while i < lines.count, out.count < 15 {
            let line = lines[i]
            if isLabel(line) { break }
            if looksLikeName(line) {
                var f = facts(line)
                if i + 1 < lines.count {
                    let next = lines[i + 1]
                    let ys = years(in: next)
                    if !ys.isEmpty, next.count <= 15 {
                        let parts = next.components(separatedBy: CharacterSet(charactersIn: "-–"))
                        f.birthYear = f.birthYear ?? parts.first.flatMap(year(in:))
                        f.deathYear = f.deathYear ?? (parts.count > 1 ? year(in: parts[1]) : nil)
                        i += 1
                    }
                }
                out.append(f)
            } else if out.isEmpty && i > start + 3 { break }
            i += 1
        }
        return out
    }

    static func proseYear(_ text: String, _ verbs: [String]) -> Int? {
        for v in verbs {
            let pattern = "\\b\(NSRegularExpression.escapedPattern(for: v))\\b[^.\\n]{0,60}?\\b(1[4-9]\\d\\d|20[0-2]\\d)\\b"
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range(at: 1), in: text) else { continue }
            return Int(text[r])
        }
        return nil
    }

    /// "Son of Henry Walker and Rose (Lee) Walker", "daughter of the late John and Mary (Smith) Brown".
    static func proseParents(_ text: String) -> (PersonFacts?, PersonFacts?)? {
        let pattern = "\\b(?:son|daughter|child)\\s+of\\s+(?:the\\s+late\\s+)?([A-Z][A-Za-z.'\\- ]{1,50}?(?:\\s*\\([A-Za-z'\\- ]+\\))?(?:\\s+[A-Z][A-Za-z'\\-]+)?)\\s+and\\s+(?:the\\s+late\\s+)?([A-Z][A-Za-z.'\\- ]{1,40}?(?:\\s*\\([A-Za-z'\\- ]+\\))?(?:\\s+[A-Z][A-Za-z'\\-]+)?)(?=[\\s]*[.,;\\n]|\\s+(?:was|who|on|in|born)\\b|$)"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r1 = Range(m.range(at: 1), in: text), let r2 = Range(m.range(at: 2), in: text) else { return nil }
        var f = splitName(String(text[r1]))
        var mo = splitName(String(text[r2]))
        // "John and Mary (Smith) Brown": the father's surname is shared with the mother's married name.
        if f.surname.isEmpty || f.givenName.isEmpty {
            let lastOfMother = String(text[r2]).split(separator: " ").last.map(String.init) ?? ""
            f = PersonFacts(givenName: f.givenName.isEmpty ? f.surname : f.givenName, surname: lastOfMother)
        }
        if mo.givenName.isEmpty { mo.givenName = mo.surname; mo.surname = "" }
        return (f, mo)
    }

    // MARK: JSON-LD

    static func jsonLDPerson(_ blocks: [String]) -> (subject: PersonFacts, father: PersonFacts?, mother: PersonFacts?, spouses: [String], children: [String])? {
        func objects(_ any: Any) -> [[String: Any]] {
            if let d = any as? [String: Any] { return [d] + (d["@graph"].map(objects) ?? []) }
            if let a = any as? [Any] { return a.flatMap(objects) }
            return []
        }
        func isPerson(_ d: [String: Any]) -> Bool {
            if let t = d["@type"] as? String { return t == "Person" }
            if let t = d["@type"] as? [String] { return t.contains("Person") }
            return false
        }
        func str(_ v: Any?) -> String? {
            if let s = v as? String { return s }
            if let d = v as? [String: Any] { return (d["name"] as? String) ?? (d["address"] as? String) }
            return nil
        }
        func facts(_ d: [String: Any]) -> PersonFacts {
            var f = (d["givenName"] as? String).map { PersonFacts(givenName: $0, surname: (d["familyName"] as? String) ?? "") } ?? splitName(str(d["name"]) ?? "")
            f.birthYear = str(d["birthDate"]).flatMap(year(in:))
            f.deathYear = str(d["deathDate"]).flatMap(year(in:))
            f.birthPlace = str(d["birthPlace"])
            return f
        }
        func list(_ v: Any?) -> [[String: Any]] {
            if let d = v as? [String: Any] { return [d] }
            if let a = v as? [[String: Any]] { return a }
            if let s = v as? String { return [["name": s]] }
            return []
        }
        for block in blocks {
            guard let data = block.data(using: .utf8), let any = try? JSONSerialization.jsonObject(with: data),
                  let p = objects(any).first(where: isPerson) else { continue }
            let subject = facts(p)
            guard !subject.isEmpty else { continue }
            let parents = list(p["parent"]).map(facts)
            let gendered = list(p["parent"]).map { ($0["gender"] as? String)?.lowercased() }
            var father: PersonFacts?, mother: PersonFacts?
            for (i, f) in parents.enumerated() {
                if gendered[i] == "female" || gendered[i] == "http://schema.org/female" { mother = mother ?? f } else if father == nil { father = f } else { mother = mother ?? f }
            }
            return (subject, father, mother, list(p["spouse"]).map { facts($0).fullName }, list(p["children"]).map { facts($0).fullName })
        }
        return nil
    }
}

extension String {
    /// "WALKER" → "Walker"; leaves mixed case alone.
    var capitalizedIfShouting: String { count > 1 && self == uppercased() && contains(where: \.isLetter) ? capitalized : self }
}
