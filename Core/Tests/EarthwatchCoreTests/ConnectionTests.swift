import XCTest
@testable import EarthwatchCore

final class MockSource: GenealogySource, @unchecked Sendable {
    let resource: ResearchResource = .wikiTree
    var profiles: [String: SourceProfile] = [:]
    var parentKeys: [String: [String]] = [:]
    var searched: [Person] = []

    func add(_ p: SourceProfile, parents: [String] = []) { profiles[p.key] = p; parentKeys[p.key] = parents }

    func search(_ person: Person) async throws -> [SourceProfile] {
        searched.append(person)
        return profiles.values.filter { $0.surname == person.surname && $0.givenName == person.givenName }
    }

    func parents(ofKey key: String) async throws -> [SourceProfile] {
        (parentKeys[key] ?? []).compactMap { profiles[$0] }
    }
}

final class ConnectionTests: XCTestCase {
    /// Owner → Dad → Grandpa Henry Walker (b.1920).  Relative Jane (living) → her mother Mary Walker (b.1948, deceased).
    /// Online: Mary Walker = Walker-10, whose parents are Henry Walker (Walker-5, b.1920) and Rose Lee.
    func makeWorld() -> (FamilyTree, UUID, UUID, MockSource) { Self.world() }

    static func world() -> (FamilyTree, UUID, UUID, MockSource) {
        var t = FamilyTree()
        let me = Person(givenName: "Alex", surname: "Walker", status: .living, events: [LifeEvent(type: .birth, date: GenealogyDate(year: 2000))], isOwner: true)
        let dad = Person(givenName: "Tom", surname: "Walker", sex: .male, status: .deceased,
                         events: [LifeEvent(type: .birth, date: GenealogyDate(year: 1950)), LifeEvent(type: .death, date: GenealogyDate(year: 2020))])
        let grandpa = Person(givenName: "Henry", surname: "Walker", sex: .male, status: .deceased,
                             events: [LifeEvent(type: .birth, date: GenealogyDate(year: 1920)), LifeEvent(type: .death, date: GenealogyDate(year: 1990))])
        [me, dad, grandpa].forEach { t.add($0) }
        t.link(parent: dad.id, child: me.id)
        t.link(parent: grandpa.id, child: dad.id)
        let jane = SharedFamilyInfo.add(relative: .init(givenName: "Jane", surname: "Doe", birthYear: 1975, isDeceased: false, sex: .female),
                                        father: nil,
                                        mother: .init(givenName: "Mary", surname: "Walker", birthYear: 1948, deathYear: 2015, isDeceased: true, sex: .female),
                                        to: &t)
        let src = MockSource()
        src.add(SourceProfile(key: "Walker-10", givenName: "Mary", surname: "Walker", sex: .female, birthDate: "1948-04-02", deathDate: "2015-00-00",
                              url: "https://www.wikitree.com/wiki/Walker-10"), parents: ["Walker-5", "Lee-7"])
        src.add(SourceProfile(key: "Walker-5", givenName: "Henry", surname: "Walker", sex: .male, birthDate: "1920-00-00", deathDate: "1990-00-00",
                              url: "https://www.wikitree.com/wiki/Walker-5"))
        src.add(SourceProfile(key: "Lee-7", givenName: "Rose", surname: "Lee", sex: .female, birthDate: "1925-00-00", deathDate: "2001-00-00"))
        return (t, me.id, jane, src)
    }

    func testFindsCommonAncestorAndRelationship() async {
        let (t, me, jane, src) = makeWorld()
        let search = ConnectionSearch(tree: t, ownerID: me, relativeID: jane, source: src)
        let result = await search.run(maxLookups: 20)
        XCTAssertNotNil(result, search.log.joined(separator: "\n"))
        XCTAssertEqual(result?.relationship.label, "first cousin")
        XCTAssertEqual(result.flatMap { search.hypothesis.persons[$0.commonAncestorIDs[0]]?.givenName }, "Henry")
        XCTAssertEqual(result?.ownerPath.count, 3)
        XCTAssertEqual(result?.relativePath.count, 3)
        XCTAssertGreaterThan(result?.confidence ?? 0, 0.5)
        XCTAssertLessThan(result?.confidence ?? 1, 1)
        // The real tree is untouched until approval.
        XCTAssertEqual(search.original.persons.count, t.persons.count)
        XCTAssertNil(RelationshipCalculator.relationship(of: jane, to: me, in: t).generationsFromA)
        // Rose Lee was added as a proposed person with a citation.
        XCTAssertTrue(search.hypothesis.persons.values.contains { $0.givenName == "Rose" && !($0.birth?.citationIDs.isEmpty ?? true) })
    }

