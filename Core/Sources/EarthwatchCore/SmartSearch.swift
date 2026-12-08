import Foundation

// MARK: - Smarter matching helpers for JARVIS research

/// Given-name equivalence: nicknames, abbreviations and common spelling variants used in old records.
public enum GivenNames {
    static let groups: [[String]] = [
        ["william", "bill", "billy", "will", "willie", "wm", "willy"], ["robert", "bob", "bobby", "rob", "robbie", "robt"],
        ["richard", "dick", "rick", "ricky", "rich", "richd"], ["james", "jim", "jimmy", "jamie", "jas"],
        ["john", "jack", "johnny", "jno", "jon"], ["joseph", "joe", "joey", "jos"], ["charles", "charlie", "chas", "chuck"],
        ["thomas", "tom", "tommy", "thos"], ["edward", "ed", "eddie", "ted", "ned", "edw"], ["henry", "harry", "hank", "hy", "hen"],
        ["elizabeth", "eliza", "liz", "lizzie", "beth", "betsy", "betty", "bess", "bessie", "libby", "elisabeth", "lisa"],
        ["margaret", "maggie", "peggy", "meg", "marge", "margie", "madge", "greta", "margarethe"],
        ["mary", "polly", "molly", "mae", "mamie", "maria", "marie", "mollie"],
        ["catherine", "katherine", "kathryn", "katharine", "kate", "katie", "kitty", "cathy", "kathy", "caty", "katarina"],
        ["ann", "anne", "anna", "annie", "nancy", "nan", "nannie"], ["hannah", "anna", "hanna", "johanna"],
        ["sarah", "sally", "sadie", "sara"], ["frances", "fanny", "fannie", "fran"], ["francis", "frank", "franz", "francisco"],
        ["abraham", "abe", "abram"], ["benjamin", "ben", "benny", "benj"], ["samuel", "sam", "sammy"],
        ["alexander", "alex", "alec", "sandy"], ["andrew", "andy", "drew", "andreas"], ["anthony", "tony", "antonio", "anton"],
        ["daniel", "dan", "danny"], ["david", "dave", "davy"], ["frederick", "fred", "freddie", "fritz", "friedrich"],
        ["george", "georg", "jorge"], ["harold", "hal", "harry"], ["lawrence", "larry", "laurence"], ["michael", "mike", "mick", "mickey", "michel"],
        ["nicholas", "nick", "nicky", "nikolaus"], ["patrick", "pat", "paddy"], ["peter", "pete", "pieter", "pierre", "pedro"],
        ["stephen", "steven", "steve", "stephan"], ["walter", "walt", "wally"], ["albert", "al", "bert", "bertie"], ["alfred", "alf", "fred"],
        ["susan", "susanna", "susannah", "sue", "suzy", "susie"], ["dorothy", "dot", "dottie", "dolly", "dora"],
        ["eleanor", "ellen", "elinor", "nell", "nellie", "ella", "nora", "elenor"], ["helen", "nell", "nellie", "lena", "helena"],
        ["jane", "jean", "jennie", "jenny", "janet", "jeanne"], ["josephine", "jo", "josie"], ["louisa", "louise", "lou", "lulu"],
        ["martha", "patsy", "mattie"], ["rebecca", "becky", "becca"], ["virginia", "ginny", "jennie"], ["wilhelmina", "minnie", "mina"],
        ["christopher", "chris", "kit"], ["matthew", "matt", "mat"], ["nathaniel", "nathan", "nat", "nate"], ["jacob", "jake", "jakob"],
        ["isaac", "ike"], ["ezekiel", "zeke"], ["jeremiah", "jerry"], ["gerald", "jerry", "gerry"], ["leonard", "leo", "len", "lenny"],
        ["raymond", "ray"], ["ronald", "ron", "ronnie"], ["donald", "don", "donnie"], ["kenneth", "ken", "kenny"], ["eugene", "gene"],
        ["augustus", "gus", "august", "augustin"], ["theodore", "ted", "teddy", "theo"], ["johann", "johannes", "hans", "jan", "john"],
        ["wilhelm", "willem", "william", "guillaume", "guillermo"], ["joseph", "giuseppe", "jose", "josef"],
        ["deborah", "debbie", "deb"], ["patricia", "pat", "patty", "tricia"], ["barbara", "barb", "babs"], ["caroline", "carrie", "carol", "carolina"],
        ["amelia", "millie", "emily"], ["mildred", "millie"], ["matilda", "tilly", "mattie"], ["lucinda", "cindy", "lucy"],
    ]

    static let index: [String: Set<Int>] = {
        var m: [String: Set<Int>] = [:]
        for (i, g) in groups.enumerated() { for n in g { m[n, default: []].insert(i) } }
        return m
    }()

    static func tokens(_ s: String) -> [String] {
        NameMatcher.normalize(s).split(separator: " ").map(String.init).filter { !$0.isEmpty }
    }

    /// Other forms of a given name, e.g. "Bill" → ["william", "billy", …]. Excludes the name itself.
    public static func variants(_ name: String) -> [String] {
        guard let first = tokens(name).first, let groupIDs = index[first] else { return [] }
        var out: [String] = []
        for i in groupIDs.sorted() { for n in groups[i] where n != first && !out.contains(n) && n.count > 2 { out.append(n) } }
        return out
    }

    /// 0…1 similarity of two given names, aware of middle names, initials and nicknames.
    public static func similarity(_ a: String, _ b: String) -> Double {
        let ta = tokens(a), tb = tokens(b)
        guard !ta.isEmpty, !tb.isEmpty else { return 0 }
        var best = max(NameMatcher.jaroWinkler(a, b), NameMatcher.jaroWinkler(ta[0], tb[0]))
        for x in ta {
            for y in tb {
                if x == y { best = max(best, x == ta[0] || y == tb[0] ? 1 : 0.92) }
                if let gx = index[x], let gy = index[y], !gx.isDisjoint(with: gy) { best = max(best, 0.93) }
                if x.count == 1 || y.count == 1, x.first == y.first { best = max(best, 0.82) }
            }
        }
        return min(1, best)
    }
}

/// Estimates a birth-year window for someone with no recorded dates, from relatives with known years.
public enum BirthEstimator {
    public static func window(for id: UUID, in tree: FamilyTree) -> ClosedRange<Int>? {
        if let y = tree.persons[id]?.birthYear { return (y - 2)...(y + 2) }
        var lows: [Int] = [], highs: [Int] = []
        for c in tree.children(of: id) { if let y = c.birthYear { lows.append(y - 50); highs.append(y - 15) } }
        for p in tree.parents(of: id) { if let y = p.birthYear { lows.append(y + 15); highs.append(y + 50) } }
        for s in tree.partners(of: id) { if let y = s.birthYear { lows.append(y - 15); highs.append(y + 15) } }
        if let d = tree.persons[id]?.deathYear { lows.append(d - 105); highs.append(d) }
        guard let lo = lows.max(), let hi = highs.min(), lo <= hi else { return nil }
        return lo...hi
    }
}
