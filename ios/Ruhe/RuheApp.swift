import AVFAudio
import CryptoKit
import SwiftUI
#if os(macOS)
import AppKit
import WebKit
#endif

@main
struct RuheApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(BrowserWindowLifecycle.self) private var windowLifecycle
    @State private var session = Session()
    #endif

    init() {
        Task { await Blocker.shared.start() }
        // Background sound and picture-in-picture are only granted to apps whose audio counts as playback.
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        #endif
        #if DEBUG
        let site = { Browser.site(URL(string: $0)) }
        assert(site("https://www.bbc.co.uk/news") == "bbc.co.uk")
        assert(site("https://cdn.example.com") == site("https://example.com/a"))
        assert(site("https://a.co.uk") != site("https://b.co.uk"))
        assert(Browser.destination(for: "example.com/x")?.absoluteString == "https://example.com/x")
        assert(Browser.destination(for: "http://localhost:8795/")?.absoluteString == "http://localhost:8795/")
        assert(Browser.destination(for: "localhost:3000")?.absoluteString == "http://localhost:3000")
        assert(Browser.destination(for: "one piece 1100", engine: SearchEngine.all[0])?.host == "duckduckgo.com")
        assert(Browser.destination(for: "a b", engine: SearchEngine.all[3])?.query == "query=a%20b")
        assert(Browser.destination(for: "https://example.com/p?id=1&fbclid=abc&utm_source=x")?.absoluteString == "https://example.com/p?id=1")
        #if os(macOS)
        assert(Browser.destination(for: "https://m.youtube.com/watch?v=aqz-KE-bpKQ&ra=m&t=30#details")?.absoluteString
               == "https://www.youtube.com/watch?v=aqz-KE-bpKQ&t=30#details")
        assert(Browser.destination(for: "https://m.youtube.com.example.org/watch?v=aqz-KE-bpKQ&ra=m")?.host == "m.youtube.com.example.org")
        assert(Browser.isDesktopYouTube(URL(string: "https://www.youtube.com/watch?v=aqz-KE-bpKQ")))
        assert(!Browser.isDesktopYouTube(URL(string: "https://www.youtube.com.other.example/watch?v=aqz-KE-bpKQ")))
        #endif
        // Bookmark files: Netscape HTML round trip, entities and folders.
        let parsed = BookmarkFile.parse(html: BookmarkFile.html([Library.Entry(url: URL(string: "https://a.example/?x=1&y=2")!, title: "A & <B>", date: .now)])
                                         + "<DL><DT><H3>Ordner</H3><DL><DT><a href='x'>no</a><DT><A HREF=\"http://b.example/\" ICON=\"data:x\">B</A></DL></DL>").entries
        assert(parsed.map(\.url.absoluteString) == ["https://a.example/?x=1&y=2", "http://b.example/"] && parsed[0].title == "A & <B>")
        assert(parsed[0].folderPath.isEmpty && parsed[1].folderPath == ["Ordner"])
        // Sync file format, shared with Android: PBKDF2-SHA256 200,000 rounds, AES-GCM combined box.
        let syncKey = Sync.key("pou-test", Data(count: 16))
        assert(syncKey.withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
               == "ee9464645021ff1073ef91cab564a6af237a043f7a0cecfed5a8584035fa5412")
        assert((try? AES.GCM.open(AES.GCM.SealedBox(combined: AES.GCM.seal(Data("x".utf8), using: syncKey).combined!), using: syncKey)) == Data("x".utf8))
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        Window("PouBrowser", id: "browser") {
            ContentView(session: session).modifier(RestoreBrowserWindows(session: session))
        }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 1200, height: 800)
            .commands { BrowserTabCommands() }
        WindowGroup("PouBrowser", id: "additional-browser", for: BrowserWindowRoute.self) { $route in
            AdditionalBrowserWindow(route: route)
        } defaultValue: {
            BrowserWindowRoute.newWindow(in: nil)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1200, height: 800)
        Settings { MacBrowserSettings(session: BrowserProfile.lastFocusedWindow ?? session) }
        #else
        WindowGroup { MobileBrowserWindow() }
            .commands { BrowserTabCommands() }
        #endif
    }
}

