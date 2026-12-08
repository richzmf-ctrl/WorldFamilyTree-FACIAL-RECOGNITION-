import Foundation

// MARK: - RESEARCH VERIFICATION ENGINE

/// A record found by research (from an online resource or entered by the owner). Never treated as fact until approved.
public struct CandidateRecord: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var resource: ResearchResource
    public var title: String
    public var url: String?
    public var recordType: ResearchCategory
    public var givenName: String?
    public var surname: String?
    public var birthYear: Int?
    public var deathYear: Int?
    public var place: String?
    public var relativeNames: [String]
    public var isPrimarySource: Bool
    public var snippet: String?

    public init(id: UUID = UUID(), resource: ResearchResource, title: String, url: String? = nil, recordType: ResearchCategory,
                givenName: String? = nil, surname: String? = nil, birthYear: Int? = nil, deathYear: Int? = nil,
                place: String? = nil, relativeNames: [String] = [], isPrimarySource: Bool = false, snippet: String? = nil) {
        self.id = id
        self.resource = resource
        self.title = title
        self.url = url
        self.recordType = recordType
        self.givenName = givenName
        self.surname = surname
        self.birthYear = birthYear
        self.deathYear = deathYear
        self.place = place
        self.relativeNames = relativeNames
        self.isPrimarySource = isPrimarySource
        self.snippet = snippet
    }
}

public struct EvidenceAssessment: Codable, Hashable, Sendable {
    public enum Verdict: String, Codable, Sendable {
        case strongMatch = "Strong match – review required"
        case probable = "Probable match – review required"
        case possible = "Possible match – more evidence needed"
        case unlikely = "Unlikely match"
        case conflicting = "Conflicting evidence"
    }
    public var confidence: Double
    public var verdict: Verdict
    public var supporting: [String]
    public var conflicts: [String]
}

public enum EvidenceScorer {
    /// Evidence-based confidence estimate for a candidate record referring to `person`.
    /// The result is an estimate for the owner's review; nothing is ever auto-confirmed.
    public static func assess(_ record: CandidateRecord, for person: Person, tree: FamilyTree) -> EvidenceAssessment {
        var score = 0.0
        var weight = 0.0
        var supporting: [String] = []
        var conflicts: [String] = []

        if let g = record.givenName {
            let s = ([person.givenName] + [person.nickname].compactMap { $0 }).map { GivenNames.similarity(g, $0) }.max() ?? 0
            score += s * 0.25; weight += 0.25
            if s > 0.9 { supporting.append("Given name matches") } else if s < 0.7 { conflicts.append("Given name differs (\(g))") }
        }
        if let sn = record.surname {
            let s = ([person.surname] + person.previousSurnames).map { NameMatcher.jaroWinkler(sn, $0) }.max() ?? 0
            score += s * 0.2; weight += 0.2
            if s > 0.9 { supporting.append("Surname matches") } else if s < 0.7 { conflicts.append("Surname differs (\(sn))") }
        }
        if let by = record.birthYear, let pby = person.birthYear {
            let d = abs(by - pby)
            let s = d == 0 ? 1 : d <= 2 ? 0.8 : d <= 5 ? 0.4 : 0
            score += s * 0.2; weight += 0.2
            if d <= 2 { supporting.append("Birth year within \(d) year(s)") } else { conflicts.append("Birth year \(by) vs \(pby)") }
        }
        if let dy = record.deathYear {
            if person.status == .living { conflicts.append("Record shows a death but the person is marked living") ; weight += 0.15 }
            else if let pdy = person.deathYear {
                let d = abs(dy - pdy)
                score += (d == 0 ? 1 : d <= 1 ? 0.7 : 0) * 0.15; weight += 0.15
                if d <= 1 { supporting.append("Death year consistent") } else { conflicts.append("Death year \(dy) vs \(pdy)") }
            }
        }
        if let place = record.place {
            let known = person.events.compactMap(\.place)
            if !known.isEmpty {
                let s = known.map { placeSimilarity(place, $0) }.max() ?? 0
                score += s * 0.1; weight += 0.1
                if s > 0.6 { supporting.append("Place overlaps a known place") }
            }
        }
        if !record.relativeNames.isEmpty {
            let relatives = (tree.parents(of: person.id) + tree.partners(of: person.id) + tree.children(of: person.id) + tree.siblings(of: person.id)).map(\.fullName)
            if !relatives.isEmpty {
                let hits = record.relativeNames.filter { name in relatives.contains { NameMatcher.jaroWinkler($0, name) > 0.9 } }
                // Family members are strong, specific evidence. A record that lists none of the known relatives stays
                // neutral, because online trees are often incomplete (especially for recent generations).
                if !hits.isEmpty {
                    score += 0.25; weight += 0.25   // a named family member that matches is full-strength evidence
                    supporting.append("Relatives named in record match tree: \(hits.joined(separator: ", "))")
                }
            }
        }
        var confidence = weight > 0 ? score / weight : 0
        // Small evidence bases cannot produce high confidence.
        confidence *= min(1, 0.55 + weight * 0.45)
        if record.isPrimarySource { confidence = min(1, confidence + 0.05); supporting.append("Primary / original record") }
        confidence = max(0, min(0.97, confidence - Double(conflicts.count) * 0.12))

        let verdict: EvidenceAssessment.Verdict
        if conflicts.count >= 2 && confidence < 0.6 { verdict = .conflicting }
        else if confidence >= 0.85 && conflicts.isEmpty { verdict = .strongMatch }
        else if confidence >= 0.7 { verdict = .probable }
        else if confidence >= 0.45 { verdict = .possible }
        else { verdict = conflicts.isEmpty ? .unlikely : .conflicting }
        return EvidenceAssessment(confidence: confidence, verdict: verdict, supporting: supporting, conflicts: conflicts)
    }

