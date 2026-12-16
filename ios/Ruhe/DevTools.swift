import SwiftUI
import UniformTypeIdentifiers
import WebKit

enum PageFindDirection { case forward, backward }

/// A page's source text, for the "Seitenquelltext" sheet.
struct PageSource: Identifiable {
    let id = UUID()
    let text: String
    let page: URL
}

/// Developer tools and the desktop-browser page commands (print, save, find), as in Chrome's menus.
extension Browser {
    /// The page as the server sent it (fetched again with the page's cookies), else the current DOM.
    func pageSource() async -> PageSource? {
        guard let webView, let page = webView.url else { return nil }
        let script = """
            try {
                const response = await fetch(location.href, { cache: 'force-cache', credentials: 'include' });
                if (response.ok) return await response.text();
            } catch (error) {}
            return '<!-- DOM -->\\n' + document.documentElement.outerHTML;
            """
        guard let text = try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient) as? String else { return nil }
        return PageSource(text: text, page: page)
    }

    func printPage() {
        guard let webView else { return }
        #if os(macOS)
        guard let window = webView.window else { return }
        let operation = webView.printOperation(with: .shared)
        operation.jobTitle = label
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        #else
        let printer = UIPrintInteractionController.shared
        let info = UIPrintInfo.printInfo()
        info.jobName = label
        printer.printInfo = info
        printer.printFormatter = webView.viewPrintFormatter()
        if UIDevice.current.userInterfaceIdiom == .pad {
            guard webView.window != nil else { return }
            let center = CGRect(x: webView.bounds.midX, y: webView.bounds.midY, width: 1, height: 1)
            printer.present(from: center, in: webView, animated: true)
        } else {
            printer.present(animated: true)
        }
        #endif
    }

    func savePageAsPDF() async {
        guard session.current === self, !session.isProfileHidden, hasCommittedPage, !isLoading,
              let webView else { return }
        let revision = navigationRevision
        let name = label.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let fileName = DownloadReceipt.fileName(name.isEmpty ? "Page.pdf" : name + ".pdf")
        #if os(macOS)
        guard let window = webView.window, window.attachedSheet == nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = fileName
        panel.directoryURL = URL.downloadsDirectory
        if !isPrivate { try? session.downloads.withCurrentFolder { panel.directoryURL = $0 } }
        guard await panel.beginSheetModal(for: window) == .OK, let target = panel.url else { return }
        defer { target.stopAccessingSecurityScopedResource() }
        func pageIsCurrent() -> Bool {
            session.current === self && !session.isProfileHidden && navigationRevision == revision
                && self.webView === webView && webView.window === window && !isLoading
        }
        do {
            guard pageIsCurrent() else { return }
            let folder = try DownloadTransfer.stagingFolder()
            let staged = folder.appending(path: "Page.pdf", directoryHint: .notDirectory)
            defer { DownloadTransfer.clean(staged) }
            try await PagePDF.render(webView, title: name, to: staged)
            guard pageIsCurrent() else { return }
            try DownloadTransfer.savePageExport(Data(contentsOf: staged, options: .mappedIfSafe), to: target, isPrivate: isPrivate)
            show(L("Seite als PDF gespeichert", "Page saved as PDF"), symbol: "checkmark.circle.fill")
        } catch {
            show(L("PDF konnte nicht gespeichert werden", "Could not save the PDF"), symbol: "exclamationmark.triangle.fill")
        }
        #else
        do {
            let folder = try DownloadTransfer.stagingFolder()
            let staged = folder.appending(path: fileName, directoryHint: .notDirectory)
            try await PagePDF.render(webView, title: name, to: staged)
            guard session.current === self, !session.isProfileHidden, navigationRevision == revision,
                  self.webView === webView else {
                DownloadTransfer.clean(staged)
                return
            }
            let data = try Data(contentsOf: staged, options: .mappedIfSafe)
            DownloadTransfer.clean(staged)
            try savePageArchive(data, fileName: fileName)
        } catch {
            show(L("PDF konnte nicht gespeichert werden", "Could not save the PDF"), symbol: "exclamationmark.triangle.fill")
        }
        #endif
    }

    /// Saves the page together with the resources captured by WebKit.
    func savePage() async {
        guard let webView else { return }
        let revision = navigationRevision
        let name = label.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let fileName = DownloadReceipt.fileName(name.isEmpty ? "Page.webarchive" : name + ".webarchive")
        let data: Data? = await withCheckedContinuation { done in
            webView.createWebArchiveData { done.resume(returning: try? $0.get()) }
        }
        guard self.webView === webView, navigationRevision == revision else { return }
        guard let data else {
            show(L("Seite ließ sich nicht sichern", "Could not save the page"), symbol: "exclamationmark.triangle.fill")
            return
        }
        do {
            #if os(macOS)
            guard session.current === self, let window = webView.window, window.attachedSheet == nil else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.webArchive]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = fileName
            panel.directoryURL = URL.downloadsDirectory
            if !isPrivate {
                try? session.downloads.withCurrentFolder { panel.directoryURL = $0 }
            }
            guard await panel.beginSheetModal(for: window) == .OK, let target = panel.url else { return }
            defer { target.stopAccessingSecurityScopedResource() }
            try DownloadTransfer.savePageExport(data, to: target, isPrivate: isPrivate)
            show(L("Seite gespeichert", "Page saved"), symbol: "checkmark.circle.fill")
            #else
            try savePageArchive(data, fileName: fileName)
            #endif
        } catch DownloadTransfer.SaveError.quarantine {
            show(L("Datei konnte nicht sicher markiert werden", "Could not quarantine the file"),
                 symbol: "exclamationmark.shield")
        } catch {
            show(error.localizedDescription, symbol: "exclamationmark.triangle.fill")
        }
    }

    func find(_ direction: PageFindDirection? = nil) {
        #if os(macOS)
        guard let direction, !findText.isEmpty else { return findInPage() }
        guard let webView, hasCommittedPage else { return }
        let configuration = WKFindConfiguration()
        configuration.backwards = direction == .backward
        configuration.wraps = true
        let query = findText
        let revision = navigationRevision
        let request = UUID()
        findRequest = request
        webView.find(query, configuration: configuration) { [weak self, weak webView] result in
            guard let self, let webView, self.webView === webView, self.findText == query,
                  self.navigationRevision == revision, self.findRequest == request, self.showsFindBar else { return }
            self.findMatch = result.matchFound
            if !result.matchFound {
                self.findMatchCount = 0
                return
            }
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView, self.webView === webView, self.findText == query,
                      self.navigationRevision == revision, self.showsFindBar else { return }
                let script = """
                    const text = (document.body?.innerText || '').toLowerCase();
                    const needle = query.toLowerCase();
                    if (!needle) return 0;
                    let count = 0, pos = 0;
                    while ((pos = text.indexOf(needle, pos)) !== -1) {
                        count += 1;
                        pos += needle.length;
                        if (count >= 999) break;
                    }
                    return count;
                    """
                if let count = try? await webView.callAsyncJavaScript(script, arguments: ["query": query], contentWorld: .defaultClient) as? Int,
                   self.findText == query, self.navigationRevision == revision, self.showsFindBar {
                    self.findMatchCount = count
                }
            }
        }
        #else
        guard let finder = webView?.findInteraction else { return }
        switch direction {
        case .forward: finder.findNext()
        case .backward: finder.findPrevious()
        default: findInPage()
        }
        #endif
    }
}

