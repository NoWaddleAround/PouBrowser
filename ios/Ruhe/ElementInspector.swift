import SwiftUI
import WebKit

struct DOMSnapshot: Decodable {
    enum SearchStatus: String, Decodable {
        case complete, invalid, limited
    }

    struct Row: Decodable, Identifiable {
        let id: Int
        let label: String
        let depth: Int
    }

    struct Detail: Decodable {
        struct Property: Decodable, Identifiable {
            let name: String
            let value: String
            var id: String { name }
        }

        struct Styles: Decodable {
            struct Rule: Decodable {
                struct Declaration: Decodable {
                    let name: String
                    let value: String
                    let important: Bool

                    var text: String { "\(name): \(value)" + (important ? " !important" : "") }
                }

                let selector: String
                let source: String
                let declarations: [Declaration]
            }

            let rules: [Rule]
            let limited: Bool
        }

        let id: Int
        let html: String
        let attributes: [Property]
        let computed: [Property]
        let box: [Int]
        let layout: [Property]
        let accessibility: [Property]
        let styles: Styles
    }

    let rows: [Row]
    var detail: Detail?
    let search: SearchStatus?
    let frameDocument: String?
}

@MainActor @Observable
final class ElementInspector {
    enum SearchMode: String, CaseIterable {
        case text, css, xpath

        var title: String {
            switch self {
            case .text: "Text"
            case .css: "CSS"
            case .xpath: "XPath"
            }
        }
    }

