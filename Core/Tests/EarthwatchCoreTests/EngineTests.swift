import XCTest
@testable import EarthwatchCore

final class ResearchTests: XCTestCase {
    func testLivingPeopleAreProtected() {
        var t = FamilyTree()
        let living = Person(givenName: "Liv", surname: "Ing", status: .living)
        t.add(living)
        let plan = ResearchPlanner.plan(for: living.id, in: t, currentYear: 2026)
        XCTAssertTrue(plan.tasks.allSatisfy { $0.category.allowedForLiving })
        XCTAssertFalse(plan.tasks.contains { $0.category == .residences || $0.category == .census })
        XCTAssertFalse(plan.blocked.isEmpty)
    }

    func testDeceasedPlanFindsGaps() throws {
        let tree = try Fixtures.tree()
        let george = Fixtures.person(tree, "George")
        let plan = ResearchPlanner.plan(for: george.id, in: tree, currentYear: 2026)
        XCTAssertTrue(plan.tasks.contains { $0.category == .relationships }) // no parents
        XCTAssertTrue(plan.tasks.contains { $0.category == .cemetery })
        XCTAssertTrue(plan.tasks.contains { $0.category == .census })
        XCTAssertFalse(plan.tasks.contains { $0.category == .birth }) // has date and place
    }

    func testEvidenceScoring() throws {
        let tree = try Fixtures.tree()
        let henry = Fixtures.person(tree, "Henry")
        let good = CandidateRecord(resource: .wikiTree, title: "Henry Walker", recordType: .birth, givenName: "Henry", surname: "Walker",
                                   birthYear: 1880, deathYear: 1950, relativeNames: ["George Walker", "Anne Price"])
        let a = EvidenceScorer.assess(good, for: henry, tree: tree)
        XCTAssertGreaterThanOrEqual(a.confidence, 0.85)
        XCTAssertEqual(a.verdict, .strongMatch)
        XCTAssertLessThan(a.confidence, 1.0, "never 100% certain")

        let bad = CandidateRecord(resource: .wikiTree, title: "Harry Walters", recordType: .birth, givenName: "Harold", surname: "Walters", birthYear: 1840, deathYear: 1899)
        let b = EvidenceScorer.assess(bad, for: henry, tree: tree)
        XCTAssertLessThan(b.confidence, 0.45)
        XCTAssertFalse(b.conflicts.isEmpty)
    }

    func testProposalNeverOverwrites() throws {
        var tree = try Fixtures.tree()
        let henry = Fixtures.person(tree, "Henry")
        let rec = CandidateRecord(resource: .internetArchive, title: "Walker family history", recordType: .birth, birthYear: 1879)
        let proposal = ResearchProposal(personID: henry.id, record: rec, assessment: EvidenceScorer.assess(rec, for: henry, tree: tree))
        _ = ProposalApplier.apply(proposal, to: &tree)
        XCTAssertEqual(tree.persons[henry.id]?.birthYear, 1880)
        XCTAssertEqual(tree.sources.count, 2)
    }

    func testFamousLeadsAreNeverClaims() throws {
        var tree = try Fixtures.tree()
        let me = Person(givenName: "Owner", surname: "Walker", status: .living, isOwner: true)
        tree.add(me)
        tree.link(parent: Fixtures.person(tree, "Paul").id, child: me.id)
        let leads = FamousResearch.leads(for: me.id, tree: tree)
        XCTAssertFalse(leads.isEmpty)
        XCTAssertTrue(leads.allSatisfy { !$0.isConfirmedConnection })
        XCTAssertEqual(leads.first?.category, .royalty)
    }

    func testSearchURLs() {
        let u = ResearchResource.familySearch.searchURL(given: "Mary Ann", surname: "Smith", birthYear: 1900, deathYear: nil)
        XCTAssertNotNil(u)
        XCTAssertTrue(u!.absoluteString.contains("Mary%20Ann"))
        XCTAssertNil(ResearchResource.gedcom.searchURL(given: "a", surname: "b", birthYear: nil, deathYear: nil))
        XCTAssertTrue(PublicEndpoints.wikiTreeSearch(first: "A", last: "B", birthYear: 1900)!.absoluteString.contains("action=searchPerson"))
    }
}

