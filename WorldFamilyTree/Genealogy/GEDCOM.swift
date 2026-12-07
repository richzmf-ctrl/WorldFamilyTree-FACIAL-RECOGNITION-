import Foundation
import UniformTypeIdentifiers

enum GEDCOM {
    static var contentTypes: [UTType] {
        var types: [UTType] = []
        if let declared = UTType("com.worldfamilytree.gedcom") { types.append(declared) }
        if let ged = UTType(filenameExtension: "ged"), !types.contains(ged) { types.append(ged) }
        types.append(contentsOf: [.plainText, .text, .data])
        return types
    }

    private struct Line {
        let level: Int
        let xref: String?
        let tag: String
        let value: String
    }

    private struct Record {
        var xref: String?
        var tag: String
        var lines: [Line]
    }

    private static func parseLines(_ text: String) -> [Line] {
        var result: [Line] = []
        let cleaned = text.replacingOccurrences(of: "\u{FEFF}", with: "")
        cleaned.enumerateLines { raw, _ in
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let sp = trimmed.firstIndex(of: " "),
                  let level = Int(trimmed[..<sp]) else { return }
            var rest = trimmed[trimmed.index(after: sp)...]
            var xref: String?
            if rest.hasPrefix("@") {
                guard let sp2 = rest.firstIndex(of: " ") else { return }
                xref = String(rest[..<sp2])
                rest = rest[rest.index(after: sp2)...]
            }
            let tag: String
            let value: String
            if let sp3 = rest.firstIndex(of: " ") {
                tag = String(rest[..<sp3]).uppercased()
                value = String(rest[rest.index(after: sp3)...])
            } else {
                tag = String(rest).uppercased()
                value = ""
            }
            result.append(Line(level: level, xref: xref, tag: tag, value: value))
        }
        return result
    }

    private static func records(_ lines: [Line]) -> [Record] {
        var recs: [Record] = []
        for line in lines {
            if line.level == 0 {
                recs.append(Record(xref: line.xref, tag: line.tag, lines: [line]))
            } else if !recs.isEmpty {
                recs[recs.count - 1].lines.append(line)
            }
        }
        return recs
    }

    static func splitName(_ value: String) -> (given: String, surname: String) {
        let parts = value.components(separatedBy: "/")
        if parts.count >= 3 {
            let given = (parts[0] + " " + parts[2...].joined(separator: " "))
                .trimmingCharacters(in: .whitespaces)
            return (given, parts[1].trimmingCharacters(in: .whitespaces))
        }
        let words = value.split(separator: " ").map(String.init)
        if words.count > 1 {
            return (words.dropLast().joined(separator: " "), words.last ?? "")
        }
        return (value.trimmingCharacters(in: .whitespaces), "")
    }