private struct BrowserSessionKey: FocusedValueKey {
    typealias Value = Session
}

#if os(iOS)
private struct ExtensionShortcutTabKey: FocusedValueKey {
    typealias Value = Browser
}
#endif

extension FocusedValues {
    var browserSession: Session? {
        get { self[BrowserSessionKey.self] }
        set { self[BrowserSessionKey.self] = newValue }
    }
    #if os(iOS)
    var extensionShortcutTab: Browser? {
        get { self[ExtensionShortcutTabKey.self] }
        set { self[ExtensionShortcutTabKey.self] = newValue }
    }
    #endif
}

private struct BrowserTabCommands: Commands {
    /// Catalyst drops a whole menu when two items of the menu bar share a title (a page that is bookmarked and
    /// was just visited). Zero-width spaces, a different number per item, keep the titles apart invisibly.
    static func unique(_ title: String, _ number: Int) -> String {
        title + String(repeating: "\u{200B}", count: number + 1)
    }

    @FocusedValue(\.browserSession) private var session
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #else
    @FocusedValue(\.extensionShortcutTab) private var extensionShortcutTab
    #endif

    @ViewBuilder private var fileActions: some View {
        Button(L("Neuer Tab", "New Tab")) { session?.newTab(); session?.addressRequests += 1 }
            .keyboardShortcut(BrowserMenuShortcut.newTab.binding)
            .disabled(session == nil)
        Button(L("Neuer privater Tab", "New Private Tab")) { session?.newPrivateTab(); session?.addressRequests += 1 }
            .keyboardShortcut(BrowserMenuShortcut.privateTab.binding)
            .disabled(session == nil)
        ReopenClosedTabMenuItem(session: session)
        Button(L("Adresse öffnen …", "Open Location …")) { session?.addressRequests += 1 }
            .keyboardShortcut(BrowserMenuShortcut.openLocation.binding)
            .disabled(session == nil)
        Divider()
        CloseTabMenuItem(session: session)
        #if os(iOS)
        Divider()
        SavePageMenuItem(session: session)
        #endif
    }