/// The source in a script-free web view: monospaced, numbered lines, searchable with ⌘F.
struct SourceView: View {
    let source: PageSource
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SourcePage(source: source)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(source.page.absoluteString)
                .inlineNavigationTitle()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button(L("Fertig", "Done")) { dismiss() } }
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: source.text, preview: SharePreview(source.page.absoluteString))
                    }
                }
        }
    }

    static func html(for text: String) -> String {
        let lines = text.components(separatedBy: "\n").map {
            "<span>" + $0.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") + "</span>"
        }
        return """
            <!doctype html><html><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <style>
            :root { color-scheme: light dark; }
            body { margin: 0; font: 12px/1.5 ui-monospace, Menlo, monospace; }
            pre { margin: 0; padding: 8px 12px 48px 0; counter-reset: line; white-space: pre-wrap; word-break: break-all; }
            span { display: block; padding-left: 5.5em; text-indent: -4.5em; }
            span::before { counter-increment: line; content: counter(line); display: inline-block; width: 4em;
                           margin-right: .5em; text-align: right; color: gray; user-select: none; }
            </style></head><body><pre>\(lines.joined())</pre></body></html>
            """
    }
}

private struct SourcePage: View {
    let source: PageSource
    #if os(macOS)
    @State private var search = ""
    @State private var searchRequest = 0
    #endif

    var body: some View {
        let html = SourceView.html(for: source.text)
        #if os(macOS)
        VStack(spacing: 0) {
            TextField(L("Quelltext durchsuchen", "Find in source"), text: $search)
                .onSubmit { searchRequest += 1 }
                .padding(8)
            ReaderPage(html: html, base: source.page, open: { _ in }, search: search, searchRequest: searchRequest)
        }
        #else
        ReaderPage(html: html, base: source.page, open: { _ in }, findable: true)
        #endif
    }
}

// MARK: Developer tools panel (console, network, element picker)

enum DevPane: String, CaseIterable, Identifiable {
    case elements, console, network, source, storage
    var id: Self { self }
    var title: String {
        switch self {
        case .elements: L("Elemente", "Elements")
        case .console: L("Konsole", "Console")
        case .network: L("Netzwerk", "Network")
        case .source: L("Quelltext", "Source")
        case .storage: L("Speicher", "Storage")
        }
    }
}