    /// Parses a GEDCOM 5.5 / 5.5.1 / 7 file into people with father/mother/spouse links.
    static func parse(_ text: String, treeName: String) -> [Person] {
        let recs = records(parseLines(text))
        var people: [Person] = []
        var indexByXref: [String: Int] = [:]
        var families: [(husb: String?, wife: String?, children: [String])] = []

        for rec in recs {
            if rec.tag == "INDI" {
                var p = Person()
                p.sourceTree = treeName
                p.gedcomID = rec.xref
                var ctx = ""
                var gotName = false
                for l in rec.lines.dropFirst() {
                    if l.level == 1 {
                        ctx = l.tag
                        switch l.tag {
                        case "NAME":
                            if !gotName {
                                let n = splitName(l.value)
                                p.givenName = n.given
                                p.surname = n.surname
                                gotName = true
                            }
                        case "SEX":
                            let v = l.value.uppercased()
                            p.sex = v.hasPrefix("M") ? .male : (v.hasPrefix("F") ? .female : .unknown)
                        case "OCCU":
                            if !l.value.isEmpty { p.occupation = l.value }
                        case "NOTE":
                            if !l.value.hasPrefix("@") {
                                p.notes += (p.notes.isEmpty ? "" : "\n") + l.value
                            }
                        case "_YDNA":
                            p.yDNAHaplogroup = l.value
                        case "_MTDNA":
                            p.mtDNAHaplogroup = l.value
                        case "_WIKIDATA":
                            p.wikidataID = l.value
                        case "_WIKITREE", "WIKITREE":
                            p.wikiTreeID = l.value
                        case "_FAMOUS":
                            p.isFamous = true
                            if !l.value.isEmpty { p.famousDescription = l.value }
                        default:
                            break
                        }
                    } else if l.level == 2 {
                        switch (ctx, l.tag) {
                        case ("NAME", "GIVN"): if p.givenName.isEmpty { p.givenName = l.value }
                        case ("NAME", "SURN"): if p.surname.isEmpty { p.surname = l.value }
                        case ("BIRT", "DATE"): p.birthDate = l.value
                        case ("BIRT", "PLAC"): p.birthPlace = l.value
                        case ("CHR", "DATE"), ("BAPM", "DATE"): if p.birthDate == nil { p.birthDate = l.value }
                        case ("CHR", "PLAC"), ("BAPM", "PLAC"): if p.birthPlace == nil { p.birthPlace = l.value }
                        case ("DEAT", "DATE"): p.deathDate = l.value
                        case ("DEAT", "PLAC"): p.deathPlace = l.value
                        case ("BURI", "DATE"): if p.deathDate == nil { p.deathDate = l.value }
                        case ("BURI", "PLAC"): if p.deathPlace == nil { p.deathPlace = l.value }
                        case ("NOTE", "CONT"): p.notes += "\n" + l.value
                        case ("NOTE", "CONC"): p.notes += l.value
                        default: break
                        }
                    }
                }
                if let x = rec.xref { indexByXref[x] = people.count }
                people.append(p)
            } else if rec.tag == "FAM" {
                var husb: String?
                var wife: String?
                var children: [String] = []
                for l in rec.lines where l.level == 1 {
                    switch l.tag {
                    case "HUSB": husb = l.value
                    case "WIFE": wife = l.value
                    case "CHIL": children.append(l.value)
                    default: break
                    }
                }
                families.append((husb, wife, children))
            }
        }

        for fam in families {
            let h = fam.husb.flatMap { indexByXref[$0] }
            let w = fam.wife.flatMap { indexByXref[$0] }
            if let h, let w, h != w {
                let hid = people[h].id
                let wid = people[w].id
                if !people[h].spouseIDs.contains(wid) { people[h].spouseIDs.append(wid) }
                if !people[w].spouseIDs.contains(hid) { people[w].spouseIDs.append(hid) }
            }
            for c in fam.children {
                guard let ci = indexByXref[c] else { continue }
                if let h, people[ci].fatherID == nil { people[ci].fatherID = people[h].id }
                if let w, people[ci].motherID == nil { people[ci].motherID = people[w].id }
            }
        }
        return people
    }

    // MARK: - Export

    private struct FamKey: Hashable {
        let husband: UUID?
        let wife: UUID?
    }

    private static func noteLines(_ tag: String, _ text: String, level: Int) -> [String] {
        let parts = text.components(separatedBy: "\n")
        guard let first = parts.first else { return [] }
        var out = ["\(level) \(tag) \(first)"]
        for p in parts.dropFirst() { out.append("\(level + 1) CONT \(p)") }
        return out
    }

