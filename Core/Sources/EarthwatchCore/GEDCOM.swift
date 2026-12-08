import Foundation

/// GEDCOM 5.5.1 importer / exporter (subset sufficient for common desktop and online genealogy exports).
public enum GEDCOM {
    public struct Node: Equatable {
        public var level: Int
        public var xref: String?
        public var tag: String
        public var value: String
        public var children: [Node] = []

        public func first(_ tag: String) -> Node? { children.first { $0.tag == tag } }
        public func all(_ tag: String) -> [Node] { children.filter { $0.tag == tag } }
        public func value(_ tag: String) -> String? { first(tag)?.value.nilIfEmpty }

        /// Value with CONT/CONC continuation lines folded in.
        public var fullText: String {
            var text = value
            for child in children {
                if child.tag == "CONC" { text += child.value }
                if child.tag == "CONT" { text += "\n" + child.value }
            }
            return text
        }
    }

    public struct ImportReport: Sendable {
        public var individuals = 0
        public var families = 0
        public var sources = 0
        public var warnings: [String] = []
    }

    public enum ImportError: Error, LocalizedError {
        case empty, notGEDCOM
        public var errorDescription: String? {
            switch self {
            case .empty: return "The file is empty."
            case .notGEDCOM: return "The file does not look like a GEDCOM file (missing 0 HEAD)."
            }
        }
    }

    // MARK: Parsing

