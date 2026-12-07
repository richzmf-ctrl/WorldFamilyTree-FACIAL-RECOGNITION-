import XCTest
@testable import EarthwatchCore

final class GEDCOMTests: XCTestCase {
    func testImportCounts() throws {
        let (tree, report) = try GEDCOM.importTree(from: Fixtures.sampleGEDCOM, referenceYear: 2026)
        XCTAssertEqual(report.individuals, 7)
        XCTAssertEqual(report.families, 3)
        XCTAssertEqual(report.sources, 1)
        XCTAssertEqual(tree.persons.count, 7)
        XCTAssertEqual(tree.partnerships.count, 1)
    }

    func testIndividualDetails() throws {
        let tree = try Fixtures.tree()
        let george = Fixtures.person(tree, "George")
        XCTAssertEqual(george.surname, "Walker")
        XCTAssertEqual(george.sex, .male)
        XCTAssertEqual(george.status, .deceased)
        XCTAssertEqual(george.birthYear, 1850)
        XCTAssertEqual(george.birth?.date?.month, 3)
        XCTAssertEqual(george.birth?.date?.day, 12)
        XCTAssertEqual(george.birth?.latitude ?? 0, 42.3601, accuracy: 0.0001)
        XCTAssertEqual(george.birth?.longitude ?? 0, -71.0589, accuracy: 0.0001)
        XCTAssertEqual(george.firstEvent(.occupation)?.detail, "Blacksmith")

        let anne = Fixtures.person(tree, "Anne")
        XCTAssertEqual(anne.birth?.date?.qualifier, .about)
        XCTAssertEqual(anne.status, .deceased)
        XCTAssertTrue(anne.notes.first?.contains("Second line") ?? false)

        let henry = Fixtures.person(tree, "Henry")
        XCTAssertEqual(henry.birth?.citationIDs.count, 1)
        XCTAssertEqual(tree.sources[henry.birth!.citationIDs[0]]?.title, "Massachusetts Birth Register")
    }

    func testLivingInference() throws {
        let sam = Fixtures.person(try Fixtures.tree(), "Sam")
        // Born 1915, no death: > 110 years before 2026 → presumed deceased.
        XCTAssertEqual(sam.status, .deceased)
        let (tree2, _) = try GEDCOM.importTree(from: "0 HEAD\n0 @I1@ INDI\n1 NAME Kid /Now/\n1 BIRT\n2 DATE 2001\n0 TRLR", referenceYear: 2026)
        XCTAssertEqual(tree2.persons.values.first?.status, .living)
    }

    func testAdoptivePedigree() throws {
        let tree = try Fixtures.tree()
        let sam = Fixtures.person(tree, "Sam")
        XCTAssertEqual(tree.parentLinks(of: sam.id).first?.type, .adoptive)
    }

    func testRoundTrip() throws {
        let tree = try Fixtures.tree()
        let exported = GEDCOM.export(tree, options: .init(privatizeLiving: false))
        XCTAssertTrue(exported.hasPrefix("0 HEAD"))
        XCTAssertTrue(exported.contains("2 PEDI adopted"))
        let (again, report) = try GEDCOM.importTree(from: exported, referenceYear: 2026)
        XCTAssertEqual(report.individuals, tree.persons.count)
        XCTAssertEqual(again.parentLinks.count, tree.parentLinks.count)
        XCTAssertEqual(again.partnerships.count, tree.partnerships.count)
        let george = Fixtures.person(again, "George")
        XCTAssertEqual(george.birthYear, 1850)
        XCTAssertEqual(george.birth?.latitude ?? 0, 42.3601, accuracy: 0.0001)
        XCTAssertEqual(Fixtures.person(again, "Sam").status, .deceased)
        XCTAssertEqual(again.parentLinks(of: Fixtures.person(again, "Sam").id).first?.type, .adoptive)
    }

    func testExportPrivatizesLiving() throws {
        var tree = FamilyTree()
        tree.add(Person(givenName: "Secret", surname: "Living", status: .living, events: [LifeEvent(type: .birth, date: GenealogyDate(raw: "2001"), place: "Home address")]))
        let out = GEDCOM.export(tree)
        XCTAssertFalse(out.contains("Secret"))
        XCTAssertFalse(out.contains("Home address"))
        XCTAssertTrue(out.contains("1 NAME Living /Living/"))
    }

    func testRejectsNonGEDCOM() {
        XCTAssertThrowsError(try GEDCOM.importTree(from: "hello"))
        XCTAssertThrowsError(try GEDCOM.importTree(from: "  "))
    }

