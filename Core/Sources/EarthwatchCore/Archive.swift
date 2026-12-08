import Foundation

// MARK: - Research proposals awaiting owner review (workflow steps 10–11)

public struct ResearchProposal: Codable, Hashable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case pending, approved, rejected }
    public var id: UUID
    public var personID: UUID
    public var record: CandidateRecord
    public var assessment: EvidenceAssessment
    public var status: Status
    public var createdAt: Date
    public var reviewedAt: Date?

    public init(id: UUID = UUID(), personID: UUID, record: CandidateRecord, assessment: EvidenceAssessment,
                status: Status = .pending, createdAt: Date = Date(), reviewedAt: Date? = nil) {
        self.id = id
        self.personID = personID
        self.record = record
        self.assessment = assessment
        self.status = status
        self.createdAt = createdAt
        self.reviewedAt = reviewedAt
    }
}

public enum ProposalApplier {
    /// Applies an owner-approved proposal: attaches a citation and fills only *missing* facts. Never overwrites existing data.
    public static func apply(_ proposal: ResearchProposal, to tree: inout FamilyTree, approvedAt: Date = Date()) -> [String] {
        guard var person = tree.persons[proposal.personID] else { return [] }
        var changes: [String] = []
        let r = proposal.record
        let citation = SourceCitation(title: r.title, repository: r.resource.rawValue, url: r.url,
                                      quality: r.isPrimarySource ? .primary : .secondary, accessed: approvedAt,
                                      note: "Approved by owner. Confidence estimate \(Int(proposal.assessment.confidence * 100))%. " + (r.snippet ?? ""))
        tree.sources[citation.id] = citation
        changes.append("Attached source: \(r.title)")
        if let by = r.birthYear, person.birth?.date == nil {
            var e = person.birth ?? LifeEvent(type: .birth)
            e.date = GenealogyDate(year: by, qualifier: .about)
            if e.place == nil { e.place = r.place }
            e.citationIDs.append(citation.id)
            person.upsertEvent(e)
            changes.append("Added birth year ABT \(by)")
        } else if var b = person.birth {
            b.citationIDs.append(citation.id)
            person.upsertEvent(b)
        }
        if let dy = r.deathYear, person.death?.date == nil, person.status != .living {
            var e = person.death ?? LifeEvent(type: .death)
            e.date = GenealogyDate(year: dy, qualifier: .about)
            e.citationIDs.append(citation.id)
            person.upsertEvent(e)
            person.status = .deceased
            changes.append("Added death year ABT \(dy)")
        }
        person.notes.append("Research (\(r.resource.rawValue)): \(r.title)\(r.url.map { " – \($0)" } ?? "")")
        tree.persons[person.id] = person
        return changes
    }
}

// MARK: - Media & archives (FAMILY FILES)

public enum MediaKind: String, Codable, Sendable { case photo, video, document }

public struct MediaItem: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var kind: MediaKind
    /// Name of the encrypted file inside the app's protected media directory.
    public var fileName: String
    public var originalFileName: String?
    public var createdAt: Date
    public var source: ImageSource
    public var personIDs: [UUID]
    public var collection: String?
    public var caption: String
    public var faceCount: Int

    public init(id: UUID = UUID(), kind: MediaKind, fileName: String, originalFileName: String? = nil, createdAt: Date = Date(),
                source: ImageSource, personIDs: [UUID] = [], collection: String? = nil, caption: String = "", faceCount: Int = 0) {
        self.id = id
        self.kind = kind
        self.fileName = fileName
        self.originalFileName = originalFileName
        self.createdAt = createdAt
        self.source = source
        self.personIDs = personIDs
        self.collection = collection
        self.caption = caption
        self.faceCount = faceCount
    }
}

public enum ArchiveSection: String, Codable, CaseIterable, Identifiable, Sendable {
    public var id: String { rawValue }
    case biography = "Biography", relationships = "Family relationships", photographs = "Photographs", videos = "Videos",
         documents = "Historical documents", records = "Genealogy records", notes = "Research notes", citations = "Source citations",
         locations = "Confirmed historical locations", checkIns = "Voluntary safety check-ins"
}

public struct ArchiveItem: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var personID: UUID
    public var section: ArchiveSection
    public var title: String
    public var body: String
    public var mediaID: UUID?
    public var date: GenealogyDate?
    public var createdAt: Date

    public init(id: UUID = UUID(), personID: UUID, section: ArchiveSection, title: String, body: String = "", mediaID: UUID? = nil,
                date: GenealogyDate? = nil, createdAt: Date = Date()) {
        self.id = id
        self.personID = personID
        self.section = section
        self.title = title
        self.body = body
        self.mediaID = mediaID
        self.date = date
        self.createdAt = createdAt
    }
}

public struct TimelineEntry: Hashable, Identifiable, Sendable {
    public var id: String
    public var sortValue: Double
    public var dateText: String
    public var title: String
    public var detail: String?
    public var isDocumented: Bool
}

public enum MemorialTimeline {
    /// Builds a timeline from documented events only; undated events are listed last and flagged.
    public static func build(for person: Person, tree: FamilyTree, archive: [ArchiveItem] = []) -> [TimelineEntry] {
        var entries: [TimelineEntry] = []
        for e in person.events {
            let label: String = {
                switch e.type {
                case .birth: return "Born"
                case .death: return "Died"
                case .burial: return "Buried"
                case .marriage: return "Married"
                case .residence: return "Lived"
                case .census: return "Census record"
                case .military: return "Military service"
                case .occupation: return "Worked as \(e.detail ?? "—")"
                case .immigration: return "Immigrated"
                default: return e.type.rawValue.capitalized
                }
            }()
            entries.append(TimelineEntry(id: e.id.uuidString, sortValue: e.date?.sortValue ?? .greatestFiniteMagnitude,
                                         dateText: e.date?.raw ?? "Undated", title: label + (e.place.map { " · \($0)" } ?? ""),
                                         detail: e.type == .occupation ? nil : e.detail, isDocumented: !e.citationIDs.isEmpty))
        }
        for p in tree.partnerships where p.involves(person.id) {
            guard let other = p.other(than: person.id).flatMap({ tree.persons[$0] }) else { continue }
            if let m = p.marriage {
                entries.append(TimelineEntry(id: p.id.uuidString, sortValue: m.date?.sortValue ?? .greatestFiniteMagnitude,
                                             dateText: m.date?.raw ?? "Undated", title: "Married \(other.fullName)" + (m.place.map { " · \($0)" } ?? ""),
                                             detail: nil, isDocumented: !m.citationIDs.isEmpty))
            }
        }
        for child in tree.children(of: person.id) {
            guard let b = child.birth?.date else { continue }
            entries.append(TimelineEntry(id: "child-\(child.id)", sortValue: b.sortValue ?? .greatestFiniteMagnitude, dateText: b.raw,
                                         title: "Child born: \(child.fullName)", detail: nil, isDocumented: !(child.birth?.citationIDs.isEmpty ?? true)))
        }
        for a in archive where a.personID == person.id && a.date != nil {
            entries.append(TimelineEntry(id: a.id.uuidString, sortValue: a.date?.sortValue ?? .greatestFiniteMagnitude,
                                         dateText: a.date?.raw ?? "", title: a.title, detail: a.body.isEmpty ? nil : a.body, isDocumented: true))
        }
        return entries.sorted { $0.sortValue < $1.sortValue }
    }
}