    static func placeSimilarity(_ a: String, _ b: String) -> Double {
        let ta = Set(NameMatcher.normalize(a).split(separator: " ").map(String.init))
        let tb = Set(NameMatcher.normalize(b).split(separator: " ").map(String.init))
        guard !ta.isEmpty, !tb.isEmpty else { return 0 }
        return Double(ta.intersection(tb).count) / Double(min(ta.count, tb.count))
    }
}

// MARK: - Research planning (JARVIS autonomous workflow steps 3–4)

public enum ResearchCategory: String, Codable, CaseIterable, Sendable {
    case names = "Full & previous names"
    case birth = "Birth records"
    case death = "Death records"
    case residences = "Historical residences"
    case marriage = "Marriage records"
    case census = "Census records"
    case obituary = "Obituaries"
    case newspapers = "Historical newspapers"
    case military = "Military records"
    case cemetery = "Cemetery records"
    case photographs = "Family photographs"
    case relationships = "Family relationships"
    case occupations = "Historical occupations"
    case famous = "Famous relatives"
    case royal = "Royal ancestry"
    case biological = "Biological branch"
    case adoptive = "Adoptive branch"

    /// Categories that may be researched for living or unknown-status people (owner-provided / consented data only).
    public var allowedForLiving: Bool {
        switch self {
        case .names, .relationships, .photographs, .biological, .adoptive, .famous, .royal: return true
        default: return false
        }
    }
}

public enum ResearchResource: String, Codable, CaseIterable, Sendable {
    case familySearch = "FamilySearch"
    case wikiTree = "WikiTree"
    case findAGrave = "Find a Grave"
    case internetArchive = "Internet Archive"
    case chroniclingAmerica = "Library of Congress – Chronicling America"
    case nationalArchives = "U.S. National Archives (NARA)"
    case ukNationalArchives = "UK National Archives"
    case userAncestry = "User-provided Ancestry records"
    case gedcom = "Imported GEDCOM"
    case userDNA = "User-provided DNA matches"

    /// Whether EARTHWATCH queries the resource itself through a documented public API.
    /// All others are opened for the owner in the browser only (respecting terms of service – no scraping).
    public var hasPublicAPI: Bool {
        switch self {
        case .wikiTree, .internetArchive, .chroniclingAmerica: return true
        default: return false
        }
    }

    public var isLocal: Bool { self == .userAncestry || self == .gedcom || self == .userDNA }

