import SwiftUI
import EarthwatchCore

struct JarvisAppView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var observatory: Observatory
    @EnvironmentObject var voice: JarvisVoice
    @State private var input = ""
    @State private var tab = 0
    @State private var activeRun: ResearchRun?
    @State private var researchPersonID: UUID?
    @State private var connectPersonID: UUID?

    var body: some View {
        AppScaffold(app: .jarvis) {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text("Assistant").tag(0)
                    Text("Research").tag(1)
                    Text("Connect").tag(3)
                    Text("Review (\(model.proposals.filter { $0.status == .pending }.count))").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(10)
                switch tab {
                case 0: assistant
                case 1: research
                case 3: ConnectionFinderView(relativeID: $connectPersonID)
                default: ProposalReviewList()
                }
            }
        }
        .sheet(item: $model.webEvidenceRequest) { req in
            if let run = model.connectionRun {
                WebEvidenceReviewSheet(run: run, page: req.page, initialPersonID: req.personID)
            }
        }
        .onAppear {
            if model.webEvidenceRequest != nil { tab = 3 }
            if let q = model.pendingJarvisQuery {
                model.pendingJarvisQuery = nil
                send(q)
            } else if model.chat.isEmpty {
                model.appendChat(ChatMessage(fromUser: false, text: "Good day. I'm J.A.R.V.I.S., running entirely on this iPhone. " + JarvisParser.helpText))
            }
        }
    }

    // MARK: Assistant

    private var assistant: some View {
        VStack(spacing: 0) {
            JarvisOrb(active: voice.isListening).frame(height: 110).padding(.top, 4)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.chat) { m in
                            HStack {
                                if m.fromUser { Spacer(minLength: 40) }
                                Text(m.text)
                                    .font(.callout)
                                    .padding(10)
                                    .background(m.fromUser ? EW.blue.opacity(0.55) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(m.fromUser ? .clear : EW.cyan.opacity(0.25)))
                                    .textSelection(.enabled)
                                if !m.fromUser { Spacer(minLength: 40) }
                            }
                            .id(m.id)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .onChange(of: model.chat.count) { _, _ in
                    if let last = model.chat.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            if voice.isListening || !voice.statusText.isEmpty {
                Text(voice.isListening ? (voice.transcript.isEmpty ? "Listening…" : voice.transcript) : voice.statusText)
                    .font(.caption).foregroundStyle(EW.cyan).padding(.horizontal)
            }
            HStack(spacing: 8) {
                Button {
                    voice.toggleListening { text in send(text) }
                } label: {
                    Image(systemName: voice.isListening ? "stop.circle.fill" : "mic.circle.fill").font(.system(size: 34))
                        .foregroundStyle(voice.isListening ? EW.red : EW.cyan)
                }
                TextField("Ask JARVIS…", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.send)
                    .onSubmit { send(input) }
                Button { send(input) } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 30)) }
                    .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(10)
            .padding(.bottom, 36)
        }
    }

    private func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        input = ""
        model.appendChat(ChatMessage(fromUser: true, text: trimmed))
        Task {
            let r = await JarvisBrain.respond(to: trimmed, model: model, observatory: observatory)
            model.appendChat(ChatMessage(fromUser: false, text: r.text))
            if model.settings.jarvisSpeaks { voice.speak(r.text) }
            if r.openConnect {
                if let id = r.connectPersonID {
                    connectPersonID = id
                    if model.connectionRun?.relativeID != id { model.autoStartConnection = true }
                }
                tab = 3
            } else if let pid = r.researchPersonID {
                researchPersonID = pid
                tab = 1
                startResearch(pid)
            } else if let app = r.openApp, app != .jarvis {
                try? await Task.sleep(nanoseconds: 700_000_000)
                model.open(app)
            }
        }
    }

    // MARK: Research

    private var research: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader(title: "Autonomous research", symbol: "sparkle.magnifyingglass")
                    Picker("Family member", selection: $researchPersonID) {
                        Text("Select a family member").tag(UUID?.none)
                        ForEach(model.tree.sortedPersons) { p in Text("\(p.fullName) \(p.lifespanText)").tag(UUID?.some(p.id)) }
                    }
                    .pickerStyle(.menu)
                    Button {
                        if let id = researchPersonID { startResearch(id) }
                    } label: {
                        Label(activeRun?.isRunning == true ? "Researching…" : "Run research workflow", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(researchPersonID == nil || activeRun?.isRunning == true)
                    Text("Living relatives: no online searches, no addresses, no location research. Deceased relatives: WikiTree & Internet Archive public APIs plus Library of Congress newspapers; FamilySearch and Find a Grave open in your browser only.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .ewCard()

                if let run = activeRun { ResearchRunView(run: run) }

                if let id = researchPersonID, let p = model.person(id) {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader(title: "Open records in browser", symbol: "safari")
                        ForEach(ResearchResource.allCases.filter { !$0.isLocal }, id: \.self) { r in
                            if !p.status.isProtectedAsLiving || r == .wikiTree, let url = r.searchURL(given: p.givenName, surname: p.surname, birthYear: p.birthYear, deathYear: p.deathYear) {
                                Link(destination: url) { Label(r.rawValue, systemImage: "arrow.up.right.square") }
                            }
                        }
                    }
                    .ewCard()
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader(title: "JARVIS suggests", symbol: "lightbulb")
                    let suggestions = ResearchPlanner.proposals(for: model.tree, limit: 8)
                    if suggestions.isEmpty {
                        Text("Import a GEDCOM file or add relatives in WorldTreeDNA and I'll propose research automatically.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(suggestions) { t in
                        Button { researchPersonID = t.personID; startResearch(t.personID) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(model.person(t.personID)?.fullName ?? "?") · \(t.category.rawValue)").font(.subheadline.weight(.semibold))
                                Text(t.reason).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        Divider().opacity(0.3)
                    }
                }
                .ewCard()
            }
            .padding(12)
            .padding(.bottom, 40)
        }
    }

    private func startResearch(_ id: UUID) {
        let run = ResearchRun(personID: id)
        activeRun = run
        Task { await run.run(model: model) }
    }
}

