import Foundation

enum ResearchLinks {
    struct Item: Identifiable {
        let id = UUID()
        let title: String
        let icon: String
        let url: URL
    }

    private static func make(_ base: String, _ items: [(String, String?)]) -> URL? {
        var c = URLComponents(string: base)
        c?.queryItems = items.compactMap { k, v in
            guard let v, !v.isEmpty else { return nil }
            return URLQueryItem(name: k, value: v)
        }
        return c?.url
    }

    /// Public genealogy record searches for a person in your tree.
    static func links(for p: Person) -> [Item] {
        let by = p.birthYear.map(String.init)
        var out: [Item] = []
        if let u = make("https://www.familysearch.org/search/record/results", [
            ("q.givenName", p.givenName), ("q.surname", p.surname),
            ("q.birthLikeDate.from", p.birthYear.map { String($0 - 2) }),
            ("q.birthLikeDate.to", p.birthYear.map { String($0 + 2) }),
        ]) { out.append(Item(title: "FamilySearch records", icon: "doc.text.magnifyingglass", url: u)) }
        if let u = make("https://www.wikitree.com/index.php", [
            ("title", "Special:SearchPerson"), ("wpFirst", p.givenName), ("wpLast", p.surname),
        ]) { out.append(Item(title: "WikiTree profiles", icon: "tree", url: u)) }
        if let u = make("https://www.findagrave.com/memorial/search", [
            ("firstname", p.givenName), ("lastname", p.surname), ("birthyear", by), ("birthyearfilter", by == nil ? nil : "2"),
        ]) { out.append(Item(title: "Find a Grave", icon: "leaf", url: u)) }
        if let u = make("https://www.ancestry.com/search/", [
            ("name", "\(p.givenName)_\(p.surname)"), ("birth", by),
        ]) { out.append(Item(title: "Ancestry search", icon: "magnifyingglass", url: u)) }
        let query = "\"\(p.fullName)\" \(by ?? "") genealogy"
        if let u = make("https://www.google.com/search", [("q", query)]) {
            out.append(Item(title: "Web search", icon: "globe", url: u))
        }
        if let k = p.wikiTreeID, let u = URL(string: "https://www.wikitree.com/wiki/\(k)") {
            out.insert(Item(title: "WikiTree profile \(k)", icon: "person.text.rectangle", url: u), at: 0)
        }
        if let q = p.wikidataID, let u = URL(string: "https://www.wikidata.org/wiki/\(q)") {
            out.insert(Item(title: "Wikidata \(q)", icon: "star.circle", url: u), at: 0)
        }
        return out
    }
}