    public func searchURL(given: String, surname: String, birthYear: Int?, deathYear: Int?) -> URL? {
        func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s }
        let full = q("\(given) \(surname)".trimmingCharacters(in: .whitespaces))
        switch self {
        case .familySearch:
            var s = "https://www.familysearch.org/search/record/results?q.givenName=\(q(given))&q.surname=\(q(surname))"
            if let b = birthYear { s += "&q.birthLikeDate.from=\(b - 2)&q.birthLikeDate.to=\(b + 2)" }
            if let d = deathYear { s += "&q.deathLikeDate.from=\(d - 2)&q.deathLikeDate.to=\(d + 2)" }
            return URL(string: s)
        case .wikiTree:
            return URL(string: "https://www.wikitree.com/index.php?title=Special:SearchPerson&wpFirst=\(q(given))&wpLast=\(q(surname))")
        case .findAGrave:
            var s = "https://www.findagrave.com/memorial/search?firstname=\(q(given))&lastname=\(q(surname))"
            if let b = birthYear { s += "&birthyear=\(b)&birthyearfilter=2" }
            if let d = deathYear { s += "&deathyear=\(d)&deathyearfilter=2" }
            return URL(string: s)
        case .internetArchive:
            return URL(string: "https://archive.org/search?query=%22\(full)%22")
        case .chroniclingAmerica:
            return URL(string: "https://www.loc.gov/collections/chronicling-america/?q=%22\(full)%22")
        case .nationalArchives:
            return URL(string: "https://catalog.archives.gov/search?q=%22\(full)%22")
        case .ukNationalArchives:
            return URL(string: "https://discovery.nationalarchives.gov.uk/results/r?_q=\(full)")
        case .userAncestry, .gedcom, .userDNA:
            return nil
        }
    }
}

public struct ResearchTask: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var personID: UUID
    public var category: ResearchCategory
    public var reason: String
    public var resources: [ResearchResource]
    public var priority: Int

    public init(id: UUID = UUID(), personID: UUID, category: ResearchCategory, reason: String, resources: [ResearchResource], priority: Int) {
        self.id = id
        self.personID = personID
        self.category = category
        self.reason = reason
        self.resources = resources
        self.priority = priority
    }
}

public struct ResearchPlan: Sendable {
    public var personID: UUID
    public var tasks: [ResearchTask]
    public var blocked: [String]
}

public enum ResearchPlanner {
    public static func plan(for personID: UUID, in tree: FamilyTree, currentYear: Int = Calendar(identifier: .gregorian).component(.year, from: Date())) -> ResearchPlan {
        guard let p = tree.persons[personID] else { return ResearchPlan(personID: personID, tasks: [], blocked: ["Person not found"]) }
        var tasks: [ResearchTask] = []
        var blocked: [String] = []
        let living = p.status.isProtectedAsLiving
        let archives: [ResearchResource] = [.familySearch, .wikiTree, .internetArchive]

        func add(_ c: ResearchCategory, _ reason: String, _ r: [ResearchResource], _ prio: Int) {
            if living && !c.allowedForLiving {
                blocked.append("\(c.rawValue): skipped – \(p.fullName) is living or of unknown status. Only information they voluntarily share may be added.")
                return
            }
            tasks.append(ResearchTask(personID: p.id, category: c, reason: reason, resources: r, priority: prio))
        }

        if p.birth?.date == nil { add(.birth, "Birth date unknown", archives + [.chroniclingAmerica], 1) }
        else if p.birth?.place == nil { add(.birth, "Birth place unknown", archives, 2) }
        let parents = tree.parents(of: p.id)
        if parents.isEmpty { add(.relationships, "No parents recorded", [.familySearch, .wikiTree, .gedcom, .userAncestry], 1) }
        else if parents.count == 1 { add(.relationships, "Only one parent recorded", [.familySearch, .wikiTree, .userAncestry], 2) }
        if p.status == .deceased {
            if p.death?.date == nil { add(.death, "Death date unknown", archives + [.findAGrave], 1) }
            if p.firstEvent(.burial) == nil { add(.cemetery, "No burial / cemetery record", [.findAGrave, .familySearch], 2) }
            if p.firstEvent(.obituary) == nil, (p.deathYear ?? 0) > 1850 { add(.obituary, "No obituary attached", [.chroniclingAmerica, .internetArchive, .findAGrave], 3) }
        }
        if !tree.partnerships.contains(where: { $0.involves(p.id) }), let by = p.birthYear, currentYear - by > 25 {
            add(.marriage, "No marriage or partnership recorded", archives, 3)
        }
        if let by = p.birthYear, !living {
            let end = p.deathYear ?? min(by + 100, currentYear)
            let censusYears = stride(from: 1790, through: 1950, by: 10).filter { $0 >= by && $0 <= end }
            let have = Set(p.events.filter { $0.type == .census }.compactMap { $0.date?.year })
            let missing = censusYears.filter { !have.contains($0) }
            if !missing.isEmpty { add(.census, "Missing census years: \(missing.prefix(6).map(String.init).joined(separator: ", "))", [.familySearch, .nationalArchives, .internetArchive], 3) }
            if p.sex != .female, (1840...1930).contains(by), p.firstEvent(.military) == nil {
                add(.military, "Possible military service era (born \(by)) – no record attached", [.nationalArchives, .familySearch, .ukNationalArchives], 4)
            }
            if p.firstEvent(.residence) == nil { add(.residences, "No historical residences recorded", [.familySearch, .internetArchive], 4) }
            if p.firstEvent(.occupation) == nil { add(.occupations, "No occupation recorded", [.familySearch, .chroniclingAmerica], 5) }
            add(.newspapers, "Search historical newspapers for mentions", [.chroniclingAmerica, .internetArchive], 5)
        }
        if p.events.isEmpty && p.notes.isEmpty { add(.names, "Very little is known – confirm full and previous names", [.gedcom, .userAncestry, .familySearch], 2) }
        let adoptiveLinks = tree.parentLinks(of: p.id).filter { $0.type == .adoptive }
        if !adoptiveLinks.isEmpty && !tree.parentLinks(of: p.id).contains(where: { $0.type == .biological }) {
            add(.biological, "Adoptive parents recorded; biological branch unknown (only with the person's consent if living)", [.userDNA, .userAncestry], 3)
        }
        return ResearchPlan(personID: p.id, tasks: tasks.sorted { $0.priority < $1.priority }, blocked: blocked)
    }