    func testDateParsing() {
        XCTAssertEqual(GenealogyDate(raw: "BEF 1900").qualifier, .before)
        XCTAssertEqual(GenealogyDate(raw: "1750/51").year, 1750)
        XCTAssertEqual(GenealogyDate(raw: "5 JAN 1801").day, 5)
        XCTAssertEqual(GenealogyDate(year: 1900, month: 2, day: 3, qualifier: .about).raw, "ABT 3 FEB 1900")
    }
}

final class RelationshipTests: XCTestCase {
    func testLabels() {
        XCTAssertEqual(RelationshipCalculator.label(fromA: 1, fromB: 0, sexOfB: .male), "father")
        XCTAssertEqual(RelationshipCalculator.label(fromA: 2, fromB: 0, sexOfB: .female), "grandmother")
        XCTAssertEqual(RelationshipCalculator.label(fromA: 3, fromB: 0, sexOfB: .female), "great-grandmother")
        XCTAssertEqual(RelationshipCalculator.label(fromA: 0, fromB: 1, sexOfB: .female), "daughter")
        XCTAssertEqual(RelationshipCalculator.label(fromA: 1, fromB: 1, sexOfB: .male), "brother")
        XCTAssertEqual(RelationshipCalculator.label(fromA: 2, fromB: 1, sexOfB: .female), "aunt")
        XCTAssertEqual(RelationshipCalculator.label(fromA: 1, fromB: 2, sexOfB: .male), "nephew")
        XCTAssertEqual(RelationshipCalculator.label(fromA: 2, fromB: 2, sexOfB: .unknown), "first cousin")
        XCTAssertEqual(RelationshipCalculator.label(fromA: 2, fromB: 3, sexOfB: .unknown), "first cousin once removed")
        XCTAssertEqual(RelationshipCalculator.label(fromA: 4, fromB: 4, sexOfB: .unknown), "third cousin")
        XCTAssertEqual(RelationshipCalculator.label(fromA: 3, fromB: 1, sexOfB: .male), "granduncle")
    }

    func testTreeRelationships() throws {
        let tree = try Fixtures.tree()
        let paul = Fixtures.person(tree, "Paul"), rose = Fixtures.person(tree, "Rose")
        let george = Fixtures.person(tree, "George"), henry = Fixtures.person(tree, "Henry"), clara = Fixtures.person(tree, "Clara")
        let sam = Fixtures.person(tree, "Sam"), anne = Fixtures.person(tree, "Anne")

        XCTAssertEqual(RelationshipCalculator.relationship(of: rose.id, to: paul.id, in: tree).label, "first cousin")
        XCTAssertEqual(RelationshipCalculator.relationship(of: george.id, to: paul.id, in: tree).label, "grandfather")
        XCTAssertEqual(RelationshipCalculator.relationship(of: clara.id, to: henry.id, in: tree).label, "sister")
        XCTAssertEqual(RelationshipCalculator.relationship(of: clara.id, to: paul.id, in: tree).label, "aunt")
        XCTAssertEqual(RelationshipCalculator.relationship(of: anne.id, to: george.id, in: tree).label, "wife / partner")
        let adoptive = RelationshipCalculator.relationship(of: rose.id, to: sam.id, in: tree)
        XCTAssertEqual(adoptive.label, "first cousin (adoptive)")
        XCTAssertFalse(adoptive.isBloodRelationship)
        XCTAssertEqual(RelationshipCalculator.relationship(of: rose.id, to: sam.id, in: tree, includeAdoptive: false), .unrelated)
    }

    func testHalfSibling() {
        var t = FamilyTree()
        let mom = Person(givenName: "Mom", surname: "A", sex: .female), dad1 = Person(givenName: "Dad1", surname: "A", sex: .male)
        let dad2 = Person(givenName: "Dad2", surname: "B", sex: .male)
        let a = Person(givenName: "Kid1", surname: "A", sex: .male), b = Person(givenName: "Kid2", surname: "B", sex: .female)
        [mom, dad1, dad2, a, b].forEach { t.add($0) }
        t.link(parent: mom.id, child: a.id); t.link(parent: dad1.id, child: a.id)
        t.link(parent: mom.id, child: b.id); t.link(parent: dad2.id, child: b.id)
        XCTAssertEqual(RelationshipCalculator.relationship(of: b.id, to: a.id, in: t).label, "half-sister")
        // Without knowledge of the second parent we must not claim "half".
        var t2 = FamilyTree()
        [mom, a, b].forEach { t2.add($0) }
        t2.link(parent: mom.id, child: a.id); t2.link(parent: mom.id, child: b.id)
        XCTAssertEqual(RelationshipCalculator.relationship(of: b.id, to: a.id, in: t2).label, "sister")
    }