    static func export(_ people: [Person], homeID: UUID?) -> String {
        var ordered = people.sorted { ($0.surname, $0.givenName) < ($1.surname, $1.givenName) }
        if let homeID, let i = ordered.firstIndex(where: { $0.id == homeID }) {
            let home = ordered.remove(at: i)
            ordered.insert(home, at: 0)
        }
        let byID = Dictionary(uniqueKeysWithValues: people.map { ($0.id, $0) })
        var xref: [UUID: String] = [:]
        for (i, p) in ordered.enumerated() { xref[p.id] = "@I\(i + 1)@" }

        func key(_ a: UUID?, _ b: UUID?) -> FamKey {
            let pa = a.flatMap { byID[$0] }
            let pb = b.flatMap { byID[$0] }
            if pa?.sex == .female || pb?.sex == .male { return FamKey(husband: b, wife: a) }
            return FamKey(husband: a, wife: b)
        }

        var famChildren: [FamKey: [UUID]] = [:]
        var famOrder: [FamKey] = []
        func touch(_ k: FamKey) {
            if famChildren[k] == nil { famChildren[k] = []; famOrder.append(k) }
        }
        for p in ordered {
            for s in p.spouseIDs where byID[s] != nil {
                touch(key(p.id, s))
            }
        }
        for p in ordered where p.fatherID != nil || p.motherID != nil {
            let k = FamKey(husband: p.fatherID.flatMap { byID[$0] != nil ? $0 : nil },
                           wife: p.motherID.flatMap { byID[$0] != nil ? $0 : nil })
            if k.husband == nil && k.wife == nil { continue }
            touch(k)
            famChildren[k, default: []].append(p.id)
        }
        var famXref: [FamKey: String] = [:]
        var famsOf: [UUID: [String]] = [:]
        var famcOf: [UUID: [String]] = [:]
        for (i, k) in famOrder.enumerated() {
            let fx = "@F\(i + 1)@"
            famXref[k] = fx
            if let h = k.husband { famsOf[h, default: []].append(fx) }
            if let w = k.wife { famsOf[w, default: []].append(fx) }
            for c in famChildren[k] ?? [] { famcOf[c, default: []].append(fx) }
        }

        var out: [String] = [
            "0 HEAD",
            "1 SOUR WorldFamilyTree",
            "2 NAME World Family Tree",
            "2 VERS 1.0",
            "1 GEDC",
            "2 VERS 5.5.1",
            "2 FORM LINEAGE-LINKED",
            "1 CHAR UTF-8",
        ]
        for p in ordered {
            guard let x = xref[p.id] else { continue }
            out.append("0 \(x) INDI")
            out.append("1 NAME \(p.givenName) /\(p.surname)/")
            if !p.givenName.isEmpty { out.append("2 GIVN \(p.givenName)") }
            if !p.surname.isEmpty { out.append("2 SURN \(p.surname)") }
            out.append("1 SEX \(p.sex.rawValue)")
            if p.birthDate != nil || p.birthPlace != nil {
                out.append("1 BIRT")
                if let d = p.birthDate { out.append("2 DATE \(d)") }
                if let pl = p.birthPlace { out.append("2 PLAC \(pl)") }
            }
            if p.deathDate != nil || p.deathPlace != nil {
                out.append("1 DEAT")
                if let d = p.deathDate { out.append("2 DATE \(d)") }
                if let pl = p.deathPlace { out.append("2 PLAC \(pl)") }
            }
            if let o = p.occupation { out.append("1 OCCU \(o)") }
            if let y = p.yDNAHaplogroup, !y.isEmpty { out.append("1 _YDNA \(y)") }
            if let m = p.mtDNAHaplogroup, !m.isEmpty { out.append("1 _MTDNA \(m)") }
            if let w = p.wikidataID { out.append("1 _WIKIDATA \(w)") }
            if let w = p.wikiTreeID { out.append("1 _WIKITREE \(w)") }
            if p.isFamous { out.append("1 _FAMOUS \(p.famousDescription ?? "")") }
            if !p.notes.isEmpty { out.append(contentsOf: noteLines("NOTE", p.notes, level: 1)) }
            for fx in famsOf[p.id] ?? [] { out.append("1 FAMS \(fx)") }
            for fx in famcOf[p.id] ?? [] { out.append("1 FAMC \(fx)") }
        }
        for k in famOrder {
            guard let fx = famXref[k] else { continue }
            out.append("0 \(fx) FAM")
            if let h = k.husband, let hx = xref[h] { out.append("1 HUSB \(hx)") }
            if let w = k.wife, let wx = xref[w] { out.append("1 WIFE \(wx)") }
            for c in famChildren[k] ?? [] {
                if let cx = xref[c] { out.append("1 CHIL \(cx)") }
            }
        }
        out.append("0 TRLR")
        return out.joined(separator: "\n") + "\n"
    }
}