    func testNeverSearchesLivingPeopleOnline() async {
        let (t, me, jane, src) = makeWorld()
        let search = ConnectionSearch(tree: t, ownerID: me, relativeID: jane, source: src)
        await search.run()
        XCTAssertFalse(src.searched.isEmpty)
        XCTAssertTrue(src.searched.allSatisfy { $0.status == .deceased })
        XCTAssertTrue(search.questions.contains { $0.contains("Jane Doe is living") })
    }

    func testSkipsLivingParentProfilesAndAmbiguousMatches() async {
        let (t, me, jane, src) = makeWorld()
        src.add(SourceProfile(key: "Walker-11", givenName: "Mary", surname: "Walker", sex: .female, birthDate: "1948-00-00", deathDate: "2015-00-00"), parents: [])
        let search = ConnectionSearch(tree: t, ownerID: me, relativeID: jane, source: src)
        let result = await search.run()
        XCTAssertNil(result, "two equally good profiles must not be guessed between")
        XCTAssertTrue(search.log.contains { $0.contains("Ambiguous") })
    }

    func testStopsWithoutLeads() async {
        var (t, me, jane, src) = makeWorld()
        src.profiles = [:]
        t.add(Person(givenName: "Noise", surname: "X"))
        let search = ConnectionSearch(tree: t, ownerID: me, relativeID: jane, source: src)
        let result = await search.run(maxLookups: 50)
        XCTAssertNil(result)
        XCTAssertTrue(search.newPersonIDs.isEmpty)
        XCTAssertTrue(search.log.last?.contains("No more leads") ?? false)
    }

    func testAlreadyConnected() async throws {
        let tree = try Fixtures.tree()
        let paul = Fixtures.person(tree, "Paul"), rose = Fixtures.person(tree, "Rose")
        let search = ConnectionSearch(tree: tree, ownerID: paul.id, relativeID: rose.id, source: MockSource())
        let r = await search.run()
        XCTAssertEqual(r?.relationship.label, "first cousin")
        XCTAssertEqual(search.lookups, 0)
    }

    func testWikiTreeParsers() throws {
        let rel = #"[{"status":0,"items":[{"key":"Walker-10","person":{"Id":10,"Name":"Walker-10","Parents":{"5":{"Name":"Walker-5","FirstName":"Henry","LastNameAtBirth":"Walker","BirthDate":"1920-00-00","DeathDate":"1990-03-01","Gender":"Male","IsLiving":0,"Privacy":60},"7":{"Name":"Lee-7","FirstName":"Rose","LastNameAtBirth":"Lee","Gender":"Female","IsLiving":1,"Privacy":60}}}}]}]"#
        let parents = try WikiTreeSource.parseRelatives(Data(rel.utf8))
        XCTAssertEqual(parents.count, 2)
        XCTAssertEqual(parents[0].key, "Walker-5")
        XCTAssertEqual(parents[0].sex, .male)
        XCTAssertEqual(parents[0].birthYear, 1920)
        XCTAssertTrue(parents[1].isLiving)
        XCTAssertEqual(SourceProfile.genealogyDate("1990-03-01")?.raw, "1 MAR 1990")
        XCTAssertEqual(SourceProfile.genealogyDate("1920-00-00")?.raw, "1920")
        let search = #"[{"status":0,"matches":[{"Name":"Walker-10","FirstName":"Mary","LastNameAtBirth":"Walker","BirthDate":"1948-04-02","Privacy":"60","IsLiving":"0"}]}]"#
        XCTAssertEqual(try WikiTreeSource.parseSearch(Data(search.utf8)).first?.isLiving, false)
    }

    func testJarvisConnectIntent() {
        XCTAssertEqual(JarvisParser.parse("How am I related to Jane Doe?"), .connect(name: "Jane Doe"))
        XCTAssertEqual(JarvisParser.parse("connect my tree with Jane Doe"), .connect(name: "Jane Doe"))
        XCTAssertEqual(JarvisParser.parse("find my connection to Jane Doe"), .connect(name: "Jane Doe"))
    }
}

/// A source that publishes whole families (parents, children, spouses), like WikiTree's getRelatives.
final class FamilySource: GenealogySource, @unchecked Sendable {
    let resource: ResearchResource = .wikiTree
    var profiles: [String: SourceProfile] = [:]
    var families: [String: (parents: [String], children: [String], spouses: [String])] = [:]
    var familyCalls = 0