    func testCycleRefused() {
        var t = FamilyTree()
        let a = Person(givenName: "A", surname: "X"), b = Person(givenName: "B", surname: "X")
        t.add(a); t.add(b)
        XCTAssertNotNil(t.link(parent: a.id, child: b.id))
        XCTAssertNil(t.link(parent: b.id, child: a.id))
        XCTAssertNil(t.link(parent: a.id, child: a.id))
    }

    func testCommonAncestors() throws {
        let tree = try Fixtures.tree()
        let lca = tree.lowestCommonAncestors(Fixtures.person(tree, "Paul").id, Fixtures.person(tree, "Rose").id)
        let names = Set(lca.compactMap { tree.persons[$0.id]?.givenName })
        XCTAssertEqual(names, ["George", "Anne"])
    }
}

final class AnalysisTests: XCTestCase {
    func testJaroWinkler() {
        XCTAssertEqual(NameMatcher.jaroWinkler("MARTHA", "MARHTA"), 0.961, accuracy: 0.001)
        XCTAssertEqual(NameMatcher.jaroWinkler("José", "jose"), 1, accuracy: 0.0001)
        XCTAssertLessThan(NameMatcher.jaroWinkler("Smith", "Okonkwo"), 0.6)
    }

    func testDuplicates() throws {
        var tree = try Fixtures.tree()
        tree.add(Person(givenName: "Georg", surname: "Walker", sex: .male, status: .deceased, events: [LifeEvent(type: .birth, date: GenealogyDate(raw: "1851"))]))
        let dups = DuplicateDetector.candidates(in: tree)
        XCTAssertEqual(dups.count, 1)
        let names = Set([tree.persons[dups[0].a]!.givenName, tree.persons[dups[0].b]!.givenName])
        XCTAssertEqual(names, ["George", "Georg"])
    }

    func testMerge() throws {
        var tree = try Fixtures.tree()
        let dup = Person(givenName: "Georg", surname: "Walker", sex: .male, status: .deceased)
        tree.add(dup)
        let child = Person(givenName: "Extra", surname: "Walker")
        tree.add(child)
        tree.link(parent: dup.id, child: child.id)
        let george = Fixtures.person(tree, "George")
        tree.merge(duplicate: dup.id, into: george.id)
        XCTAssertNil(tree.persons[dup.id])
        XCTAssertTrue(tree.children(of: george.id).contains { $0.givenName == "Extra" })
    }

    func testConflicts() {
        var t = FamilyTree()
        let parent = Person(givenName: "P", surname: "X", sex: .female, status: .deceased,
                            events: [LifeEvent(type: .birth, date: GenealogyDate(raw: "1900")), LifeEvent(type: .death, date: GenealogyDate(raw: "1890"))])
        let child = Person(givenName: "C", surname: "X", status: .deceased, events: [LifeEvent(type: .birth, date: GenealogyDate(raw: "1895"))])
        t.add(parent); t.add(child)
        t.link(parent: parent.id, child: child.id)
        let messages = ConflictDetector.conflicts(in: t, currentYear: 2026).map(\.message)
        XCTAssertTrue(messages.contains("Death date is before birth date"))
        XCTAssertTrue(messages.contains { $0.hasPrefix("Born before parent") })
    }

    func testCleanTreeHasNoErrors() throws {
        let errors = ConflictDetector.conflicts(in: try Fixtures.tree(), currentYear: 2026).filter { $0.severity == .error }
        XCTAssertTrue(errors.isEmpty, "\(errors)")
    }

    func testDNA() {
        XCTAssertEqual(DNAEstimator.candidates(sharedCM: 3400).first?.relationships, "Parent / child")
        XCTAssertTrue(DNAEstimator.candidates(sharedCM: 870).contains { $0.relationships == "First cousin" })
        XCTAssertEqual(DNAEstimator.isConsistent(label: "first cousin", sharedCM: 850), true)
        XCTAssertEqual(DNAEstimator.isConsistent(label: "first cousin", sharedCM: 3000), false)
        XCTAssertEqual(DNAEstimator.isConsistent(label: "half-brother", sharedCM: 1700), true)
        XCTAssertNil(DNAEstimator.isConsistent(label: "wife / partner", sharedCM: 10))
    }
}