struct DevStorage: Decodable {
    let ticket: String
    let origin: String
    let local: [String]
    let session: [String]
    let databases: [String]
    let caches: [String]
    let workers: [String]
    let cacheAvailable: Bool
    let workerAvailable: Bool
    let more: Bool
    let omitted: Int
}

private enum WebStorageArea: String, CaseIterable {
    case local, session
    var title: String { self == .local ? "Local Storage" : "Session Storage" }
}

private struct WebStorageItem: Decodable {
    var value: String?
    var revision: Int?
}

private struct WebStorageWrite: Decodable {
    let status: String
}

private enum WebStorageResource: String {
    case cache, worker

    var title: String { self == .cache ? "Cache Storage" : "Service Workers" }
    var removalTitle: String {
        self == .cache ? L("Cache löschen", "Delete Cache") : L("Service Worker abmelden", "Unregister Service Worker")
    }

    func names(in storage: DevStorage) -> [String] { self == .cache ? storage.caches : storage.workers }
    func isAvailable(in storage: DevStorage) -> Bool { self == .cache ? storage.cacheAvailable : storage.workerAvailable }
}

private struct WebStorageRemoval {
    let resource: WebStorageResource
    let name: String
    let ticket: String
    let origin: String

    var label: String {
        guard !name.isEmpty else { return L("Ohne Namen", "Unnamed") }
        let visible = name.unicodeScalars.map { scalar in
            if scalar == "\\" { return "\\\\" }
            if CharacterSet.controlCharacters.contains(scalar) { return "\\u{\(String(scalar.value, radix: 16))}" }
            return String(scalar)
        }.joined()
        return "„\(visible)“"
    }
    var arguments: [String: String] { ["ticket": ticket, "origin": origin, "area": resource.rawValue, "name": name] }
}

private struct WebStorageSelection: Identifiable {
    let id = UUID()
    let storage: DevStorage
    let area: WebStorageArea
    var key: String? = nil
    var value: String? = nil
    var revision: Int? = nil

    func arguments(_ name: String) -> [String: Any] {
        ["ticket": storage.ticket, "origin": storage.origin, "area": area.rawValue, "name": name]
    }
}

extension Browser {
    func setExternalInspection(_ enabled: Bool) {
        guard !isPrivate, !isTemporaryPopup, hasCommittedPage else { return }
        allowsExternalInspection = enabled
        if enabled {
            #if os(macOS)
            let path = L("Safari › Entwickler › Apps und Geräte untersuchen", "Safari › Develop › Inspect Apps and Devices")
            #else
            let path = L("Safari auf dem Mac › Entwickler › dein Gerät", "Safari on Mac › Develop › your device")
            #endif
            show(L("Web Inspector für diesen Tab verfügbar. ", "Web Inspector is available for this tab. ") + path,
                 symbol: "ladybug")
        }
    }