final class SafetyTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testStatuses() {
        let policy = SafetyStatusPolicy(freshWindow: 3600)
        let living = Person(givenName: "L", surname: "X", status: .living)
        let dead = Person(givenName: "D", surname: "X", status: .deceased)
        XCTAssertEqual(policy.status(for: dead, lastCheckIn: nil, openRequest: nil, now: now), .deceased)
        XCTAssertEqual(policy.status(for: living, lastCheckIn: nil, openRequest: nil, now: now), .unknown)
        let fresh = CheckIn(personID: living.id, timestamp: now.addingTimeInterval(-600), latitude: 1, longitude: 2, placeName: "Home", method: .sharedByRelative)
        XCTAssertEqual(policy.status(for: living, lastCheckIn: fresh, openRequest: nil, now: now), .confirmed)
        let old = CheckIn(personID: living.id, timestamp: now.addingTimeInterval(-7200), latitude: 1, longitude: 2, placeName: "Home", method: .sharedByRelative)
        XCTAssertEqual(policy.status(for: living, lastCheckIn: old, openRequest: nil, now: now), .outdated)
        let req = CheckInRequest(personID: living.id, requestedAt: now.addingTimeInterval(-60))
        XCTAssertEqual(policy.status(for: living, lastCheckIn: old, openRequest: req, now: now), .awaiting)
        XCTAssertEqual(policy.status(for: living, lastCheckIn: fresh.with(timestamp: now), openRequest: req, now: now), .confirmed)
    }

    func testConsent() {
        let p = Person(givenName: "Kid", surname: "X", status: .living)
        XCTAssertNotEqual(ConsentLedger.check(.faceEnrollment, for: p, records: []), .allowed)
        var c = ConsentRecord(personID: p.id, scope: .faceEnrollment, grantor: .parentOrGuardian)
        XCTAssertEqual(ConsentLedger.check(.faceEnrollment, for: p, records: [c]), .allowed)
        c.revokedAt = Date()
        XCTAssertNotEqual(ConsentLedger.check(.faceEnrollment, for: p, records: [c]), .allowed)
        let wrong = ConsentRecord(personID: p.id, scope: .faceEnrollment, grantor: .ownerForDeceased)
        XCTAssertNotEqual(ConsentLedger.check(.faceEnrollment, for: p, records: [wrong]), .allowed)
        let dead = Person(givenName: "Great", surname: "Gran", status: .deceased)
        XCTAssertEqual(ConsentLedger.check(.photoArchive, for: dead, records: []), .allowed)
        XCTAssertNotEqual(ConsentLedger.check(.stationVerification, for: dead, records: []), .allowed)
    }
}

extension CheckIn {
    func with(timestamp: Date) -> CheckIn { var c = self; c.timestamp = timestamp; return c }
}

final class ObservatoryTests: XCTestCase {
    func testCountdownAndHonestLogging() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var s = RefreshScheduler(now: t0)
        XCTAssertTrue(s.isDue(now: t0))
        XCTAssertEqual(s.freshness(now: t0), .never)
        s.record(RefreshLogEntry(startedAt: t0, finishedAt: t0, trigger: .foregroundTimer, outcome: .failed("offline")))
        XCTAssertNil(s.lastSuccessfulRefresh, "a failed refresh must not be reported as successful")
        XCTAssertEqual(s.secondsRemaining(now: t0), 300)
        XCTAssertEqual(s.countdownText(now: t0.addingTimeInterval(1)), "4:59")
        s.record(RefreshLogEntry(startedAt: t0, finishedAt: t0.addingTimeInterval(300), trigger: .foregroundTimer, outcome: .succeeded(itemsUpdated: 4)))
        XCTAssertEqual(s.lastSuccessfulRefresh, t0.addingTimeInterval(300))
        XCTAssertEqual(s.freshness(now: t0.addingTimeInterval(400)), .fresh)
        XCTAssertEqual(s.freshness(now: t0.addingTimeInterval(300 + 3000)), .stale)
        s.record(RefreshLogEntry(startedAt: t0, finishedAt: t0.addingTimeInterval(600), trigger: .backgroundTask, outcome: .skipped("not granted")))
        XCTAssertEqual(s.lastSuccessfulRefresh, t0.addingTimeInterval(300))
    }

    func testPolicy() {
        XCTAssertEqual(RefreshPolicy.evaluate(DeviceConditions()), .proceed)
        if case .postpone = RefreshPolicy.evaluate(DeviceConditions(isOnline: false)) {} else { XCTFail() }
        if case .postpone = RefreshPolicy.evaluate(DeviceConditions(thermal: .critical)) {} else { XCTFail() }
        if case .reduced = RefreshPolicy.evaluate(DeviceConditions(thermal: .serious)) {} else { XCTFail() }
        if case .postpone = RefreshPolicy.evaluate(DeviceConditions(batteryLevel: 0.05)) {} else { XCTFail() }
        XCTAssertEqual(RefreshPolicy.evaluate(DeviceConditions(batteryLevel: 0.05, isCharging: true)), .proceed)
        if case .reduced = RefreshPolicy.evaluate(DeviceConditions(batteryLevel: 0.8, lowPowerMode: true)) {} else { XCTFail() }
    }

    func testSimulationIsDeterministicAndSynthetic() {
        var a = SimulationWorld(seed: 7), b = SimulationWorld(seed: 7)
        for _ in 0..<100 { a.step(dt: 1); b.step(dt: 1) }
        XCTAssertEqual(a.agents, b.agents)
        XCTAssertTrue(a.agents.allSatisfy { $0.isSynthetic && $0.codename.hasPrefix("SIM-") })
        for _ in 0..<5000 { a.step(dt: 1) }
        XCTAssertTrue(a.agents.allSatisfy { abs($0.latitude - a.centerLatitude) < 0.08 })
    }

    func testBackoff() {
        var b = ReconnectBackoff(base: 2, maxDelay: 10)
        XCTAssertEqual([b.nextDelay(), b.nextDelay(), b.nextDelay(), b.nextDelay()], [2, 4, 8, 10])
        b.reset()
        XCTAssertEqual(b.nextDelay(), 2)
    }
}

