import SwiftUI
import WebKit
import EarthwatchCore

/// In-app browser for the owner's own genealogy research. Pages the owner opens are read locally
/// (only when they ask JARVIS to use one) and kept in memory – never uploaded or stored.
@MainActor
final class ResearchWebController: NSObject, ObservableObject, WKNavigationDelegate {
    let webView: WKWebView
    @Published var title = ""
    @Published var urlText = ""
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    var onPageLoaded: ((WebPageSnapshot) -> Void)?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()   // keeps the owner's own site logins (e.g. FamilySearch)
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
    }

    func load(_ url: URL) { webView.load(URLRequest(url: url)) }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { isLoading = true; sync() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { isLoading = false; sync() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { isLoading = false; sync() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        sync()
        Task { if let s = await snapshot() { onPageLoaded?(s) } }
    }

    private func sync() {
        title = webView.title ?? ""
        urlText = webView.url?.absoluteString ?? ""
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    /// Reads the visible text, title and schema.org data of the current page.
    func snapshot() async -> WebPageSnapshot? {
        let js = """
        JSON.stringify({u: location.href, t: document.title,
          x: (document.body ? document.body.innerText : '').slice(0, 150000),
          j: Array.from(document.querySelectorAll('script[type="application/ld+json"]')).map(function(s){ return s.textContent; }).slice(0, 10)})
        """
        guard let raw = try? await webView.evaluateJavaScript(js) as? String, let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return WebPageSnapshot(url: obj["u"] as? String ?? urlText, title: obj["t"] as? String ?? title,
                               text: obj["x"] as? String ?? "", jsonLD: obj["j"] as? [String] ?? [])
    }
}

struct ResearchWebView: UIViewRepresentable {
    let controller: ResearchWebController
    func makeUIView(context: Context) -> WKWebView { controller.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct ResearchBrowserView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let person: Person?
    let startURL: URL?
    /// Called when the owner taps "It's on this page".
    let onUsePage: (WebPageSnapshot) -> Void
    @StateObject private var web = ResearchWebController()
    @State private var address = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    TextField("Search or enter a website", text: $address)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.webSearch)
                        .submitLabel(.go).onSubmit(go)
                        .padding(8).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
                    if web.isLoading { ProgressView().controlSize(.small) }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                if let person {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(WebEvidenceExtractor.searchLinks(for: person).enumerated()), id: \.offset) { _, link in
                                Button(link.title) { web.load(link.url) }.font(.caption).buttonStyle(.bordered)
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                    .padding(.bottom, 6)
                }
                ResearchWebView(controller: web)
                HStack {
                    Button { web.webView.goBack() } label: { Image(systemName: "chevron.left") }.disabled(!web.canGoBack)
                    Button { web.webView.goForward() } label: { Image(systemName: "chevron.right") }.disabled(!web.canGoForward)
                    Button { web.webView.reload() } label: { Image(systemName: "arrow.clockwise") }
                    Spacer()
                    Button {
                        Task {
                            if let page = await web.snapshot() {
                                model.lastWebPage = page
                                onUsePage(page)
                            }
                        }
                    } label: {
                        Label(person.map { "\($0.givenName) is on this page" } ?? "It's on this page", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent).tint(EW.green)
                    .disabled(web.urlText.isEmpty)
                }
                .padding(10)
                .background(.bar)
            }
            .navigationTitle(web.title.isEmpty ? "Research browser" : web.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .onAppear {
                web.onPageLoaded = { page in model.lastWebPage = page }
                if let startURL { web.load(startURL) }
                else if let person, let first = WebEvidenceExtractor.searchLinks(for: person).first { web.load(first.url) }
            }
            .onChange(of: web.urlText) { _, u in address = u }
        }
    }

    private func go() {
        let t = address.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        if let u = URL(string: t), u.scheme != nil { web.load(u) }
        else if t.contains("."), !t.contains(" "), let u = URL(string: "https://" + t) { web.load(u) }
        else {
            var c = URLComponents(string: "https://www.google.com/search")!
            c.queryItems = [URLQueryItem(name: "q", value: t)]
            if let u = c.url { web.load(u) }
        }
    }
}

/// Shows what JARVIS read from a page and lets the owner correct and approve it.
struct WebEvidenceReviewSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var run: ConnectionRun
    let page: WebPageSnapshot
    let initialPersonID: UUID?
    @State private var personID: UUID?
    @State private var evidence: WebEvidence?
    @State private var useFather = true
    @State private var useMother = true
    @State private var confirmed = false

    private var people: [Person] {
        let stuck = run.stuck.compactMap { run.tree.persons[$0] }
        let rest = run.tree.sortedPersons.filter { p in !run.stuck.contains(p.id) && !p.isOwner }
        return stuck + rest
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Page") {
                    Text(page.title.isEmpty ? page.site : page.title).font(.subheadline.weight(.semibold))
                    if let u = URL(string: page.url) { Link(page.url, destination: u).font(.caption2).lineLimit(2) }
                }
                Section("Who is this page about?") {
                    Picker("Person", selection: $personID) {
                        Text("Choose…").tag(UUID?.none)
                        ForEach(people) { p in
                            Text("\(run.stuck.contains(p.id) ? "⚠︎ " : "")\(p.fullName) \(p.lifespanText)").tag(UUID?.some(p.id))
                        }
                    }
                }
                if let e = Binding($evidence) {
                    Section("What JARVIS read – fix anything that's wrong") {
                        TextField("Given names", text: e.subject.givenName)
                        TextField("Surname", text: e.subject.surname)
                        yearField("Born", e.subject.birthYear)
                        yearField("Died", e.subject.deathYear)
                        TextField("Birthplace", text: Binding(get: { e.wrappedValue.subject.birthPlace ?? "" },
                                                              set: { e.wrappedValue.subject.birthPlace = $0.isEmpty ? nil : $0 }))
                    }
                    parentSection("Father", e.father, $useFather)
                    parentSection("Mother", e.mother, $useMother)
                    if !e.wrappedValue.spouseNames.isEmpty || !e.wrappedValue.childNames.isEmpty {
                        Section("Also on the page") {
                            if !e.wrappedValue.spouseNames.isEmpty { Text("Spouse: " + e.wrappedValue.spouseNames.joined(separator: ", ")).font(.caption) }
                            if !e.wrappedValue.childNames.isEmpty { Text("Children: " + e.wrappedValue.childNames.joined(separator: ", ")).font(.caption) }
                        }
                    }
                    Section("How well it fits – \(Int(e.wrappedValue.confidence * 100))%") {
                        ForEach(e.wrappedValue.checks, id: \.self) { Label($0, systemImage: "checkmark.circle").foregroundStyle(EW.green).font(.caption) }
                        ForEach(e.wrappedValue.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(EW.gold).font(.caption) }
                        if e.wrappedValue.checks.isEmpty && e.wrappedValue.warnings.isEmpty { Text("Choose who the page is about.").font(.caption) }
                    }
                    Section {
                        Toggle("I checked this page – it's the right person", isOn: $confirmed)
                    } footer: {
                        Text("Only the facts above and the page link are saved, as a source in the research copy of your tree. Your real tree changes only when you approve the finished connection.")
                    }
                }
            }
            .navigationTitle("Use this page?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Approve") { approve() }.disabled(!confirmed || personID == nil || evidence == nil) }
            }
            .onAppear { personID = initialPersonID ?? run.stuck.first; read() }
            .onChange(of: personID) { _, _ in read() }
        }
    }

    private func yearField(_ label: String, _ value: Binding<Int?>) -> some View {
        TextField(label + " (year)", text: Binding(get: { value.wrappedValue.map(String.init) ?? "" }, set: { value.wrappedValue = Int($0) }))
            .keyboardType(.numberPad)
    }

    @ViewBuilder
    private func parentSection(_ title: String, _ facts: Binding<PersonFacts?>, _ use: Binding<Bool>) -> some View {
        if let f = Binding(facts) {
            Section(title) {
                Toggle("Add \(title.lowercased()) from this page", isOn: use)
                if use.wrappedValue {
                    TextField("Given names", text: f.givenName)
                    TextField("Surname at birth", text: f.surname)
                    yearField("Born", f.birthYear)
                    yearField("Died", f.deathYear)
                    Toggle("Deceased", isOn: f.isDeceased)
                }
            }
        }
    }

    private func read() {
        let person = personID.flatMap { run.tree.persons[$0] }
        evidence = WebEvidenceExtractor.extract(page, about: person, knownParents: person.map { run.tree.parents(of: $0.id) } ?? [])
    }

    private func approve() {
        guard var e = evidence, let pid = personID, let person = run.tree.persons[pid] else { return }
        if !useFather { e.father = nil }
        if !useMother { e.mother = nil }
        WebEvidenceExtractor.score(&e, page: page, for: person, knownParents: run.tree.parents(of: pid))
        let msg = run.apply(e, to: pid)
        model.appendChat(ChatMessage(fromUser: false, text: msg))
        dismiss()
    }
}