    /// Reports the page's console and uncaught errors to the app. Runs in the page's own world, since that is
    /// where `console` is called; only in tabs whose developer tools were opened.
    static let consoleScript = WKUserScript(source: """
        (() => {
            if (window.__pouConsole) return;
            window.__pouConsole = true;
            const show = value => {
                try {
                    if (typeof value === 'string') return value;
                    if (value instanceof Error) return value.stack || value.message;
                    if (value instanceof Node) return value.outerHTML ? value.outerHTML.slice(0, 500) : String(value);
                    return JSON.stringify(value) ?? String(value);
                } catch (error) { return String(value); }
            };
            const send = (level, values) => {
                try {
                    webkit.messageHandlers.devConsole.postMessage(JSON.stringify({
                        level, text: (window === top ? '' : '[' + location.host + '] ') + values.map(show).join(' ').slice(0, 4000) }));
                } catch (error) {}
            };
            for (const level of ['log', 'info', 'debug', 'warn', 'error']) {
                const original = console[level];
                console[level] = function (...values) { send(level, values); return original.apply(this, values); };
            }
            addEventListener('error', event => {
                if (event.message) send('error', [event.message + ' (' + String(event.filename || '').split('/').pop() + ':' + event.lineno + ')']);
            });
            addEventListener('unhandledrejection', event => send('error', ['Uncaught (in promise) ', event.reason]));
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false)

    /// From now on (and after every reload) the page's console lines come to the panel.
    func startConsole() {
        guard !capturesConsole, let webView else { return }
        capturesConsole = true
        webView.configuration.userContentController.addUserScript(Self.consoleScript)
        webView.evaluateJavaScript(Self.consoleScript.source)
    }

    /// Runs typed JavaScript in the page itself, like Chrome's console (native, so a page's CSP does not stop it).
    func evaluate(_ code: String) {
        guard let webView else { return }
        let generation = devConsole.evaluationGeneration
        devConsole.append(level: "input", text: code)
        webView.evaluateJavaScript(code, in: nil, in: .page) { [weak self, weak webView] result in
            guard let self, let webView, self.webView === webView, self.devConsole.evaluationGeneration == generation else { return }
            switch result {
            case .success(let value): self.devConsole.append(level: "result", text: Self.describe(value))
            case .failure(let error as NSError):
                // undefined, functions and DOM nodes cannot cross into the app.
                if error.domain == WKError.errorDomain, error.code == WKError.javaScriptResultTypeIsUnsupported.rawValue {
                    self.devConsole.append(level: "result", text: "undefined")
                } else {
                    self.devConsole.append(level: "error",
                        text: error.userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)
                }
            }
        }
    }

    private static func describe(_ value: Any) -> String {
        switch value {
        case let text as String: return "\"" + text + "\""
        case is NSNull: return "null"
        case let number as NSNumber: return CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
        default:
            guard JSONSerialization.isValidJSONObject(value),
                  let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) else {
                return String(describing: value)
            }
            return String(decoding: data, as: UTF8.self)
        }
    }

    fileprivate var networkDocument: DevNetworkDocument? {
        guard session.current === self, !session.isProfileHidden, hasCommittedPage, !isLoading,
              let webView, !webView.isLoading, let url, url == webView.url, let origin = WebsiteOrigin(url) else { return nil }
        return DevNetworkDocument(view: ObjectIdentifier(webView), revision: navigationRevision, address: url, origin: origin)
    }

    fileprivate func networkSnapshot(for document: DevNetworkDocument) async -> DevNetworkSnapshot? {
        guard networkDocument == document, let webView else { return nil }
        let result = try? await webView.callAsyncJavaScript("return JSON.stringify(pouInspector.readPerformance(1000))",
                                                            in: nil, contentWorld: ElementInspector.world)
        guard !Task.isCancelled, networkDocument == document, let json = result as? String else { return nil }
        return DevNetworkSnapshot.read(json, origin: document.origin)
    }

    fileprivate func storageQuery<Value: Decodable>(_ expression: String, arguments: [String: Any] = [:]) async -> Value? {
        guard session.current === self, session.devTools == .storage, !session.isProfileHidden, hasCommittedPage, !isLoading,
              let webView, let origin = WebsiteOrigin(webView.url) else { return nil }
        if let expected = arguments["origin"] as? String, expected != origin.address { return nil }
        let revision = navigationRevision
        let result = try? await webView.callAsyncJavaScript("return JSON.stringify(await \(expression))",
                                                             arguments: arguments, contentWorld: ElementInspector.world)
        guard !Task.isCancelled, self.webView === webView, navigationRevision == revision, session.current === self, session.devTools == .storage,
              !session.isProfileHidden, hasCommittedPage, !isLoading, WebsiteOrigin(webView.url) == origin,
              let json = result as? String, json.utf8.count <= 3_000_000 else { return nil }
        let value = try? JSONDecoder().decode(Value.self, from: Data(json.utf8))
        if let storage = value as? DevStorage, storage.origin != origin.address { return nil }
        return value
    }

    func inspectElement() { elementInspector.start(webView) }

}

private struct WebStorageEditor: View {
    let browser: Browser
    let selection: WebStorageSelection
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var key: String
    @State private var value: String
    @State private var busy = false
    @State private var confirmsDelete = false
    @State private var error: String?
    private var oversized: Bool { selection.revision != nil && selection.value == nil }

    init(browser: Browser, selection: WebStorageSelection, saved: @escaping () -> Void) {
        self.browser = browser
        self.selection = selection
        self.saved = saved
        _key = State(initialValue: selection.key ?? "")
        _value = State(initialValue: selection.value ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Text(selection.storage.origin).font(.caption).textSelection(.enabled)
                if let key = selection.key {
                    LabeledContent(L("Schlüssel", "Key")) { Text(key.isEmpty ? L("Leerer Schlüssel", "Empty Key") : key) }
                } else {
                    TextField(L("Schlüssel", "Key"), text: $key)
                        .browserInputWithoutCapitalization().autocorrectionDisabled()
                }
                if oversized {
                    Text(L("Dieser Wert kann im Editor nicht angezeigt werden.", "This value cannot be displayed in the editor."))
                } else {
                    TextEditor(text: $value)
                        .accessibilityLabel(L("Wert", "Value"))
                        .font(.system(.body, design: .monospaced))
                        .browserInputWithoutCapitalization().autocorrectionDisabled().privacySensitive()
                        .frame(minHeight: 140)
                        .disabled(busy)
                }
                if let error { Text(error).foregroundStyle(.secondary) }
                if selection.key != nil {
                    Button(L("Eintrag löschen …", "Delete Entry …"), role: .destructive) { confirmsDelete = true }
                        .disabled(busy)
                }
            }
            .padding()
            .navigationTitle(selection.area.title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Schließen", "Close")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if !oversized {
                        Button(L("Sichern", "Save")) { submit(value) }
                            .disabled(busy || key.utf16.count > 1024 || value.utf16.count > 32768)
                    }
                }
            }
            .confirmationDialog(L("Diesen Speichereintrag löschen?", "Delete This Storage Entry?"),
                                isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button(L("Löschen", "Delete"), role: .destructive) { submit(nil) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #endif
    }

    private func submit(_ replacement: String?) {
        guard !busy else { return }
        busy = true
        var args = selection.arguments(selection.key ?? key)
        args["expected"] = selection.revision.map { $0 as Any } ?? NSNull()
        args["value"] = replacement.map { $0 as Any } ?? NSNull()
        Task {
            let result: WebStorageWrite? = await browser.storageQuery("pouInspector.setStorageItem(ticket, origin, area, name, expected, value)",
                                                                      arguments: args)
            busy = false
            if result?.status == "saved" {
                saved()
                dismiss()
            } else {
                error = result?.status == "changed"
                    ? L("Der Schlüssel oder Wert wurde inzwischen geändert. Öffne den Eintrag erneut.", "The key or value changed. Reopen the entry.")
                    : L("Änderung konnte nicht gespeichert werden.", "The change could not be saved.")
            }
        }
    }
}

/// Chrome-style developer tools under the page (Mac) or in a sheet (iPhone).
struct DevToolsPanel: View {
    let browser: Browser
    @Binding var pane: DevPane?
    @State private var code = ""
    @State private var consoleFilter = DevConsole.Filter.all
    @State private var networkMeasurements: (document: DevNetworkDocument, snapshot: DevNetworkSnapshot)?
    @State private var networkLoad = UUID()
    @State private var storage: DevStorage?
    @State private var storageSelection: WebStorageSelection?
    @State private var storageRemoval: WebStorageRemoval?
    @State private var activeStorageRemoval: UUID?
    @State private var storageNotice: String?
    @State private var storageError: String?
    @State private var storageRead = UUID()
    @State private var storageLoad = UUID()
    @State private var storageOffset = 0
    @State private var filter = ""
    @State private var source: PageSource?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    panePicker.pickerStyle(.segmented).fixedSize()
                    panePicker.pickerStyle(.menu)
                }
                Button(L("Element untersuchen", "Inspect element"), systemImage: "cursorarrow.rays") {
                    pane = .elements
                    browser.inspectElement()
                }
                .labelStyle(.iconOnly)
                .help(L("Element untersuchen", "Inspect element"))
                Button(browser.allowsExternalInspection ? L("Web Inspector trennen", "Disconnect Web Inspector")
                       : L("Web Inspector für diesen Tab freigeben", "Allow Web Inspector for This Tab"),
                       systemImage: browser.allowsExternalInspection ? "ladybug.fill" : "ladybug") {
                    browser.setExternalInspection(!browser.allowsExternalInspection)
                }
                .labelStyle(.iconOnly)
                .help(L("Web Inspector", "Web Inspector"))
                .disabled(browser.isPrivate || browser.isTemporaryPopup || !browser.hasCommittedPage)
                Spacer()
                if pane != .source {
                    TextField(L("Filter", "Filter"), text: $filter)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 180)
                }
                Button(L("Leeren / neu laden", "Clear / refresh"), systemImage: pane == .console ? "trash" : "arrow.clockwise") {
                    if pane == .console { browser.devConsole.clear() } else { Task { await refresh() } }
                }
                .labelStyle(.iconOnly)
                Button(L("Schließen", "Close"), systemImage: "xmark") { pane = nil }
                    .labelStyle(.iconOnly)
                    #if os(iOS)
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    #endif
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            Divider()
            switch pane ?? .console {
            case .elements: ElementsView(browser: browser, filter: filter)
            case .console: console
            case .network: network
            case .storage: storagePanel
            case .source:
                if let source {
                    SourcePage(source: source)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(Color.browserBackground)
        .font(.system(.caption, design: .monospaced))
        .task(id: pane) {
            if pane == .elements {
                await browser.elementInspector.loadIfNeeded(browser.webView)
            } else if pane != .network {
                if pane == .console { browser.startConsole() }
                await refresh()
            }
        }
        .task(id: pane == .network ? browser.networkDocument : nil) {
            if pane == .network { await refreshNetwork() }
        }
        .onChange(of: pane) { _, value in
            if value != .elements { browser.elementInspector.leave(browser.webView) }
            if value != .storage { clearStorage() }
            if value != .network { networkMeasurements = nil }
        }
        .onDisappear { browser.elementInspector.leave(browser.webView) }
        .onChange(of: browser.navigationRevision) { clearStorage() }
        .onChange(of: browser.session.isProfileHidden) {
            clearStorage()
            if browser.session.isProfileHidden {
                networkMeasurements = nil
                browser.elementInspector.leave(browser.webView)
            } else if pane == .elements {
                Task { await browser.elementInspector.loadIfNeeded(browser.webView) }
            }
            if !browser.session.isProfileHidden, pane == .storage { Task { await refresh() } }
        }
        .onChange(of: browser.isLoading) {
            if browser.isLoading { clearStorage() }
            else if pane == .storage { Task { await refresh() } }
        }
        .onChange(of: browser.hasCommittedPage) { _, committed in
            if committed && pane != .network { Task { await refresh() } }
            else { clearStorage() }
        }
        .sheet(item: $storageSelection) { selection in
            WebStorageEditor(browser: browser, selection: selection) { Task { await refresh() } }
        }
        .confirmationDialog(L("Website-Daten entfernen?", "Remove Website Data?"), isPresented: Binding(
            get: { storageRemoval != nil }, set: { if !$0 { storageRemoval = nil } }
        ), titleVisibility: .visible, presenting: storageRemoval) { removal in
            Button(removal.resource.removalTitle, role: .destructive) { removeStorageResource(removal) }
            Button(L("Abbrechen", "Cancel"), role: .cancel) {}
        } message: { removal in
            Text("\(removal.origin)\n\(removal.label)")
        }
        .alert(storageError ?? "", isPresented: Binding(get: { storageError != nil }, set: { if !$0 { storageError = nil } })) {
            Button("OK") {}
        }
    }

    private var panePicker: some View {
        Picker(L("Bereich", "Pane"), selection: Binding(get: { pane ?? .console }, set: { pane = $0 })) {
            ForEach(DevPane.allCases) { Text($0.title).tag($0) }
        }
    }

    private func matches(_ text: String) -> Bool {
        filter.isEmpty || text.localizedCaseInsensitiveContains(filter)
    }

    private var console: some View {
        let entries = browser.devConsole.entries(for: consoleFilter).filter { matches($0.text) }
        return VStack(spacing: 0) {
            HStack {
                Picker(L("Meldungsstufe", "Log level"), selection: $consoleFilter) {
                    ForEach(DevConsole.Filter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                Spacer()
                Button(L("Protokoll behalten", "Preserve log"), systemImage: browser.devConsole.preservesLog ? "checkmark.square" : "square") {
                    browser.devConsole.preservesLog.toggle()
                }
                .accessibilityAddTraits(browser.devConsole.preservesLog ? .isSelected : [])
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            Divider()
            ScrollViewReader { list in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(entries) { entry in
                            HStack(alignment: .top, spacing: 6) {
                                Text(Self.mark(entry.level)).foregroundStyle(.secondary).frame(width: 14)
                                Text(entry.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .foregroundStyle(Self.colour(entry.level))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Self.background(entry.level))
                            .id(entry.id)
                            Divider()
                        }
                    }
                }
                .onChange(of: entries.last?.id) { _, last in
                    if let last { list.scrollTo(last, anchor: .bottom) }
                }
            }
            Divider()
            HStack(spacing: 6) {
                Text("›").foregroundStyle(.blue)
                TextField(L("JavaScript eingeben", "Type JavaScript"), text: $code)
                    .browserInputWithoutCapitalization()
                    .autocorrectionDisabled()
                    .onSubmit {
                        guard !code.isEmpty else { return }
                        browser.evaluate(code)
                        code = ""
                    }
            }
            .padding(8)
        }
    }

    private var network: some View {
        let document = browser.networkDocument
        let snapshot = networkMeasurements.flatMap { $0.document == document ? $0.snapshot : nil }
        let resources = snapshot?.resources.filter { matches($0.url) || matches(resourceSummary($0)) } ?? []
        let protection = browser.hasCommittedPage && browser.session.current === browser && !browser.session.isProfileHidden
            ? browser.protectionLog : BrowserProtectionLog()
        let blocked = protection.events.filter { matches(protectionReason($0.reason)) || $0.origin.map(matches) == true }
        return List {
            if let snapshot {
                Section(L("Hauptdokument", "Main document")) {
                    if let document = snapshot.document { resourceRow(document) }
                    navigationMetric(L("Erstes Antwortbyte ab Anfrage", "First response byte from request"), snapshot.navigation.firstByte)
                    navigationMetric(L("Erster sichtbarer Seiteninhalt", "First contentful paint"), snapshot.navigation.firstContentfulPaint)
                    navigationMetric("DOMContentLoaded", snapshot.navigation.contentReady)
                    navigationMetric(L("Load-Ereignis abgeschlossen", "Load event completed"), snapshot.navigation.load)
                }
                Section(L("Ressourcen nach Dauer (\(resources.count))", "Resources by duration (\(resources.count))")) {
                    if snapshot.limited {
                        Text(L("Bis zu 1.000 Ressourcen aus bis zu 2.000 von WebKit verfügbaren Messungen.",
                               "Up to 1,000 resources from up to 2,000 measurements available in WebKit.")).foregroundStyle(.secondary)
                    }
                    if snapshot.bufferFull == true {
                        Text(L("Der WebKit-Messpuffer war voll. Weitere Abrufe können fehlen.",
                               "WebKit’s timing buffer filled up. Some requests may be missing.")).foregroundStyle(.secondary)
                    }
                    ForEach(resources) { resourceRow($0) }
                }
            } else {
                Text(L("Keine Messwerte für dieses Dokument verfügbar.", "No measurements available for this document."))
                    .foregroundStyle(.secondary)
            }
            Section(L("Von PouBrowser blockiert (\(blocked.count))", "Blocked by PouBrowser (\(blocked.count))")) {
                if protection.count > protection.events.count {
                    let limit = BrowserProtectionLog.eventLimit
                    Text(L("Die Liste enthält die ersten \(limit) Blockierungen.", "The list shows the first \(limit) blocks."))
                        .foregroundStyle(.secondary)
                }
                Text(L("WebKit-Filterlisten melden keine einzelnen blockierten Ressourcen.",
                       "WebKit filter lists do not report individual blocked resources.")).foregroundStyle(.secondary)
                ForEach(Array(blocked.enumerated()), id: \.offset) { _, event in
                    LabeledContent(protectionReason(event.reason)) {
                        if let origin = event.origin { Text(origin).textSelection(.enabled) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 22)
    }

    private func protectionReason(_ reason: BrowserProtectionLog.Event.Reason) -> String {
        switch reason {
        case .blockedSite: L("Gesperrte Website", "Blocked site")
        case .externalApp: L("Weiterleitung an externe App", "External app redirect")
        case .redirect: L("Erzwungene Weiterleitung", "Forced redirect")
        case .calendar: L("Kalender-Datei", "Calendar file")
        case .popup: L("Popup", "Pop-up")
        }
    }

    private func navigationMetric(_ label: String, _ time: Int?) -> some View {
        LabeledContent(label, value: time.map { "\($0) ms" } ?? "–")
    }

    private func resourceSummary(_ resource: DevResource) -> String {
        [
            resource.initiator.isEmpty ? nil : resource.initiator,
            resource.status.map { "HTTP \($0)" },
            resource.bytes.map { $0.formatted(.byteCount(style: .file)) },
            resource.protocolName.isEmpty ? nil : resource.protocolName,
            "Start +\(resource.start) ms",
            L("Dauer \(resource.duration) ms", "Duration \(resource.duration) ms"),
            resource.receive.map { L("Antworttransfer \($0) ms", "Response transfer \($0) ms") },
        ].compactMap { $0 }.joined(separator: " · ")
    }

    private func resourceRow(_ resource: DevResource) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(resource.url).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Text(resourceSummary(resource))
                .foregroundStyle((resource.status ?? 0) >= 400 ? Color.red : Color.secondary)
        }
    }

    private func refreshNetwork() async {
        let load = UUID()
        networkLoad = load
        guard pane == .network, let document = browser.networkDocument else {
            networkMeasurements = nil
            return
        }
        let snapshot = await browser.networkSnapshot(for: document)
        guard !Task.isCancelled, pane == .network, networkLoad == load, browser.networkDocument == document else { return }
        networkMeasurements = snapshot.map { (document, $0) }
    }

    private var storagePanel: some View {
        List {
            if let storage {
                Text(storage.origin).foregroundStyle(.secondary).textSelection(.enabled)
                if let storageNotice { Text(storageNotice).foregroundStyle(.secondary) }
                webStorageRows(.local, names: storage.local, storage: storage)
                webStorageRows(.session, names: storage.session, storage: storage)
                if storage.omitted > 0 {
                    Text(L("\(storage.omitted) Einträge können nicht angezeigt werden.", "\(storage.omitted) entries cannot be displayed."))
                        .foregroundStyle(.secondary)
                }
                if storageOffset > 0 || storage.more {
                    HStack {
                        Button(L("Vorherige Einträge", "Previous Entries")) { moveStoragePage(by: -100) }
                            .disabled(storageOffset == 0)
                        Spacer()
                        Button(L("Weitere Einträge", "More Entries")) { moveStoragePage(by: 100) }
                            .disabled(!storage.more)
                    }
                    .buttonStyle(.borderless)
                }
                storageRows("IndexedDB", storage.databases)
                storageResourceRows(.cache, storage: storage)
                storageResourceRows(.worker, storage: storage)
            } else {
                Text(L("Speicher für dieses Dokument nicht verfügbar.", "Storage is unavailable for this document."))
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.plain)
        .disabled(activeStorageRemoval != nil)
    }

    private func webStorageRows(_ area: WebStorageArea, names: [String], storage: DevStorage) -> some View {
        Section(area.title) {
            Button(L("Eintrag hinzufügen …", "Add Entry …"), systemImage: "plus") {
                storageRead = UUID()
                storageSelection = WebStorageSelection(storage: storage, area: area)
            }
            ForEach(Array(names.filter(matches).enumerated()), id: \.offset) { _, name in
                Button {
                    let read = UUID()
                    storageRead = read
                    var selection = WebStorageSelection(storage: storage, area: area, key: name)
                    Task {
                        let item: WebStorageItem? = await browser.storageQuery("pouInspector.storageItem(ticket, origin, area, name)",
                                                                           arguments: selection.arguments(name))
                        guard storageRead == read, self.storage?.ticket == storage.ticket, pane == .storage else { return }
                        if let item, let revision = item.revision {
                            selection.value = item.value
                            selection.revision = revision
                            storageSelection = selection
                        } else {
                            storageError = L("Eintrag nicht mehr verfügbar.", "This entry is no longer available.")
                        }
                    }
                } label: {
                    Text(name.isEmpty ? L("Leerer Schlüssel", "Empty Key") : name).lineLimit(1)
                }
            }
        }
    }

    private func clearStorage() {
        storageRead = UUID()
        storageLoad = UUID()
        storageSelection = nil
        storageRemoval = nil
        activeStorageRemoval = nil
        storageNotice = nil
        storageError = nil
        storage = nil
        storageOffset = 0
    }

    private func moveStoragePage(by step: Int) {
        guard activeStorageRemoval == nil else { return }
        storageRead = UUID()
        storageLoad = UUID()
        storage = nil
        storageRemoval = nil
        storageNotice = nil
        storageOffset += step
        Task { await refresh() }
    }

    private func storageRows(_ title: String, _ rows: [String]) -> some View {
        Section(title) {
            ForEach(Array(rows.filter(matches).enumerated()), id: \.offset) { _, name in
                Text(name).textSelection(.enabled)
            }
        }
    }

    private func storageResourceRows(_ resource: WebStorageResource, storage: DevStorage) -> some View {
        Section(resource.title) {
            if !resource.isAvailable(in: storage) {
                Text(L("Für dieses Dokument nicht verfügbar.", "Unavailable for this document.")).foregroundStyle(.secondary)
            }
            ForEach(Array(resource.names(in: storage).filter(matches).enumerated()), id: \.offset) { _, name in
                let removal = WebStorageRemoval(resource: resource, name: name, ticket: storage.ticket, origin: storage.origin)
                Button {
                    storageRemoval = removal
                } label: {
                    Label(removal.label, systemImage: resource == .cache ? "trash" : "xmark.circle")
                        .lineLimit(1)
                }
                .accessibilityHint(resource.removalTitle)
            }
        }
    }

    private func removeStorageResource(_ removal: WebStorageRemoval) {
        guard activeStorageRemoval == nil, pane == .storage, let storage,
              storage.ticket == removal.ticket, storage.origin == removal.origin,
              removal.resource.names(in: storage).contains(removal.name) else { return }
        storageNotice = nil
        let revision = browser.navigationRevision
        let operation = UUID()
        activeStorageRemoval = operation
        Task {
            guard activeStorageRemoval == operation else { return }
            let result: WebStorageWrite? = await browser.storageQuery(
                "pouInspector.removeStorageResource(ticket, origin, area, name)", arguments: removal.arguments)
            guard activeStorageRemoval == operation else { return }
            activeStorageRemoval = nil
            guard pane == .storage, browser.navigationRevision == revision, self.storage?.ticket == removal.ticket else { return }
            switch result?.status {
            case "removed":
                storageNotice = removal.resource == .cache ? L("Cache gelöscht.", "Cache deleted.")
                    : L("Abmeldung angefordert.", "Unregistration requested.")
            case "missing": storageNotice = L("Eintrag nicht mehr verfügbar.", "This entry is no longer available.")
            default: storageError = L("Eintrag konnte nicht entfernt werden.", "The entry could not be removed.")
            }
            await refresh()
        }
    }

    private func refresh() async {
        switch pane ?? .console {
        case .elements: await browser.elementInspector.refresh(browser.webView)
        case .network: await refreshNetwork()
        case .source: source = await browser.pageSource()
        case .storage:
            guard activeStorageRemoval == nil else { return }
            let load = UUID()
            storageLoad = load
            let offset = storageOffset
            let value: DevStorage? = await browser.storageQuery("pouInspector.readStorage(offset)", arguments: ["offset": offset])
            if !Task.isCancelled, pane == .storage, storageLoad == load, storageOffset == offset { storage = value }
        case .console: break
        }
    }

    private static func mark(_ level: String) -> String {
        switch level {
        case "input": "›"
        case "result": "‹"
        case "error": "✕"
        case "warn": "⚠"
        case "element": "◎"
        default: " "
        }
    }

    private static func colour(_ level: String) -> Color {
        switch level {
        case "error": .red
        case "warn": .orange
        case "input": .blue
        case "debug": .secondary
        default: .primary
        }
    }

    private static func background(_ level: String) -> Color {
        switch level {
        case "error": .red.opacity(0.08)
        case "warn": .yellow.opacity(0.1)
        default: .clear
        }
    }
}