    var body: some Commands {
        #if os(macOS)
        CommandGroup(replacing: .appInfo) {
            Button(L("Über PouBrowser", "About PouBrowser")) {
                let webKit = Bundle(for: WKWebView.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String
                let version = webKit.map { "WebKit \($0)" } ?? "WebKit"
                let details = NSAttributedString(string: ProcessInfo.processInfo.operatingSystemVersionString + "\n" + version)
                NSApp.orderFrontStandardAboutPanel(options: [.credits: details])
            }
        }
        CommandGroup(replacing: .newItem) {
            Button(L("Neues Fenster", "New Window")) {
                openWindow(id: "additional-browser", value: BrowserWindowRoute.newWindow(in: session?.profile.id))
            }
            .keyboardShortcut("n")
            Button(L("Browserprofile …", "Browser Profiles …")) { session?.showsProfiles = true }
                .disabled(session == nil)
            Divider()
            fileActions
        }
        #else
        CommandMenu(L("Browser", "Browser")) { fileActions }
        CommandMenu(L("Erweiterungskürzel", "Extension Shortcuts")) {
            if let target = extensionShortcutTab, let session, session.current === target {
                let extensions = session.extensions
                ForEach(extensions.active, id: \.uniqueIdentifier) { context in
                    ForEach(context.commands, id: \.id) { command in
                        if let assigned = extensions.mobileShortcut(for: command, in: context) {
                            Button("\(Extensions.name(of: context)) · \(Extensions.title(of: command))") {
                                guard extensionShortcutTab === target else { return }
                                extensions.runMobileShortcut(assigned, command: command, in: context, for: target)
                            }
                            .keyboardShortcut(assigned.binding)
                        }
                    }
                }
            }
        }
        #endif
        CommandGroup(replacing: .printItem) {
            PrintSaveMenuItems(session: session)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            FindMenuItems(session: session)
        }
        #if os(macOS)
        CommandGroup(after: .toolbar) {
            Button(session?.showsBookmarksBar == true ? L("Lesezeichenleiste ausblenden", "Hide Bookmarks Bar") : L("Lesezeichenleiste einblenden", "Show Bookmarks Bar")) {
                session?.showsBookmarksBar.toggle()
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            Button(session?.verticalTabs == true ? L("Tabs oben anzeigen", "Show Tabs on Top") : L("Tabs seitlich anzeigen", "Show Tabs on the Side")) {
                session?.verticalTabs.toggle()
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            Button(session?.compact == true ? L("Kompaktmodus beenden", "Exit Compact Mode") : L("Kompaktmodus", "Compact Mode")) {
                session?.compact.toggle()
            }
            .keyboardShortcut("\\")
            Divider()
            PageActionMenuItems(session: session)
        }
        #else
        CommandMenu(L("Darstellung", "View")) {
            if session?.allowsSplitView == true {
                Button(session?.showsBookmarksBar == true ? L("Lesezeichenleiste ausblenden", "Hide Bookmarks Bar") : L("Lesezeichenleiste einblenden", "Show Bookmarks Bar")) {
                    session?.showsBookmarksBar.toggle()
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                Button(session?.verticalTabs == true ? L("Tabs oben anzeigen", "Show Tabs on Top") : L("Tabs seitlich anzeigen", "Show Tabs on the Side")) {
                    session?.verticalTabs.toggle()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
            }
            PageActionMenuItems(session: session)
        }
        #endif
        CommandMenu(L("Verlauf", "History")) {
            HistoryNavigationMenuItems(session: session)
            #if os(macOS)
            Divider()
            HistoryListMenuItems(session: session)
            #endif
            Divider()
            Button(L("Gesamtverlauf anzeigen", "Show Full History")) { session?.openLibrary(.history) }
                .keyboardShortcut(BrowserMenuShortcut.history.binding)
                .disabled(session?.hasRegularTab != true)
            // Chrome has it under Fenster; Catalyst cannot add to that menu.
            Button(L("Downloads", "Downloads")) { session?.showsDownloads = true }
                #if os(macOS)
                .keyboardShortcut("l", modifiers: [.command, .option])
                #else
                .keyboardShortcut(BrowserMenuShortcut.mobileDownloads.binding)
                #endif
                .disabled(session == nil)
        }
        CommandMenu(L("Lesezeichen", "Bookmarks")) {
            Button(L("Lesezeichenmanager öffnen", "Bookmark Manager")) { session?.showsLibrary = true }
                .keyboardShortcut(BrowserMenuShortcut.bookmarks.binding)
                .disabled(session == nil)
            BookmarkThisTabMenuItem(session: session)
            Button(L("Alle Tabs als Lesezeichen speichern", "Bookmark All Tabs")) {
                if let added = session?.bookmarkAllTabs() {
                    session?.current?.show(L("\(added) Lesezeichen hinzugefügt", "\(added) bookmarks added"), symbol: "star.fill")
                } else {
                    session?.current?.show(L("Die Lesezeichen konnten nicht gespeichert werden.", "The bookmarks could not be saved."))
                }
            }
            .keyboardShortcut(BrowserMenuShortcut.bookmarkAllTabs.binding)
            Button(L("Lesezeichen aus Datei importieren …", "Import Bookmarks from File …")) { session?.openLibrary(.importFile) }
            #if os(macOS)
            Divider()
            BookmarksListMenuItems(session: session)
            #endif
        }
        CommandMenu(L("Tab", "Tab")) {
            TabAdjacentMenuItems(session: session)
            Divider()
            CurrentTabMenuItems(session: session)
            Divider()
            TabJumpMenuItems(session: session)
        }
        CommandMenu(L("Entwickler", "Developer")) {
            DeveloperMenuItems(session: session)
        }
    }
}

private struct ReopenClosedTabMenuItem: View {
    let session: Session?
    var body: some View {
        Button(L("Geschlossenen Tab wieder öffnen", "Reopen Closed Tab")) { session?.reopenClosedTab() }
            .keyboardShortcut(BrowserMenuShortcut.reopenTab.binding)
            .disabled(session?.closedTabs.isEmpty != false)
    }
}

private struct CloseTabMenuItem: View {
    let session: Session?
    var body: some View {
        let tab = session?.current
        Button(L("Tab schließen", "Close Tab")) { if let tab { session?.close(tab) } }
            .keyboardShortcut(BrowserMenuShortcut.closeTab.binding)
            .disabled(tab == nil)
    }
}

private struct SavePageMenuItem: View {
    let session: Session?
    var body: some View {
        let tab = session?.current
        Button(L("Seite sichern unter …", "Save Page As …")) { Task { await tab?.savePage() } }
            .keyboardShortcut(BrowserMenuShortcut.savePage.binding)
            .disabled(tab?.hasCommittedPage != true)
    }
}

private struct PrintSaveMenuItems: View {
    let session: Session?
    var body: some View {
        let tab = session?.current
        let hasPage = tab?.hasCommittedPage == true
        SavePageMenuItem(session: session)
        Button(L("Seite als PDF sichern …", "Save Page as PDF …")) { Task { await tab?.savePageAsPDF() } }
            .disabled(!hasPage || tab?.isLoading != false)
        Button(L("Drucken …", "Print …")) { tab?.printPage() }
            .keyboardShortcut(BrowserMenuShortcut.printPage.binding)
            .disabled(!hasPage)
    }
}

private struct FindMenuItems: View {
    let session: Session?
    var body: some View {
        let tab = session?.current
        let hasPage = tab?.hasCommittedPage == true
        Button(L("Suchen …", "Find …")) { tab?.find() }
            .keyboardShortcut(BrowserMenuShortcut.find.binding)
            .disabled(!hasPage)
        Button(L("Weitersuchen", "Find Next")) { tab?.find(.forward) }
            .keyboardShortcut(BrowserMenuShortcut.findNext.binding)
            .disabled(!hasPage)
        Button(L("Rückwärts suchen", "Find Previous")) { tab?.find(.backward) }
            .keyboardShortcut(BrowserMenuShortcut.findPrevious.binding)
            .disabled(!hasPage)
    }
}

private struct PageActionMenuItems: View {
    let session: Session?
    var body: some View {
        let tab = session?.current
        let hasPage = tab?.hasCommittedPage == true
        Button(L("Stoppen", "Stop")) { tab?.webView?.stopLoading() }
            .keyboardShortcut(".")
            .disabled(tab?.isLoading != true)
        Button(L("Diese Seite neu laden", "Reload This Page")) { tab?.reload() }
            .keyboardShortcut(BrowserMenuShortcut.reload.binding)
            .disabled(tab?.address == nil)
        Button(L("Neu laden erzwingen", "Force Reload This Page")) { tab?.webView?.reloadFromOrigin() }
            .keyboardShortcut(BrowserMenuShortcut.forceReload.binding)
            .disabled(!hasPage)
        Button(L("Lesemodus", "Reader Mode")) { session?.readerRequests += 1 }
            .keyboardShortcut(BrowserMenuShortcut.readerMode.binding)
            .disabled(!hasPage)
        Divider()
        Button(L("Originalgröße", "Actual Size")) { tab?.changeZoom(by: nil) }
            .keyboardShortcut(BrowserMenuShortcut.actualSize.binding)
            .disabled(!hasPage)
        Button(L("Vergrößern", "Zoom In")) { tab?.changeZoom(by: 0.1) }
            .keyboardShortcut("+")
            .disabled(!hasPage)
        Button(L("Verkleinern", "Zoom Out")) { tab?.changeZoom(by: -0.1) }
            .keyboardShortcut("-")
            .disabled(!hasPage)
    }
}

private struct HistoryNavigationMenuItems: View {
    let session: Session?
    var body: some View {
        let tab = session?.current
        Button(L("Zurück", "Back")) { tab?.goBack() }
            .keyboardShortcut("[")
            .disabled(tab?.canGoBack != true)
        Button(L("Vorwärts", "Forward")) { tab?.webView?.goForward() }
            .keyboardShortcut("]")
            .disabled(tab?.canGoForward != true)
    }
}

#if os(macOS)
private struct HistoryListMenuItems: View {
    let session: Session?
    var body: some View {
        Section(L("Kürzlich geschlossen", "Recently Closed")) {
            ForEach(Array((session?.closedTabs ?? []).reversed().enumerated()), id: \.offset) { index, closed in
                Button(BrowserTabCommands.unique(closed.label, index)) {
                    session?.reopenClosedTab(id: closed.id)
                }
            }
        }
        if let session, session.hasRegularTab {
            Section(L("Kürzlich besucht", "Recently Visited")) {
                ForEach(Array(session.library.history.prefix(10).enumerated()), id: \.offset) { index, entry in
                    Button(BrowserTabCommands.unique(entry.title, 10 + index)) { session.current?.open(entry.url) }
                }
            }
        }
    }
}

private struct BookmarksListMenuItems: View {
    let session: Session?
    var body: some View {
        ForEach(Array((session?.library.bookmarks ?? []).prefix(20).enumerated()), id: \.offset) { index, entry in
            Button(BrowserTabCommands.unique(entry.title, 20 + index)) { session?.current?.open(entry.url) }
        }
    }
}
#endif

private struct BookmarkThisTabMenuItem: View {
    let session: Session?
    var body: some View {
        let tab = session?.current
        Button(session?.library.isBookmarked(tab?.address) == true ? L("Lesezeichen entfernen", "Remove Bookmark") : L("Lesezeichen für diesen Tab erstellen", "Bookmark This Tab")) {
            if let tab, let url = tab.address { session?.library.toggleBookmark(url, title: tab.label) }
        }
        .keyboardShortcut(BrowserMenuShortcut.bookmarkTab.binding)
        .disabled(tab?.address == nil)
    }
}

private struct TabAdjacentMenuItems: View {
    let session: Session?
    var body: some View {
        let disabled = (session?.tabs.count ?? 0) < 2
        Button(L("Nächster Tab", "Next Tab")) { session?.selectAdjacentTab(by: 1) }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            .disabled(disabled)
        Button(L("Vorheriger Tab", "Previous Tab")) { session?.selectAdjacentTab(by: -1) }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            .disabled(disabled)
        // Chrome's other way, ⌃Tab: same items, not shown twice in spirit but SwiftUI needs a button per shortcut.
        Button(L("Nächster Tab (⌃⇥)", "Next Tab (⌃⇥)")) { session?.selectAdjacentTab(by: 1) }
            .keyboardShortcut(.tab, modifiers: .control)
            .disabled(disabled)
        Button(L("Vorheriger Tab (⌃⇧⇥)", "Previous Tab (⌃⇧⇥)")) { session?.selectAdjacentTab(by: -1) }
            .keyboardShortcut(.tab, modifiers: [.control, .shift])
            .disabled(disabled)
    }
}

private struct CurrentTabMenuItems: View {
    let session: Session?
    var body: some View {
        let tab = session?.current
        // One button for both, so ⌃⌘S is registered once. The tab to the right joins, or the one to the left
        // at the end of the row.
        if session?.allowsSplitView == true {
            Button(session?.split.isEmpty == false ? L("Geteilte Ansicht beenden", "Close Split View") : L("Geteilte Ansicht mit nächstem Tab", "Split View with Next Tab")) {
                guard let session else { return }
                if !session.split.isEmpty { return session.split = [] }
                if let index = session.tabs.firstIndex(where: { $0 === session.current }) {
                    session.showSplit(with: session.tabs[index + 1 < session.tabs.count ? index + 1 : index - 1])
                }
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            .disabled((session?.tabs.count ?? 0) < 2)
            Divider()
        }
        Button(L("Tab duplizieren", "Duplicate Tab")) {
            if let url = tab?.address { _ = session?.openInNewTab(url, inBackground: false) }
        }
        .disabled(tab?.address == nil)
        Button(tab?.isMuted == true ? L("Ton einschalten", "Unmute Site") : L("Website stummschalten", "Mute Site")) {
            if let tab { tab.setMuted(!tab.isMuted) }
        }
        Button(tab?.isPinned == true ? L("Tab loslösen", "Unpin Tab") : L("Tab anpinnen", "Pin Tab")) {
            if let tab { session?.setPinned(tab, !tab.isPinned) }
        }
        .disabled(tab.flatMap { session?.canPin($0) } != true)
        Button(tab?.keepsAwake == true ? L("Tab wieder einschlafen lassen", "Allow Tab to Sleep") : L("Tab wach halten", "Keep Tab Awake")) {
            tab?.keepsAwake.toggle()
        }
        .disabled(tab == nil)
        Button(L("Tab nach links verschieben", "Move Tab Left")) { moveTab(by: -1) }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option, .shift])
            .disabled(tab.flatMap { session?.adjacentTab(to: $0, by: -1) } == nil)
        Button(L("Tab nach rechts verschieben", "Move Tab Right")) { moveTab(by: 1) }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option, .shift])
            .disabled(tab.flatMap { session?.adjacentTab(to: $0, by: 1) } == nil)
        Divider()
        Button(L("Andere Tabs schließen", "Close Other Tabs")) {
            session?.tabs.filter { $0 !== tab && !$0.isPinned }.forEach { session?.close($0) }
        }
        .disabled((session?.tabs.count ?? 0) < 2)
        Button(L("Tabs rechts schließen", "Close Tabs to the Right")) {
            if let tabs = session?.tabs, let index = tabs.firstIndex(where: { $0 === tab }) { tabs[(index + 1)...].filter { !$0.isPinned }.forEach { session?.close($0) } }
        }
        .disabled(session?.tabs.last === tab)
        let duplicates = session?.duplicateTabs.count ?? 0
        if duplicates > 0 {
            Button(L("\(duplicates) doppelte Tabs schließen", "Close \(duplicates) Duplicate Tabs")) {
                session?.closeDuplicateTabs()
            }
        }
    }

    private func moveTab(by offset: Int) {
        guard let session, let tab = session.current, let destination = session.adjacentTab(to: tab, by: offset) else { return }
        _ = session.moveTab(tab, toward: destination)
    }
}

private struct TabJumpMenuItems: View {
    let session: Session?
    var body: some View {
        let count = session?.tabs.count ?? 0
        Button(L("Tabs suchen …", "Search Tabs …")) { session?.showsTabSearch = true }
            .keyboardShortcut(BrowserMenuShortcut.searchTabs.binding)
            .disabled(session == nil)
        Divider()
        // ⌘1 to ⌘8 pick that tab, ⌘9 the last one, as in Chrome.
        ForEach(1..<10) { number in
            Button(number == 9 ? L("Letzter Tab", "Last Tab") : L("Tab \(number)", "Tab \(number)")) {
                guard let tabs = session?.tabs, !tabs.isEmpty else { return }
                if number == 9 { session?.select(tabs[tabs.count - 1]) } else if number <= tabs.count { session?.select(tabs[number - 1]) }
            }
            .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
            .disabled(count < (number == 9 ? 1 : number))
        }
    }
}

private struct DeveloperMenuItems: View {
    let session: Session?
    var body: some View {
        let tab = session?.current
        let hasPage = tab?.hasCommittedPage == true
        Button(session?.devTools == nil ? L("Entwicklertools", "Developer Tools") : L("Entwicklertools schließen", "Close Developer Tools")) {
            session?.devTools = session?.devTools == nil ? .console : nil
        }
        .keyboardShortcut(BrowserMenuShortcut.developer.binding)
        .disabled(!hasPage && session?.devTools == nil)
        Button(L("Element untersuchen", "Inspect Element")) {
            session?.devTools = .elements
            tab?.inspectElement()
        }
        .keyboardShortcut(BrowserMenuShortcut.inspect.binding)
        .disabled(!hasPage)
        Button(L("JavaScript-Konsole", "JavaScript Console")) { session?.devTools = .console }
            .keyboardShortcut(BrowserMenuShortcut.console.binding)
            .disabled(!hasPage)
        Button(L("Netzwerk", "Network")) { session?.devTools = .network }
        Button(tab?.allowsExternalInspection == true ? L("Web Inspector trennen", "Disconnect Web Inspector")
               : L("Web Inspector für diesen Tab freigeben", "Allow Web Inspector for This Tab")) {
            if let tab { tab.setExternalInspection(!tab.allowsExternalInspection) }
        }
        .disabled(!hasPage || tab?.isPrivate == true || tab?.isTemporaryPopup == true)
        Divider()
        Button(L("Seitenquelltext anzeigen", "View Page Source")) { session?.showSource() }
            .keyboardShortcut(BrowserMenuShortcut.viewSource.binding)
            .disabled(!hasPage)
    }
}