    func add(_ p: SourceProfile, parents: [String] = [], children: [String] = [], spouses: [String] = []) {
        profiles[p.key] = p; families[p.key] = (parents, children, spouses)
    }
    func search(_ person: Person) async throws -> [SourceProfile] {
        profiles.values.filter { $0.surname == person.surname && GivenNames.similarity($0.givenName, person.givenName) >= 0.9 }.sorted { $0.key < $1.key }
    }
    func parents(ofKey key: String) async throws -> [SourceProfile] { (families[key]?.parents ?? []).compactMap { profiles[$0] } }
    func family(ofKey key: String) async throws -> SourceFamily {
        familyCalls += 1
        let f = families[key]
        return SourceFamily(person: profiles[key], parents: (f?.parents ?? []).compactMap { profiles[$0] },
                            children: (f?.children ?? []).compactMap { profiles[$0] }, spouses: (f?.spouses ?? []).compactMap { profiles[$0] })
    }
}

final class SmartResearchTests: XCTestCase {

    static let findAGravePage = WebPageSnapshot(
        url: "https://www.findagrave.com/memorial/12345/mary-doe",
        title: "Mary Walker Doe (1948-2015) - Find a Grave Memorial",
        text: """
        Mary Walker Doe
        Birth
        2 Apr 1948
        Springfield, Sangamon County, Illinois, USA
        Death
        5 Jan 2015 (aged 66)
        Chicago, Cook County, Illinois, USA
        Burial
        Oak Ridge Cemetery
        Family Members
        Parents
        Henry Walker
        1920–1990
        Rose Lee Walker
        1925–2001
        Spouse
        John Doe
        1945–2010
        Flowers
        """)

    func testFamilyConfirmationResolvesCommonNames() async {
        let w = ConnectionTests.world()
        var t = w.0
        let me = w.1, jane = w.2
        let mary = t.parents(of: jane)[0].id
        let john = Person(givenName: "John", surname: "Doe", sex: .male, status: .deceased,
                          events: [LifeEvent(type: .birth, date: GenealogyDate(year: 1945)), LifeEvent(type: .death, date: GenealogyDate(year: 2010))])
        t.add(john); t.link(parent: john.id, child: jane); t.partner(john.id, mary)
        let src = FamilySource()
        src.add(SourceProfile(key: "Walker-10", givenName: "Mary", surname: "Walker", sex: .female, birthDate: "1948-00-00", deathDate: "2015-00-00"),
                parents: ["Walker-5", "Lee-7"], spouses: ["Doe-3"])
        src.add(SourceProfile(key: "Walker-11", givenName: "Mary", surname: "Walker", sex: .female, birthDate: "1948-00-00", deathDate: "2015-00-00"))
        src.add(SourceProfile(key: "Doe-3", givenName: "John", surname: "Doe", sex: .male, birthDate: "1945-00-00", deathDate: "2010-00-00"))
        src.add(SourceProfile(key: "Walker-5", givenName: "Henry", surname: "Walker", sex: .male, birthDate: "1920-00-00", deathDate: "1990-00-00"))
        src.add(SourceProfile(key: "Lee-7", givenName: "Rose", surname: "Lee", sex: .female, birthDate: "1925-00-00", deathDate: "2001-00-00"))
        let search = ConnectionSearch(tree: t, ownerID: me, relativeID: jane, source: src)
        let result = await search.run(maxLookups: 40)
        XCTAssertEqual(result?.relationship.label, "first cousin", search.log.joined(separator: "\n"))
        XCTAssertTrue(search.steps.contains { $0.summary.contains("Walker-10") && $0.summary.contains("family confirms") })
        XCTAssertFalse(search.steps.contains { $0.summary.contains("Walker-11") })
    }

    func testOwnerConfirmsNearMiss() async {
        let (t, me, jane, src) = ConnectionTests.world()
        src.profiles["Walker-10"]?.birthDate = "1953-00-00"   // the record's year disagrees with what Jane shared
        let search = ConnectionSearch(tree: t, ownerID: me, relativeID: jane, source: src)
        let first = await search.run(maxLookups: 20)
        XCTAssertNil(first)
        let mary = t.parents(of: jane)[0].id
        XCTAssertTrue(search.stuckPersonIDs.contains(mary))
        XCTAssertEqual(search.nearMisses[mary]?.first?.profile.key, "Walker-10")
        search.confirmCandidate(personID: mary, key: "Walker-10")
        let result = await search.run(maxLookups: 20)
        XCTAssertEqual(result?.relationship.label, "first cousin", search.log.joined(separator: "\n"))
        XCTAssertTrue(result?.supportingSteps.contains { $0.summary.hasPrefix("You confirmed") } ?? false)
    }