    public static func parseNodes(_ text: String) -> [Node] {
        var roots: [Node] = []
        var stack: [Node] = []

        func attach(_ node: Node) {
            // Pop until parent level is node.level - 1
            while let last = stack.last, last.level >= node.level {
                let finished = stack.removeLast()
                if stack.isEmpty { roots.append(finished) } else { stack[stack.count - 1].children.append(finished) }
            }
            stack.append(node)
        }

        let cleaned = text.replacingOccurrences(of: "\u{FEFF}", with: "")
        for rawLine in cleaned.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            var parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).map(String.init)
            guard let level = Int(parts[0]) else { continue }
            var rest = parts.count > 1 ? parts[1] : ""
            var xref: String?
            if rest.hasPrefix("@") {
                parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
                xref = parts[0]
                rest = parts.count > 1 ? parts[1] : ""
            }
            let tagSplit = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let tag = tagSplit.first?.uppercased() ?? ""
            let value = (tagSplit.count > 1 ? tagSplit[1] : "").replacingOccurrences(of: "@@", with: "@")
            attach(Node(level: level, xref: xref, tag: tag, value: value))
        }
        while !stack.isEmpty {
            let finished = stack.removeLast()
            if stack.isEmpty { roots.append(finished) } else { stack[stack.count - 1].children.append(finished) }
        }
        return roots
    }

    public static func importTree(from text: String, referenceYear: Int = Calendar(identifier: .gregorian).component(.year, from: Date())) throws -> (FamilyTree, ImportReport) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ImportError.empty }
        let nodes = parseNodes(text)
        guard nodes.first?.tag == "HEAD" else { throw ImportError.notGEDCOM }

        var report = ImportReport()
        var tree = FamilyTree()
        var personByXref: [String: UUID] = [:]
        var sourceByXref: [String: UUID] = [:]
        // Child pedigree per (childXref, famXref)
        var pedigree: [String: ParentLinkType] = [:]

        for node in nodes where node.tag == "SOUR" {
            guard let xref = node.xref else { continue }
            let citation = SourceCitation(gedcomID: xref,
                                          title: node.first("TITL")?.fullText ?? "Untitled source",
                                          author: node.value("AUTH"),
                                          repository: node.value("PUBL") ?? node.first("REPO")?.value,
                                          url: node.value("WWW") ?? node.value("_URL"),
                                          quality: .secondary,
                                          note: node.first("NOTE")?.fullText)
            tree.sources[citation.id] = citation
            sourceByXref[xref] = citation.id
            report.sources += 1
        }

        func citations(in node: Node) -> [UUID] {
            node.all("SOUR").compactMap { s in
                if let id = sourceByXref[s.value] { return id }
                // Inline source text.
                let text = s.fullText.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { return nil }
                let c = SourceCitation(title: text, quality: .secondary)
                tree.sources[c.id] = c
                return c.id
            }
        }

        func event(from node: Node, type: EventType) -> LifeEvent {
            let map = node.first("PLAC")?.first("MAP")
            func coord(_ tag: String) -> Double? {
                guard var v = map?.value(tag) else { return nil }
                var sign = 1.0
                if v.hasPrefix("S") || v.hasPrefix("W") { sign = -1 }
                if v.hasPrefix("N") || v.hasPrefix("S") || v.hasPrefix("E") || v.hasPrefix("W") { v.removeFirst() }
                return Double(v).map { $0 * sign }
            }
            var detail = node.value.nilIfEmpty
            if detail?.uppercased() == "Y" { detail = nil }
            if type == .custom, let t = node.value("TYPE") { detail = [t, detail].compactMap { $0 }.joined(separator: ": ") }
            return LifeEvent(type: type, date: node.value("DATE").map(GenealogyDate.init(raw:)),
                             place: node.value("PLAC"), latitude: coord("LATI"), longitude: coord("LONG"),
                             detail: detail, citationIDs: citations(in: node))
        }

        for node in nodes where node.tag == "INDI" {
            guard let xref = node.xref else { continue }
            let names = node.all("NAME")
            let primary = names.first
            var given = primary?.value("GIVN") ?? ""
            var surname = primary?.value("SURN") ?? ""
            if let raw = primary?.value, given.isEmpty || surname.isEmpty {
                let parsed = parseName(raw)
                if given.isEmpty { given = parsed.given }
                if surname.isEmpty { surname = parsed.surname }
            }
            var previous: [String] = []
            for alt in names.dropFirst() {
                let s = alt.value("SURN") ?? parseName(alt.value).surname
                if !s.isEmpty, s != surname, !previous.contains(s) { previous.append(s) }
            }
            if let marriedName = primary?.value("_MARNM"), !marriedName.isEmpty { previous.append(surname); surname = marriedName }

            var person = Person(gedcomID: xref, givenName: given, surname: surname, previousSurnames: previous,
                                nickname: primary?.value("NICK"),
                                sex: Sex(rawValue: node.value("SEX")?.uppercased() ?? "U") ?? .unknown)
            for child in node.children {
                if let type = EventType(gedcomTag: child.tag) {
                    var e = event(from: child, type: type)
                    if type == .occupation, let v = child.value.nilIfEmpty { e.detail = v }
                    person.events.append(e)
                }
                if child.tag == "NOTE" { person.notes.append(child.fullText) }
                if child.tag == "FAMC", let ped = child.value("PEDI") {
                    pedigree["\(xref)|\(child.value)"] = ParentLinkType(gedcomPedigree: ped)
                }
            }
            for adop in node.all("ADOP") {
                if let famc = adop.first("FAMC") { pedigree["\(xref)|\(famc.value)"] = .adoptive }
            }
            let hasDeath = node.first("DEAT") != nil || node.first("BURI") != nil
            if hasDeath {
                person.status = .deceased
            } else if let by = person.birthYear {
                person.status = referenceYear - by > 110 ? .deceased : .living
            } else {
                person.status = .unknown
            }
            person.biography = person.notes.first ?? ""
            tree.add(person)
            personByXref[xref] = person.id
            report.individuals += 1
        }

        for node in nodes where node.tag == "FAM" {
            guard let famXref = node.xref else { continue }
            report.families += 1
            let parentIDs = [node.value("HUSB"), node.value("WIFE")].compactMap { $0 }.compactMap { personByXref[$0] }
            if parentIDs.count == 2 {
                let marriage = node.first("MARR").map { event(from: $0, type: .marriage) }
                var p = Partnership(partnerA: parentIDs[0], partnerB: parentIDs[1], marriage: marriage,
                                    divorced: node.first("DIV") != nil, gedcomID: famXref)
                if p.marriage == nil, node.first("MARR") != nil { p.marriage = LifeEvent(type: .marriage) }
                tree.partnerships.append(p)
            }
            for chil in node.all("CHIL") {
                guard let childID = personByXref[chil.value] else {
                    report.warnings.append("Family \(famXref) references missing child \(chil.value)")
                    continue
                }
                // Some exporters store the pedigree under FAM/CHIL/_FREL & _MREL.
                var type = pedigree["\(chil.value)|\(famXref)"] ?? .biological
                if let frel = chil.value("_FREL") ?? chil.value("_MREL") {
                    let t = ParentLinkType(gedcomPedigree: frel.lowercased() == "natural" ? "birth" : frel)
                    if t != .unknown { type = t }
                }
                for parentID in parentIDs {
                    if tree.link(parent: parentID, child: childID, type: type) == nil {
                        report.warnings.append("Skipped invalid or duplicate parent link in \(famXref)")
                    }
                }
            }
        }
        return (tree, report)
    }

    public static func parseName(_ raw: String) -> (given: String, surname: String) {
        let parts = raw.components(separatedBy: "/")
        if parts.count >= 2 {
            let given = (parts[0] + (parts.count > 2 ? parts[2] : "")).trimmingCharacters(in: .whitespaces)
            return (given, parts[1].trimmingCharacters(in: .whitespaces))
        }
        let words = raw.split(separator: " ").map(String.init)
        guard words.count > 1 else { return (raw.trimmingCharacters(in: .whitespaces), "") }
        return (words.dropLast().joined(separator: " "), words.last!)
    }

    // MARK: Export

    public struct ExportOptions: Sendable {
        /// Replace details of living (and unknown-status) people with "Living" placeholders.
        public var privatizeLiving: Bool
        public init(privatizeLiving: Bool = true) { self.privatizeLiving = privatizeLiving }
    }

    public static func export(_ tree: FamilyTree, options: ExportOptions = ExportOptions(), date: Date = Date()) -> String {
        var lines: [String] = []
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "d MMM yyyy"
        lines += ["0 HEAD", "1 SOUR ZMF_EARTHWATCH", "2 VERS 0.3.0", "2 NAME ZMF EARTHWATCH AI",
                  "1 DATE \(df.string(from: date).uppercased())", "1 GEDC", "2 VERS 5.5.1", "2 FORM LINEAGE-LINKED", "1 CHAR UTF-8"]

        let persons = tree.sortedPersons
        var indiXref: [UUID: String] = [:]
        for (i, p) in persons.enumerated() { indiXref[p.id] = "@I\(i + 1)@" }
        let sources = tree.sources.values.sorted { $0.title < $1.title }
        var sourXref: [UUID: String] = [:]
        for (i, s) in sources.enumerated() { sourXref[s.id] = "@S\(i + 1)@" }

        // Families: partnerships plus parent groups.
        struct Fam { var xref: String; var a: UUID?; var b: UUID?; var children: [(UUID, ParentLinkType)]; var partnership: Partnership? }
        var fams: [Fam] = []
        func famIndex(_ a: UUID?, _ b: UUID?) -> Int {
            if let i = fams.firstIndex(where: { Set([$0.a, $0.b].compactMap { $0 }) == Set([a, b].compactMap { $0 }) }) { return i }
            fams.append(Fam(xref: "@F\(fams.count + 1)@", a: a, b: b, children: [], partnership: nil))
            return fams.count - 1
        }
        for p in tree.partnerships {
            let i = famIndex(p.partnerA, p.partnerB)
            fams[i].partnership = p
        }
        for child in persons {
            let links = tree.parentLinks(of: child.id)
            guard !links.isEmpty else { continue }
            // Group parents: pair those who are partners, otherwise single-parent families.
            var remaining = links
            while let first = remaining.first {
                remaining.removeFirst()
                var partnerLink: ParentLink?
                if let j = remaining.firstIndex(where: { other in
                    other.type == first.type && tree.partnerships.contains { $0.involves(first.parentID) && $0.involves(other.parentID) }
                }) ?? (remaining.count == 1 && remaining[0].type == first.type ? 0 : nil) {
                    partnerLink = remaining.remove(at: j)
                }
                let i = famIndex(first.parentID, partnerLink?.parentID)
                fams[i].children.append((child.id, first.type))
            }
        }

        func emitEvent(_ e: LifeEvent, level: Int) {
            let tag = e.type.gedcomTag
            if e.type == .occupation || (e.type == .custom && e.detail != nil) {
                lines.append("\(level) \(tag) \(sanitize(e.detail ?? ""))")
            } else {
                lines.append("\(level) \(tag)")
                if let d = e.detail, e.type != .custom { lines.append("\(level + 1) NOTE \(sanitize(d))") }
            }
            if let d = e.date { lines.append("\(level + 1) DATE \(sanitize(d.raw))") }
            if let p = e.place {
                lines.append("\(level + 1) PLAC \(sanitize(p))")
                if let lat = e.latitude, let lon = e.longitude {
                    lines.append("\(level + 2) MAP")
                    lines.append("\(level + 3) LATI \(lat >= 0 ? "N" : "S")\(abs(lat))")
                    lines.append("\(level + 3) LONG \(lon >= 0 ? "E" : "W")\(abs(lon))")
                }
            }
            for c in e.citationIDs { if let x = sourXref[c] { lines.append("\(level + 1) SOUR \(x)") } }
        }

        for p in persons {
            let x = indiXref[p.id]!
            lines.append("0 \(x) INDI")
            let privatized = options.privatizeLiving && p.status.isProtectedAsLiving
            if privatized {
                lines.append("1 NAME Living /\(sanitize(p.surname))/")
                lines.append("1 SEX \(p.sex.rawValue)")
            } else {
                lines.append("1 NAME \(sanitize(p.givenName)) /\(sanitize(p.surname))/")
                if !p.givenName.isEmpty { lines.append("2 GIVN \(sanitize(p.givenName))") }
                if !p.surname.isEmpty { lines.append("2 SURN \(sanitize(p.surname))") }
                if let n = p.nickname { lines.append("2 NICK \(sanitize(n))") }
                for s in p.previousSurnames { lines.append("1 NAME \(sanitize(p.givenName)) /\(sanitize(s))/"); lines.append("2 TYPE aka") }
                lines.append("1 SEX \(p.sex.rawValue)")
                for e in p.events { emitEvent(e, level: 1) }
                if p.status == .deceased && p.death == nil { lines.append("1 DEAT Y") }
                for n in p.notes { appendText("NOTE", n, level: 1, into: &lines) }
            }
            for (i, f) in fams.enumerated() where f.children.contains(where: { $0.0 == p.id }) {
                lines.append("1 FAMC \(fams[i].xref)")
                if let ped = f.children.first(where: { $0.0 == p.id })?.1.gedcomPedigree, !privatized || ped != "birth" {
                    lines.append("2 PEDI \(ped)")
                }
            }
            for f in fams where f.a == p.id || f.b == p.id { lines.append("1 FAMS \(f.xref)") }
        }

        for f in fams {
            lines.append("0 \(f.xref) FAM")
            let members = [f.a, f.b].compactMap { $0 }.compactMap { tree.persons[$0] }
            var husbandUsed = false
            for m in members {
                if m.sex == .female || (husbandUsed && m.sex != .male) { lines.append("1 WIFE \(indiXref[m.id]!)") }
                else if !husbandUsed { lines.append("1 HUSB \(indiXref[m.id]!)"); husbandUsed = true }
                else { lines.append("1 WIFE \(indiXref[m.id]!)") }
            }
            if let p = f.partnership {
                let anyLiving = members.contains { $0.status.isProtectedAsLiving }
                if let m = p.marriage, !(options.privatizeLiving && anyLiving) { emitEvent(m, level: 1) }
                if p.divorced { lines.append("1 DIV Y") }
            }
            for (c, _) in f.children { if let x = indiXref[c] { lines.append("1 CHIL \(x)") } }
        }

        for s in sources {
            lines.append("0 \(sourXref[s.id]!) SOUR")
            appendText("TITL", s.title, level: 1, into: &lines)
            if let a = s.author { lines.append("1 AUTH \(sanitize(a))") }
            if let r = s.repository { lines.append("1 PUBL \(sanitize(r))") }
            if let u = s.url { lines.append("1 WWW \(sanitize(u))") }
            if let n = s.note { appendText("NOTE", n, level: 1, into: &lines) }
        }
        lines.append("0 TRLR")
        return lines.joined(separator: "\n") + "\n"
    }

    static func sanitize(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "@", with: "@@")
    }

    static func appendText(_ tag: String, _ text: String, level: Int, into lines: inout [String]) {
        let paragraphs = text.components(separatedBy: "\n")
        for (i, para) in paragraphs.enumerated() {
            let chunks = para.chunked(200)
            for (j, chunk) in chunks.enumerated() {
                let clean = chunk.replacingOccurrences(of: "@", with: "@@")
                if i == 0 && j == 0 { lines.append("\(level) \(tag) \(clean)") }
                else if j == 0 { lines.append("\(level + 1) CONT \(clean)") }
                else { lines.append("\(level + 1) CONC \(clean)") }
            }
        }
    }
}

extension String {
    var nilIfEmpty: String? {
        let t = trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    func chunked(_ size: Int) -> [String] {
        guard count > size else { return [self] }
        var result: [String] = []
        var current = startIndex
        while current < endIndex {
            let next = index(current, offsetBy: size, limitedBy: endIndex) ?? endIndex
            result.append(String(self[current..<next]))
            current = next
        }
        return result
    }
}
