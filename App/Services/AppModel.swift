import Foundation
import SwiftUI
import EarthwatchCore

struct ChatMessage: Codable, Identifiable, Hashable {
    var id = UUID()
    var fromUser: Bool
    var text: String
    var date = Date()
}

struct OSNotification: Identifiable, Hashable {
    var id = UUID()
    var app: EarthwatchAppID
    var title: String
    var body: String
    var date = Date()
}

enum WallpaperStyle: String, Codable, CaseIterable, Identifiable {
    case webGrid = "Web Grid", starfield = "Starfield", aurora = "Aurora"
    var id: String { rawValue }
}

struct OSSettings: Codable, Equatable, Identifiable {
    var id = UUID(uuidString: "00000000-0000-0000-0000-00000000E05E")!
    var requireOwnerAuth = true
    var wallpaper: WallpaperStyle = .webGrid
    var dock: [EarthwatchAppID] = [.gps, .jarvis, .worldTreeDNA, .safetyCenter]
    var jarvisSpeaks = true
    var notificationsEnabled = true
    var backgroundRefreshEnabled = true
    var freshWindowHours: Double = 6
    var activeFaceModelID: String? = nil
    var faceMetricEuclidean = false
    var faceThreshold: Double = FaceVerifier.cosineDefault.threshold
    var reduceMotion = false
    var offlineMode = false
    var onboardingComplete = false
}

/// Central state for EARTHWATCH OS. All persistent data flows through the encrypted `EarthwatchStore`.
@MainActor
final class AppModel: ObservableObject {
    static var shared: AppModel!

    let store: EarthwatchStore?
    let media: MediaVault
    let modelsDirectory: URL
    private let keyProvider: KeychainKeyProvider?

    @Published var tree = FamilyTree()
    @Published var checkIns: [CheckIn] = []
    @Published var checkInRequests: [CheckInRequest] = []
    @Published var consents: [ConsentRecord] = []
    @Published var faceProfiles: [FaceProfile] = []
    @Published var faceTemplates: [FaceTemplate] = []
    @Published var mediaItems: [MediaItem] = []
    @Published var cameras: [CameraFeed] = []
    @Published var proposals: [ResearchProposal] = []
    @Published var archiveItems: [ArchiveItem] = []
    @Published var chat: [ChatMessage] = []
    @Published var settings = OSSettings() { didSet { if settings != oldValue { persistSettings() } } }
    @Published var storageError: String?

    // OS shell state
    @Published var isLocked = true
    @Published var openApp: EarthwatchAppID?
    @Published var recentApps: [EarthwatchAppID] = []
    @Published var notifications: [OSNotification] = []
    @Published var showNotificationCenter = false
    @Published var showControlCenter = false
    @Published var showAppSwitcher = false
    @Published var simulationMode = false
    @Published var pendingJarvisQuery: String?
    @Published var focusedPersonID: UUID?
    // Tree-connection research survives leaving JARVIS (e.g. to look something up in the browser).
    @Published var connectionRun: ConnectionRun?
    @Published var autoStartConnection = false
    /// The last page the owner viewed in the research browser. Memory only; never stored or uploaded.
    @Published var lastWebPage: WebPageSnapshot?
    /// Set to open the "use this page as evidence" review.
    @Published var webEvidenceRequest: WebEvidenceRequest?

