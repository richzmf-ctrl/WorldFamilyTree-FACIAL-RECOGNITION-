import Foundation
import SwiftUI
import UIKit

struct PendingImport: Identifiable {
    let id = UUID()
    var treeName: String
    var people: [UUID: Person]
    var firstPersonID: UUID?
    var matches: [MergeCandidate]
}

enum LinkRole: String, Identifiable, CaseIterable {
    case father, mother, spouse, child
    var id: String { rawValue }
    var title: String {
        switch self {
        case .father: return "Father"
        case .mother: return "Mother"
        case .spouse: return "Spouse"
        case .child: return "Child"
        }
    }
}

struct ExportFile: Identifiable {
    let id = UUID()
    let url: URL
}

@MainActor
final class TreeStore: ObservableObject {
    @Published var data = TreeData() {
        didSet {
            dataVersion &+= 1
            scheduleSave()
        }
    }
    @Published var pendingImport: PendingImport?
    @Published var importError: String?

    private var dataVersion = 0
    private var saveItem: DispatchWorkItem?
    private var homeAncestorCache: (version: Int, home: UUID, ancestors: [UUID: Int])?
    private let imageCache = NSCache<NSString, UIImage>()

    static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var dataURL: URL { documentsURL.appendingPathComponent("worldfamilytree.json") }
    static var facesDirectory: URL {
        let url = documentsURL.appendingPathComponent("Faces", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    init() {
        if let raw = try? Data(contentsOf: Self.dataURL),
           let decoded = try? JSONDecoder().decode(TreeData.self, from: raw) {
            data = decoded
        }
    }

    private func scheduleSave() {
        saveItem?.cancel()
        let snapshot = data
        let item = DispatchWorkItem {
            if let encoded = try? JSONEncoder().encode(snapshot) {
                try? encoded.write(to: TreeStore.dataURL, options: .atomic)
            }
        }
        saveItem = item
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    // MARK: - Lookup

    func person(_ id: UUID?) -> Person? {
        guard let id else { return nil }
        return data.people[id]
    }

    var homePerson: Person? { person(data.homePersonID) }

    var allPeople: [Person] {
        data.people.values.sorted {
            ($0.surname.lowercased(), $0.givenName.lowercased()) < ($1.surname.lowercased(), $1.givenName.lowercased())
        }
    }

    func search(_ query: String) -> [Person] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return allPeople }
        return allPeople.filter { p in
            p.fullName.lowercased().contains(q)
                || (p.birthPlace ?? "").lowercased().contains(q)
                || (p.deathPlace ?? "").lowercased().contains(q)
                || (p.birthDate ?? "").lowercased().contains(q)
                || p.sourceTree.lowercased().contains(q)
        }
    }

    var famousPeople: [Person] {
        data.people.values.filter { $0.isFamous }.sorted { ($0.birthYear ?? 0) > ($1.birthYear ?? 0) }
    }

    var surnameCount: Int {
        Set(data.people.values.map { $0.surname.lowercased() }.filter { !$0.isEmpty }).count
    }

    func children(of id: UUID) -> [Person] {
        data.people.values
            .filter { $0.fatherID == id || $0.motherID == id }
            .sorted { ($0.birthYear ?? 9999) < ($1.birthYear ?? 9999) }
    }

    func siblings(of id: UUID) -> [Person] {
        guard let p = person(id) else { return [] }
        return data.people.values.filter { other in
            other.id != id && (
                (p.fatherID != nil && other.fatherID == p.fatherID) ||
                (p.motherID != nil && other.motherID == p.motherID)
            )
        }
        .sorted { ($0.birthYear ?? 9999) < ($1.birthYear ?? 9999) }
    }

    func spouses(of id: UUID) -> [Person] {
        var ids = Set(person(id)?.spouseIDs ?? [])
        for child in children(of: id) {
            if let f = child.fatherID, f != id { ids.insert(f) }
            if let m = child.motherID, m != id { ids.insert(m) }
        }
        return ids.compactMap { person($0) }.sorted { $0.fullName < $1.fullName }
    }

    // MARK: - Relationships

    func homeAncestors() -> [UUID: Int]? {
        guard let home = data.homePersonID else { return nil }
        if let cache = homeAncestorCache, cache.version == dataVersion, cache.home == home {
            return cache.ancestors
        }
        let ancestors = RelationshipCalculator.ancestors(of: home, people: data.people)
        homeAncestorCache = (dataVersion, home, ancestors)
        return ancestors
    }

    func relationship(to id: UUID) -> Relationship? {
        guard let home = data.homePersonID else { return nil }
        return RelationshipCalculator.relationship(from: home, to: id, people: data.people, ancestorsOfA: homeAncestors())
    }

    func bloodKind(to id: UUID) -> BloodKind? {
        guard let home = data.homePersonID else { return nil }
        return RelationshipCalculator.bloodKind(from: home, to: id, people: data.people, ancestorsOfA: homeAncestors())?.kind
    }

    func relationshipLabel(to id: UUID) -> String? {
        guard let rel = relationship(to: id) else { return nil }
        if rel.label == "Self" { return "You (home person)" }
        return "Your " + rel.label
    }

    func isAncestorOfHome(_ id: UUID) -> Bool {
        guard let anc = homeAncestors(), let g = anc[id] else { return false }
        return g > 0
    }

    // MARK: - Editing

    func upsert(_ person: Person) {
        data.people[person.id] = person
        if data.homePersonID == nil { data.homePersonID = person.id }
    }

    func setHome(_ id: UUID) {
        data.homePersonID = id
    }

    func delete(_ id: UUID) {
        var d = data
        d.people[id] = nil
        for key in Array(d.people.keys) {
            guard var p = d.people[key] else { continue }
            var changed = false
            if p.fatherID == id { p.fatherID = nil; changed = true }
            if p.motherID == id { p.motherID = nil; changed = true }
            if p.spouseIDs.contains(id) { p.spouseIDs.removeAll { $0 == id }; changed = true }
            if changed { d.people[key] = p }
        }
        for face in d.faces where face.personID == id {
            try? FileManager.default.removeItem(at: Self.facesDirectory.appendingPathComponent(face.imageFileName))
        }
        d.faces.removeAll { $0.personID == id }
        d.findings.removeAll { $0.personID == id }
        for i in d.dnaMatches.indices where d.dnaMatches[i].linkedPersonID == id {
            d.dnaMatches[i].linkedPersonID = nil
        }
        if d.homePersonID == id { d.homePersonID = nil }
        data = d
    }

    static func marry(_ d: inout TreeData, _ a: UUID, _ b: UUID) {
        guard a != b, d.people[a] != nil, d.people[b] != nil else { return }
        if d.people[a]?.spouseIDs.contains(b) == false { d.people[a]?.spouseIDs.append(b) }
        if d.people[b]?.spouseIDs.contains(a) == false { d.people[b]?.spouseIDs.append(a) }
    }

    /// Links `relativeID` to `anchorID` in the given role ("relative is anchor's father", etc).
    func link(_ relativeID: UUID, as role: LinkRole, to anchorID: UUID) {
        guard relativeID != anchorID, let anchor = data.people[anchorID], data.people[relativeID] != nil else { return }
        var d = data
        switch role {
        case .father:
            d.people[anchorID]?.fatherID = relativeID
            if d.people[relativeID]?.sex == .unknown { d.people[relativeID]?.sex = .male }
            if let m = anchor.motherID { Self.marry(&d, relativeID, m) }
        case .mother:
            d.people[anchorID]?.motherID = relativeID
            if d.people[relativeID]?.sex == .unknown { d.people[relativeID]?.sex = .female }
            if let f = anchor.fatherID { Self.marry(&d, relativeID, f) }
        case .spouse:
            Self.marry(&d, anchorID, relativeID)
        case .child:
            if anchor.sex == .female {
                d.people[relativeID]?.motherID = anchorID
            } else {
                d.people[relativeID]?.fatherID = anchorID
            }
            if anchor.spouseIDs.count == 1, let spouse = anchor.spouseIDs.first {
                if anchor.sex == .female {
                    if d.people[relativeID]?.fatherID == nil { d.people[relativeID]?.fatherID = spouse }
                } else {
                    if d.people[relativeID]?.motherID == nil { d.people[relativeID]?.motherID = spouse }
                }
            }
        }
        data = d
    }

    func unlink(_ relativeID: UUID, from anchorID: UUID) {
        var d = data
        if d.people[anchorID]?.fatherID == relativeID { d.people[anchorID]?.fatherID = nil }
        if d.people[anchorID]?.motherID == relativeID { d.people[anchorID]?.motherID = nil }
        if d.people[relativeID]?.fatherID == anchorID { d.people[relativeID]?.fatherID = nil }
        if d.people[relativeID]?.motherID == anchorID { d.people[relativeID]?.motherID = nil }
        d.people[anchorID]?.spouseIDs.removeAll { $0 == relativeID }
        d.people[relativeID]?.spouseIDs.removeAll { $0 == anchorID }
        data = d
    }

    func markResearched(_ id: UUID) {
        data.people[id]?.lastResearched = Date()
    }

    func eraseAll() {
        try? FileManager.default.removeItem(at: Self.facesDirectory)
        imageCache.removeAllObjects()
        data = TreeData()
    }

    // MARK: - Faces

    func addFace(personID: UUID, image: UIImage, featurePrint: Data?, revision: Int, encoding: Data?) {
        let name = UUID().uuidString + ".jpg"
        if let jpg = image.jpegData(compressionQuality: 0.85) {
            try? jpg.write(to: Self.facesDirectory.appendingPathComponent(name))
        }
        data.faces.append(FaceSample(personID: personID, imageFileName: name, featurePrint: featurePrint, revision: revision, encoding: encoding))
    }

    private var upgradingFaces = false

    /// Computes face_recognition encodings for faces tagged before the engine was added.
    func upgradeFaceEncodings() {
        guard !upgradingFaces, FaceEngine.usesFaceRecognition else { return }
        let pending = data.faces.filter { $0.encoding == nil }
        guard !pending.isEmpty else { return }
        upgradingFaces = true
        let jobs: [(UUID, URL)] = pending.map { ($0.id, Self.facesDirectory.appendingPathComponent($0.imageFileName)) }
        Task.detached(priority: .utility) {
            var results: [UUID: Data] = [:]
            for (id, url) in jobs {
                guard let img = UIImage(contentsOfFile: url.path), let enc = FaceEngine.encoding(forCrop: img) else { continue }
                results[id] = enc
            }
            await MainActor.run {
                for i in self.data.faces.indices {
                    if let enc = results[self.data.faces[i].id] { self.data.faces[i].encoding = enc }
                }
                self.upgradingFaces = false
            }
        }
    }

    func removeFace(_ sample: FaceSample) {
        try? FileManager.default.removeItem(at: Self.facesDirectory.appendingPathComponent(sample.imageFileName))
        data.faces.removeAll { $0.id == sample.id }
    }

    func faces(for personID: UUID) -> [FaceSample] {
        data.faces.filter { $0.personID == personID }
    }

    func image(for sample: FaceSample) -> UIImage? {
        let key = sample.imageFileName as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        guard let img = UIImage(contentsOfFile: Self.facesDirectory.appendingPathComponent(sample.imageFileName).path) else { return nil }
        imageCache.setObject(img, forKey: key)
        return img
    }

    func portrait(for personID: UUID) -> UIImage? {
        guard let sample = data.faces.last(where: { $0.personID == personID }) else { return nil }
        return image(for: sample)
    }

    var taggedPeopleCount: Int { Set(data.faces.map { $0.personID }).count }

    // MARK: - Findings

    func addFinding(_ finding: ResearchFinding) {
        if data.findings.contains(where: { $0.personID == finding.personID && $0.kind == finding.kind && $0.wikidataID == finding.wikidataID }) {
            return
        }
        data.findings.insert(finding, at: 0)
        if data.findings.count > 2000 { data.findings.removeLast(data.findings.count - 2000) }
    }

    func setFindingStatus(_ id: UUID, _ status: FindingStatus) {
        guard let i = data.findings.firstIndex(where: { $0.id == id }) else { return }
        data.findings[i].status = status
    }

    func findings(for personID: UUID) -> [ResearchFinding] {
        data.findings.filter { $0.personID == personID && $0.status != .dismissed }
    }

    // MARK: - Research order

    func researchOrder(skipRecent: Bool) -> [UUID] {
        var order: [UUID] = []
        var seen = Set<UUID>()
        if let anc = homeAncestors() {
            for (id, _) in anc.sorted(by: { $0.value < $1.value }) {
                order.append(id)
                seen.insert(id)
            }
        }
        for p in data.people.values.sorted(by: { ($0.birthYear ?? 9999) < ($1.birthYear ?? 9999) }) where !seen.contains(p.id) {
            order.append(p.id)
        }
        if skipRecent {
            let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
            order = order.filter { id in
                guard let p = data.people[id] else { return false }
                return (p.lastResearched ?? .distantPast) < cutoff
            }
        }
        return order
    }

    // MARK: - Wikidata integration

    func applyWikidata(id qid: String, description: String?, to personID: UUID) {
        data.people[personID]?.wikidataID = qid
        data.people[personID]?.isFamous = true
        if let description, !description.isEmpty {
            data.people[personID]?.famousDescription = description
        }
    }

    static func person(from e: WDEntity, places: [String: String]) -> Person {
        var p = Person()
        var parts = e.label.split(separator: " ").map(String.init)
        if parts.count > 1 {
            p.surname = parts.removeLast()
            p.givenName = parts.joined(separator: " ")
        } else {
            p.givenName = e.label
        }
        p.sex = e.sex
        p.birthDate = e.birth?.gedcom
        p.deathDate = e.death?.gedcom
        p.birthPlace = e.birthPlaces.first.flatMap { places[$0] }
        p.deathPlace = e.deathPlaces.first.flatMap { places[$0] }
        p.wikidataID = e.id
        p.isFamous = true
        p.famousDescription = e.description
        p.sourceTree = "Jarvis · Wikidata"
        return p
    }

    enum WikidataRole { case father, mother, child, spouse }

    func applyWikiTree(key: String, to personID: UUID) {
        data.people[personID]?.wikiTreeID = key
    }

    /// True when a person may still be alive. Jarvis never searches public records for living people.
    func isLikelyLiving(_ id: UUID) -> Bool {
        guard let p = person(id) else { return true }
        if p.deathDate != nil || p.deathPlace != nil { return false }
        let year = Calendar.current.component(.year, from: Date())
        if let b = p.birthYear { return b > year - 100 }
        if let gen = homeAncestors()?[id], gen >= 3 { return false }
        let childYears = children(of: id).compactMap { $0.birthYear }
        if let oldest = childYears.min(), oldest < year - 90 { return false }
        return true
    }

    @discardableResult
    func linkWikidataRelative(_ e: WDEntity, places: [String: String], role: WikidataRole, of anchorID: UUID) -> (id: UUID, created: Bool)? {
        let probe = Self.person(from: e, places: places)
        let anchorQ = data.people[anchorID]?.wikidataID
        let anchorIsMother = anchorQ.map { e.mothers.contains($0) } ?? false
        return linkExternalRelative(probe, role: role, of: anchorID, anchorIsMother: anchorIsMother) { $0.wikidataID == e.id }
    }

    /// Adds (or finds and links) a relative found in an outside source. Returns the tree id and
    /// whether a new person was created. Existing people that strongly match are merged instead
    /// (this is how separate trees get combined through common ancestors).
    @discardableResult
    func linkExternalRelative(_ probe: Person, role: WikidataRole, of anchorID: UUID, anchorIsMother: Bool = false,
                              isSameRecord: (Person) -> Bool) -> (id: UUID, created: Bool)? {
        guard let anchor = data.people[anchorID] else { return nil }
        var d = data

        var targetID: UUID? = d.people.values.first(where: isSameRecord)?.id
        if targetID == nil {
            let candidates: [Person]
            switch role {
            case .father: candidates = [anchor.fatherID].compactMap { $0 }.compactMap { d.people[$0] }
            case .mother: candidates = [anchor.motherID].compactMap { $0 }.compactMap { d.people[$0] }
            case .child: candidates = d.people.values.filter { $0.fatherID == anchorID || $0.motherID == anchorID }
            case .spouse: candidates = anchor.spouseIDs.compactMap { d.people[$0] }
            }
            targetID = candidates.first(where: { TreeMerger.namesCompatible($0, probe) })?.id
        }
        if targetID == nil {
            let key = TreeMerger.soundex(TreeMerger.norm(probe.surname))
            var best: (UUID, Int)?
            for other in d.people.values where TreeMerger.soundex(TreeMerger.norm(other.surname)) == key {
                let s = TreeMerger.score(other, probe, people: d.people, otherPeople: [:]).score
                if s >= 85, s > (best?.1 ?? 0) { best = (other.id, s) }
            }
            targetID = best?.0
        }

        let id: UUID
        var created = false
        if let t = targetID, var existing = d.people[t] {
            if existing.wikidataID == nil { existing.wikidataID = probe.wikidataID }
            if existing.wikiTreeID == nil { existing.wikiTreeID = probe.wikiTreeID }
            if probe.isFamous {
                existing.isFamous = true
                if existing.famousDescription == nil { existing.famousDescription = probe.famousDescription }
            }
            if existing.birthDate == nil { existing.birthDate = probe.birthDate }
            if existing.deathDate == nil { existing.deathDate = probe.deathDate }
            if existing.birthPlace == nil { existing.birthPlace = probe.birthPlace }
            if existing.deathPlace == nil { existing.deathPlace = probe.deathPlace }
            if existing.sex == .unknown { existing.sex = probe.sex }
            d.people[t] = existing
            id = t
        } else {
            d.people[probe.id] = probe
            id = probe.id
            created = true
        }

        guard id != anchorID else { return nil }
        switch role {
        case .father:
            if d.people[anchorID]?.fatherID == nil { d.people[anchorID]?.fatherID = id }
            if let m = d.people[anchorID]?.motherID, d.people[anchorID]?.fatherID == id { Self.marry(&d, id, m) }
        case .mother:
            if d.people[anchorID]?.motherID == nil { d.people[anchorID]?.motherID = id }
            if let f = d.people[anchorID]?.fatherID, d.people[anchorID]?.motherID == id { Self.marry(&d, id, f) }
        case .child:
            if anchor.sex == .female || anchorIsMother {
                if d.people[id]?.motherID == nil { d.people[id]?.motherID = anchorID }
            } else {
                if d.people[id]?.fatherID == nil { d.people[id]?.fatherID = anchorID }
            }
        case .spouse:
            Self.marry(&d, anchorID, id)
        }
        data = d
        return (id, created)
    }

    // MARK: - GEDCOM import / export

    func prepareImport(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let raw = try Data(contentsOf: url)
            let bytes = [UInt8](raw.prefix(2))
            let isUTF16 = bytes == [0xFF, 0xFE] || bytes == [0xFE, 0xFF]
            let text = (isUTF16 ? String(data: raw, encoding: .utf16) : String(data: raw, encoding: .utf8))
                ?? String(data: raw, encoding: .isoLatin1)
                ?? ""
            prepareImport(text: text, treeName: url.deletingPathExtension().lastPathComponent)
        } catch {
            importError = "Couldn't read that file: \(error.localizedDescription)"
        }
    }