    /// Proposes the people across the whole tree whose research would add the most information.
    public static func proposals(for tree: FamilyTree, limit: Int = 10) -> [ResearchTask] {
        tree.persons.keys.flatMap { plan(for: $0, in: tree).tasks }
            .sorted { ($0.priority, tree.persons[$0.personID]?.fullName ?? "") < ($1.priority, tree.persons[$1.personID]?.fullName ?? "") }
            .prefix(limit).map { $0 }
    }
}

// MARK: - Famous relative research

public enum FamousCategory: String, CaseIterable, Codable, Sendable {
    case royalty = "British & European royalty"
    case presidents = "United States presidents"
    case hollywood = "Hollywood actors"
    case marvel = "Marvel actors"
    case hungerGames = "Hunger Games actors"
    case percyJackson = "Percy Jackson actors"
    case onceUponATime = "Once Upon a Time actors"
    case strangerThings = "Stranger Things actors"
    case disney = "Disney stars"
    case musicians = "Singers & musicians"
    case broadway = "Broadway performers"
    case reality = "Reality competition stars"

    public var priority: Int { FamousCategory.allCases.firstIndex(of: self)! + 1 }

    /// Public WikiTree categories/projects used as a starting point. These hold published, sourced trees of notable people.
    public var wikiTreeStartingPoint: URL? {
        switch self {
        case .royalty: return URL(string: "https://www.wikitree.com/wiki/Project:European_Aristocrats")
        case .presidents: return URL(string: "https://www.wikitree.com/wiki/Category:Presidents_of_the_United_States")
        default: return URL(string: "https://www.wikitree.com/wiki/Project:Notables")
        }
    }
}

public struct FamousResearchLead: Hashable, Identifiable, Sendable {
    public var id: String { "\(category.rawValue)-\(ancestorID)" }
    public var category: FamousCategory
    public var ancestorID: UUID
    public var rationale: String
    /// Always false: a lead is a suggestion to research, never a claimed connection.
    public let isConfirmedConnection = false
}

public enum FamousResearch {
    /// Ranks the tree's deceased, well-documented ancestors as starting points for each famous-relative category.
    /// Leads are research suggestions only – a connection is never asserted without sourced, owner-approved evidence.
    public static func leads(for ownerID: UUID, tree: FamilyTree, categories: [FamousCategory] = FamousCategory.allCases) -> [FamousResearchLead] {
        let ancestors = tree.ancestors(of: ownerID, includeAdoptive: true)
        let deceased: [(Person, Int)] = ancestors.compactMap { entry -> (Person, Int)? in
            guard let p = tree.persons[entry.key], p.status == .deceased else { return nil }
            return (p, entry.value.generation)
        }
        var out: [FamousResearchLead] = []
        for category in categories.sorted(by: { $0.priority < $1.priority }) {
            let earlyOnly = category == .royalty || category == .presidents
            let pool = deceased.filter { earlyOnly ? (($0.0.birthYear ?? 9999) < 1900 || $0.1 >= 3) : true }
                .sorted { ($0.1, $0.0.fullName) > ($1.1, $1.0.fullName) }
                .prefix(3)
            for (person, gen) in pool {
                out.append(FamousResearchLead(category: category, ancestorID: person.id,
                    rationale: "Generation \(gen) ancestor \(person.fullName) (\(person.lifespanText)). Compare their documented line against sourced published trees for \(category.rawValue.lowercased())."))
            }
        }
        return out
    }
}