final class FaceTests: XCTestCase {
    func testOneToOneVerification() {
        let pid = UUID()
        let base: [Float] = (0..<128).map { Float(sin(Double($0))) }
        let near = base.enumerated().map { $0.element + (($0.offset % 7 == 0) ? 0.05 : 0) }
        let far: [Float] = (0..<128).map { Float(cos(Double($0) * 3.1)) }
        let templates = [FaceTemplate(profileID: pid, vector: base, modelIdentifier: "test"), FaceTemplate(profileID: pid, vector: near, modelIdentifier: "test")]
        let v = FaceVerifier.cosineDefault
        XCTAssertTrue(v.verify(probe: near, against: templates, consent: .allowed).accepted)
        XCTAssertFalse(v.verify(probe: far, against: templates, consent: .allowed).accepted)
        XCTAssertFalse(v.verify(probe: base, against: templates, consent: .denied("no")).accepted)
        XCTAssertFalse(v.verify(probe: base, against: [templates[0]], consent: .allowed).accepted, "needs two templates")
    }

    func testMotion() {
        let a = [UInt8](repeating: 10, count: 100)
        var b = a
        XCTAssertFalse(MotionDetector.isMotion(previous: a, current: b))
        for i in 0..<5 { b[i] = 200 }
        XCTAssertTrue(MotionDetector.isMotion(previous: a, current: b))
    }

    func testCameraValidation() {
        XCTAssertNotNil(CameraFeed(name: "x", category: .city, kind: .hls, url: "rtsp://x", provider: "p", authorizationNote: "n").validationError)
        XCTAssertNotNil(CameraFeed(name: "x", category: .city, kind: .hls, url: "https://x.com/a.m3u8", provider: "p", authorizationNote: "").validationError)
        XCTAssertNil(CameraFeed(name: "x", category: .city, kind: .hls, url: "https://x.com/a.m3u8", provider: "City DOT", authorizationNote: "Public feed").validationError)
    }
}

final class FeedTests: XCTestCase {
    func testUSGS() throws {
        let json = #"{"features":[{"id":"us1","properties":{"mag":5.2,"place":"10 km N of X","time":1700000000000,"url":"https://e/1","title":"M 5.2 - X"},"geometry":{"coordinates":[-120.5,35.1,10]}}]}"#
        let e = try FeedParsers.usgsEarthquakes(Data(json.utf8))
        XCTAssertEqual(e.first?.latitude, 35.1)
        XCTAssertEqual(e.first?.longitude, -120.5)
        XCTAssertEqual(e.first?.severity, "M5.2")
    }

    func testEONET() throws {
        let json = #"{"events":[{"id":"EONET_1","title":"Wildfire A","link":"https://e","categories":[{"id":"wildfires"}],"geometry":[{"date":"2026-11-30T00:00:00Z","type":"Point","coordinates":[-110.0,40.0]}]},{"id":"EONET_2","title":"Ice","categories":[{"id":"seaLakeIce"}],"geometry":[{"date":"2026-11-30T00:00:00Z","type":"Polygon","coordinates":[[[1,2],[3,4]]]}]}]}"#
        let e = try FeedParsers.eonetEvents(Data(json.utf8))
        XCTAssertEqual(e.count, 2)
        XCTAssertEqual(e[0].kind, .wildfire)
        XCTAssertEqual(e[0].latitude, 40)
        XCTAssertNotNil(e[0].date)
        XCTAssertNil(e[1].latitude)
    }