    func testWebPageEvidenceConnectsTrees() async {
        let (t, me, jane, src) = ConnectionTests.world()
        src.profiles = [:]   // nothing online – JARVIS gets stuck on Mary
        let search = ConnectionSearch(tree: t, ownerID: me, relativeID: jane, source: src)
        let first = await search.run(maxLookups: 20)
        XCTAssertNil(first)
        let mary = t.parents(of: jane)[0].id
        XCTAssertTrue(search.stuckPersonIDs.contains(mary))

        let e = WebEvidenceExtractor.extract(Self.findAGravePage, about: search.hypothesis.persons[mary])
        XCTAssertEqual(e.subject.birthYear, 1948)
        XCTAssertEqual(e.subject.deathYear, 2015)
        XCTAssertEqual(e.father?.fullName, "Henry Walker")
        XCTAssertEqual(e.father?.birthYear, 1920)
        XCTAssertEqual(e.mother?.givenName, "Rose")
        XCTAssertEqual(e.mother?.surname, "Lee")
        XCTAssertEqual(e.spouseNames, ["John Doe"])
        XCTAssertTrue(e.subject.birthPlace?.contains("Springfield") ?? false)
        XCTAssertGreaterThanOrEqual(e.confidence, 0.8, "\(e.checks) \(e.warnings)")
        XCTAssertTrue(e.checks.contains { $0.contains("maiden/middle") })

        search.applyWebEvidence(e, to: mary, confidence: e.confidence)
        let result = await search.run(maxLookups: 20)
        XCTAssertEqual(result?.relationship.label, "first cousin", search.log.joined(separator: "\n"))
        XCTAssertTrue(result?.supportingSteps.contains { if case .webEvidence = $0.kind { return true }; return false } ?? false)
        XCTAssertTrue(result?.supportingSteps.contains { $0.sourceURL == Self.findAGravePage.url } ?? false)
    }

    func testWebEvidenceFromWrongPersonIsFlagged() {
        let other = Person(givenName: "Susan", surname: "Black", status: .deceased, events: [LifeEvent(type: .birth, date: GenealogyDate(year: 1900))])
        let e = WebEvidenceExtractor.extract(Self.findAGravePage, about: other)
        XCTAssertLessThan(e.confidence, 0.5)
        XCTAssertFalse(e.warnings.isEmpty)
    }

    func testWikiTreePageAndProse() {
        let page = WebPageSnapshot(url: "https://www.wikitree.com/wiki/Walker-5",
                                   title: "Henry Walker (1920 - 1990) | WikiTree FREE Family Tree",
                                   text: "Henry Walker\nBorn 3 May 1920 in Springfield, Illinois.\nSon of George Walker and Anne (Price) Walker\nBrother of Sam\nDied 1990")
        let e = WebEvidenceExtractor.extract(page, about: nil)
        XCTAssertEqual(e.wikiTreeKey, "Walker-5")
        XCTAssertEqual(e.subject.fullName, "Henry Walker")
        XCTAssertEqual(e.subject.birthYear, 1920)
        XCTAssertEqual(e.subject.deathYear, 1990)
        XCTAssertEqual(e.father?.fullName, "George Walker")
        XCTAssertEqual(e.mother?.givenName, "Anne")
        XCTAssertEqual(e.mother?.surname, "Price")
        XCTAssertNil(WebEvidenceExtractor.wikiTreeKey(from: "https://www.wikitree.com/wiki/Special:SearchPerson"))
    }

    func testJSONLDAndObituaryProse() {
        let ld = #"{"@context":"https://schema.org","@type":"Person","name":"Henry Walker","birthDate":"1920-05-03","deathDate":"1990","parent":[{"@type":"Person","name":"Anne Price","gender":"Female"},{"@type":"Person","name":"George Walker","gender":"Male"}]}"#
        let e = WebEvidenceExtractor.extract(WebPageSnapshot(url: "https://example.org/p", title: "Record", text: "", jsonLD: [ld]), about: nil)
        XCTAssertEqual(e.subject.fullName, "Henry Walker")
        XCTAssertEqual(e.subject.birthYear, 1920)
        XCTAssertEqual(e.father?.fullName, "George Walker")
        XCTAssertEqual(e.mother?.fullName, "Anne Price")

        let obit = WebPageSnapshot(url: "https://news.example/obit", title: "Obituaries",
                                   text: "Mary passed away peacefully on January 5, 2015. She was born in 1948, the daughter of the late John and Mary (Smith) Brown, and grew up in Ohio.")
        let o = WebEvidenceExtractor.extract(obit, about: nil)
        XCTAssertEqual(o.subject.deathYear, 2015)
        XCTAssertEqual(o.subject.birthYear, 1948)
        XCTAssertEqual(o.father?.fullName, "John Brown")
        XCTAssertEqual(o.mother?.surname, "Smith")
    }