    init(baseDirectory: URL? = nil, keyProvider: KeyProvider? = nil) {
        let fm = FileManager.default
        let base = baseDirectory ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Earthwatch", isDirectory: true)
        try? fm.createDirectory(at: base, withIntermediateDirectories: true,
                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let kc = keyProvider == nil ? KeychainKeyProvider() : nil
        self.keyProvider = kc
        let provider: KeyProvider = keyProvider ?? kc!
        let vault = Vault(keyProvider: provider)
        media = MediaVault(directory: base.appendingPathComponent("Media", isDirectory: true), vault: vault)
        modelsDirectory = base.appendingPathComponent("Models", isDirectory: true)
        try? fm.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        do {
            store = try EarthwatchStore(url: base.appendingPathComponent("earthwatch.sqlite"), vault: vault)
        } catch {
            store = nil
            storageError = error.localizedDescription
        }
        load()
    }

    // MARK: Loading / persistence

    func load() {
        guard let store else { return }
        do {
            tree = try store.loadTree()
            checkIns = try store.all(CheckIn.self, in: .checkIns).sorted { $0.timestamp > $1.timestamp }
            checkInRequests = try store.all(CheckInRequest.self, in: .checkInRequests)
            consents = try store.all(ConsentRecord.self, in: .consents)
            faceProfiles = try store.all(FaceProfile.self, in: .faceProfiles)
            faceTemplates = try store.all(FaceTemplate.self, in: .faceTemplates)
            mediaItems = try store.all(MediaItem.self, in: .media).sorted { $0.createdAt > $1.createdAt }
            cameras = try store.all(CameraFeed.self, in: .cameras)
            proposals = try store.all(ResearchProposal.self, in: .proposals)
            archiveItems = try store.all(ArchiveItem.self, in: .archiveItems)
            chat = try store.all(ChatMessage.self, in: .chat).sorted { $0.date < $1.date }
            if let s = try store.all(OSSettings.self, in: .settings).first { settings = s }
            if cameras.isEmpty { seedDiagnosticsCamera() }
        } catch {
            storageError = "Could not read the encrypted database: \(error.localizedDescription)"
        }
    }

    func persist<T: Encodable & Identifiable>(_ value: T, _ collection: EarthwatchStore.Collection) where T.ID == UUID {
        do { try store?.put(value, in: collection) } catch { storageError = error.localizedDescription }
    }

    func unpersist(_ id: UUID, _ collection: EarthwatchStore.Collection) {
        do { try store?.delete(id: id.uuidString, from: collection) } catch { storageError = error.localizedDescription }
    }

    private func persistSettings() { persist(settings, .settings) }

    /// Applies a tree mutation and writes only the records that changed.
    func updateTree(_ change: (inout FamilyTree) -> Void) {
        let old = tree
        var new = tree
        change(&new)
        tree = new
        syncCollection(old: Array(old.persons.values), new: Array(new.persons.values), .persons)
        syncCollection(old: old.parentLinks, new: new.parentLinks, .parentLinks)
        syncCollection(old: old.partnerships, new: new.partnerships, .partnerships)
        syncCollection(old: Array(old.sources.values), new: Array(new.sources.values), .sources)
        syncCollection(old: old.dnaMatches, new: new.dnaMatches, .dnaMatches)
    }

    private func syncCollection<T: Codable & Identifiable & Hashable>(old: [T], new: [T], _ c: EarthwatchStore.Collection) where T.ID == UUID {
        let oldByID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let newIDs = Set(new.map(\.id))
        for item in new where oldByID[item.id] != item { persist(item, c) }
        for id in oldByID.keys where !newIDs.contains(id) { unpersist(id, c) }
    }

    // MARK: OS shell

    func open(_ app: EarthwatchAppID) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            showNotificationCenter = false
            showControlCenter = false
            showAppSwitcher = false
            openApp = app
        }
        recentApps.removeAll { $0 == app }
        recentApps.insert(app, at: 0)
    }

    func goHome() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) {
            openApp = nil
            showAppSwitcher = false
        }
    }

    func lock() {
        goHome()
        isLocked = true
    }

    func notify(_ app: EarthwatchAppID, _ title: String, _ body: String, local: Bool = false) {
        notifications.insert(OSNotification(app: app, title: title, body: body), at: 0)
        if notifications.count > 100 { notifications.removeLast(notifications.count - 100) }
        if local && settings.notificationsEnabled { LocalNotifier.post(title: title, body: body) }
    }

    // MARK: Family helpers

    var owner: Person? { tree.owner }

    func person(_ id: UUID?) -> Person? { id.flatMap { tree.persons[$0] } }

    func latestCheckIn(for id: UUID) -> CheckIn? { checkIns.first { $0.personID == id } }

    func openRequest(for id: UUID) -> CheckInRequest? {
        checkInRequests.filter { $0.personID == id }.max { $0.requestedAt < $1.requestedAt }
    }

    var safetyPolicy: SafetyStatusPolicy { SafetyStatusPolicy(freshWindow: settings.freshWindowHours * 3600) }

    func safetyStatus(for p: Person, now: Date = Date()) -> SafetyStatus {
        safetyPolicy.status(for: p, lastCheckIn: latestCheckIn(for: p.id), openRequest: openRequest(for: p.id), now: now)
    }

    func addCheckIn(_ c: CheckIn) {
        checkIns.insert(c, at: 0)
        checkIns.sort { $0.timestamp > $1.timestamp }
        persist(c, .checkIns)
        for r in checkInRequests where r.personID == c.personID && r.requestedAt <= c.timestamp { unpersist(r.id, .checkInRequests) }
        checkInRequests.removeAll { $0.personID == c.personID && $0.requestedAt <= c.timestamp }
        notify(.safetyCenter, "Check-in confirmed", "\(person(c.personID)?.fullName ?? "Family member") · \(c.placeName)")
    }

    func requestCheckIn(for id: UUID) {
        let r = CheckInRequest(personID: id)
        checkInRequests.append(r)
        persist(r, .checkInRequests)
    }

    func deleteCheckIn(_ c: CheckIn) {
        checkIns.removeAll { $0.id == c.id }
        unpersist(c.id, .checkIns)
    }

    func consentDecision(_ scope: ConsentScope, for p: Person) -> ConsentLedger.Decision {
        ConsentLedger.check(scope, for: p, records: consents)
    }

    func grantConsent(_ c: ConsentRecord) {
        consents.append(c)
        persist(c, .consents)
    }

    func revokeConsent(_ c: ConsentRecord) {
        guard let i = consents.firstIndex(where: { $0.id == c.id }) else { return }
        consents[i].revokedAt = Date()
        persist(consents[i], .consents)
        // Revoking face consent deletes the person's biometric templates immediately.
        if c.scope == .faceEnrollment, let profile = faceProfiles.first(where: { $0.personID == c.personID }) {
            deleteTemplates(for: profile.id)
        }
    }

    // MARK: Face memory

    func saveTemplate(_ t: FaceTemplate) {
        faceTemplates.append(t)
        persist(t, .faceTemplates)
    }

    func templates(for profileID: UUID) -> [FaceTemplate] {
        faceTemplates.filter { $0.profileID == profileID && $0.modelIdentifier == FaceEngine.activeModelIdentifier(settings: settings, modelsDirectory: modelsDirectory) }
    }

    func deleteTemplates(for profileID: UUID) {
        for t in faceTemplates where t.profileID == profileID { unpersist(t.id, .faceTemplates) }
        faceTemplates.removeAll { $0.profileID == profileID }
        try? store?.compact()
    }

    func upsertProfile(_ p: FaceProfile) {
        if let i = faceProfiles.firstIndex(where: { $0.id == p.id }) { faceProfiles[i] = p } else { faceProfiles.append(p) }
        persist(p, .faceProfiles)
    }

    func deleteProfile(_ p: FaceProfile) {
        deleteTemplates(for: p.id)
        faceProfiles.removeAll { $0.id == p.id }
        unpersist(p.id, .faceProfiles)
        try? store?.compact()
    }

    func deleteAllBiometricData() {
        try? store?.deleteAll(in: .faceTemplates)
        try? store?.deleteAll(in: .faceProfiles)
        faceTemplates = []
        faceProfiles = []
        try? store?.compact()
        notify(.faceMemory, "Biometric data deleted", "All face profiles and templates were permanently removed.")
    }

    // MARK: Media

    @discardableResult
    func addMedia(data: Data, kind: MediaKind, source: ImageSource, originalName: String? = nil, personIDs: [UUID] = [], collection: String? = nil, faceCount: Int = 0) -> MediaItem? {
        do {
            let file = try media.write(data)
            let item = MediaItem(kind: kind, fileName: file, originalFileName: originalName, source: source, personIDs: personIDs, collection: collection, faceCount: faceCount)
            mediaItems.insert(item, at: 0)
            persist(item, .media)
            return item
        } catch {
            storageError = error.localizedDescription
            return nil
        }
    }

    func updateMedia(_ item: MediaItem) {
        if let i = mediaItems.firstIndex(where: { $0.id == item.id }) { mediaItems[i] = item }
        persist(item, .media)
    }

    func deleteMedia(_ item: MediaItem) {
        media.delete(item.fileName)
        mediaItems.removeAll { $0.id == item.id }
        unpersist(item.id, .media)
    }

    // MARK: Archives, cameras, proposals, chat

    func upsertArchive(_ a: ArchiveItem) {
        if let i = archiveItems.firstIndex(where: { $0.id == a.id }) { archiveItems[i] = a } else { archiveItems.append(a) }
        persist(a, .archiveItems)
    }

    func deleteArchive(_ a: ArchiveItem) {
        if let m = a.mediaID, let item = mediaItems.first(where: { $0.id == m }) { deleteMedia(item) }
        archiveItems.removeAll { $0.id == a.id }
        unpersist(a.id, .archiveItems)
    }

    func upsertCamera(_ c: CameraFeed) {
        if let i = cameras.firstIndex(where: { $0.id == c.id }) { cameras[i] = c } else { cameras.append(c) }
        persist(c, .cameras)
    }

    func deleteCamera(_ c: CameraFeed) {
        cameras.removeAll { $0.id == c.id }
        unpersist(c.id, .cameras)
    }

    func upsertProposal(_ p: ResearchProposal) {
        if let i = proposals.firstIndex(where: { $0.id == p.id }) { proposals[i] = p } else { proposals.append(p) }
        persist(p, .proposals)
    }

    func approve(_ proposal: ResearchProposal) -> [String] {
        var p = proposal
        p.status = .approved
        p.reviewedAt = Date()
        var changes: [String] = []
        updateTree { changes = ProposalApplier.apply(p, to: &$0) }
        upsertProposal(p)
        return changes
    }

    func reject(_ proposal: ResearchProposal) {
        var p = proposal
        p.status = .rejected
        p.reviewedAt = Date()
        upsertProposal(p)
    }

    func appendChat(_ m: ChatMessage) {
        chat.append(m)
        persist(m, .chat)
    }

    func clearChat() {
        try? store?.deleteAll(in: .chat)
        chat = []
    }

    // MARK: Data management

    func importGEDCOM(_ text: String, merge: Bool) throws -> GEDCOM.ImportReport {
        let (imported, report) = try GEDCOM.importTree(from: text)
        updateTree { tree in
            if !merge { tree = FamilyTree(persons: tree.persons.values.filter(\.isOwner)) }
            for p in imported.persons.values { tree.persons[p.id] = p }
            tree.parentLinks += imported.parentLinks
            tree.partnerships += imported.partnerships
            for s in imported.sources.values { tree.sources[s.id] = s }
        }
        let suggestions = ResearchPlanner.proposals(for: tree, limit: 5)
        if !suggestions.isEmpty {
            notify(.jarvis, "JARVIS research suggestions", "\(suggestions.count) research tasks proposed from the imported tree. Open J.A.R.V.I.S. to review.")
        }
        return report
    }

    func eraseEverything() {
        for c in EarthwatchStore.Collection.allCases { try? store?.deleteAll(in: c) }
        try? store?.compact()
        media.deleteAll()
        tree = FamilyTree(); checkIns = []; checkInRequests = []; consents = []; faceProfiles = []; faceTemplates = []
        mediaItems = []; cameras = []; proposals = []; archiveItems = []; chat = []; notifications = []
        settings = OSSettings()
        seedDiagnosticsCamera()
    }

    /// Apple's public HLS sample stream, used only as a connection-diagnostics test pattern.
    private func seedDiagnosticsCamera() {
        let test = CameraFeed(name: "Diagnostics test pattern (Apple HLS sample)", category: .privateAuthorized, kind: .hls,
                              url: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8",
                              provider: "Apple Developer sample stream", authorizationNote: "Public developer test stream – not a real camera")
        upsertCamera(test)
    }

    func ensureOwnerProfile(name: String) {
        guard owner == nil else { return }
        let parts = GEDCOM.parseName(name)
        updateTree { $0.add(Person(givenName: parts.given, surname: parts.surname, status: .living, isOwner: true)) }
    }
}


struct WebEvidenceRequest: Identifiable {
    let id = UUID()
    let page: WebPageSnapshot
    let personID: UUID?
}