    func testWikiTreeExcludesLiving() throws {
        let json = #"[{"status":0,"matches":[{"Name":"Walker-1","FirstName":"Henry","LastNameAtBirth":"Walker","BirthDate":"1880-00-00","DeathDate":"1950-01-01","Privacy":60,"IsLiving":0,"FatherName":"George Walker"},{"Name":"Walker-2","FirstName":"Liv","LastNameAtBirth":"Walker","BirthDate":"1990-01-01","Privacy":60,"IsLiving":1}]}]"#
        let r = try FeedParsers.wikiTreeSearch(Data(json.utf8))
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].birthYear, 1880)
        XCTAssertEqual(r[0].url, "https://www.wikitree.com/wiki/Walker-1")
    }

    func testInternetArchive() throws {
        let json = #"{"response":{"docs":[{"identifier":"walkerfamily00","title":"The Walker family","year":"1901","description":["A","history"]}]}}"#
        let r = try FeedParsers.internetArchive(Data(json.utf8))
        XCTAssertEqual(r.first?.url, "https://archive.org/details/walkerfamily00")
        XCTAssertEqual(r.first?.snippet, "A history")
    }

    func testGIBSTemplate() {
        let t = PublicEndpoints.gibsTileTemplate(layer: .viirsTrueColor, date: "2026-12-01")
        XCTAssertTrue(t.contains("VIIRS_SNPP_CorrectedReflectance_TrueColor/default/2026-12-01/GoogleMapsCompatible_Level9/{z}/{y}/{x}.jpg"))
    }
}

final class JarvisTests: XCTestCase {
    func testIntents() {
        XCTAssertEqual(JarvisParser.parse("Open satellites"), .openApp(.satellites))
        XCTAssertEqual(JarvisParser.parse("Jarvis, research Henry Walker"), .research(name: "Henry Walker"))
        XCTAssertEqual(JarvisParser.parse("How is Rose Bell related to Paul Walker?"), .relationship(personA: "Paul Walker", personB: "Rose Bell"))
        XCTAssertEqual(JarvisParser.parse("find duplicates"), .findDuplicates)
        XCTAssertEqual(JarvisParser.parse("start simulation"), .simulation(on: true))
        XCTAssertEqual(JarvisParser.parse("stop simulation"), .simulation(on: false))
        XCTAssertEqual(JarvisParser.parse("Any famous relatives?"), .famousLeads)
        XCTAssertEqual(JarvisParser.parse(""), .help)
    }

    func testResolvePerson() throws {
        let tree = try Fixtures.tree()
        XCTAssertEqual(JarvisParser.resolvePerson("henry walker", in: tree)?.givenName, "Henry")
        XCTAssertNil(JarvisParser.resolvePerson("Zebulon Quixote", in: tree))
    }
}

#if canImport(SQLite3) && canImport(CryptoKit)
final class StoreTests: XCTestCase {
    func makeStore() throws -> (EarthwatchStore, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ew-\(UUID().uuidString).sqlite")
        let key = Data((0..<32).map { UInt8($0) })
        return (try EarthwatchStore(url: url, vault: Vault(keyProvider: StaticKeyProvider(key))), url)
    }

    func testTreePersistenceAndEncryption() throws {
        let (store, url) = try makeStore()
        let tree = try Fixtures.tree()
        try store.saveTree(tree)
        let loaded = try store.loadTree()
        XCTAssertEqual(loaded.persons.count, 7)
        XCTAssertEqual(loaded.parentLinks.count, tree.parentLinks.count)
        XCTAssertEqual(store.schemaVersion, 3)
        // Plaintext names must not appear in the database file.
        let raw = try Data(contentsOf: url)
        XCTAssertNil(raw.range(of: Data("Blacksmith".utf8)))
    }

    func testWrongKeyFails() throws {
        let (store, url) = try makeStore()
        try store.put(Person(givenName: "A", surname: "B"), in: .persons)
        let other = try EarthwatchStore(url: url, vault: Vault(keyProvider: StaticKeyProvider(Data(repeating: 9, count: 32))))
        XCTAssertThrowsError(try other.all(Person.self, in: .persons))
    }

    func testDeleteBiometrics() throws {
        let (store, _) = try makeStore()
        let t = FaceTemplate(profileID: UUID(), vector: [1, 2, 3], modelIdentifier: "x")
        try store.put(t, in: .faceTemplates)
        XCTAssertEqual(store.count(in: .faceTemplates), 1)
        try store.deleteAll(in: .faceTemplates)
        try store.compact()
        XCTAssertEqual(store.count(in: .faceTemplates), 0)
    }
}
#endif