    func testGivenNamesAndEstimates() {
        XCTAssertGreaterThanOrEqual(GivenNames.similarity("Bill", "William"), 0.9)
        XCTAssertGreaterThanOrEqual(GivenNames.similarity("Polly", "Mary Ann"), 0.9)
        XCTAssertGreaterThanOrEqual(GivenNames.similarity("Henry James", "Henry"), 0.95)
        XCTAssertLessThan(GivenNames.similarity("Harold", "Henry"), 0.9)
        XCTAssertTrue(GivenNames.variants("Bill").contains("william"))

        let (t, _, jane, _) = ConnectionTests.world()
        // Mary has a birth year: ±2 window.
        XCTAssertEqual(BirthEstimator.window(for: t.parents(of: jane)[0].id, in: t), 1946...1950)
        var u = t
        let unknown = Person(givenName: "Old", surname: "Walker", status: .deceased)
        u.add(unknown); u.link(parent: unknown.id, child: t.parents(of: jane)[0].id)
        XCTAssertEqual(BirthEstimator.window(for: unknown.id, in: u), 1898...1933)
    }

    func testWikiTreeQueriesUseSpreadAndOtherSurnames() {
        let p = Person(givenName: "Mary Ann", surname: "Doe", previousSurnames: ["Walker"], status: .deceased,
                       events: [LifeEvent(type: .birth, date: GenealogyDate(year: 1948), place: "Springfield, Illinois")])
        let urls = WikiTreeSource.queries(for: p, birthWindow: nil).map(\.absoluteString)
        XCTAssertTrue(urls[0].contains("dateSpread=2") && urls[0].contains("FirstName=Mary&"))
        XCTAssertTrue(urls.contains { $0.contains("LastName=Walker") })
        XCTAssertTrue(urls.contains { $0.contains("FirstName=Polly") || $0.contains("FirstName=Molly") })
        XCTAssertTrue(urls.contains { $0.contains("BirthLocation=Illinois") })
        XCTAssertLessThanOrEqual(urls.count, 5)
        let undated = Person(givenName: "Old", surname: "Walker", status: .deceased)
        let w = WikiTreeSource.queries(for: undated, birthWindow: 1898...1933).map(\.absoluteString)
        XCTAssertTrue(w[0].contains("BirthDate=1915") && w[0].contains("dateSpread=18"))
    }

    func testWikiTreeFamilyParser() throws {
        let json = #"[{"status":0,"items":[{"key":"Lincoln-103","person":{"Name":"Lincoln-103","FirstName":"Abraham","LastNameAtBirth":"Lincoln","BirthDate":"1809-02-12","DeathDate":"1865-04-15","Gender":"Male","IsLiving":0,"Privacy":60,"Parents":{"731541":{"Name":"Lincoln-102","FirstName":"Thomas","LastNameAtBirth":"Lincoln","Gender":"Male","IsLiving":0,"Privacy":60}},"Children":{"1":{"Name":"Lincoln-1","FirstName":"Robert","LastNameAtBirth":"Lincoln","BirthDate":"1843-08-01","Gender":"Male","IsLiving":0,"Privacy":60},"2":{"Id":5,"Privacy":20}},"Spouses":{"9":{"Name":"Todd-282","FirstName":"Mary","LastNameAtBirth":"Todd","Gender":"Female","IsLiving":0,"Privacy":60}}}}]}]"#
        let f = try WikiTreeSource.parseFamily(Data(json.utf8))
        XCTAssertEqual(f.person?.key, "Lincoln-103")
        XCTAssertEqual(f.parents.map(\.key), ["Lincoln-102"])
        XCTAssertEqual(f.children.map(\.key), ["Lincoln-1"], "private profiles without a name are dropped")
        XCTAssertEqual(f.spouses.first?.fullName, "Mary Todd")
    }

    func testJarvisWebPageIntent() {
        XCTAssertEqual(JarvisParser.parse("It's on the website I was on"), .useWebPage(name: nil))
        XCTAssertEqual(JarvisParser.parse("Jarvis, Henry Walker is on the page I was looking at"), .useWebPage(name: "Henry Walker"))
        XCTAssertEqual(JarvisParser.parse("I found her on that site"), .useWebPage(name: nil))
        XCTAssertEqual(JarvisParser.parse("use this page for Rose Lee"), .useWebPage(name: "Rose Lee"))
        XCTAssertEqual(JarvisParser.parse("Research Mary Page"), .research(name: "Mary Page"))
    }
}