    static let world = WKContentWorld.world(name: "PouBrowser.Elements")
    static let script = WKUserScript(
        source: Bundle.main.url(forResource: "inspector", withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "",
        injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world
    )

    private(set) var snapshot: DOMSnapshot?
    private(set) var picking = false
    private(set) var error: String?
    private(set) var frameRevision = UUID()
    @ObservationIgnored private var frames = [(document: String, frame: WKFrameInfo)]()
    @ObservationIgnored private var selectedFrame: WKFrameInfo?
    @ObservationIgnored private var selectedFrameDocument: String?
    @ObservationIgnored private var request = UUID()
    @ObservationIgnored private var documentID = UUID()

    func reset() {
        request = UUID()
        documentID = UUID()
        frames.removeAll()
        selectFrame(nil, document: nil)
        snapshot = nil
        picking = false
        error = nil
    }

    func receive(_ message: WKScriptMessage, browser: Browser) {
        guard let payload = message.body as? [String: String], let command = payload["event"],
              let document = payload["document"], document.utf8.count == 32 else { return }
        switch command {
        case "ready":
            if !message.frameInfo.isMainFrame {
                frames.removeAll { $0.document == document }
                if frames.count == 64 { frames.removeFirst() }
                frames.append((document, message.frameInfo))
            }
        case "document":
            guard message.frameInfo.isMainFrame, browser.session.current === browser,
                  browser.session.devTools == .elements else { return }
            Task { await loadIfNeeded(browser.webView) }
        case "pick":
            guard picking, browser.session.current === browser else { return }
            cancel(browser.webView)
            selectFrame(message.frameInfo, document: document)
            Task { await refresh(browser.webView) }
        case "depart":
            frames.removeAll { $0.document == document }
            guard selectedFrameDocument == document else { return }
            selectFrame(nil, document: nil)
            request = UUID()
            snapshot = nil
            if browser.session.current === browser, browser.session.devTools == .elements {
                Task { await loadIfNeeded(browser.webView) }
            }
        case "cancel":
            cancel(browser.webView)
        default: break
        }
    }

    private func selectFrame(_ frame: WKFrameInfo?, document: String?) {
        let nextDocument = frame?.isMainFrame == false ? document : nil
        if selectedFrameDocument != nextDocument { frameRevision = UUID() }
        selectedFrameDocument = nextDocument
        selectedFrame = frame
    }

    func inspectContext(_ id: Int, frame: WKFrameInfo, browser: Browser) {
        let document = documentID
        let revision = browser.navigationRevision
        Task { [weak browser] in
            guard let browser, browser.session.current === browser, self.documentID == document,
                  browser.navigationRevision == revision, let view = browser.webView else { return }
            self.cancel(browser.webView)
            let (token, value): (UUID, DOMSnapshot?) = await self.run(
                "pouInspector.inspectContext(id)", in: view, ["id": id], frame: frame
            )
            if self.request == token, browser.session.current === browser, browser.webView === view,
               browser.navigationRevision == revision, self.documentID == document {
                guard let value else {
                    browser.show(L("Das Element ist nicht mehr verfügbar.", "The element is no longer available."))
                    return
                }
                self.selectFrame(frame, document: value.frameDocument)
                self.snapshot = value
                browser.session.devTools = .elements
            }
        }
    }

    func start(_ view: WKWebView?) {
        guard let view else { return }
        cancel(view)
        request = UUID()
        picking = true
        error = nil
        runInFrames(view, "pouInspector.start()")
    }

    func cancel(_ view: WKWebView?) {
        guard picking else { return }
        picking = false
        if let view { runInFrames(view, "pouInspector.cancel()") }
    }

    func leave(_ view: WKWebView?) {
        cancel(view)
        request = UUID()
        snapshot = nil
    }

    private func runInFrames(_ view: WKWebView, _ script: String) {
        for frame in [nil] + frames.map({ Optional.some($0.frame) }) {
            view.evaluateJavaScript(script, in: frame, in: Self.world, completionHandler: nil)
        }
    }

    func refresh(_ view: WKWebView?) async {
        if snapshot?.search != nil { snapshot = nil }
        let (token, value): (UUID, DOMSnapshot?) = await run("pouInspector.snapshot()", in: view)
        guard request == token else { return }
        if value == nil, selectedFrame?.isMainFrame == false {
            selectFrame(nil, document: nil)
            let (retry, fallback): (UUID, DOMSnapshot?) = await run("pouInspector.snapshot()", in: view)
            if request == retry { snapshot = fallback }
        } else {
            snapshot = value
        }
    }

    func loadIfNeeded(_ view: WKWebView?) async {
        if snapshot == nil, !picking { await refresh(view) }
    }

    func search(_ mode: SearchMode, query: String, browser: Browser) async {
        guard !picking, browser.session.devTools == .elements, browser.session.current === browser,
              !browser.session.isProfileHidden, browser.hasCommittedPage, !browser.isLoading,
              let view = browser.webView, !query.isEmpty, query.utf16.count <= 512 else { return }
        let revision = browser.navigationRevision
        snapshot = nil
        let (token, result): (UUID, DOMSnapshot?) = await run(
            "pouInspector.search(mode, query)", in: view, ["mode": mode.rawValue, "query": query]
        )
        guard request == token, browser.session.devTools == .elements, browser.session.current === browser,
              !browser.session.isProfileHidden, browser.navigationRevision == revision, browser.webView === view else { return }
        snapshot = result
    }

    func select(_ id: Int, in view: WKWebView?) async {
        guard !picking, snapshot?.rows.contains(where: { $0.id == id }) == true else { return }
        let (token, value): (UUID, DOMSnapshot.Detail?) = await run("pouInspector.select(id)", in: view, ["id": id])
        if request == token { snapshot?.detail = value }
    }

    func edit(_ kind: String, name: String, value: String, in view: WKWebView?) async {
        guard let id = snapshot?.detail?.id, name.utf8.count <= 256, value.utf8.count <= 32_768 else { return }
        let (token, result): (UUID, DOMSnapshot?) = await run(
            "pouInspector.edit(id, kind, name, value)", in: view, ["id": id, "kind": kind, "name": name, "value": value]
        )
        if request == token, let result { snapshot = result }
    }

    private func run<Value: Decodable>(_ expression: String, in view: WKWebView?,
                                       _ arguments: [String: Any] = [:], frame: WKFrameInfo? = nil) async -> (UUID, Value?) {
        let token = UUID()
        request = token
        guard let view else { return (token, nil) }
        do {
            let result = try await view.callAsyncJavaScript("return pouInspector.serialize(\(expression))",
                                                           arguments: arguments, in: frame ?? selectedFrame, contentWorld: Self.world)
            guard request == token, let json = result as? String, json.utf8.count <= 3_000_000 else { return (token, nil) }
            error = nil
            return (token, try JSONDecoder().decode(Value?.self, from: Data(json.utf8)))
        } catch {
            if request == token { self.error = L("Element nicht verfügbar. Baum aktualisieren.", "Element unavailable. Refresh the tree.") }
            return (token, nil)
        }
    }
}

struct ElementsView: View {
    let browser: Browser
    let filter: String
    @State private var editKind = "style"
    @State private var name = ""
    @State private var value = ""
    @State private var searchMode = ElementInspector.SearchMode.text
    @State private var searchQuery = ""
    #if os(iOS)
    @FocusState private var searchFocused: Bool
    #endif

