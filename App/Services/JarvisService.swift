import Foundation
import AVFoundation
import Speech
import EarthwatchCore

/// J.A.R.V.I.S. voice layer: on-device speech recognition + speech synthesis. No cloud AI.
@MainActor
final class JarvisVoice: NSObject, ObservableObject {
    @Published var isListening = false
    @Published var transcript = ""
    @Published var statusText = ""

    private let synthesizer = AVSpeechSynthesizer()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    func speak(_ text: String) {
        synthesizer.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text.replacingOccurrences(of: "•", with: ""))
        u.voice = AVSpeechSynthesisVoice(language: "en-GB")
        u.rate = 0.5
        u.pitchMultiplier = 0.9
        synthesizer.speak(u)
    }

    func stopSpeaking() { synthesizer.stopSpeaking(at: .immediate) }

    func toggleListening(onFinal: @escaping (String) -> Void) {
        if isListening { stop(); return }
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor in
                guard status == .authorized else { self.statusText = "Speech recognition permission denied"; return }
                do { try self.start(onFinal: onFinal) } catch { self.statusText = error.localizedDescription; self.stop() }
            }
        }
    }

    private func start(onFinal: @escaping (String) -> Void) throws {
        guard let recognizer, recognizer.isAvailable else { statusText = "Speech recognizer unavailable"; return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
            statusText = "Listening (on-device)"
        } else {
            statusText = "On-device recognition unavailable for this language – voice input disabled to keep audio local"
            return
        }
        request = req
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak req] buffer, _ in req?.append(buffer) }
        engine.prepare()
        try engine.start()
        isListening = true
        transcript = ""
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    self.transcript = result.bestTranscription.formattedString
                    if result.isFinal {
                        let text = self.transcript
                        self.stop()
                        onFinal(text)
                    }
                }
                if error != nil { self.stop() }
            }
        }
    }

    func stop() {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// JARVIS CORE: turns parsed intents into actions on local data.
@MainActor
enum JarvisBrain {
    struct Response {
        var text: String
        var openApp: EarthwatchAppID?
        var researchPersonID: UUID?
        var connectPersonID: UUID?
        var openConnect = false
    }

    static func respond(to input: String, model: AppModel, observatory: Observatory?) async -> Response {
        let tree = model.tree
        switch JarvisParser.parse(input) {
        case .help:
            return Response(text: JarvisParser.helpText)
        case .openApp(let app):
            return Response(text: "Opening \(app.title).", openApp: app)
        case .research(let name):
            guard let p = JarvisParser.resolvePerson(name, in: tree) else {
                return Response(text: "I couldn't find \"\(name)\" in your family tree. Add them in WorldTreeDNA first – I never research people outside your tree.")
            }
            if p.status.isProtectedAsLiving, !p.isOwner, model.owner != nil {
                return Response(text: "\(p.fullName) is living, so I won't search the internet for them directly. Instead I'll research their deceased ancestors from what they've shared, one generation at a time, until our two family lines meet. Starting connection research.", connectPersonID: p.id, openConnect: true)
            }
            let restricted = p.status.isProtectedAsLiving ? " \(p.fullName) is living or of unknown status, so I'll only use information they've shared and your own records – no online searches." : ""
            return Response(text: "Starting the research workflow for \(p.fullName).\(restricted)", researchPersonID: p.id)
        case .relationship(let a, let b):
            guard let pa = JarvisParser.resolvePerson(a, in: tree), let pb = JarvisParser.resolvePerson(b, in: tree) else {
                return Response(text: "I need both people to be in your tree to calculate a relationship.")
            }
            let r = RelationshipCalculator.relationship(of: pb.id, to: pa.id, in: tree)
            if r == .unrelated { return Response(text: "I found no documented connection between \(pa.fullName) and \(pb.fullName) in this tree.") }
            var text = "\(pb.fullName) is \(pa.fullName)'s \(r.label)."
            let ancestors = r.commonAncestorIDs.compactMap { tree.persons[$0]?.fullName }
            if !ancestors.isEmpty && r.generationsFromB ?? 0 > 0 && r.generationsFromA ?? 0 > 0 { text += " Common ancestor(s): \(ancestors.joined(separator: " & "))." }
            text += " This is based only on relationships recorded in your tree."
            return Response(text: text)
        case .findDuplicates:
            let d = DuplicateDetector.candidates(in: tree)
            if d.isEmpty { return Response(text: "No likely duplicate profiles found.") }
            let lines = d.prefix(5).map { "• \(tree.persons[$0.a]?.fullName ?? "?") ↔ \(tree.persons[$0.b]?.fullName ?? "?") (\(Int($0.score * 100))%)" }
            return Response(text: "Possible duplicates – please review before merging:\n" + lines.joined(separator: "\n"), openApp: nil)
        case .findConflicts:
            let c = ConflictDetector.conflicts(in: tree)
            if c.isEmpty { return Response(text: "No conflicting dates or relationships detected.") }
            let lines = c.prefix(6).map { "• \(tree.persons[$0.personID]?.fullName ?? "?"): \($0.message)" }
            return Response(text: "\(c.count) issue(s) found:\n" + lines.joined(separator: "\n"))
        case .famousLeads:
            guard let owner = model.owner else { return Response(text: "Set up your own profile in WorldTreeDNA first so I can trace your ancestors.") }
            let leads = FamousResearch.leads(for: owner.id, tree: tree)
            if leads.isEmpty { return Response(text: "Your tree needs documented deceased ancestors before famous-relative research can start. No celebrity or royal connection is claimed.") }
            let lines = leads.prefix(5).map { "• \($0.category.rawValue): start from \(tree.persons[$0.ancestorID]?.fullName ?? "?")" }
            return Response(text: "Research leads (not connections – nothing is confirmed without sourced evidence):\n" + lines.joined(separator: "\n"), openApp: .worldTreeDNA)
        case .status:
            let people = tree.persons.values.filter { $0.status != .deceased }
            let confirmed = people.filter { model.safetyStatus(for: $0) == .confirmed }.count
            var text = "\(tree.persons.count) people in your tree. \(confirmed) of \(people.count) living relatives have a confirmed recent check-in."
            if let obs = observatory {
                text += " Observatory: \(obs.scheduler.freshness().rawValue.lowercased()); next refresh in \(obs.scheduler.countdownText()). \(obs.hazards.count) environmental events loaded. \(obs.connectionDescription)."
                if let last = obs.log.first { text += " Last refresh: \(last.outcome.label)." }
            }
            text += " Pending research proposals: \(model.proposals.filter { $0.status == .pending }.count)."
            return Response(text: text)
        case .refresh:
            guard let obs = observatory else { return Response(text: "Observatory unavailable.") }
            let outcome = await obs.refresh(trigger: .manual)
            return Response(text: "Refresh finished: \(outcome.label).")
        case .connect(let name):
            guard let owner = model.owner else { return Response(text: "Create your owner profile first so I know whose tree to start from.") }
            guard let p = JarvisParser.resolvePerson(name, in: tree) else {
                return Response(text: "\(name) isn't in your tree yet. Add them with what they've shared – their parents' and grandparents' names and birth years – and I'll research upward until our lines meet.", openConnect: true)
            }
            let r = RelationshipCalculator.relationship(of: p.id, to: owner.id, in: tree)
            if r.generationsFromA != nil {
                return Response(text: "Already connected: \(p.fullName) is your \(r.label). Common ancestor(s): \(r.commonAncestorIDs.compactMap { tree.persons[$0]?.fullName }.joined(separator: " & ")).")
            }
            return Response(text: "Searching for the common ancestor between you and \(p.fullName). I'll climb both family lines through public records of deceased ancestors, bit by bit, and show you the evidence before anything is merged.", connectPersonID: p.id, openConnect: true)
        case .useWebPage(let name):
            guard let page = model.lastWebPage else {
                return Response(text: "I haven't seen a page yet. In JARVIS ▸ Connect, tap \"Search the web\" next to the person, find them, and tell me again. If you found them in Safari, copy the link and tap \"Paste link\" there.", openConnect: true)
            }
            guard let run = model.connectionRun else {
                return Response(text: "Start connection research with your relative first (JARVIS ▸ Connect). Then I can use \(page.site) as evidence for whoever I got stuck on.", openConnect: true)
            }
            if run.isRunning { return Response(text: "I'm still researching – give me a moment, then tell me again.", openConnect: true) }
            var personID = run.stuck.first
            if let name, let p = JarvisParser.resolvePerson(name, in: run.tree) { personID = p.id }
            model.webEvidenceRequest = WebEvidenceRequest(page: page, personID: personID)
            let who = personID.flatMap { run.tree.persons[$0]?.fullName } ?? "the person"
            return Response(text: "Reading \(page.site) – \"\(page.title)\". Here's what I found about \(who). Check it and approve it if it's right.", openConnect: true)
        case .checkIn(let name):
            guard let p = JarvisParser.resolvePerson(name, in: tree) else { return Response(text: "I couldn't find \(name) in your tree.") }
            return Response(text: "Open Safety Center to record a check-in that \(p.fullName) shared with you. I never determine anyone's location myself.", openApp: .safetyCenter)
        case .simulation(let on):
            model.simulationMode = on
            return Response(text: on ? "Simulation mode on. Everything on the map is fictional synthetic data." : "Simulation mode off.", openApp: on ? .gps : nil)
        case .search(let q):
            if let p = JarvisParser.resolvePerson(q, in: tree) {
                let rel = model.owner.map { RelationshipCalculator.relationship(of: p.id, to: $0.id, in: tree).label } ?? ""
                return Response(text: "\(p.fullName) \(p.lifespanText). \(rel.isEmpty || rel.hasPrefix("No") ? "" : "Your \(rel). ")\(p.biography.prefix(200))")
            }
            return Response(text: "Nothing in your local data matches \"\(q)\".")
        case .unknown(let text):
            if let p = JarvisParser.resolvePerson(text, in: tree) {
                return Response(text: "\(p.fullName) \(p.lifespanText). Say \"research \(p.fullName)\" to start the research workflow.")
            }
            return Response(text: "I didn't understand that. Say \"help\" to see what I can do – I run fully on this iPhone, so my vocabulary is limited to family-research and EARTHWATCH commands.")
        }
    }
}