    func prepareImport(text: String, treeName: String) {
        let people = GEDCOM.parse(text, treeName: treeName)
        guard !people.isEmpty else {
            importError = "No people were found in that file. Make sure it is a GEDCOM (.ged) export."
            return
        }
        var dict: [UUID: Person] = [:]
        for p in people { dict[p.id] = p }
        let matches = data.people.isEmpty ? [] : TreeMerger.findMatches(existing: data.people, incoming: dict)
        pendingImport = PendingImport(treeName: treeName, people: dict, firstPersonID: people.first?.id, matches: matches)
    }

    @discardableResult
    func commitImport(_ pending: PendingImport, combine: Bool, minScore: Int) -> (added: Int, merged: Int) {
        var d = data
        let wasEmpty = d.people.isEmpty
        var mapping: [UUID: UUID] = [:]
        if combine {
            for m in pending.matches where m.score >= minScore {
                mapping[m.incomingID] = m.existingID
            }
        }
        let result = TreeMerger.merge(into: &d.people, incoming: pending.people, mapping: mapping)
        if wasEmpty || d.homePersonID == nil {
            d.homePersonID = pending.firstPersonID
        }
        if !mapping.isEmpty {
            let f = ResearchFinding(
                personID: d.homePersonID ?? pending.firstPersonID ?? UUID(),
                kind: .treeMerge,
                title: "Combined “\(pending.treeName)” with your tree",
                detail: "\(result.merged) shared people merged, \(result.added) new people added.",
                confidence: 100,
                status: .accepted
            )
            d.findings.insert(f, at: 0)
        }
        data = d
        pendingImport = nil
        return result
    }

