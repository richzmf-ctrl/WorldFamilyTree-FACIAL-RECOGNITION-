import Foundation

struct MergeCandidate: Identifiable {
    let id = UUID()
    let existingID: UUID
    let incomingID: UUID
    let score: Int
    let reasons: [String]
}

/// Finds the same person in two trees and combines them.
enum TreeMerger {
    static func norm(_ s: String?) -> String {
        guard let s else { return "" }
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
        let kept = folded.unicodeScalars.map { CharacterSet.letters.contains($0) ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    static func firstGiven(_ p: Person) -> String {
        norm(p.givenName).split(separator: " ").first.map(String.init) ?? ""
    }

    static func soundex(_ s: String) -> String {
        let codes: [Character: Character] = [
            "b": "1", "f": "1", "p": "1", "v": "1",
            "c": "2", "g": "2", "j": "2", "k": "2", "q": "2", "s": "2", "x": "2", "z": "2",
            "d": "3", "t": "3", "l": "4", "m": "5", "n": "5", "r": "6",
        ]
        let letters = s.lowercased().filter { $0.isASCII && $0.isLetter }
        guard let first = letters.first else { return "" }
        var result = String(first).uppercased()
        var last = codes[first]
        for ch in letters.dropFirst() {
            let code = codes[ch]
            if let c = code, c != last {
                result.append(c)
                if result.count == 4 { break }
            }
            if ch != "h" && ch != "w" { last = code }
        }
        return result.padding(toLength: 4, withPad: "0", startingAt: 0)
    }

    static func namesCompatible(_ a: Person, _ b: Person) -> Bool {
        let ga = firstGiven(a), gb = firstGiven(b)
        guard !ga.isEmpty, !gb.isEmpty, ga == gb || ga.hasPrefix(gb) || gb.hasPrefix(ga) else { return false }
        if let ya = a.birthYear, let yb = b.birthYear, abs(ya - yb) > 3 { return false }
        return true
    }

    private static func placeTokens(_ s: String?) -> Set<String> {
        Set(norm(s).split(separator: " ").map(String.init).filter { $0.count > 2 })
    }

    /// 0–99 likelihood that `a` (from `people`) and `b` (from `otherPeople`) are the same person.
    static func score(_ a: Person, _ b: Person, people: [UUID: Person], otherPeople: [UUID: Person]) -> (score: Int, reasons: [String]) {
        var s = 0
        var why: [String] = []
        let sa = norm(a.surname), sb = norm(b.surname)
        guard !sa.isEmpty, !sb.isEmpty else { return (0, []) }
        if sa == sb {
            s += 30; why.append("Same surname")
        } else if soundex(sa) == soundex(sb) {
            s += 18; why.append("Similar surname")
        } else {
            return (0, [])
        }
        let ga = firstGiven(a), gb = firstGiven(b)
        guard !ga.isEmpty, !gb.isEmpty else { return (0, []) }
        if ga == gb {
            s += 30; why.append("Same given name")
        } else if ga.first == gb.first && (ga.hasPrefix(gb) || gb.hasPrefix(ga)) {
            s += 15; why.append("Similar given name")
        } else {
            return (0, [])
        }
        if a.sex != .unknown && b.sex != .unknown && a.sex != b.sex { return (0, []) }
        if let ya = a.birthYear, let yb = b.birthYear {
            switch abs(ya - yb) {
            case 0: s += 25; why.append("Born \(ya)")
            case 1: s += 18; why.append("Born ~\(ya)")
            case 2: s += 10
            case 3...5: s -= 10
            default: return (0, [])
            }
        }
        if let ya = a.deathYear, let yb = b.deathYear {
            let d = abs(ya - yb)
            if d <= 1 { s += 10; why.append("Died \(ya)") } else if d > 5 { return (0, []) }
        }
        if !placeTokens(a.birthPlace).isDisjoint(with: placeTokens(b.birthPlace)) {
            s += 5; why.append("Same birthplace")
        }
        if let fa = a.fatherID.flatMap({ people[$0] }), let fb = b.fatherID.flatMap({ otherPeople[$0] }) {
            if firstGiven(fa) == firstGiven(fb) && !firstGiven(fa).isEmpty { s += 10; why.append("Father matches") } else { s -= 10 }
        }
        if let ma = a.motherID.flatMap({ people[$0] }), let mb = b.motherID.flatMap({ otherPeople[$0] }) {
            if firstGiven(ma) == firstGiven(mb) && !firstGiven(ma).isEmpty { s += 10; why.append("Mother matches") } else { s -= 10 }
        }
        return (max(0, min(99, s)), why)
    }

    static func findMatches(existing: [UUID: Person], incoming: [UUID: Person], minScore: Int = 60) -> [MergeCandidate] {
        var index: [String: [Person]] = [:]
        for p in existing.values {
            let k = soundex(norm(p.surname))
            if !k.isEmpty { index[k, default: []].append(p) }
        }
        var all: [MergeCandidate] = []
        for q in incoming.values {
            let k = soundex(norm(q.surname))
            guard !k.isEmpty, let bucket = index[k] else { continue }
            for p in bucket {
                let r = score(p, q, people: existing, otherPeople: incoming)
                if r.score >= minScore {
                    all.append(MergeCandidate(existingID: p.id, incomingID: q.id, score: r.score, reasons: r.reasons))
                }
            }
        }
        all.sort { $0.score > $1.score }
        var usedE = Set<UUID>(), usedI = Set<UUID>()
        var result: [MergeCandidate] = []
        for c in all where !usedE.contains(c.existingID) && !usedI.contains(c.incomingID) {
            result.append(c)
            usedE.insert(c.existingID)
            usedI.insert(c.incomingID)
        }
        return result
    }

    /// Adds `incoming` to `people`; incoming people listed in `mapping` are merged into the existing person.
    @discardableResult
    static func merge(into people: inout [UUID: Person], incoming: [UUID: Person], mapping: [UUID: UUID]) -> (added: Int, merged: Int) {
        func m(_ id: UUID?) -> UUID? {
            guard let id else { return nil }
            return mapping[id] ?? id
        }
        var added = 0, merged = 0
        var spouseFixups: [(UUID, UUID)] = []
        for (iid, inc) in incoming {
            var r = inc
            r.fatherID = m(inc.fatherID)
            r.motherID = m(inc.motherID)
            r.spouseIDs = inc.spouseIDs.compactMap { m($0) }
            if let eid = mapping[iid], var ex = people[eid] {
                if ex.birthDate == nil { ex.birthDate = r.birthDate }
                if ex.birthPlace == nil { ex.birthPlace = r.birthPlace }
                if ex.deathDate == nil { ex.deathDate = r.deathDate }
                if ex.deathPlace == nil { ex.deathPlace = r.deathPlace }
                if ex.occupation == nil { ex.occupation = r.occupation }
                if ex.sex == .unknown { ex.sex = r.sex }
                if ex.fatherID == nil { ex.fatherID = r.fatherID }
                if ex.motherID == nil { ex.motherID = r.motherID }
                if ex.yDNAHaplogroup == nil { ex.yDNAHaplogroup = r.yDNAHaplogroup }
                if ex.mtDNAHaplogroup == nil { ex.mtDNAHaplogroup = r.mtDNAHaplogroup }
                if ex.wikidataID == nil { ex.wikidataID = r.wikidataID }
                if ex.wikiTreeID == nil { ex.wikiTreeID = r.wikiTreeID }
                if r.isFamous { ex.isFamous = true; ex.famousDescription = ex.famousDescription ?? r.famousDescription }
                if !r.notes.isEmpty && !ex.notes.contains(r.notes) {
                    ex.notes += (ex.notes.isEmpty ? "" : "\n\n") + "From \(r.sourceTree):\n" + r.notes
                }
                for s in r.spouseIDs where s != eid && !ex.spouseIDs.contains(s) {
                    ex.spouseIDs.append(s)
                    spouseFixups.append((s, eid))
                }
                people[eid] = ex
                merged += 1
            } else {
                people[iid] = r
                for s in r.spouseIDs { spouseFixups.append((s, iid)) }
                added += 1
            }
        }
        for (a, b) in spouseFixups where a != b {
            if people[a]?.spouseIDs.contains(b) == false { people[a]?.spouseIDs.append(b) }
        }
        return (added, merged)
    }
}
