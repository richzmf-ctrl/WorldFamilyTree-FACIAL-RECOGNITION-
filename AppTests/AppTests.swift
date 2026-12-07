import XCTest
import UIKit
import EarthwatchCore
@testable import EarthwatchOS

@MainActor
final class AppModelTests: XCTestCase {
    private func makeModel() -> (AppModel, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ew-app-\(UUID().uuidString)")
        let model = AppModel(baseDirectory: dir, keyProvider: StaticKeyProvider(Data(repeating: 7, count: 32)))
        return (model, dir)
    }

    func testPersistenceRoundTrip() throws {
        let (model, dir) = makeModel()
        XCTAssertNil(model.storageError)
        model.ensureOwnerProfile(name: "Ada Walker")
        let owner = try XCTUnwrap(model.owner)
        model.addCheckIn(CheckIn(personID: owner.id, latitude: 1, longitude: 2, placeName: "Home", method: .ownerSelf))
        model.settings.wallpaper = .aurora

        let reloaded = AppModel(baseDirectory: dir, keyProvider: StaticKeyProvider(Data(repeating: 7, count: 32)))
        XCTAssertEqual(reloaded.owner?.fullName, "Ada Walker")
        XCTAssertEqual(reloaded.checkIns.count, 1)
        XCTAssertEqual(reloaded.settings.wallpaper, .aurora)
        XCTAssertEqual(reloaded.cameras.count, 1, "diagnostics test pattern seeded once")
        XCTAssertEqual(reloaded.safetyStatus(for: owner), .confirmed)
    }

    func testGEDCOMImportProposesResearch() throws {
        let (model, _) = makeModel()
        let ged = "0 HEAD\n0 @I1@ INDI\n1 NAME Old /Timer/\n1 BIRT\n2 DATE 1801\n1 DEAT\n2 DATE 1870\n0 TRLR"
        let report = try model.importGEDCOM(ged, merge: true)
        XCTAssertEqual(report.individuals, 1)
        XCTAssertTrue(model.notifications.contains { $0.app == .jarvis })
    }

    func testMediaVaultEncryptsAtRest() throws {
        let (model, dir) = makeModel()
        let secret = Data("family secret".utf8)
        let item = try XCTUnwrap(model.addMedia(data: secret, kind: .document, source: .historicalScan))
        let raw = try Data(contentsOf: dir.appendingPathComponent("Media").appendingPathComponent(item.fileName))
        XCTAssertNil(raw.range(of: secret))
        XCTAssertEqual(try model.media.read(item.fileName), secret)
        model.deleteMedia(item)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Media").appendingPathComponent(item.fileName).path))
    }

    func testRevokingConsentDeletesTemplates() throws {
        let (model, _) = makeModel()
        model.updateTree { $0.add(Person(givenName: "Kid", surname: "W", status: .living)) }
        let kid = try XCTUnwrap(model.tree.persons.values.first { $0.givenName == "Kid" })
        let consent = ConsentRecord(personID: kid.id, scope: .faceEnrollment, grantor: .parentOrGuardian)
        model.grantConsent(consent)
        let profile = FaceProfile(personID: kid.id, confirmedName: "Kid W", relationship: "child")
        model.upsertProfile(profile)
        model.saveTemplate(FaceTemplate(profileID: profile.id, vector: [1, 0, 0], modelIdentifier: FaceEngine.visionModelID))
        XCTAssertEqual(model.faceTemplates.count, 1)
        model.revokeConsent(consent)
        XCTAssertEqual(model.faceTemplates.count, 0)
        XCTAssertNotEqual(model.consentDecision(.faceEnrollment, for: kid), .allowed)
    }

    func testFaceDetectionOnBlankImageFindsNothing() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 200)).image { ctx in
            UIColor.darkGray.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        }
        XCTAssertEqual(try FaceEngine.detectFaces(in: image).count, 0)
        let (redacted, faces) = FaceEngine.redactFaces(in: image)
        XCTAssertEqual(faces, 0)
        XCTAssertNotNil(redacted.cgImage)
    }

    func testJarvisNeverResearchesStrangers() async {
        let (model, _) = makeModel()
        let r = await JarvisBrain.respond(to: "research Totally Unknown Person", model: model, observatory: nil)
        XCTAssertNil(r.researchPersonID)
        XCTAssertTrue(r.text.contains("never research people outside your tree"))
    }

    func testRefreshIsLoggedHonestlyWhenOffline() async {
        let (model, _) = makeModel()
        model.settings.offlineMode = true
        let obs = Observatory(model: model)
        let outcome = await obs.refresh(trigger: .manual)
        XCTAssertFalse(outcome.didRefresh)
        XCTAssertNil(obs.scheduler.lastSuccessfulRefresh)
        XCTAssertEqual(obs.log.count, 1)
    }
}