    func exportGEDCOMFile() -> ExportFile? {
        let text = GEDCOM.export(Array(data.people.values), homeID: data.homePersonID)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("WorldFamilyTree.ged")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return ExportFile(url: url)
        } catch {
            return nil
        }
    }

    // MARK: - DNA

    func addDNAMatches(_ matches: [DNAMatch]) {
        var d = data
        for m in matches {
            if let i = d.dnaMatches.firstIndex(where: { $0.name.lowercased() == m.name.lowercased() }) {
                var existing = d.dnaMatches[i]
                existing.sharedCM = m.sharedCM
                existing.longestBlock = m.longestBlock ?? existing.longestBlock
                if !m.ancestralSurnames.isEmpty { existing.ancestralSurnames = m.ancestralSurnames }
                existing.yHaplogroup = m.yHaplogroup ?? existing.yHaplogroup
                existing.mtHaplogroup = m.mtHaplogroup ?? existing.mtHaplogroup
                d.dnaMatches[i] = existing
            } else {
                d.dnaMatches.append(m)
            }
        }
        d.dnaMatches.sort { $0.sharedCM > $1.sharedCM }
        data = d
    }

    func updateDNAMatch(_ m: DNAMatch) {
        if let i = data.dnaMatches.firstIndex(where: { $0.id == m.id }) {
            data.dnaMatches[i] = m
        } else {
            data.dnaMatches.append(m)
        }
    }

    func paternalLine(from id: UUID) -> [Person] {
        var line: [Person] = []
        var cur = person(id)
        var seen = Set<UUID>()
        while let p = cur, !seen.contains(p.id) {
            line.append(p)
            seen.insert(p.id)
            cur = person(p.fatherID)
        }
        return line
    }

    func maternalLine(from id: UUID) -> [Person] {
        var line: [Person] = []
        var cur = person(id)
        var seen = Set<UUID>()
        while let p = cur, !seen.contains(p.id) {
            line.append(p)
            seen.insert(p.id)
            cur = person(p.motherID)
        }
        return line
    }

    /// Everyone whose direct father-line reaches the same earliest known ancestor (shares Y-DNA if male).
    func yDNASharers(of id: UUID) -> [Person] {
        guard let root = paternalLine(from: id).last?.id else { return [] }
        return data.people.values.filter { p in
            p.id != id && p.sex == .male && paternalLine(from: p.id).last?.id == root
        }.sorted { $0.fullName < $1.fullName }
    }

    func mtDNASharers(of id: UUID) -> [Person] {
        guard let root = maternalLine(from: id).last?.id else { return [] }
        return data.people.values.filter { p in
            p.id != id && maternalLine(from: p.id).last?.id == root
        }.sorted { $0.fullName < $1.fullName }
    }
}