struct ResearchRunView: View {
    @ObservedObject var run: ResearchRun
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Workflow", symbol: "list.number")
            ForEach(run.steps) { step in
                HStack(alignment: .top, spacing: 8) {
                    Group {
                        switch step.state {
                        case .waiting: Image(systemName: "circle").foregroundStyle(.secondary)
                        case .running: ProgressView().controlSize(.small)
                        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(EW.green)
                        case .skipped: Image(systemName: "minus.circle.fill").foregroundStyle(EW.gold)
                        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(EW.red)
                        }
                    }
                    .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(step.id). \(step.title)").font(.subheadline)
                        if !step.detail.isEmpty { Text(step.detail).font(.caption2).foregroundStyle(.secondary) }
                    }
                }
            }
            if let plan = run.plan, !plan.blocked.isEmpty {
                DisclosureGroup("Privacy restrictions (\(plan.blocked.count))") {
                    ForEach(plan.blocked, id: \.self) { Text($0).font(.caption2).foregroundStyle(.secondary) }
                }
                .font(.caption)
            }
            if !run.summary.isEmpty { Text(run.summary).font(.caption.weight(.semibold)).foregroundStyle(EW.cyan) }
        }
        .ewCard()
    }
}

struct ProposalReviewList: View {
    @EnvironmentObject var model: AppModel
    @State private var message: String?

    var body: some View {
        List {
            if let message { Text(message).font(.caption).foregroundStyle(EW.green) }
            let pending = model.proposals.filter { $0.status == .pending }.sorted { $0.assessment.confidence > $1.assessment.confidence }
            if pending.isEmpty {
                EmptyStateView(symbol: "tray", title: "Nothing to review", message: "Research proposals appear here. Nothing is added to your tree until you approve it.")
                    .listRowBackground(Color.clear)
            }
            ForEach(pending) { p in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(model.person(p.personID)?.fullName ?? "?").font(.caption.weight(.bold)).foregroundStyle(EW.cyan)
                        Spacer()
                        Text("\(Int(p.assessment.confidence * 100))% estimate").font(.caption.monospacedDigit())
                    }
                    Text(p.record.title).font(.subheadline.weight(.semibold))
                    Text("\(p.record.resource.rawValue) · \(p.assessment.verdict.rawValue)").font(.caption2).foregroundStyle(.secondary)
                    if let s = p.record.snippet { Text(s).font(.caption2).foregroundStyle(.secondary).lineLimit(3) }
                    ForEach(p.assessment.supporting, id: \.self) { Label($0, systemImage: "plus.circle").font(.caption2).foregroundStyle(EW.green) }
                    ForEach(p.assessment.conflicts, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.caption2).foregroundStyle(.orange) }
                    if let u = p.record.url, let url = URL(string: u) { Link("Open source", destination: url).font(.caption) }
                    HStack {
                        Button("Approve") {
                            let changes = model.approve(p)
                            message = "Approved: " + changes.joined(separator: "; ")
                        }
                        .buttonStyle(.borderedProminent).tint(EW.green)
                        Button("Reject", role: .destructive) { model.reject(p) }.buttonStyle(.bordered)
                    }
                    .font(.caption)
                }
                .padding(.vertical, 4)
            }
            let reviewed = model.proposals.filter { $0.status != .pending }
            if !reviewed.isEmpty {
                Section("Reviewed") {
                    ForEach(reviewed) { p in
                        HStack {
                            Image(systemName: p.status == .approved ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(p.status == .approved ? EW.green : .secondary)
                            Text(p.record.title).font(.caption).lineLimit(1)
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }
}

struct JarvisOrb: View {
    var active: Bool
    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                for i in 0..<5 {
                    let r = 26 + Double(i) * 8 + sin(t * (active ? 6 : 1.5) + Double(i)) * (active ? 6 : 2)
                    g.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                             with: .color(EW.cyan.opacity(0.6 - Double(i) * 0.1)), lineWidth: 1.5)
                }
                g.fill(Path(ellipseIn: CGRect(x: c.x - 18, y: c.y - 18, width: 36, height: 36)),
                       with: .radialGradient(Gradient(colors: [.white, EW.cyan, .clear]), center: c, startRadius: 0, endRadius: 22))
            }
        }
    }
}