    private var inspector: ElementInspector { browser.elementInspector }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            if inspector.picking {
                Text(L("Element auf der Seite auswählen …", "Select an element on the page …"))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }
            if let error = inspector.error {
                Text(error).foregroundStyle(.secondary).padding(6)
            }
            if let snapshot = inspector.snapshot {
                GeometryReader { area in
                    HStack(spacing: 0) {
                        ScrollViewReader { scroll in
                            List(snapshot.rows.filter {
                                snapshot.search != nil || filter.isEmpty || $0.label.localizedCaseInsensitiveContains(filter)
                            }) { row in
                                Button {
                                    Task { await inspector.select(row.id, in: browser.webView) }
                                } label: {
                                    Text(row.label).lineLimit(1).padding(.leading, CGFloat(min(row.depth, 20)) * 9)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .listRowBackground(row.id == snapshot.detail?.id ? Color.accentColor.opacity(0.18) : Color.clear)
                                .id(row.id)
                            }
                            .listStyle(.plain)
                            .onChange(of: snapshot.detail?.id, initial: true) { _, selected in
                                if let selected, snapshot.rows.contains(where: { $0.id == selected }) { scroll.scrollTo(selected) }
                            }
                        }
                        .frame(width: area.size.width * 0.44)
                        Divider()
                        if let detail = snapshot.detail { properties(detail) }
                    }
                }
            }
        }
        .onChange(of: browser.navigationRevision) { searchQuery = "" }
        .onChange(of: inspector.frameRevision) { searchQuery = "" }
        .onChange(of: browser.session.isProfileHidden) { if browser.session.isProfileHidden { searchQuery = "" } }
    }

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Picker(L("Suchmodus", "Search mode"), selection: $searchMode) {
                    ForEach(ElementInspector.SearchMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                TextField(L("In diesem Frame suchen", "Find in this frame"), text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .focused($searchFocused)
                    #endif
                    .onSubmit(find)
                Button(L("DOM durchsuchen", "Search DOM"), systemImage: "magnifyingglass", action: find)
                    .labelStyle(.iconOnly)
                    .disabled(!canFind)
                if inspector.snapshot?.search != nil {
                    Button(L("Suche beenden", "Clear DOM search"), systemImage: "xmark.circle") {
                        searchQuery = ""
                        Task { await inspector.refresh(browser.webView) }
                    }
                    .labelStyle(.iconOnly)
                }
            }
            if searchQuery.utf16.count > 512 {
                Text(L("Maximal 512 UTF-16-Codeeinheiten.", "Maximum 512 UTF-16 code units.")).foregroundStyle(.secondary)
            } else if let snapshot = inspector.snapshot, let status = snapshot.search {
                Text(searchSummary(status, count: snapshot.rows.count)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private var canFind: Bool {
        !inspector.picking && browser.hasCommittedPage && !browser.isLoading &&
            searchQuery.utf16.count <= 512 && !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func find() {
        guard canFind else { return }
        #if os(iOS)
        searchFocused = false
        #endif
        let mode = searchMode, query = searchQuery
        Task { await inspector.search(mode, query: query, browser: browser) }
    }

    private func searchSummary(_ status: DOMSnapshot.SearchStatus, count: Int) -> String {
        switch status {
        case .invalid: L("Ungültiger Suchausdruck.", "Invalid search expression.")
        case .limited: L("Treffer: \(count) (Teilansicht)", "Matches: \(count) (partial)")
        case .complete: L("Treffer: \(count)", "Matches: \(count)")
        }
    }

    private func properties(_ detail: DOMSnapshot.Detail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                Text(detail.html).textSelection(.enabled)
                if detail.box.count == 4 {
                    Text("\(detail.box[0]) × \(detail.box[1]) px · x \(detail.box[2]) · y \(detail.box[3])")
                }
                Picker(L("Bearbeiten", "Edit"), selection: $editKind) {
                    Text("CSS").tag("style")
                    Text(L("Attribut", "Attribute")).tag("attribute")
                    Text("HTML").tag("html")
                }
                .pickerStyle(.segmented)
                if editKind != "html" { TextField(L("Name", "Name"), text: $name) }
                TextField(L("Wert", "Value"), text: $value, axis: .vertical)
                Button(L("Anwenden", "Apply")) {
                    Task { await inspector.edit(editKind, name: name, value: value, in: browser.webView) }
                }
                .disabled(editKind != "html" && name.isEmpty)
                matchedStyles(detail.styles)
                rows(L("Layout und Box-Modell", "Layout and box model"), detail.layout)
                rows(L("Attribute", "Attributes"), detail.attributes)
                rows(L("Barrierefreiheit", "Accessibility"), detail.accessibility)
                rows(L("Berechnete Stile", "Computed styles"), detail.computed)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func matchedStyles(_ styles: DOMSnapshot.Detail.Styles) -> some View {
        DisclosureGroup(L("CSS-Regeln", "CSS rules") + " (\(styles.rules.count))") {
            LazyVStack(alignment: .leading, spacing: 9) {
                if styles.limited {
                    Text(L("Einige CSS-Regeln sind hier nicht verfügbar.", "Some CSS rules are unavailable here."))
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(styles.rules.enumerated()), id: \.offset) { _, rule in
                    let title = rule.selector.isEmpty ? L("Inline-Stil", "Inline style") : rule.selector
                    let declarations = rule.declarations.map(\.text)
                    let shown = filter.isEmpty || title.localizedCaseInsensitiveContains(filter) ||
                        rule.source.localizedCaseInsensitiveContains(filter)
                        ? declarations : declarations.filter { $0.localizedCaseInsensitiveContains(filter) }
                    if !shown.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).bold().textSelection(.enabled)
                            if !rule.source.isEmpty {
                                Text(rule.source).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            ForEach(Array(shown.enumerated()), id: \.offset) { _, declaration in
                                Text(declaration).textSelection(.enabled)
                            }
                        }
                        .font(.system(.caption, design: .monospaced))
                    }
                }
            }
        }
    }

    private func rows(_ title: String, _ properties: [DOMSnapshot.Detail.Property]) -> some View {
        DisclosureGroup(title) {
            LazyVStack(alignment: .leading) {
                ForEach(properties) { property in
                    Text("\(property.name): \(property.value)").textSelection(.enabled)
                }
            }
        }
    }
}
