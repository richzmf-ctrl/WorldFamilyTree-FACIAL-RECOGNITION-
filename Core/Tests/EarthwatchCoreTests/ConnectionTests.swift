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
    func makeWorld() -> (FamilyTree, UUID, UUID, MockSource) {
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
