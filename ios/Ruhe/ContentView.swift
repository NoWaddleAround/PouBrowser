import SwiftUI
#if os(macOS)
import AppKit
import Carbon.HIToolbox
#else
import SafariServices
import UIKit
#endif
import WebKit

struct ContentView: View {
    let session: Session
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openBrowserWindow
    @State private var tabStripWidth = 0.0
    @State private var hasSheet = false
    @Environment(\.appearsActive) private var appearsActive
    @State private var hoveredTab: Browser?
    @State private var readyHoverTab: Browser?
    @State private var hoverMouseMonitor: Any?
    @State private var selectedAddressSuggestion: URL?
    @State private var addressCompletion: (query: String, display: String, url: URL)?
    @State private var addressFocus = MacAddressField.Focus()
    #else
    let selectProfile: (UUID?) -> Void
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage("addressBarOnTop") private var addressBarOnTop = false
    @AppStorage("mobileTabBar") private var mobileTabBar = "landscape"
    @State private var showsBrowserSettings = false
    @State private var showsExtensionManagement = false
    @State private var afterMobileSettings: (() -> Void)?
    @State private var landscape = false
    @State private var pageShare: BrowserLink.PageShare?
    @State private var settingsSearch = ""
    @State private var confirmsWebsiteDataClear = false
    @State private var clearedWebsiteData = false
    #endif
    @State private var groupingTab: Browser?
    @State private var renamingGroup: UUID?
    @State private var groupName = ""
    @State private var showsProtection = false
    @State private var mountedStartPage = false
    @State private var address = ""
    @State private var siteConnection: SiteConnectionDetails?
    @State private var confirmsWipe = false
    @State private var showsTabs = false
    @State private var showsLicenses = false
    @State private var showsQRCode = false
    @State private var article: Browser.Article?
    /// The site waiting for the user's yes to be forgotten.
    @State private var forgetting: (site: String, browser: Browser)?
    @State private var blocking: String?
    @State private var showsSiteLists = false
    @State private var showsPasswords = false
    @State private var showsSync = false
    @State private var showsTabShares = false
    @State private var focusesNewTab = false
    /// Compact mode: the bars are out while the pointer is on them (or the address field is in use).
    @State private var revealsBars = false
    @State private var barsHeight = 0.0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    #if os(macOS)
    @State private var editing = false
    @FocusState private var finding: Bool
    #else
    @FocusState private var editing: Bool
    #endif
    @Environment(\.scenePhase) private var scenePhase

    /// The tab in front.
    private var browser: Browser { session.current }

    private var regularPage: Bool {
        !browser.isPrivate && !browser.isTemporaryPopup && session.split.isEmpty
    }

    private var browserChrome: some View {
        // Keep the toolbar and the window anchor alive when WebViewHost changes identity.
        let regular = regularPage
        let showStart = regular && browser.address == nil && !browser.hasCommittedPage
        let content = ZStack {
            if !showStart || regular {
                pages
                    .opacity(showStart ? 0 : 1)
                    .allowsHitTesting(!showStart)
                    .accessibilityHidden(showStart)
                    .transaction { $0.animation = nil }
            }
            // Reuse the regular start page only within this window and profile.
            if regular, showStart || mountedStartPage {
                startPage
                    .equatable()
                    .opacity(showStart ? 1 : 0)
                    .disabled(!showStart)
                    .accessibilityHidden(!showStart)
                    .allowsHitTesting(showStart)
                    .transaction { $0.animation = nil }
            }
        }
        return content
            // Compact mode: a strip along the top edge brings the bars out over the page.
            .overlay(alignment: .top) {
                Group {
                    if isMac, session.compact {
                        if revealsBars || editing || session.showsDownloads {
                            macBars
                                .onGeometryChange(for: Double.self) { $0.size.height } action: { barsHeight = $0 }
                                .onHover { inside in if !inside && !editing { revealsBars = false } }
                                .transition(.move(edge: .top))
                        } else {
                            #if os(macOS)
                            Color.clear.frame(height: 32).contentShape(.rect).onHover { if $0 { revealsBars = true } }
                            #endif
                        }
                    }
                }
                .animation(.easeOut(duration: 0.2), value: revealsBars || editing)
            }
            // Under the Mac's address field, above the iPhone's.
            .overlay(alignment: suggestionsAlignment) {
                let entries = suggestions
                let calc = editing ? MacAddressCalculator.evaluate(address) : nil
                if !entries.isEmpty || calc != nil {
                    #if os(macOS)
                    let selectedURL = selectedAddressSuggestion
                    #else
                    let selectedURL: URL? = nil
                    #endif
                    let list = SuggestionList(entries: entries, library: session.library,
                                              selected: selectedURL,
                                              openTabs: Set(entries.map(\.url).filter { addressTab(for: $0) != nil }),
                                              calculation: calc,
                                              copyCalculation: copyCalculation) { url in
                        openAddressSuggestion(url, inNewTab: false)
                    }
                    .padding(.top, isMac && session.compact ? barsHeight : 0)
                    #if os(macOS)
                    if MacBrowserPerformance.isEnabled {
                        let query = addressCompletion?.display == address ? addressCompletion?.query ?? address : address
                        list.onGeometryChange(for: String?.self) { $0.size.height > 0 ? query : nil } action: { laidOut in
                            guard laidOut != nil, let start = session.suggestionTiming else { return }
                            session.suggestionTiming = nil
                            MacBrowserPerformance.report("suggestions", since: start)
                        }
                    } else {
                        list
                    }
                    #else
                    list
                    #endif
                }
            }
            // Where the link under the pointer goes (Mac and iPad pointer/trackpad).
            .overlay(alignment: .bottomLeading) {
                if !browser.hoverLink.isEmpty {
                    Text(browser.hoverLink)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(reduceTransparency ? AnyShapeStyle(Color.browserSecondaryBackground) : AnyShapeStyle(.regularMaterial),
                                    in: .rect(cornerRadius: 6))
                        .frame(maxWidth: 520, alignment: .leading)
                        .padding(6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay { if let glance = session.glance { glanceCard(glance) } }
            // Floats over the page: a notice per blocked popup must not make the page jump.
            .overlay(alignment: .bottom) {
                Group {
                    if let notice = browser.notice { noticeRow(notice) }
                }
                .animation(.default, value: browser.notice)
            }
            // The empty stacks stay as the coloured strips behind the status bar and the home indicator.
            .safeAreaInset(edge: .top, spacing: 0) {
                if isMac {
                    if !session.compact { macBars }
                } else {
                    #if os(iOS)
                    VStack(spacing: 0) {
                        if !hidesBars {
                            if !(horizontalSizeClass == .regular && session.verticalTabs),
                               mobileTabBar == "always" || (mobileTabBar == "landscape" && landscape) { tabStrip }
                            if addressBarOnTop || horizontalSizeClass == .regular { bar }
                            if horizontalSizeClass == .regular, session.showsBookmarksBar, !browser.isPrivate,
                               !session.library.bookmarks.isEmpty || !session.library.bookmarkCollection.folders.isEmpty {
                                MacBookmarksBar(session: session).equatable()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .background(reduceTransparency ? AnyShapeStyle(Color.browserSecondaryBackground) : AnyShapeStyle(.bar))
                    #endif
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                #if os(macOS)
                if browser.showsFindBar { findBar }
                #endif
                if isMac, session.devTools != nil {
                    VStack(spacing: 0) {
                        Divider()
                        DevToolsPanel(browser: browser, pane: devTools).id(ObjectIdentifier(browser)).frame(height: 320)
                    }
                }
                #if os(iOS)
                VStack(spacing: 0) {
                    if !hidesBars {
                        VStack(spacing: 0) {
                            ProgressView(value: browser.progress)
                                .opacity(browser.isLoading ? 1 : 0)
                                .accessibilityHidden(!browser.isLoading)
                            if !addressBarOnTop && horizontalSizeClass != .regular { bar }
                            if horizontalSizeClass != .regular { phoneActions }
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity)
                .background(reduceTransparency ? AnyShapeStyle(Color.browserSecondaryBackground) : AnyShapeStyle(.bar))
                #endif
            }
            .safeAreaInset(edge: .leading, spacing: 0) {
                #if os(macOS)
                if session.verticalTabs, !session.compact { tabColumn }
                #else
                if horizontalSizeClass == .regular, session.verticalTabs, !hidesBars { tabColumn }
                #endif
            }
            #if os(macOS)
            .overlayPreferenceValue(TabHoverAnchor.self) { anchor in
                if let anchor, let tab = readyHoverTab, hoveredTab === tab, canPreview(tab) {
                    GeometryReader { area in
                        let image = tab.hoverPreview
                        if let frame = TabHoverPlacement.card(anchor: area[anchor.bounds], in: area.size,
                                                               besideTab: anchor.vertical, showsImage: image != nil) {
                            hoverCard(for: tab, image: image, frame: frame)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .task(id: hoveredTab?.dragID) {
                guard let tab = hoveredTab else { return }
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, hoveredTab === tab, canPreview(tab), NSEvent.pressedMouseButtons == 0 else { return }
                readyHoverTab = tab
                hoverMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
                    clearHoverPreview()
                    return event
                }
            }
            .onChange(of: session.profile.showsTabPreviews) { clearHoverPreview() }
            .onChange(of: appearsActive) { clearHoverPreview() }
            .onChange(of: session.verticalTabs) { clearHoverPreview() }
            .onChange(of: session.compact) { clearHoverPreview() }
            .onDisappear { clearHoverPreview() }
            #endif
    }

    var body: some View {
        #if os(macOS)
        if let tab = session.current {
            let view = activeBrowser.ignoresSafeArea(.container, edges: .top)
            if MacBrowserPerformance.isEnabled {
                let id = ObjectIdentifier(tab)
                view.onGeometryChange(for: ObjectIdentifier?.self) {
                    $0.size.width > 0 && $0.size.height > 0 ? id : nil
                } action: { laidOut in
                    guard laidOut != nil, session.current === tab else { return }
                    MacBrowserPerformance.reportLaunch()
                    if let timing = session.tabTiming, timing.tab == id {
                        session.tabTiming = nil
                        MacBrowserPerformance.report(timing.event, since: timing.start)
                    }
                }
            } else {
                view
            }
        }
        #else
        activeBrowser
        #endif
    }

    private var activeBrowserCore: some View {
        browserChrome
            .animation(.easeOut(duration: 0.25), value: hidesBars)
            .onChange(of: browser.address, initial: true) {
                siteConnection = nil
                #if os(iOS)
                pageShare = nil
                showAddress()
                #else
                if !editing { showAddress() }
                #endif
            }
            .onChange(of: ObjectIdentifier(browser)) {
                if siteConnection != nil { siteConnection = nil }
                if showsProtection { showsProtection = false }
                #if os(macOS)
                if hoveredTab != nil || readyHoverTab != nil || hoverMouseMonitor != nil { clearHoverPreview() }
                if browser.address != nil {
                    if editing { editing = false }
                    if finding { finding = false }
                } else if regularPage, !browser.hasCommittedPage, !mountedStartPage {
                    mountedStartPage = true
                }
                if !regularPage || browser.webView?.window?.firstResponder !== browser.webView { focusPage() }
                #else
                pageShare = nil
                if browser.address == nil, regularPage, !browser.hasCommittedPage, !mountedStartPage {
                    mountedStartPage = true
                }
                #endif
                showAddress()
            }
            .onChange(of: browser.navigationRevision) {
                siteConnection = nil
                #if os(iOS)
                pageShare = nil
                #else
                focusPage()
                #endif
            }
            #if os(macOS)
            .onReceive(NotificationCenter.default.publisher(for: Browser.webViewDidAttach)) { note in
                guard let tab = session.current, let view = note.object as? WKWebView, view === tab.webView else { return }
                if regularPage { applyPageFocus(to: tab) } else { focusPage() }
            }
            .onChange(of: browser.hasCommittedPage) {
                if browser.hasCommittedPage { focusPage() }
            }
            .onChange(of: browser.showsFindBar) {
                if !browser.showsFindBar {
                    finding = false
                    focusPage()
                }
            }
            #endif
            .onChange(of: session.isProfileHidden) {
                siteConnection = nil
                #if os(iOS)
                if session.isProfileHidden { pageShare = nil }
                #endif
                if session.isProfileHidden { showsPasswords = false }
            }
            .onChange(of: browser.isLoading) { siteConnection = nil }
            .onChange(of: editing) {
                #if os(macOS)
                if editing && browser.address == nil { return }
                #endif
                showAddress()
                if editing { selectAddressText() }
            }
            #if os(iOS)
            .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { landscape = $0 }
            .onChange(of: session.externalNavigationRevision) { revealExternalPage() }
            .sheet(isPresented: $showsBrowserSettings, onDismiss: runAfterMobileSettings) { phoneSettings }
            .sheet(isPresented: Binding(get: { session.safariSignIn != nil }, set: {
                if !$0 { session.safariSignIn = nil }
            })) {
                if let url = session.safariSignIn { SafariSignInView(url: url).ignoresSafeArea() }
            }
            .fullScreenCover(isPresented: $showsTabs, onDismiss: focusNewTab) {
                TabOverview(session: session) { isPrivate, groupAnchor in
                    session.newTab(isPrivate: isPrivate, after: groupAnchor)
                    focusesNewTab = true
                }
            }
            #endif
            .sheet(isPresented: $showsLicenses) { LicensesView() }
            .sheet(item: $article) { found in ReaderView(article: found) { browser.open($0) } }
            .confirmationDialog(
                L("Alle Daten von \(forgetting?.site ?? "") löschen und ihre Tabs schließen?", "Delete all data of \(forgetting?.site ?? "") and close its tabs?"),
                isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                titleVisibility: .visible
            ) {
                Button(L("Seite vergessen", "Forget this site"), role: .destructive) {
                    if let request = forgetting, session.current === request.browser {
                        Task {
                            guard session.current === request.browser else { return }
                            await session.forget(site: request.site, privateBrowsing: request.browser.isPrivate)
                        }
                    }
                }
            }
            .sheet(isPresented: $showsSiteLists) { SiteListsView(session: session) }
            .confirmationDialog(
                L("\(blocking ?? "") sperren? Seiten, Popups, Weiterleitungen und eingebettete Inhalte von dort laden dann nicht mehr.",
                  "Block \(blocking ?? "")? Its pages, popups, redirects and embedded content will no longer load."),
                isPresented: Binding(get: { blocking != nil }, set: { if !$0 { blocking = nil } }),
                titleVisibility: .visible
            ) {
                Button(L("Seite sperren", "Block this site"), role: .destructive) {
                    if let site = blocking { session.block(site: site) }
                }
            }
            .confirmationDialog(
                session.mediaOffer?.url.lastPathComponent ?? "",
                isPresented: Binding(get: { session.mediaOffer != nil }, set: { if !$0 { session.mediaOffer = nil } }),
                titleVisibility: .visible, presenting: session.mediaOffer
            ) { offer in
                Button(offer.isVideo ? L("Video laden", "Download video") : L("Audio laden", "Download audio")) {
                    offer.tab?.download(offer.url)
                }
                if offer.isVideo {
                    Button(L("Nur Ton laden (m4a)", "Download sound only (m4a)")) { offer.tab?.download(offer.url, audioOnly: true) }
                }
            }
            #if os(iOS)
            .sheet(item: Binding(get: { session.sharedFile?.isPrivate == browser.isPrivate ? session.sharedFile : nil },
                                 set: { session.sharedFile = $0 })) { shared in
                ShareSheet(file: shared.url).presentationDetents([.medium, .large])
            }
            .sheet(item: Binding(get: { pageShare.flatMap { isCurrentShare($0) ? $0 : nil } }, set: { pageShare = $0 })) { request in
                ShareSheet(page: request.address) {
                    guard isCurrentShare(request), let view = browser.homeScreenWebView(for: request.address),
                          request.includesDocument(ObjectIdentifier(view)) else { return nil }
                    return view
                }
            }
            #endif
            .sheet(item: Binding(get: { session.viewedSource }, set: { session.viewedSource = $0 })) { SourceView(source: $0) }
            .sheet(isPresented: Binding(get: { !isMac && session.devTools != nil }, set: { if !$0 { session.devTools = nil } })) {
                DevToolsPanel(browser: browser, pane: devTools).id(ObjectIdentifier(browser)).presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            .sheet(isPresented: $showsSync) { SyncView(session: session) }
            .sheet(isPresented: $showsTabShares) { MacTabShares(session: session) }
            .sheet(isPresented: $showsPasswords) { PasswordsView(session: session) }
            .confirmationDialog(
                L("Passwort für \(session.passwordOffer?.user ?? "") auf \(session.passwordOffer?.site.address ?? "") speichern?",
                  "Save the password for \(session.passwordOffer?.user ?? "") on \(session.passwordOffer?.site.address ?? "")?"),
                isPresented: Binding(get: { session.passwordOffer != nil }, set: { if !$0 { session.passwordOffer = nil } }),
                titleVisibility: .visible, presenting: session.passwordOffer
            ) { offer in
                Button(L("Speichern", "Save")) {
                    guard let origin = browser.committedPasswordOrigin, !browser.isPrivate,
                          offer.site == .origin(origin) else { return }
                    let status = session.passwords.save(offer)
                    browser.log("PASSWORT gespeichert für \(offer.site.address): \(status)")
                    browser.show(status == errSecSuccess ? L("Passwort gespeichert", "Password saved") : L("Passwort ließ sich nicht speichern (\(status))", "Could not save the password (\(status))"),
                                 symbol: status == errSecSuccess ? "key.fill" : "exclamationmark.triangle.fill")
                }
                Button(L("Nicht jetzt", "Not now"), role: .cancel) {}
            } message: { _ in
                Text(L("Es liegt im Schlüsselbund dieses Geräts. Einsetzen geht nur mit Face ID, Touch ID oder Code.",
                       "It is kept in this device's keychain. Filling it in needs Face ID, Touch ID or the passcode."))
            }
            .sheet(isPresented: Bindable(session).showsLibrary, onDismiss: { session.libraryPage = .bookmarks }) {
                LibraryView(session: session, page: session.libraryPage) { browser.open($0) }
            }
            #if os(iOS)
            .sheet(isPresented: Bindable(session).showsDownloads) { DownloadsView(session: session) }
            #endif
            .sheet(isPresented: Bindable(session).showsTabSearch) { TabSearchView(session: session) }
            .sheet(isPresented: $showsQRCode) { if let url = browser.address { QRCodeView(url: url) } }
            .onChange(of: session.addressRequests) {
                revealsBars = true   // compact mode: the field must be on screen to take the cursor
                #if os(iOS)
                if editing { selectAddressText() }
                else { Task { @MainActor in editing = true } }
                #endif
            }
            .onChange(of: session.readerRequests) {
                if browser.hasCommittedPage { showReader() }
            }
            .onChange(of: session.showsDownloads) { _, open in
                if open {
                    showsProtection = false
                    siteConnection = nil
                }
            }
            #if os(iOS)
            .onChange(of: horizontalSizeClass, initial: true) { _, sizeClass in
                let regular = sizeClass == .regular
                session.allowsSplitView = regular
                if !regular && !session.split.isEmpty { session.split = [] }
            }
            #endif
            #if os(macOS)
            .onOpenURL { url in
                session.openExternal(url)
            }
            #endif
            // The log shows a jump into another app; the reading position is saved for the way back.
            .onChange(of: scenePhase, initial: !isMac) { old, new in
                switch new {
                case .active: session.appBecameActive()
                case .inactive: if old == .active { session.appIsLeaving() }
                default: session.appWentToBackground()
                }
            }
    }

    private var activeBrowser: some View {
        activeBrowserCore
            .confirmationDialog(
                L("Cookies, Cache, Anmeldungen, Verlauf und alle Tabs werden gelöscht.", "Cookies, cache, sign-ins, history and all tabs will be deleted."),
                isPresented: $confirmsWipe, titleVisibility: .visible
            ) {
                Button(L("Alles löschen", "Clear everything"), role: .destructive) {
                    Task { await session.wipe() }
                }
            }
            #if os(macOS)
            .focusedSceneValue(\.browserSession, hasSheet ? nil : session)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willBeginSheetNotification)) { note in
                if let window = note.object as? NSWindow, window === session.nativeWindow { hasSheet = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { note in
                if let window = note.object as? NSWindow, window === session.nativeWindow { hasSheet = false }
            }
            #else
            .focusedSceneValue(\.browserSession, mobileCommandSession)
            .focusedSceneValue(\.extensionShortcutTab, mobileExtensionShortcutTab)
            #endif
            .alert(renamingGroup == nil ? L("Neue Tabgruppe", "New Tab Group") : L("Tabgruppe umbenennen", "Rename Tab Group"),
                   isPresented: Binding(get: { groupingTab != nil || renamingGroup != nil }, set: {
                       if !$0 { groupingTab = nil; renamingGroup = nil }
                   })) {
                TextField(L("Gruppenname", "Group Name"), text: $groupName)
                Button(L("Speichern", "Save")) {
                    if let groupingTab { session.createGroup(with: [groupingTab], name: groupName) }
                    if let renamingGroup { session.renameGroup(renamingGroup, to: groupName) }
                }
                .disabled(groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(L("Abbrechen", "Cancel"), role: .cancel) {}
            }
            .task {
                guard !session.isProfileHidden else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                session.profile.open(session)
                await session.extensions.start()
            }
            .task {
                try? await Task.sleep(for: .milliseconds(900))
                if !Task.isCancelled && !mountedStartPage { mountedStartPage = true }
            }
            #if os(macOS)
            .onDisappear { session.profile.close(session) }
            .background { BrowserWindowAnchor(session: session, handleTextKey: handleTextKey) }
            .sheet(isPresented: Bindable(session).showsProfiles) {
                BrowserProfilesView(selectedID: session.profile.id) { id in
                    if let id {
                        openBrowserWindow(id: "additional-browser", value: BrowserWindowRoute(profileID: id, windowID: nil))
                    } else {
                        openBrowserWindow(id: "browser")
                    }
                }
            }
            #endif
            .task { await session.blocker.start() }
    }

    /// Installed extensions: a tap runs the extension's button (often its popup). Adding takes an unpacked folder or a .zip.
    private var extensionsMenu: some View {
        Menu {
            ForEach(session.extensions.active, id: \.uniqueIdentifier) { context in
                Button { context.performAction(for: browser) } label: {
                    Label {
                        Text(Extensions.name(of: context))
                    } icon: {
                        if let icon = context.action(for: browser)?.icon(for: CGSize(width: 20, height: 20))
                            ?? context.webExtension.icon(for: CGSize(width: 20, height: 20)) {
                            Image(browserImage: icon)
                        } else {
                            Image(systemName: "puzzlepiece.extension")
                        }
                    }
                }
                .disabled(browser.isPrivate || browser.isTemporaryPopup)
                let commands = context.commands.filter { !["_execute_action", "_execute_browser_action", "_execute_page_action"].contains($0.id) }
                if !commands.isEmpty {
                    Menu(L("Befehle von \(Extensions.name(of: context))", "\(Extensions.name(of: context)) commands")) {
                        ForEach(commands, id: \.id) { command in
                            Button(Extensions.title(of: command)) { session.extensions.run(command, in: context, for: browser) }
                        }
                    }
                    .disabled(browser.isPrivate || browser.isTemporaryPopup)
                }
            }
            Section {
                if let item = browser.chromeWebStoreItem {
                    Button(L("Aus dem Chrome Web Store hinzufügen …", "Add from Chrome Web Store …"),
                           systemImage: "plus.circle") {
                        Task { await session.extensions.install(item, from: browser) }
                    }
                    .disabled(session.extensions.installing || session.extensions.updatingExtension != nil)
                }
                #if os(macOS)
                Button(L("Erweiterungen verwalten …", "Manage Extensions …"), systemImage: "slider.horizontal.3") {
                    session.settingsPane = .extensions
                    openSettings()
                }
                #else
                Button(L("Erweiterungen verwalten …", "Manage Extensions …"), systemImage: "slider.horizontal.3") {
                    showsExtensionManagement = true
                    showsBrowserSettings = true
                }
                #endif
            }
        } label: {
            Label(L("Erweiterungen", "Extensions"), systemImage: "puzzlepiece.extension").iconFrame()
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        #endif
        .help(L("Erweiterungen", "Extensions"))
    }

    private var isMac: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    #if os(macOS)
    private var findBar: some View {
        let tab = browser
        return HStack {
            TextField(L("Auf der Seite suchen", "Find on page"), text: Bindable(tab).findText)
                .focused($finding)
                .task(id: tab.findFocusRequest) {
                    await Task.yield()
                    guard !Task.isCancelled, session.current === tab, tab.showsFindBar else { return }
                    finding = true
                    if !tab.findText.isEmpty { tab.find(.forward) }
                }
                .onSubmit { tab.find(.forward) }
            if tab.findMatch == false {
                Text(L("Nicht gefunden", "Not found")).foregroundStyle(.secondary)
            } else if let count = tab.findMatchCount, count > 0 {
                Text(count >= 999 ? L("999+ Treffer", "999+ matches") : L("\(count) Treffer", "\(count) matches"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Button(L("Rückwärts suchen", "Find previous"), systemImage: "chevron.up") { tab.find(.backward) }
                .labelStyle(.iconOnly)
            Button(L("Weitersuchen", "Find next"), systemImage: "chevron.down") { tab.find(.forward) }
                .labelStyle(.iconOnly)
            Button(L("Fertig", "Done"), systemImage: "xmark") { tab.showsFindBar = false }
                .labelStyle(.iconOnly)
                .keyboardShortcut(.cancelAction)
        }
        .padding(8)
        .background(.bar)
        .id(tab.dragID)
    }
    #endif

    /// While typing something other than the open page's address.
    private var suggestions: [Library.Entry] {
        guard editing, !browser.isPrivate, !session.isProfileHidden, address != browser.address?.absoluteString else { return [] }
        #if os(macOS)
        let query = addressCompletion?.display == address ? addressCompletion?.query ?? address : address
        #else
        let query = address
        #endif
        let tabs = addressSuggestionTabs.compactMap { tab in
            tab.address.map { Library.Entry(url: $0, title: tab.label, date: tab.lastSelectedAt) }
        }
        return session.library.macSuggestions(for: query, tabs: tabs)
    }

    private var addressSuggestionTabs: [Browser] {
        guard !session.isProfileHidden, !browser.isPrivate else { return [] }
        let windows = session.profile.openWindows.isEmpty ? [session] : session.profile.openWindows
        return windows.filter { !$0.isProfileHidden }.flatMap(\.tabs).filter {
            $0 !== browser && !$0.isPrivate && !$0.isTemporaryPopup && BrowserLink.webURL($0.address) != nil
        }
    }

    private func addressTab(for url: URL) -> Browser? {
        addressSuggestionTabs.first { $0.address == url }
    }

    private func copyCalculation(_ result: String) {
        copyToClipboard(result)
        editing = false
        showAddress()
        #if os(macOS)
        focusPage()
        #endif
        browser.show(L("Ergebnis kopiert: \(result)", "Result copied: \(result)"), symbol: "doc.on.clipboard")
    }

    private func openAddressSuggestion(_ url: URL, inNewTab: Bool) {
        #if os(macOS)
        let query = addressCompletion?.display == address ? addressCompletion?.query ?? address : address
        #else
        let query = address
        #endif
        if !browser.isPrivate, !session.isProfileHidden {
            session.library.recordInputChoice(prefix: query, url: url)
        }
        let tab = inNewTab ? nil : addressTab(for: url)
        editing = false
        if let tab {
            tab.session.select(tab)
            #if os(macOS)
            if tab.session !== session {
                tab.session.nativeWindow?.makeKeyAndOrderFront(nil)
                tab.webView?.window?.makeFirstResponder(tab.webView)
            }
            #endif
        }
        else if inNewTab { session.openInNewTab(url, from: browser) }
        else { browser.open(url) }
        #if os(macOS)
        focusPage()
        #endif
    }

    private func submitAddress(inNewTab: Bool = false) {
        #if os(macOS)
        if let selection = selectedAddressSuggestion, suggestions.contains(where: { $0.url == selection }) {
            openAddressSuggestion(selection, inNewTab: inNewTab)
        } else if let completion = addressCompletion, completion.display == address,
                  suggestions.contains(where: { $0.url == completion.url }) {
            openAddressSuggestion(completion.url, inNewTab: inNewTab)
        } else if !inNewTab, selectedAddressSuggestion == nil, let calc = MacAddressCalculator.evaluate(address) {
            copyCalculation(calc)
        } else {
            let text = addressCompletion?.display == address ? addressCompletion?.query ?? address : address
            editing = false
            browser.go(text, inNewTab: inNewTab)
            focusPage()
        }
        #else
        if !inNewTab, let calc = MacAddressCalculator.evaluate(address) {
            copyCalculation(calc)
        } else {
            editing = false
            browser.go(address, inNewTab: inNewTab)
        }
        #endif
    }

    #if os(macOS)
    private func completeAddress(after old: String, typed text: String) {
        if addressCompletion?.display == text { return }
        let previous = addressCompletion?.query ?? old
        addressCompletion = nil
        selectedAddressSuggestion = nil
        guard editing, text.count > previous.count || old == browser.address?.absoluteString,
              let editor = session.nativeWindow?.firstResponder as? NSTextView, editor.isFieldEditor,
              editor.string == text, editor.selectedRange().location == text.utf16.count, !editor.hasMarkedText(),
              let completion = Library.macAddressCompletion(for: text, entries: suggestions) else { return }
        addressCompletion = (text, completion.display, completion.url)
        address = completion.display
    }

    private func focusPage() {
        guard let tab = session.current else { return }
        Task { @MainActor in
            applyPageFocus(to: tab)
        }
    }

    private func applyPageFocus(to tab: Browser) {
        guard !editing, !finding, !tab.showsFindBar, tab.pageFailure == nil, tab.hasCommittedPage, tab.session === session,
              session.current === tab, !session.isProfileHidden,
                  let view = tab.webView, let window = view.window,
              window.attachedSheet == nil else { return }
        if let responder = window.firstResponder as? NSView, responder.isDescendant(of: view) { return }
        window.makeFirstResponder(view)
    }

    private func handleTextKey(_ event: NSEvent) -> Bool {
        guard session.current != nil else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .shift, .option])
        let key = Int(event.keyCode)
        // The window can lose its field editor when the outgoing WebView detaches.
        // Restore it before AppKit dispatches the first key, without replaying the event.
        if addressFocus.pending === browser || addressFocus.handled != session.addressRequests {
            addressFocus.pending = nil
            if browser.address == nil, let window = event.window, window.attachedSheet == nil,
               modifiers.isDisjoint(with: [.command, .control]), key != kVK_Escape, key != kVK_Tab {
                // A fast keystroke can arrive while the previous tab's editor is still attached.
                let requested = addressFocus.handled != session.addressRequests
                if requested { window.contentView?.layoutSubtreeIfNeeded() }
                if requested || window.firstResponder === window {
                    addressFocus.apply(session.addressRequests, in: session, to: browser)
                }
            }
        }
        guard let editor = event.window?.firstResponder as? NSTextView, editor.isFieldEditor, !editor.hasMarkedText()
        else { return false }
        let isReturn = key == kVK_Return || key == kVK_ANSI_KeypadEnter
        if finding, modifiers == .shift, isReturn {
            browser.find(.backward)
            return true
        }
        guard editing, modifiers.subtracting(.option).isEmpty else { return false }
        if isReturn {
            submitAddress(inNewTab: event.modifierFlags.contains(.option))
            return true
        }
        guard !event.modifierFlags.contains(.option) else { return false }
        if MacBrowserPerformance.isEnabled, !browser.isPrivate, !session.isProfileHidden,
           event.characters?.unicodeScalars.contains(where: { !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) == true {
            session.suggestionTiming = event.timestamp
        }
        if key == kVK_Escape {
            editing = false
            event.window?.makeFirstResponder(nil)
            focusPage()
            return true
        }
        if (key == kVK_RightArrow || key == kVK_End), let completion = addressCompletion {
            addressCompletion?.query = completion.display
            return false
        }
        guard key == kVK_DownArrow || key == kVK_UpArrow else { return false }
        let entries = suggestions
        guard !entries.isEmpty else { return false }
        let down = key == kVK_DownArrow
        let current = entries.firstIndex { $0.url == selectedAddressSuggestion }
        let next = current.map { ($0 + (down ? 1 : entries.count - 1)) % entries.count } ?? (down ? 0 : entries.count - 1)
        selectedAddressSuggestion = entries[next].url
        return true
    }
    #endif

    private func toggleBookmark() {
        guard let url = browser.address else { return }
        session.library.toggleBookmark(url, title: browser.label)
    }

    #if os(iOS)
    private func revealExternalPage() {
        editing = false
        focusesNewTab = false
        afterMobileSettings = nil
        showsBrowserSettings = false
        showsExtensionManagement = false
        showsTabs = false
        showsLicenses = false
        showsSiteLists = false
        showsPasswords = false
        showsSync = false
        showsQRCode = false
        confirmsWipe = false
        article = nil
        forgetting = nil
        blocking = nil
        siteConnection = nil
        session.showsLibrary = false
        session.showsDownloads = false
        session.showsTabSearch = false
        session.safariSignIn = nil
        session.mediaOffer = nil
        session.sharedFile = nil
        pageShare = nil
        session.viewedSource = nil
        session.devTools = nil
        session.closeGlance()
    }

    private var mobileCommandSession: Session? {
        guard !showsTabs, !showsBrowserSettings, !showsLicenses, !showsSiteLists, !showsPasswords, !showsSync,
              !showsQRCode, !confirmsWipe, article == nil, forgetting == nil, blocking == nil,
              !session.showsLibrary, !session.showsDownloads, !session.showsTabSearch,
              session.safariSignIn == nil, session.passwordOffer == nil, session.mediaOffer == nil,
              session.sharedFile == nil, session.viewedSource == nil,
              pageShare == nil,
              session.glance == nil, session.devTools == nil else { return nil }
        return session
    }

    private var mobileExtensionShortcutTab: Browser? {
        guard mobileCommandSession != nil, !editing, siteConnection == nil, !session.isProfileHidden,
              browser.hasCommittedPage, !browser.isPrivate, !browser.isTemporaryPopup else { return nil }
        return browser
    }

    private func isCurrentShare(_ request: BrowserLink.PageShare) -> Bool {
        !session.isProfileHidden && request.matches(tab: ObjectIdentifier(browser), revision: browser.navigationRevision,
                                                     address: browser.address,
                                                     view: browser.homeScreenWebView(for: request.address).map(ObjectIdentifier.init))
    }
    #endif

    private var startPage: StartPage {
        var start = StartPage(library: session.library, status: session.blocker.status,
                              isPrivate: browser.isPrivate) { url in
            editing = false
            browser.open(url)
        } search: { text in
            editing = false
            browser.go(text)
        } openInNewTab: { url in
            session.openInNewTab(url, inBackground: true, from: browser)
        }
        start.activeTabID = browser.address == nil ? browser.dragID : nil
        return start
    }

    /// While reading down a page the bars are out of the way. Typing an address and the start page keep them.
    /// The tab in front with its start page or wake-up picture.
    private var page: some View {
        let regular = regularPage
        let hideWeb = regular && browser.address == nil && !browser.hasCommittedPage
        #if os(macOS)
        let host = WebViewHost(webView: browser.webView,
                               isHidden: hideWeb,
                               session: regular ? session : nil,
                               onShow: regular ? { view in
            if let tab = session.current, tab.webView === view { applyPageFocus(to: tab) }
        } : nil)
            .id(regular ? nil : ObjectIdentifier(browser.webView))
            .onAppear { focusPage() }
            .allowsHitTesting(browser.pageFailure == nil)
            .accessibilityHidden(browser.pageFailure != nil)
            .overlay {
                if colorScheme == .dark && !browser.hasCommittedPage {
                    Color.browserBackground.allowsHitTesting(false)
                }
            }
        #else
        let host = WebViewHost(webView: browser.webView,
                               isHidden: hideWeb,
                               session: regular ? session : nil)
            .id(regular ? nil : ObjectIdentifier(browser.webView))
            .allowsHitTesting(browser.pageFailure == nil)
            .accessibilityHidden(browser.pageFailure != nil)
            .overlay {
                if colorScheme == .dark && !browser.hasCommittedPage {
                    Color.browserBackground.allowsHitTesting(false)
                }
            }
        #endif
        let showsOverlayStart = !regular && browser.address == nil
        return host
            .overlay {
                if browser.isTemporaryPopup, browser.address == nil {
                    ProgressView(L("Anmeldefenster wird geöffnet …", "Opening sign-in window …"))
                } else if showsOverlayStart {
                    startPage.id(browser)
                } else if !browser.hasCommittedPage, let preview = browser.previewImage {
                    // Prevents a white flash while a sleeping tab wakes and restores its page.
                    GeometryReader { geo in
                        Image(browserImage: preview)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                            .clipped()
                    }
                    .background(Color.browserBackground)
                    .allowsHitTesting(false)
                }
            }
            .overlay {
                if let failure = browser.pageFailure { failurePage(failure, for: browser) }
            }
    }

    /// The page, or on Mac / regular-width iPad two tabs side by side with a divider to drag.
    @ViewBuilder private var pages: some View {
        // The pair is read once: the geometry reader's closure can run again after the split was ended.
        if session.allowsSplitView, case let pair = session.split, pair.count == 2, pair.contains(where: { $0 === browser }) {
            GeometryReader { geo in
                let dividerWidth: CGFloat = isMac ? 6 : 16
                HStack(spacing: 0) {
                    pane(pair[0]).frame(width: max(0, geo.size.width * session.splitRatio - dividerWidth / 2))
                    ZStack {
                        Color.clear
                        Rectangle()
                            .fill(Color.browserSeparator)
                            .frame(width: isMac ? 6 : 1)
                    }
                    .frame(width: dividerWidth)
                    .contentShape(.rect)
                    .gesture(DragGesture(coordinateSpace: .named("split")).onChanged {
                        session.splitRatio = min(0.8, max(0.2, $0.location.x / max(geo.size.width, 1)))
                    })
                    .accessibilityLabel(L("Trennlinie", "Divider"))
                    pane(pair[1])
                }
                .coordinateSpace(.named("split"))
            }
        } else {
            page
        }
    }

    /// One half of the split view; the half in front is outlined, a click into the other brings it forward.
    @ViewBuilder private func pane(_ tab: Browser) -> some View {
        if tab === browser {
            page.overlay { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false) }
        } else if tab.address == nil {
            // An empty tab's web view is blank; its start page shows once it is in front.
            ContentUnavailableView(L("Neuer Tab", "New Tab"), systemImage: "plus.square")
                .contentShape(.rect)
                .onTapGesture { session.select(tab) }
        } else if let view = tab.webView {
            if let failure = tab.pageFailure {
                failurePage(failure, for: tab)
                    .onTapGesture { session.select(tab) }
            } else {
                WebViewHost(webView: view).id(ObjectIdentifier(view))
                    .overlay {
                        if colorScheme == .dark && !tab.hasCommittedPage {
                            Color.browserBackground.allowsHitTesting(false)
                        }
                    }
            }
        } else {
            Color.browserBackground.onAppear { tab.activate() }
        }
    }

    private func failurePage(_ failure: MacPageFailure, for tab: Browser) -> some View {
        let title: String
        let symbol: String
        switch failure.reason {
        case .offline:
            title = L("Keine Internetverbindung", "No Internet Connection")
            symbol = "wifi.slash"
        case .hostNotFound:
            title = L("Adresse nicht gefunden", "Address Not Found")
            symbol = "globe"
        case .timeout:
            title = L("Zeitüberschreitung", "Connection Timed Out")
            symbol = "clock"
        case .certificate:
            title = L("Verbindung nicht privat", "Connection Not Private")
            symbol = "exclamationmark.lock"
        case .crashed:
            title = L("Seite wiederholt abgestürzt", "Page Repeatedly Crashed")
            symbol = "exclamationmark.triangle"
        }
        #if os(macOS)
        let active = appearsActive
        #else
        let active = scenePhase == .active
        #endif
        return VStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(failure.url.host ?? "")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Button { tab.reload() } label: {
                HStack(spacing: 6) {
                    Text(L("Neu laden", "Reload"))
                    #if os(macOS)
                    MacKeycap("⌘R")
                    #endif
                }
            }
            .buttonStyle(.borderedProminent)
            #if os(iOS)
            .controlSize(.large)
            #endif
            if failure.reason == .certificate, let origin = WebsiteOrigin(failure.url),
               let details = tab.failedSiteConnectionDetails(origin) {
                Button(L("Verbindungsdetails", "Connection Details")) { siteConnection = details }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.browserBackground)
        .task(id: active && tab === browser ? failure.id : nil) {
            guard active, tab === browser else { return }
            await tab.retryWhenNetworkReturns(failure)
        }
    }

    /// Zen's "Glance": the ⌥-clicked link in a card over the page, kept as a tab or closed again.
    private func glanceCard(_ glance: Browser) -> some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture { session.closeGlance() }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if glance.address?.scheme == "http" {
                        Image(systemName: "lock.slash").foregroundStyle(.orange).accessibilityLabel(L("Nicht sicher", "Not secure"))
                    }
                    Text(glance.label)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(L("Als Tab öffnen", "Open as Tab"), systemImage: "plus.square.on.square") { session.keepGlance() }
                        .keyboardShortcut(BrowserMenuShortcut.openPreview.binding)
                    Button(L("Schließen", "Close"), systemImage: "xmark") { session.closeGlance() }
                        .labelStyle(.iconOnly)
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
                .overlay(alignment: .bottom) {
                    if glance.isLoading { ProgressView(value: glance.progress).progressViewStyle(.linear) }
                }
                if let view = glance.webView { WebViewHost(webView: view).id(ObjectIdentifier(view)) }
            }
            .clipShape(.rect(cornerRadius: 12))
            .shadow(radius: 20)
            .containerRelativeFrame([.horizontal, .vertical]) { length, _ in length * 0.82 }
        }
    }

    private var hidesBars: Bool { browser.barsHidden && !editing && browser.address != nil && !isMac }

    private var suggestionsAlignment: Alignment {
        #if os(iOS)
        addressBarOnTop || horizontalSizeClass == .regular ? .top : .bottom
        #else
        .top
        #endif
    }

    /// Site name while reading, full address while editing.
    private func showAddress() {
        #if os(macOS)
        if addressCompletion != nil { addressCompletion = nil }
        if selectedAddressSuggestion != nil { selectedAddressSuggestion = nil }
        #endif
        let url = browser.address
        let host = url?.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
        let next = (editing ? url?.absoluteString : host) ?? ""
        if address != next { address = next }
    }

    private func selectAddressText() {
        guard !address.isEmpty else { return }
        Task { @MainActor in
            guard editing else { return }
            #if os(macOS)
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
            #else
            UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
            #endif
        }
    }

    #if os(iOS)
    private func closeMobileSettings(then action: @escaping () -> Void) {
        afterMobileSettings = action
        showsBrowserSettings = false
    }

    private func runAfterMobileSettings() {
        showsExtensionManagement = false
        let action = afterMobileSettings
        afterMobileSettings = nil
        action?()
    }

    @ViewBuilder private var activeDownloadsButton: some View {
        let active = session.downloads.items.filter(\.isActive)
        if !active.isEmpty {
            let total = active.reduce(0.0) { $0 + $1.progress } / Double(active.count)
            Button { session.showsDownloads = true } label: {
                ZStack {
                    Circle()
                        .stroke(Color.browserSeparator, lineWidth: 2)
                        .frame(width: 24, height: 24)
                    Circle()
                        .trim(from: 0, to: max(0.08, total))
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 24, height: 24)
                    Image(systemName: "arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                }
                .frame(width: 44, height: 44)
                .contentShape(.rect)
            }
            .accessibilityLabel(L("Downloads", "Downloads"))
            .accessibilityValue(L("\(active.count) aktiv", "\(active.count) active"))
        }
    }

    private var mobileProtectionButton: some View {
        Button {
            if !showsProtection { siteConnection = nil }
            showsProtection.toggle()
        } label: {
            Label(L("Website-Schutz", "Website Protection"), systemImage: "shield.lefthalf.filled")
                .iconFrame()
                .blockedBadge(browser.protectionLog.count)
        }
        .tint(browser.filteringAllowed ? .accentColor : .secondary)
        .accessibilityValue(protectionSummary)
        .popover(isPresented: $showsProtection, arrowEdge: horizontalSizeClass == .regular ? .top : .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text(browser.address?.host ?? "").font(.headline).lineLimit(1)
                Toggle(L("Werbe- und Trackerschutz", "Ads and Tracker Protection"), isOn: Bindable(browser).filteringAllowed)
                    .toggleStyle(.switch)
                    .disabled(!browser.canChangeSiteFiltering)
                Text(protectionSummary).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Divider()
                Menu(L("Website-Optionen", "Site Options")) { siteProtection }
                Button(L("Website-Ausnahmen …", "Website Exceptions …")) {
                    showsProtection = false
                    showsSiteLists = true
                }
            }
            .padding(16)
            .frame(minWidth: 280)
            .presentationCompactAdaptation(.popover)
        }
    }

    private var phoneActions: some View {
        HStack(spacing: 4) {
            historyButton(backward: true)
            historyButton(backward: false)
            Spacer()
            if browser.hasVideo && session.floatsVideo {
                icon(L("Bild-in-Bild", "Picture in Picture"), "pip.enter") { browser.toggleFloat() }
            }
            activeDownloadsButton
            extensionsMenu
            if browser.address != nil {
                mobileProtectionButton
            }
            Menu {
                phoneMenu
            } label: {
                Label(L("Menü", "Menu"), systemImage: "ellipsis").iconFrame()
            }
        }
        .padding(.horizontal, 8)
    }
    #endif

    /// What applies to the site in front: the shield in the Mac's address field, part of the gear menu on the phone.
    /// Mac: the shield in the address field. The iPhone's gear menu shows the same parts, the rarer ones a level down.
    @ViewBuilder private var siteSettings: some View {
        if browser.address != nil {
            zoomRow
            Section { pageActions }
            siteProtection
        }
    }

    private var protectionSummary: String {
        let count = browser.protectionLog.count.formatted()
        return L("\(count) von PouBrowser blockiert", "\(count) blocked by PouBrowser")
    }

    private var zoomRow: some View {
        Section(L("Seitenzoom", "Page Zoom")) {
            ControlGroup {
                Button(L("Kleiner", "Smaller"), systemImage: "minus.magnifyingglass") { browser.changeZoom(by: -0.1) }
                Button("\(Int((browser.zoom * 100).rounded())) %") { browser.changeZoom(by: nil) }
                    .monospacedDigit()
                Button(L("Größer", "Larger"), systemImage: "plus.magnifyingglass") { browser.changeZoom(by: 0.1) }
            }
        }
    }

    /// What one does with the page: keep it, pass it on, search or read it.
    @ViewBuilder private var pageActions: some View {
        let tab = browser
        if let pageURL = tab.address {
            if session.library.isBookmarked(pageURL) {
                Button(L("Lesezeichen entfernen", "Remove bookmark"), systemImage: "star.slash") { toggleBookmark() }
            } else {
                Button(L("Lesezeichen hinzufügen", "Add bookmark"), systemImage: "star") { toggleBookmark() }
            }
            #if os(iOS)
            if BrowserLink.webURL(pageURL) != nil {
                let revision = tab.navigationRevision
                let document = tab.homeScreenWebView(for: pageURL).map(ObjectIdentifier.init)
                Button(L("Seite teilen", "Share page"), systemImage: "square.and.arrow.up") {
                    if let request = BrowserLink.PageShare(address: pageURL, tab: ObjectIdentifier(tab), revision: revision,
                                                           documentView: document), isCurrentShare(request) {
                        pageShare = request
                    }
                }
            } else if pageURL.user == nil, pageURL.password == nil {
                ShareLink(item: pageURL) {
                    Label(L("Seite teilen", "Share page"), systemImage: "square.and.arrow.up")
                }
            }
            #else
            ShareLink(item: pageURL) {
                Label(L("Seite teilen", "Share page"), systemImage: "square.and.arrow.up")
            }
            #endif
            Button(L("QR-Code", "QR code"), systemImage: "qrcode") { showsQRCode = true }
            if browser.hasCommittedPage {
                Button(L("Auf der Seite suchen", "Find on page"), systemImage: "magnifyingglass") {
                    browser.findInPage()
                }
                Button(L("Lesemodus", "Reader mode"), systemImage: "doc.plaintext", action: showReader)
                if let clean = BrowserLink.cleanPageLink(pageURL) {
                    Button(L("Bereinigten Seitenlink kopieren", "Copy Clean Page Link"), systemImage: "link.badge.plus") {
                        let copied = copyLocalLinkToClipboard(clean)
                        browser.show(copied ? L("Seitenlink kopiert", "Page link copied")
                                            : L("Seitenlink konnte nicht kopiert werden", "Could not copy the page link"),
                                     symbol: copied ? "link" : "exclamationmark.triangle")
                    }
                }
                Button(L("Link zur Textstelle kopieren", "Copy link to highlight"), systemImage: "link") {
                    browser.copyHighlightLink()
                }
                #if os(iOS)
                Button(L("Als PDF sichern …", "Save as PDF …"), systemImage: "doc.richtext") {
                    Task { await tab.savePageAsPDF() }
                }
                .disabled(tab.isLoading)
                Button(L("Drucken …", "Print …"), systemImage: "printer") { tab.printPage() }
                #endif
                if browser.hasVideo { videoMenu }
                Button(L("Seitenquelltext anzeigen", "View page source"), systemImage: "chevron.left.forwardslash.chevron.right") {
                    session.showSource()
                }
                Button(L("Entwicklertools", "Developer tools"), systemImage: "hammer") { session.devTools = .console }
                Button(browser.isMuted ? L("Ton einschalten", "Unmute tab") : L("Tab stummschalten", "Mute tab"),
                       systemImage: browser.isMuted ? "speaker.wave.2" : "speaker.slash") { browser.setMuted(!browser.isMuted) }
                #if os(iOS)
                Button(browser.keepsAwake ? L("Tab wieder einschlafen lassen", "Allow Tab to Sleep") : L("Tab wach halten", "Keep Tab Awake"),
                       systemImage: browser.keepsAwake ? "bolt.slash" : "bolt") { browser.keepsAwake.toggle() }
                #endif
            }
        }
    }

    /// Speed, jumps and a louder sound for the video or audio that played last.
    private var videoMenu: some View {
        Menu {
            Menu(L("Tempo", "Speed")) {
                ForEach([0.5, 1, 1.25, 1.5, 2, 3], id: \.self) { speed in
                    Button(speed.formatted() + "×") { browser.videoTool("speed", speed) }
                }
            }
            Button(L("10 s zurück", "Back 10 s"), systemImage: "gobackward.10") { browser.videoTool("seek", -10) }
            Button(L("10 s vor", "Forward 10 s"), systemImage: "goforward.10") { browser.videoTool("seek", 10) }
            Button(L("Intro überspringen (+85 s)", "Skip intro (+85 s)"), systemImage: "forward.end") { browser.videoTool("seek", 85) }
            Menu(L("Lautstärke", "Volume")) {
                ForEach([1.0, 2, 3], id: \.self) { level in
                    Button("\(Int(level * 100)) %") { browser.videoTool("boost", level) }
                }
            }
        } label: {
            Label(L("Video", "Video"), systemImage: "play.rectangle")
        }
    }

    /// The switches and tools of the protection on this site.
    @ViewBuilder private var siteProtection: some View {
        if let pageURL = browser.address {
            Section {
                Toggle(isOn: Bindable(browser).scriptsAllowed) {
                    Label(L("JavaScript auf dieser Seite", "JavaScript on this site"), systemImage: "chevron.left.forwardslash.chevron.right")
                }
                Toggle(isOn: Bindable(browser).popupsAllowed) {
                    Label(L("Popups auf dieser Seite", "Popups on this site"), systemImage: "macwindow.on.rectangle")
                }
                Toggle(isOn: Bindable(browser).filteringAllowed) {
                    Label(L("Werbeblocker auf dieser Seite", "Ad blocker on this site"), systemImage: "shield.lefthalf.filled")
                }
                .disabled(!browser.canChangeSiteFiltering)
                if !browser.isPrivate, let site = Browser.site(pageURL) {
                    Toggle(L("Drittanbieter-Cookies blockieren", "Block third-party cookies"), isOn: Binding(
                        get: {
                            session.profile.trackingProtection.rules(
                                permitsThirdPartyCookies: session.thirdPartyCookieExceptions.contains(site)).cookies
                        },
                        set: { session.setThirdPartyCookiesAllowed(!$0, for: site) }
                    ))
                    .disabled(!session.profile.trackingProtection.rules().cookies)
                }
                if !browser.isPrivate, !browser.isTemporaryPopup, let origin = browser.committedPermissionOrigin {
                    let tab = browser
                    let revision = tab.navigationRevision
                    Menu(L("Website-Berechtigungen", "Website Permissions"), systemImage: "lock.shield") {
                        ForEach(SitePermission.supported) { permission in
                            Picker(permission.title, selection: Binding(
                                get: { session.profile.sitePermissions.choice(permission, on: origin) },
                                set: { choice in
                                    guard tab.navigationRevision == revision, tab.committedPermissionOrigin == origin else { return }
                                    session.setSitePermissions([permission: choice], on: origin)
                                }
                            ))
                            {
                                ForEach(SitePermissionChoice.allCases) { Text($0.title).tag($0) }
                            }
                        }
                    }
                }
                if !isMac {
                    Toggle(isOn: Bindable(browser).desktopMode) {
                        Label(L("Desktop-Webseite", "Desktop site"), systemImage: "desktopcomputer")
                    }
                    Text(protectionSummary)
                }
            }
            if browser.hasCommittedPage {
                Section {
                    Button(L("Element ausblenden", "Hide element"), systemImage: "eye.slash", action: hideElement)
                    if let site = Browser.site(pageURL), let hidden = session.hiddenElements[site]?.count {
                        Button(L("Ausgeblendete Elemente zurücksetzen (\(hidden))", "Restore hidden elements (\(hidden))"),
                               systemImage: "eye") {
                            session.restoreHidden(on: site)
                            browser.reload()
                        }
                    }
                }
            }
            if let site = Browser.site(pageURL) {
                Section {
                    Toggle(isOn: Binding(
                        get: { session.forgetSites.contains(site) },
                        set: { session.setForget($0, site: site) }
                    )) {
                        Label(L("Beim Schließen vergessen", "Forget when closed"), systemImage: "flame")
                    }
                    Button(L("Seite vergessen …", "Forget this site …"), systemImage: "flame", role: .destructive) {
                        forgetting = (site, browser)
                    }
                    Button(L("Seite sperren …", "Block this site …"), systemImage: "nosign", role: .destructive) {
                        blocking = site
                    }
                }
            }
        }
    }

    #if os(iOS)
    @ViewBuilder private var phoneMenu: some View {
        if browser.address != nil {
            zoomRow
            Section { pageActions }
        }
        Section { appActions }
        Button(L("Einstellungen", "Settings"), systemImage: "gearshape") {
            showsExtensionManagement = false
            showsBrowserSettings = true
        }
    }
    #endif

    private func showReader() {
        let tab = browser
        Task {
            if let found = await tab.readerArticle() {
                article = found
            } else {
                tab.show(L("Kein Artikeltext gefunden", "No article text found"), symbol: "doc.text.magnifyingglass")
            }
        }
    }

    /// The next tap on the page picks what disappears, on this page and on every later page of the site.
    private func hideElement() {
        guard let site = Browser.site(browser.address) else { return }
        let tab = browser
        tab.show(L("Tippe auf das Element, das verschwinden soll", "Tap the element to hide"), symbol: "eye.slash", lasting: true)
        Task {
            guard let selector = await tab.pickElement(), !selector.isEmpty else { return }
            session.hide(selector, on: site)
            tab.show(L("Element ausgeblendet", "Element hidden"), symbol: "eye.slash")
        }
    }

    @ViewBuilder private var appActions: some View {
        if !isMac {
            Button(L("Lesezeichen und Verlauf", "Bookmarks and history"), systemImage: "book") { session.showsLibrary = true }
        }
        Button(L("Neuer privater Tab", "New private tab"), systemImage: "eye.slash") {
            session.newPrivateTab()
            editing = true
        }
        Button(L("Downloads", "Downloads"), systemImage: "arrow.down.circle") { session.showsDownloads = true }
        if !isMac, session.canShareTabs {
            Button(L("Tab-Freigaben …", "Tab Shares …"), systemImage: "square.and.arrow.up.on.square") { showsTabShares = true }
        }
    }

    #if os(iOS)
    private func matchesSettings(_ keywords: String...) -> Bool {
        let needle = settingsSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        return keywords.contains { $0.lowercased().contains(needle) }
    }

    private func trackingProtectionSummary(_ level: TrackingProtection) -> String {
        switch level {
        case .system:
            return L("Nur WebKit-Grundschutz ohne Filterlisten und ohne Blockieren von Drittanbieter-Cookies.",
                     "WebKit baseline protection only, without filter lists or third-party cookie blocking.")
        case .basic:
            return L("Werbe- und Tracker-Filterlisten aktiv; Drittanbieter-Cookies bleiben erlaubt.",
                     "Ad and tracker filter lists enabled; third-party cookies remain allowed.")
        case .balanced:
            return L("Empfohlen: Filterlisten aktiv und Drittanbieter-Cookies blockiert.",
                     "Recommended: filter lists enabled and third-party cookies blocked.")
        case .strict:
            return L("Filterlisten, Drittanbieter-Cookies und Drittanbieter-Skripte werden blockiert. Einzelne Websites können eingeschränkt sein.",
                     "Filter lists, third-party cookies, and third-party scripts are blocked. Some websites may break.")
        }
    }

    private var phoneSettings: some View {
        NavigationStack {
            Form {
                if matchesSettings("Standardbrowser", "Default Browser", "Browserprofile", "Browser Profiles", "Profil") {
                    Section(L("Standardbrowser und Profil", "Default Browser and Profile")) {
                        if let settings = URL(string: UIApplication.openDefaultApplicationsSettingsURLString) {
                            Link(destination: settings) {
                                Label(L("Standard-Apps öffnen …", "Open Default Apps …"), systemImage: "globe")
                            }
                        }
                        NavigationLink {
                            BrowserProfilesView(selectedID: session.profile.id) { id in
                                if id != session.profile.id { closeMobileSettings { selectProfile(id) } }
                            }
                        } label: {
                            LabeledContent {
                                Text(session.profileName)
                            } label: {
                                Label(L("Browserprofile", "Browser Profiles"), systemImage: "person.crop.circle")
                            }
                        }
                    }
                }
                if matchesSettings("Start", "Tabs", "Symbolleiste", "Toolbar", "Adressleiste", "Address Bar", "Lesezeichenleiste", "Bookmarks Bar", "Startseite", "Shortcuts", "Angepinnt", "Pinned", "Inaktive") {
                    Section(L("Start und Tabs", "Startup and Tabs")) {
                        Picker(L("Beim Start", "On Startup"), selection: Binding(
                            get: { session.startupMode }, set: { session.startupMode = $0 }
                        )) {
                            Text(L("Vorherige Tabs", "Previous Tabs")).tag(Session.StartupMode.previous)
                            Text(L("Startseite", "Start Page")).tag(Session.StartupMode.startPage)
                            Text(L("Bestimmte Seite", "Specific Page")).tag(Session.StartupMode.address)
                        }
                        if session.startupMode == .address {
                            TextField(L("Startadresse", "Startup Address"), text: Binding(
                                get: { session.startupAddress }, set: { session.startupAddress = $0 }
                            ))
                            .browserInputWithoutCapitalization()
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                        }
                        Toggle(L("Angepinnte Tabs auf eigener Domain halten", "Keep pinned tabs on their domain"),
                               isOn: Bindable(session).pinsStayOnDomain)
                        Toggle(L("Schnellzugriffe auf der Startseite", "Start page shortcuts"),
                               isOn: Bindable(session.library).showsStartPageShortcuts)
                        if horizontalSizeClass == .regular {
                            Toggle(L("Lesezeichenleiste anzeigen", "Show bookmarks bar"), isOn: Bindable(session).showsBookmarksBar)
                            Toggle(L("Tabs seitlich anzeigen", "Show tabs on the side"), isOn: Bindable(session).verticalTabs)
                        } else {
                            Picker(L("Adressleiste", "Address Bar"), selection: $addressBarOnTop) {
                                Text(L("Oben", "Top")).tag(true)
                                Text(L("Unten", "Bottom")).tag(false)
                            }
                            Picker(L("Tab-Leiste", "Tab Bar"), selection: $mobileTabBar) {
                                Text(L("Aus", "Off")).tag("off")
                                Text(L("Im Querformat", "Landscape")).tag("landscape")
                                Text(L("Immer", "Always")).tag("always")
                            }
                        }
                        Picker(L("Inaktive Tabs schließen", "Close Inactive Tabs"), selection: Binding(
                            get: { session.closesInactiveTabs }, set: { session.closesInactiveTabs = $0 }
                        )) {
                            Text(L("Manuell", "Manually")).tag(0)
                            Text(L("Nach einem Tag", "After One Day")).tag(1)
                            Text(L("Nach einer Woche", "After One Week")).tag(7)
                            Text(L("Nach 30 Tagen", "After 30 Days")).tag(30)
                        }
                    }
                }
                if matchesSettings("Suche", "Search", "Erweiterungen", "Extensions", "Synchronisierung", "Sync", "Tab-Freigaben", "Tab Shares") {
                    SearchEngineSettings(profile: session.profile)
                    Section(L("Erweiterungen und Werkzeuge", "Extensions and Tools")) {
                        Button {
                            showsExtensionManagement = true
                        } label: {
                            Label(L("Erweiterungen", "Extensions"), systemImage: "puzzlepiece.extension")
                        }
                        Button(L("Synchronisierung", "Sync"), systemImage: "arrow.triangle.2.circlepath") {
                            closeMobileSettings { showsSync = true }
                        }
                        if session.canShareTabs {
                            Button(L("Tab-Freigaben …", "Tab Shares …"), systemImage: "square.and.arrow.up.on.square") {
                                closeMobileSettings { showsTabShares = true }
                            }
                        }
                    }
                }
                if matchesSettings("Datenschutz", "Privacy", "Trackerschutz", "Tracking Protection", "Cookie", "HTTPS", "Passwörter", "Passwords", "Passkey", "Ausnahmen", "Exceptions", "Abdunkeln", "Darken", "Bild-in-Bild", "Picture in Picture") {
                    Section {
                        Picker(L("Trackerschutz", "Tracking Protection"), selection: Binding(
                            get: { session.profile.trackingProtection }, set: { session.profile.trackingProtection = $0 }
                        )) {
                            Text(L("System", "System")).tag(TrackingProtection.system)
                            Text(L("Basis", "Basic")).tag(TrackingProtection.basic)
                            Text(L("Ausgewogen", "Balanced")).tag(TrackingProtection.balanced)
                            Text(L("Streng", "Strict")).tag(TrackingProtection.strict)
                        }
                        NavigationLink {
                            SiteListsView(session: session, inSettings: true).navigationTitle(L("Website-Ausnahmen", "Website Exceptions"))
                        } label: {
                            Label(L("Website-Ausnahmen", "Website Exceptions"), systemImage: "list.bullet.rectangle")
                        }
                        Button(L("Passwörter", "Passwords"), systemImage: "key") { closeMobileSettings { showsPasswords = true } }
                        Toggle(isOn: Bindable(session).rejectsCookies) {
                            Label(L("Cookie-Banner ablehnen", "Reject cookie banners"), systemImage: "checkmark.shield")
                        }
                        Toggle(isOn: Bindable(session).httpsOnly) {
                            Label(L("Nur HTTPS", "HTTPS only"), systemImage: "lock")
                        }
                        Toggle(isOn: Bindable(session).darkPages) {
                            Label(L("Seiten abdunkeln", "Darken pages"), systemImage: "moon")
                        }
                        Toggle(isOn: Bindable(session).floatsVideo) {
                            Label(L("Bild-in-Bild", "Picture in Picture"), systemImage: "pip")
                        }
                    } header: {
                        Text(L("Datenschutz und Sicherheit", "Privacy and Security"))
                    } footer: {
                        Text(trackingProtectionSummary(session.profile.trackingProtection))
                    }
                    PasskeyAccessSection()
                }
                if matchesSettings("Daten", "Cache", "Website-Daten", "Website Data", "Filterlisten", "Filter Lists", "Protokoll", "Log", "Lizenzen", "Licenses", "Löschen", "Clear", "Version") {
                    Section(session.blocker.status) {
                        Button(L("Filterlisten aktualisieren", "Update filter lists"), systemImage: "arrow.down.circle") {
                            Task { await session.blocker.update() }
                        }
                        .disabled(session.blocker.isUpdating)
                        Button(L("Website-Daten und Cache löschen …", "Clear Website Data and Cache …"), systemImage: "trash") {
                            confirmsWebsiteDataClear = true
                        }
                        .disabled(session.profile.websiteData.isClearing)
                        if session.profile.websiteData.isClearing {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text(L("Website-Daten werden gelöscht …", "Clearing website data …"))
                                    .foregroundStyle(.secondary)
                            }
                        } else if clearedWebsiteData {
                            Label(L("Website-Daten und Cache gelöscht", "Website data and cache cleared"), systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        ShareLink(L("Protokoll teilen", "Share log"), item: session.logFile)
                        Button(L("Lizenzen", "Licenses"), systemImage: "doc.text") { closeMobileSettings { showsLicenses = true } }
                    }
                    Section {
                        Button(L("Alle Browserdaten löschen …", "Clear All Browsing Data …"), systemImage: "flame", role: .destructive) {
                            closeMobileSettings { confirmsWipe = true }
                        }
                    } footer: {
                        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
                        let webKitVersion = Bundle(for: WKWebView.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
                        Text("PouBrowser \(appVersion)" + (webKitVersion.isEmpty ? "" : " · WebKit \(webKitVersion)"))
                            .monospacedDigit()
                    }
                }
            }
            .searchable(text: $settingsSearch, prompt: L("Einstellungen suchen", "Search settings"))
            .navigationDestination(isPresented: $showsExtensionManagement) {
                ExtensionManagementView(session: session).navigationTitle(L("Erweiterungen", "Extensions"))
            }
            .navigationTitle(L("Einstellungen", "Settings"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Fertig", "Done")) { showsBrowserSettings = false }
                }
            }
            .alert(L("Website-Daten und Cache löschen?", "Clear Website Data and Cache?"), isPresented: $confirmsWebsiteDataClear) {
                Button(L("Löschen", "Clear"), role: .destructive) {
                    clearedWebsiteData = false
                    Task {
                        await session.profile.websiteData.clear()
                        clearedWebsiteData = true
                    }
                }
                Button(L("Abbrechen", "Cancel"), role: .cancel) {}
            } message: {
                Text(L("Cookies, Cache und lokaler Speicher dieses Profils werden entfernt. Offene Tabs, Lesezeichen und Verlauf bleiben erhalten.",
                       "Cookies, cache, and local storage for this profile will be removed. Open tabs, bookmarks, and history are kept."))
            }
        }
    }
    #endif

    // MARK: Mac: desktop browser layout, tab strip on top, then the toolbar with the address field

    private var devTools: Binding<DevPane?> {
        Binding(get: { session.devTools }, set: { session.devTools = $0 })
    }

    private var macBars: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            if session.verticalTabs && !session.compact {
                windowDragArea.frame(height: 36)
            } else {
                tabStrip
            }
            #else
            if !session.verticalTabs || session.compact { tabStrip }
            #endif
            HStack(spacing: 3) {
                // The keyboard shortcuts of these buttons live in the menu bar (RuheApp), as in Chrome.
                historyButton(backward: true)
                historyButton(backward: false)
                if browser.isLoading {
                    icon(L("Laden abbrechen", "Stop loading"), "xmark") { browser.webView.stopLoading() }
                } else {
                    icon(L("Neu laden", "Reload"), "arrow.clockwise") { browser.reload() }
                        .disabled(browser.address == nil)
                }
                addressField
                    .padding(.horizontal, 6)
                if browser.hasVideo && session.floatsVideo {
                    icon(L("Bild-in-Bild", "Picture in Picture"), "pip.enter") { browser.toggleFloat() }
                }
                icon(L("Lesezeichen und Verlauf", "Bookmarks and history"), "book") { session.showsLibrary = true }
                #if os(macOS)
                MacDownloadsButton(session: session)
                #else
                icon(L("Downloads", "Downloads"), "arrow.down.circle") { session.showsDownloads = true }
                #endif
                #if os(macOS)
                MacExtensionsMenu(
                    session: session,
                    disabled: browser.isPrivate || browser.isTemporaryPopup,
                    storeItem: browser.chromeWebStoreItem,
                    activeCount: session.extensions.active.count,
                    busy: session.extensions.installing || session.extensions.updatingExtension != nil,
                    openSettings: { openSettings() }
                )
                .equatable()
                #else
                extensionsMenu
                #endif
                #if os(macOS)
                MacOverflowMenu(
                    session: session,
                    hasClosedTabs: !session.closedTabs.isEmpty,
                    canShareTabs: session.canShareTabs,
                    showsPasswords: $showsPasswords,
                    showsSync: $showsSync,
                    showsTabShares: $showsTabShares,
                    showsLicenses: $showsLicenses,
                    confirmsWipe: $confirmsWipe,
                    openNewTab: openNewTab
                )
                .equatable()
                #else
                Menu {
                    Section {
                        Button(L("Neuer Tab", "New tab"), systemImage: "plus") { openNewTab() }
                        if !session.closedTabs.isEmpty {
                            Button(L("Geschlossenen Tab öffnen", "Reopen closed tab"), systemImage: "arrow.uturn.backward") {
                                session.reopenClosedTab()
                            }
                        }
                    }
                    Button(L("Neuer privater Tab", "New private tab"), systemImage: "eye.slash") {
                        session.newPrivateTab()
                        editing = true
                    }
                    Section {
                        Button(L("Passwörter", "Passwords"), systemImage: "key") { showsPasswords = true }
                        Button(L("Synchronisierung", "Sync"), systemImage: "arrow.triangle.2.circlepath") { showsSync = true }
                        Button(L("Lizenzen", "Licenses"), systemImage: "doc.text") { showsLicenses = true }
                        ShareLink(L("Protokoll teilen", "Share log"), item: session.logFile)
                    }
                    Section {
                        Button(L("Alles löschen", "Clear everything"), systemImage: "flame", role: .destructive) { confirmsWipe = true }
                    }
                } label: {
                    Label(L("Menü", "Menu"), systemImage: "line.3.horizontal").iconFrame()
                }
                .help(L("Menü", "Menu"))
                #endif
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.browserBackground)
            if session.showsBookmarksBar, !browser.isPrivate,
               !session.library.bookmarks.isEmpty || !session.library.bookmarkCollection.folders.isEmpty {
                MacBookmarksBar(session: session).equatable()
            }
            Group {
                if browser.isLoading {
                    ProgressView(value: browser.progress)
                        .progressViewStyle(.linear)
                } else {
                    Color.clear
                }
            }
            .frame(height: 2)
            Divider()
        }
        .background(Color.browserSecondaryBackground)
    }

    private struct MacBookmarksBar: View, Equatable {
        let session: Session
        @Environment(\.colorScheme) private var colorScheme

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.session === rhs.session
        }

        var body: some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(session.library.bookmarkFolders(in: []), id: \.self) { name in
                        BookmarkBarFolder(library: session.library, path: [name]) { session.current?.open($0) }
                            #if os(macOS)
                            .menuStyle(.borderlessButton)
                            #endif
                            .fixedSize()
                    }
                    ForEach(session.library.bookmarks.filter { $0.folderPath.isEmpty }, id: \.self) { entry in
                        Button { session.current?.open(entry.url) } label: {
                            Label {
                                Text(entry.title)
                            } icon: {
                                if let icon = session.library.icon(for: entry.url) {
                                    let dark = colorScheme == .dark && session.library.isDarkIcon(for: entry.url)
                                    Image(browserImage: icon).resizable().scaledToFit().frame(width: 14, height: 14)
                                        .padding(dark ? 1.5 : 0)
                                        .background(dark ? Color.white.opacity(0.12) : .clear, in: .rect(cornerRadius: 4))
                                } else {
                                    Image(systemName: "globe")
                                }
                            }
                                .labelStyle(.titleAndIcon)
                                .font(.caption)
                                .lineLimit(1)
                                .frame(maxWidth: 160)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help(entry.url.absoluteString)
                        .contextMenu {
                            Button(L("In neuem Tab öffnen", "Open in New Tab"), systemImage: "plus.square") {
                                session.openInNewTab(entry.url, inBackground: true, from: session.current)
                            }
                            Button(L("Entfernen", "Remove"), systemImage: "trash", role: .destructive) { session.library.removeBookmark(entry) }
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            .frame(height: 28)
            .background(Color.browserBackground)
        }
    }

    #if os(macOS)
    private struct MacExtensionsMenu: View, Equatable {
        let session: Session
        let disabled: Bool
        let storeItem: ChromeWebStore.Item?
        let activeCount: Int
        let busy: Bool
        let openSettings: () -> Void

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.session === rhs.session && lhs.disabled == rhs.disabled &&
                lhs.storeItem == rhs.storeItem && lhs.activeCount == rhs.activeCount && lhs.busy == rhs.busy
        }

        var body: some View {
            Menu {
                ForEach(session.extensions.active, id: \.uniqueIdentifier) { context in
                    Button {
                        if let tab = session.current { context.performAction(for: tab) }
                    } label: {
                        Label {
                            Text(Extensions.name(of: context))
                        } icon: {
                            if let icon = session.current.flatMap({ context.action(for: $0)?.icon(for: CGSize(width: 20, height: 20)) })
                                ?? context.webExtension.icon(for: CGSize(width: 20, height: 20)) {
                                Image(browserImage: icon)
                            } else {
                                Image(systemName: "puzzlepiece.extension")
                            }
                        }
                    }
                    .disabled(disabled)
                    let commands = context.commands.filter { !["_execute_action", "_execute_browser_action", "_execute_page_action"].contains($0.id) }
                    if !commands.isEmpty {
                        Menu(L("Befehle von \(Extensions.name(of: context))", "\(Extensions.name(of: context)) commands")) {
                            ForEach(commands, id: \.id) { command in
                                Button(Extensions.title(of: command)) {
                                    if let tab = session.current { session.extensions.run(command, in: context, for: tab) }
                                }
                            }
                        }
                        .disabled(disabled)
                    }
                }
                Section {
                    if let item = storeItem {
                        Button(L("Aus dem Chrome Web Store hinzufügen …", "Add from Chrome Web Store …"),
                               systemImage: "plus.circle") {
                            if let tab = session.current { Task { await session.extensions.install(item, from: tab) } }
                        }
                        .disabled(busy)
                    }
                    Button(L("Erweiterungen verwalten …", "Manage Extensions …"), systemImage: "slider.horizontal.3") {
                        session.settingsPane = .extensions
                        openSettings()
                    }
                }
            } label: {
                Label(L("Erweiterungen", "Extensions"), systemImage: "puzzlepiece.extension").iconFrame()
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Erweiterungen", "Extensions"))
        }
    }

    private struct MacOverflowMenu: View, Equatable {
        let session: Session
        let hasClosedTabs: Bool
        let canShareTabs: Bool
        @Binding var showsPasswords: Bool
        @Binding var showsSync: Bool
        @Binding var showsTabShares: Bool
        @Binding var showsLicenses: Bool
        @Binding var confirmsWipe: Bool
        let openNewTab: () -> Void

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.session === rhs.session && lhs.hasClosedTabs == rhs.hasClosedTabs && lhs.canShareTabs == rhs.canShareTabs
        }

        var body: some View {
            Menu {
                Section {
                    Button(L("Neuer Tab", "New tab"), systemImage: "plus") { openNewTab() }
                    if hasClosedTabs {
                        Button(L("Geschlossenen Tab öffnen", "Reopen closed tab"), systemImage: "arrow.uturn.backward") {
                            session.reopenClosedTab()
                        }
                    }
                }
                Button(L("Neuer privater Tab", "New private tab"), systemImage: "eye.slash") {
                    session.newPrivateTab()
                    session.addressRequests += 1
                }
                Section {
                    SettingsLink {
                        Label(L("Einstellungen …", "Settings …"), systemImage: "gearshape")
                    }
                    Button(L("Passwörter", "Passwords"), systemImage: "key") { showsPasswords = true }
                    Button(L("Synchronisierung", "Sync"), systemImage: "arrow.triangle.2.circlepath") { showsSync = true }
                    if canShareTabs {
                        Button(L("Tab-Freigaben …", "Tab Shares …"), systemImage: "rectangle.on.rectangle") { showsTabShares = true }
                    }
                    Button(L("Lizenzen", "Licenses"), systemImage: "doc.text") { showsLicenses = true }
                    ShareLink(L("Protokoll teilen", "Share log"), item: session.logFile)
                }
                Section {
                    Button(L("Alles löschen", "Clear everything"), systemImage: "flame", role: .destructive) { confirmsWipe = true }
                }
            } label: {
                Label(L("Menü", "Menu"), systemImage: "line.3.horizontal").iconFrame()
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Menü", "Menu"))
        }
    }
    #endif

    private struct BookmarkBarFolder: View {
        let library: Library
        let path: [String]
        let open: (URL) -> Void

        var body: some View {
            let folders = library.bookmarkFolders(in: path)
            let entries = library.bookmarks.filter { $0.folderPath == path }
            Menu {
                if folders.isEmpty && entries.isEmpty { Text(L("Leer", "Empty")) }
                ForEach(folders, id: \.self) { name in
                    BookmarkBarFolder(library: library, path: path + [name], open: open)
                }
                ForEach(entries, id: \.self) { entry in
                    Button { open(entry.url) } label: {
                        Label {
                            Text(entry.title)
                        } icon: {
                            if let icon = library.icon(for: entry.url) { Image(browserImage: icon) }
                            else { Image(systemName: "globe") }
                        }
                    }
                }
            } label: {
                Label(path.last ?? "", systemImage: "folder").font(.caption).lineLimit(1)
            }
        }
    }

    /// The tabs one below the other, readable with many open (Floorp, Zen).
    private var tabColumn: some View {
        VStack(spacing: 0) {
            ScrollViewReader { column in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        tabRows(vertical: true)
                    }
                    .padding(6)
                }
                .onChange(of: ObjectIdentifier(browser), initial: true) { _, front in
                    withAnimation { column.scrollTo(front) }
                }
                #if os(macOS)
                .onScrollGeometryChange(for: CGPoint.self, of: { $0.contentOffset }) { _, _ in clearHoverPreview() }
                #endif
            }
            Divider()
            HStack {
                icon(L("Tabs suchen", "Search tabs"), "magnifyingglass") { session.showsTabSearch = true }
                Spacer()
                icon(L("Neuer Tab", "New tab"), "plus") { openNewTab() }
            }
            .padding(.horizontal, 6)
        }
        .frame(width: 240)
        .background(Color.browserSecondaryBackground)
        .overlay(alignment: .trailing) { Divider() }
    }

    private var tabStrip: some View {
        #if os(macOS)
        Color.clear
            .frame(height: 36)
            .overlay(alignment: .leading) {
                HStack(spacing: 0) {
                    ScrollViewReader { strip in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 3) {
                                tabRows()
                            }
                            .padding(.horizontal, 4)
                        }
                        // The tab in front stays in view, also a new one at the end.
                        .onChange(of: ObjectIdentifier(browser), initial: true) { _, front in
                            guard horizontalTabWidth <= Self.minimumTabWidth else { return }
                            withAnimation { strip.scrollTo(front) }
                        }
                        .onScrollGeometryChange(for: CGPoint.self, of: { $0.contentOffset }) { _, _ in clearHoverPreview() }
                        .onChange(of: tabStripWidth) { _, _ in
                            if let tab = session.current { strip.scrollTo(ObjectIdentifier(tab)) }
                        }
                    }
                    .frame(width: tabStripWidth > 0 ? min(visibleTabStripWidth, availableTabStripWidth) : nil)
                    icon(L("Neuer Tab", "New tab"), "plus") { openNewTab() }
                    windowDragArea.frame(minWidth: titleDragWidth, maxWidth: .infinity)
                    icon(L("Tabs suchen", "Search tabs"), "magnifyingglass") { session.showsTabSearch = true }
                }
                .padding(.leading, Self.titleLeading)
                .padding(.trailing, Self.titleTrailing)
                .frame(width: tabStripWidth > 0 ? tabStripWidth : nil, height: 36)
            }
            .onGeometryChange(for: Double.self) { $0.size.width } action: { tabStripWidth = $0 }
        #else
        HStack(spacing: 0) {
            ScrollViewReader { strip in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 3) {
                        tabRows()
                    }
                    .padding(.horizontal, 4)
                }
                // The tab in front stays in view, also a new one at the end.
                .onChange(of: ObjectIdentifier(browser), initial: true) { _, front in
                    withAnimation { strip.scrollTo(front) }
                }
            }
            icon(L("Neuer Tab", "New tab"), "plus") { openNewTab() }
            Spacer(minLength: 0)
            icon(L("Tabs suchen", "Search tabs"), "magnifyingglass") { session.showsTabSearch = true }
        }
        .padding(.leading, 4)
        .padding(.top, 4)
        .frame(height: 40, alignment: .bottom)
        #endif
    }

    private var horizontalTabWidth: Double {
        #if os(macOS)
        let pinned = visibleStripTabs.count { $0.isPinned }
        let normal = Double(max(1, visibleStripTabs.count - pinned))
        return min(220, max(Self.minimumTabWidth, (availableTabStripWidth - Double(pinned) * 39
            - Double(session.tabGroups.count) * 103 - 8) / normal - 3))
        #else
        return 150
        #endif
    }

    #if os(macOS)
    private static let minimumTabWidth: Double = 60
    private static let titleLeading: Double = 84
    private static let titleTrailing: Double = 5
    fileprivate static let chromeButtonSize: Double = 30

    private var titleDragWidth: Double { session.profile.id == nil ? 24 : 116 }

    private var availableTabStripWidth: Double {
        max(0, tabStripWidth - Self.titleLeading - Self.titleTrailing - 2 * Self.chromeButtonSize - titleDragWidth)
    }

    private var windowDragArea: some View {
        Color.clear
            .overlay(alignment: .trailing) {
                if session.profile.id != nil {
                    Text(session.profileName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 96, alignment: .trailing)
                        .padding(.trailing, 10)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(.rect)
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents()
            .onTapGesture(count: 2) {
                guard let window = session.nativeWindow, !window.styleMask.contains(.fullScreen) else { return }
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "Fill":
                    if let frame = window.screen?.visibleFrame { window.setFrame(frame, display: true, animate: true) }
                case "Maximize", "Zoom", nil: window.performZoom(nil)
                default: break
                }
            }
    }

    private struct TabHoverAnchor: PreferenceKey {
        struct Placement {
            let bounds: Anchor<CGRect>
            let vertical: Bool
        }

        static var defaultValue: Placement? { nil }
        static func reduce(value: inout Placement?, nextValue: () -> Placement?) {
            if let next = nextValue() { value = next }
        }
    }

    private func canPreview(_ tab: Browser) -> Bool {
        guard let current = session.current else { return false }
        return session.profile.showsTabPreviews && appearsActive && !current.isPrivate && !tab.isPrivate && !tab.isTemporaryPopup &&
            !session.isProfileHidden && tab !== current && tab.session === session && session.tabs.contains { $0 === tab }
    }

    private func clearHoverPreview() {
        if let monitor = hoverMouseMonitor {
            NSEvent.removeMonitor(monitor)
            hoverMouseMonitor = nil
        }
        hoveredTab = nil
        readyHoverTab = nil
    }

    private func hoverCard(for tab: Browser, image: BrowserImage?, frame: CGRect) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                TabTitle(title: tab.hoverPreviewTitle)
                    .font(.callout.weight(.semibold))
                if let origin = WebsiteOrigin(tab.address) {
                    Text(verbatim: origin.address)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: TabHoverPlacement.titleHeight,
                   maxHeight: TabHoverPlacement.titleHeight, alignment: .leading)
            if let image, frame.height > TabHoverPlacement.titleHeight {
                Image(browserImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: frame.width, height: frame.height - TabHoverPlacement.titleHeight, alignment: .top)
                    .clipped()
            }
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .background(Color.browserBackground)
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.browserSeparator.opacity(0.7)))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .position(x: frame.midX, y: frame.midY)
    }

    private var visibleStripTabs: [Browser] {
        let collapsed = Set(session.tabGroups.filter(\.collapsed).map(\.id))
        return session.tabs.filter { tab in tab === browser || tab.groupID.map(collapsed.contains) != true }
    }

    private var visibleTabStripWidth: Double {
        let normalWidth = horizontalTabWidth + 3
        let tabs = visibleStripTabs.reduce(0.0) { $0 + ($1.isPinned ? 39 : normalWidth) }
        return tabs + Double(session.tabGroups.count) * 103 + 8
    }
    #endif

    @ViewBuilder private func tabRows(vertical: Bool = false) -> some View {
        #if os(macOS)
        let groups = Dictionary(uniqueKeysWithValues: session.tabGroups.map { ($0.id, $0) })
        let leaders = Dictionary(session.tabs.compactMap { tab in tab.groupID.map { ($0, tab) } },
                                 uniquingKeysWith: { first, _ in first })
        let width = vertical ? 210 : horizontalTabWidth
        ForEach(session.tabs, id: \.self) { tab in
            let group = tab.groupID.flatMap { groups[$0] }
            if let group, leaders[group.id] === tab { groupChip(group, vertical: vertical) }
            if group?.collapsed != true || tab === browser {
                MacTabCell(session: session, tab: tab, vertical: vertical, width: width,
                           selected: tab === browser, previewable: canPreview(tab),
                           isPreviewTarget: readyHoverTab === tab,
                           onHover: { hovered, inside in
                               if inside, canPreview(hovered), NSEvent.pressedMouseButtons == 0 {
                                   if hoveredTab !== hovered { clearHoverPreview() }
                                   hoveredTab = hovered
                               } else if hoveredTab === hovered {
                                   clearHoverPreview()
                               }
                           },
                           onClearHover: { clearHoverPreview() },
                           onDisappearTab: { gone in if hoveredTab === gone { clearHoverPreview() } },
                           onGroup: { target in groupName = ""; groupingTab = target })
                    .equatable()
                    .id(ObjectIdentifier(tab))
            }
        }
        #else
        let groups = Dictionary(uniqueKeysWithValues: session.tabGroups.map { ($0.id, $0) })
        let leaders = Dictionary(session.tabs.compactMap { tab in tab.groupID.map { ($0, tab) } },
                                 uniquingKeysWith: { first, _ in first })
        ForEach(session.tabs, id: \.self) { tab in
            let group = tab.groupID.flatMap { groups[$0] }
            if let group, leaders[group.id] === tab { groupChip(group, vertical: vertical) }
            if group?.collapsed != true || tab === browser {
                tabChip(tab, vertical: vertical, width: vertical ? 210 : horizontalTabWidth).id(ObjectIdentifier(tab))
            }
        }
        #endif
    }

    private func groupChip(_ group: BrowserTabGroup, vertical: Bool) -> some View {
        Button { session.toggleGroup(group.id) } label: {
            HStack(spacing: 5) {
                Image(systemName: group.collapsed ? "chevron.right" : "chevron.down")
                TabTitle(title: group.name)
            }
            .font(.caption.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.13), in: .rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .frame(width: vertical ? nil : 100)
        .help(group.name)
        .accessibilityValue(group.collapsed ? L("Reduziert", "Collapsed") : L("Erweitert", "Expanded"))
        .contextMenu {
            Button(L("Umbenennen …", "Rename …")) { groupName = group.name; renamingGroup = group.id }
            Button(L("Gruppe auflösen", "Ungroup Tabs")) { session.ungroup(group.id) }
        }
    }

    #if os(macOS)
    // Only the old and new selection change on a tab switch. Each cell observes its own tab without copying ContentView.
    private struct MacTabCell: View, Equatable {
        let session: Session
        let tab: Browser
        let vertical: Bool
        let width: Double
        let selected: Bool
        let previewable: Bool
        let isPreviewTarget: Bool
        let onHover: (Browser, Bool) -> Void
        let onClearHover: () -> Void
        let onDisappearTab: (Browser) -> Void
        let onGroup: (Browser) -> Void
        @Environment(\.colorScheme) private var colorScheme
        @State private var hovering = false

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.tab === rhs.tab && lhs.vertical == rhs.vertical && lhs.width == rhs.width &&
                lhs.selected == rhs.selected && lhs.previewable == rhs.previewable &&
                lhs.isPreviewTarget == rhs.isPreviewTarget
        }

        var body: some View {
            let showsClose = vertical || selected || hovering
            let small = tab.isPinned && !vertical
            let tooltip = previewable ? "" : tab.label
            let spacing = !vertical && width < 96 ? 2.0 : 6.0
            HStack(spacing: spacing) {
                if small, tab.isPlaying || tab.isMuted {
                    Button { tab.setMuted(!tab.isMuted) } label: {
                        Image(systemName: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.caption)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(tooltip)
                } else if small {
                    Group {
                        if !tab.isPrivate, let icon = session.library.icon(for: tab.address) {
                            Image(browserImage: icon).resizable().scaledToFit().frame(width: 16, height: 16)
                        } else {
                            Text(tab.label.prefix(1).uppercased()).font(.callout.weight(.semibold))
                        }
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(tab.label)
                    .help(tooltip)
                } else {
                    if !tab.isPrivate, let icon = session.library.icon(for: tab.address) {
                        let dark = colorScheme == .dark && session.library.isDarkIcon(for: tab.address)
                        Image(browserImage: icon).resizable().scaledToFit().frame(width: 15, height: 15)
                            .padding(dark ? 1.5 : 0)
                            .background(dark ? Color.white.opacity(0.12) : .clear, in: .rect(cornerRadius: 4))
                    } else {
                        Image(systemName: tab.isPrivate ? "eye.slash" : tab.address == nil ? "shield.lefthalf.filled" : "globe")
                            .font(.caption)
                            .foregroundStyle(tab.isPrivate ? AnyShapeStyle(.purple) : AnyShapeStyle(.secondary))
                    }
                    if tab.isPlaying || tab.isMuted {
                        Button { tab.setMuted(!tab.isMuted) } label: {
                            Image(systemName: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.caption)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help(tab.isMuted ? L("Ton einschalten", "Unmute tab") : L("Tab stummschalten", "Mute tab"))
                    }
                    TabTitle(title: tab.label)
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(tooltip)
                    if !tab.isPinned && showsClose {
                        Button { session.close(tab) } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.bold))
                                .frame(width: 22, height: 22)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(L("„\(tab.label)“ schließen", "Close “\(tab.label)”"))
                        .help(L("Tab schließen", "Close tab"))
                    }
                }
            }
            .padding(.leading, small ? 0 : 7)
            .padding(.trailing, small ? 0 : 3)
            .frame(width: vertical ? nil : small ? 36 : width, height: vertical ? 32 : 30)
            .frame(maxWidth: vertical ? .infinity : nil)
            .background(selected ? Color.browserBackground : .clear, in: .rect(cornerRadius: 8))
            .overlay(alignment: .bottom) {
                if selected {
                    Capsule().fill(Color.accentColor).frame(width: 18, height: 2).padding(.bottom, 2)
                }
            }
            .contentShape(.rect)
            .onTapGesture {
                onClearHover()
                session.select(tab)
            }
            .overlay {
                TabMiddleClick { session.close(tab) }
                    .accessibilityHidden(true)
            }
            .anchorPreference(key: TabHoverAnchor.self, value: .bounds) {
                isPreviewTarget ? TabHoverAnchor.Placement(bounds: $0, vertical: vertical) : nil
            }
            .onDisappear { onDisappearTab(tab) }
            .draggable(tab.dragID.uuidString)
            .dropDestination(for: String.self) { items, _ in
                guard items.count == 1, let id = items.first.flatMap(UUID.init(uuidString:)) else { return false }
                if let draggedTab = session.tabs.first(where: { $0.dragID == id }) {
                    return session.moveTab(draggedTab, toward: tab)
                }
                for source in session.profile.openWindows where source !== session {
                    if let draggedTab = source.tabs.first(where: { $0.dragID == id }), source.canMoveToWindow(draggedTab) {
                        source.move(draggedTab, to: session)
                        _ = session.moveTab(draggedTab, toward: tab)
                        return true
                    }
                }
                return false
            }
            .contextMenu {
                Button(L("Neuer Tab rechts", "New Tab to the Right"), systemImage: "plus") {
                    session.newTab(isPrivate: tab.isPrivate, after: tab)
                    session.addressRequests += 1
                }
                if let address = BrowserLink.webURL(tab.address) {
                    Button(L("Adresse kopieren", "Copy Address"), systemImage: "link") {
                        copyToClipboard(address.absoluteString)
                    }
                    if !tab.isTemporaryPopup, !session.isProfileHidden {
                        Button(L("Bereinigten Seitenlink kopieren", "Copy Clean Page Link"), systemImage: "link.badge.plus") {
                            guard session.tabs.contains(tab), !tab.isTemporaryPopup, !session.isProfileHidden,
                                  tab.address == address, let clean = BrowserLink.cleanPageLink(address) else { return }
                            let copied = copyLocalLinkToClipboard(clean)
                            session.current?.show(copied ? L("Seitenlink kopiert", "Page link copied")
                                                         : L("Seitenlink konnte nicht kopiert werden", "Could not copy the page link"),
                                                  symbol: copied ? "link" : "exclamationmark.triangle")
                        }
                    }
                }
                let otherWindows = session.profile.otherWindows(excluding: session)
                if session.canMoveToWindow(tab), !otherWindows.isEmpty {
                    Menu(L("In anderes Fenster verschieben", "Move to Another Window"), systemImage: "macwindow.on.rectangle") {
                        ForEach(otherWindows, id: \.self) { window in
                            Button(window.windowName) { session.move(tab, to: window) }
                        }
                    }
                }
                if session.canGroup(tab) {
                    Menu(L("Tabgruppe", "Tab Group"), systemImage: "square.stack") {
                        Button(L("Neue Gruppe …", "New Group …")) { onGroup(tab) }
                        ForEach(session.tabGroups.filter { $0.id != tab.groupID }) { group in
                            Button(group.name) { session.assignGroup(group.id, to: [tab]) }
                        }
                        if tab.groupID != nil {
                            Button(L("Aus Gruppe entfernen", "Remove From Group")) { session.assignGroup(nil, to: [tab]) }
                        }
                    }
                }
                Divider()
                Button(L("Neu laden", "Reload"), systemImage: "arrow.clockwise") { tab.reload() }
                    .disabled(tab.address == nil)
                Button(L("Duplizieren", "Duplicate"), systemImage: "plus.square.on.square") {
                    if let url = tab.address { session.openInNewTab(url, from: tab) }
                }
                .disabled(tab.address == nil)
                Button(tab.isMuted ? L("Ton einschalten", "Unmute Tab") : L("Tab stummschalten", "Mute Tab"),
                       systemImage: tab.isMuted ? "speaker.wave.2" : "speaker.slash") { tab.setMuted(!tab.isMuted) }
                Button(tab.isPinned ? L("Tab loslösen", "Unpin Tab") : L("Tab anpinnen", "Pin Tab"),
                       systemImage: tab.isPinned ? "pin.slash" : "pin") { session.setPinned(tab, !tab.isPinned) }
                .disabled(!session.canPin(tab))
                if !selected {
                    Button(L("In geteilter Ansicht öffnen", "Open in Split View"), systemImage: "rectangle.split.2x1") { session.showSplit(with: tab) }
                }
                Divider()
                Button(L("Schließen", "Close"), systemImage: "xmark") { session.close(tab) }
                Button(L("Andere Tabs schließen", "Close Other Tabs")) {
                    session.tabs.filter { $0 !== tab && !$0.isPinned }.forEach(session.close)
                }
                .disabled(session.tabs.count < 2)
                Button(L("Tabs rechts schließen", "Close Tabs to the Right")) {
                    if let index = session.tabs.firstIndex(where: { $0 === tab }) { session.tabs[(index + 1)...].filter { !$0.isPinned }.forEach(session.close) }
                }
                .disabled(session.tabs.last === tab)
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { session.select(tab) }
            .onHover { inside in
                hovering = inside
                onHover(tab, inside)
            }
            .accessibilityActions {
                if !tab.isPinned && !showsClose {
                    Button(L("Tab schließen", "Close tab")) { session.close(tab) }
                }
            }
        }
    }
    #endif

    private func tabChip(_ tab: Browser, vertical: Bool = false, width: Double = 210,
                         isCurrent selected: Bool? = nil, previewable: Bool = false, showsClose: Bool = true) -> some View {
        let isCurrent = selected ?? (tab === session.current)
        let small = tab.isPinned && !vertical
        #if os(macOS)
        let tooltip = previewable ? "" : tab.label
        let spacing = !vertical && width < 96 ? 2.0 : 6.0
        #else
        let tooltip = tab.label
        let spacing = 6.0
        #endif
        return HStack(spacing: spacing) {
            if small, tab.isPlaying || tab.isMuted {
                Button { tab.setMuted(!tab.isMuted) } label: {
                    Image(systemName: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.caption)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(tooltip)
            } else if small {
                Group {
                    if !tab.isPrivate, let icon = session.library.icon(for: tab.address) {
                        Image(browserImage: icon).resizable().scaledToFit().frame(width: 16, height: 16)
                    } else {
                        Text(tab.label.prefix(1).uppercased()).font(.callout.weight(.semibold))
                    }
                }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(tab.label)
                    .help(tooltip)
            } else {
            if !tab.isPrivate, let icon = session.library.icon(for: tab.address) {
                let dark = colorScheme == .dark && session.library.isDarkIcon(for: tab.address)
                Image(browserImage: icon).resizable().scaledToFit().frame(width: 15, height: 15)
                    .padding(dark ? 1.5 : 0)
                    .background(dark ? Color.white.opacity(0.12) : .clear, in: .rect(cornerRadius: 4))
            } else {
                Image(systemName: tab.isPrivate ? "eye.slash" : tab.address == nil ? "shield.lefthalf.filled" : "globe")
                    .font(.caption)
                    .foregroundStyle(tab.isPrivate ? AnyShapeStyle(.purple) : AnyShapeStyle(.secondary))
            }
            if tab.isPlaying || tab.isMuted {
                Button { tab.setMuted(!tab.isMuted) } label: {
                    Image(systemName: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(tab.isMuted ? L("Ton einschalten", "Unmute tab") : L("Tab stummschalten", "Mute tab"))
            }
            TabTitle(title: tab.label)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(tooltip)
            if !tab.isPinned && showsClose { Button { session.close(tab) } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .frame(width: 22, height: 22)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(L("„\(tab.label)“ schließen", "Close “\(tab.label)”"))
            .help(L("Tab schließen", "Close tab")) }
            }
        }
        .padding(.leading, small ? 0 : isMac ? 7 : 12)
        .padding(.trailing, small ? 0 : isMac ? 3 : 6)
        .frame(width: vertical ? nil : small ? (isMac ? 36 : 40) : width, height: isMac ? (vertical ? 32 : 30) : 33)
        .frame(maxWidth: vertical ? .infinity : nil)
        .background(isCurrent ? Color.browserBackground : .clear, in: .rect(cornerRadius: 8))
        .overlay(alignment: .bottom) {
            if isCurrent {
                Capsule().fill(Color.accentColor).frame(width: 18, height: 2).padding(.bottom, 2)
            }
        }
        .contentShape(.rect)
        .onTapGesture {
            #if os(macOS)
            clearHoverPreview()
            #endif
            session.select(tab)
        }
        #if os(macOS)
        .overlay {
            TabMiddleClick { session.close(tab) }
                .accessibilityHidden(true)
        }
        .anchorPreference(key: TabHoverAnchor.self, value: .bounds) {
            readyHoverTab === tab ? TabHoverAnchor.Placement(bounds: $0, vertical: vertical) : nil
        }
        .onDisappear { if hoveredTab === tab { clearHoverPreview() } }
        #endif
        .draggable(tab.dragID.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard items.count == 1, let id = items.first.flatMap(UUID.init(uuidString:)) else { return false }
            if let draggedTab = session.tabs.first(where: { $0.dragID == id }) {
                return session.moveTab(draggedTab, toward: tab)
            }
            #if os(macOS)
            for source in session.profile.openWindows where source !== session {
                if let draggedTab = source.tabs.first(where: { $0.dragID == id }), source.canMoveToWindow(draggedTab) {
                    source.move(draggedTab, to: session)
                    _ = session.moveTab(draggedTab, toward: tab)
                    return true
                }
            }
            #endif
            return false
        }
        .contextMenu {
            Button(L("Neuer Tab rechts", "New Tab to the Right"), systemImage: "plus") {
                session.newTab(isPrivate: tab.isPrivate, after: tab)
                #if os(macOS)
                session.addressRequests += 1
                #else
                editing = true
                #endif
            }
            if let address = BrowserLink.webURL(tab.address) {
                Button(L("Adresse kopieren", "Copy Address"), systemImage: "link") {
                    copyToClipboard(address.absoluteString)
                }
                if !tab.isTemporaryPopup, !session.isProfileHidden {
                    Button(L("Bereinigten Seitenlink kopieren", "Copy Clean Page Link"), systemImage: "link.badge.plus") {
                        guard session.tabs.contains(tab), !tab.isTemporaryPopup, !session.isProfileHidden,
                              tab.address == address, let clean = BrowserLink.cleanPageLink(address) else { return }
                        let copied = copyLocalLinkToClipboard(clean)
                        session.current?.show(copied ? L("Seitenlink kopiert", "Page link copied")
                                                     : L("Seitenlink konnte nicht kopiert werden", "Could not copy the page link"),
                                              symbol: copied ? "link" : "exclamationmark.triangle")
                    }
                }
            }
            #if os(macOS)
            let otherWindows = session.profile.otherWindows(excluding: session)
            if session.canMoveToWindow(tab), !otherWindows.isEmpty {
                Menu(L("In anderes Fenster verschieben", "Move to Another Window"), systemImage: "macwindow.on.rectangle") {
                    ForEach(otherWindows, id: \.self) { window in
                        Button(window.windowName) { session.move(tab, to: window) }
                    }
                }
            }
            #endif
            if session.canGroup(tab) {
                Menu(L("Tabgruppe", "Tab Group"), systemImage: "square.stack") {
                    Button(L("Neue Gruppe …", "New Group …")) { groupName = ""; groupingTab = tab }
                    ForEach(session.tabGroups.filter { $0.id != tab.groupID }) { group in
                        Button(group.name) { session.assignGroup(group.id, to: [tab]) }
                    }
                    if tab.groupID != nil {
                        Button(L("Aus Gruppe entfernen", "Remove From Group")) { session.assignGroup(nil, to: [tab]) }
                    }
                }
            }
            Divider()
            Button(L("Neu laden", "Reload"), systemImage: "arrow.clockwise") { tab.reload() }
                .disabled(tab.address == nil)
            Button(L("Duplizieren", "Duplicate"), systemImage: "plus.square.on.square") {
                if let url = tab.address { session.openInNewTab(url, from: tab) }
            }
            .disabled(tab.address == nil)
            Button(tab.isMuted ? L("Ton einschalten", "Unmute Tab") : L("Tab stummschalten", "Mute Tab"),
                   systemImage: tab.isMuted ? "speaker.wave.2" : "speaker.slash") { tab.setMuted(!tab.isMuted) }
            Button(tab.isPinned ? L("Tab loslösen", "Unpin Tab") : L("Tab anpinnen", "Pin Tab"),
                   systemImage: tab.isPinned ? "pin.slash" : "pin") { session.setPinned(tab, !tab.isPinned) }
            .disabled(!session.canPin(tab))
            #if os(iOS)
            Button(tab.keepsAwake ? L("Tab wieder einschlafen lassen", "Allow Tab to Sleep") : L("Tab wach halten", "Keep Tab Awake"),
                   systemImage: tab.keepsAwake ? "bolt.slash" : "bolt") { tab.keepsAwake.toggle() }
            #endif
            if !isCurrent && session.allowsSplitView {
                Button(L("In geteilter Ansicht öffnen", "Open in Split View"), systemImage: "rectangle.split.2x1") { session.showSplit(with: tab) }
            }
            Divider()
            Button(L("Schließen", "Close"), systemImage: "xmark") { session.close(tab) }
            Button(L("Andere Tabs schließen", "Close Other Tabs")) {
                session.tabs.filter { $0 !== tab && !$0.isPinned }.forEach(session.close)
            }
            .disabled(session.tabs.count < 2)
            Button(L("Tabs rechts schließen", "Close Tabs to the Right")) {
                if let index = session.tabs.firstIndex(where: { $0 === tab }) { session.tabs[(index + 1)...].filter { !$0.isPinned }.forEach(session.close) }
            }
            .disabled(session.tabs.last === tab)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { session.select(tab) }
    }

    private func openNewTab() {
        session.newTab()
        #if os(macOS)
        session.addressRequests += 1
        #else
        editing = true
        #endif
    }

    private var bar: some View {
        HStack(spacing: 4) {
            #if os(iOS)
            if horizontalSizeClass == .regular {
                historyButton(backward: true)
                historyButton(backward: false)
            }
            #endif
            addressField
            if editing {
                Button(L("Abbrechen", "Cancel")) { editing = false }
                    .padding(.horizontal, 8)
            } else {
                #if os(iOS)
                if horizontalSizeClass == .regular {
                    if browser.hasVideo && session.floatsVideo {
                        icon(L("Bild-in-Bild", "Picture in Picture"), "pip.enter") { browser.toggleFloat() }
                    }
                    activeDownloadsButton
                    extensionsMenu
                    tabsButton
                    Menu { phoneMenu } label: {
                        Label(L("Menü", "Menu"), systemImage: "ellipsis").iconFrame()
                    }
                } else {
                    tabsButton
                }
                #else
                tabsButton
                #endif
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var tabsButton: some View {
        Button {
            browser.capturePreview()
            showsTabs = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.on.square")
                Text(session.tabs.count, format: .number)
                    .font(.caption.weight(.semibold).monospacedDigit())
            }
            .padding(.horizontal, 6)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        }
        .accessibilityLabel(L("Tabübersicht", "Tab overview"))
        .accessibilityValue(L("\(session.tabs.count) offen", "\(session.tabs.count) open"))
    }

    private func focusNewTab() {
        guard focusesNewTab else { return }
        focusesNewTab = false
        editing = true
    }

    private var addressField: some View {
        HStack(spacing: 6) {
            let origin = editing ? nil : WebsiteOrigin(browser.address)
            let insecure = origin?.usesHTTPS == false || (origin != nil && !browser.hasOnlySecureContent)
            let symbol = browser.isPrivate ? "eye.slash" : origin == nil ? "magnifyingglass" : insecure ? "lock.slash" : "globe"
            if origin != nil {
                Button {
                    #if os(macOS)
                    showsProtection = false
                    session.showsDownloads = false
                    #endif
                    siteConnection = browser.siteConnectionDetails()
                } label: {
                    Image(systemName: symbol)
                        .font(.subheadline)
                        .frame(width: isMac ? 24 : 44, height: isMac ? 30 : 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(browser.isPrivate ? Color.purple : insecure ? Color.orange : Color.secondary)
                .accessibilityLabel(L("Verbindungsdetails", "Connection Details"))
                .accessibilityValue(insecure ? L("Nicht sicher", "Not secure") : "")
                .help(L("Verbindungsdetails", "Connection Details"))
            } else {
                Image(systemName: symbol)
                    .font(.subheadline)
                    .foregroundStyle(browser.isPrivate ? Color.purple : Color.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
            }
            if browser.isPrivate {
                Text(L("Privat", "Private"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.purple)
                    .accessibilityHidden(true)
            }
            Group {
                #if os(macOS)
                MacAddressField(session: session, tab: browser, request: session.addressRequests,
                                focus: addressFocus, text: $address, editing: $editing,
                                completion: addressCompletion?.display == address ? addressCompletion?.query : nil)
                    .frame(maxWidth: .infinity)
                #else
                TextField(L("Adresse oder Suche", "Address or search"), text: $address)
                #endif
            }
                #if os(iOS)
                .focused($editing)
                #endif
                .accessibilityLabel(browser.isPrivate ? L("Privat: Adresse oder Suche", "Private: address or search") : L("Adresse oder Suche", "Address or search"))
                .browserInputWithoutCapitalization()
                #if os(iOS)
                .keyboardType(.webSearch)
                #endif
                .autocorrectionDisabled()
                .submitLabel(.go)
                #if os(macOS)
                .onChange(of: address) { old, new in completeAddress(after: old, typed: new) }
                #else
                .onSubmit { submitAddress() }
                #endif
            if !editing, session.passwords.has(browser.address) {
                PasswordButton(browser: browser, passwords: session.passwords)
            }
            if editing {
                if !address.isEmpty {
                    small(L("Eingabe leeren", "Clear text"), "xmark.circle.fill") { address = "" }
                }
            } else if isMac {
                #if os(macOS)
                if browser.hasCommittedPage {
                    Button(action: showReader) {
                        Label(L("Lesemodus", "Reader Mode"), systemImage: "doc.plaintext")
                            .labelStyle(.iconOnly)
                            .frame(width: 28, height: 30)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(L("Lesemodus (⌥⌘R)", "Reader Mode (⌥⌘R)"))
                }
                #endif
                if browser.address != nil {
                    let marked = session.library.isBookmarked(browser.address)
                    Button(action: toggleBookmark) {
                        Label(marked ? L("Lesezeichen entfernen", "Remove bookmark") : L("Lesezeichen hinzufügen", "Add bookmark"),
                              systemImage: marked ? "star.fill" : "star")
                            .labelStyle(.iconOnly)
                            .frame(width: 28, height: 30)
                            .contentShape(.rect)
                    }
                    #if os(macOS)
                    .buttonStyle(.plain)
                    #endif
                    .tint(marked ? .accentColor : .secondary)
                    .help(marked ? L("Lesezeichen entfernen", "Remove bookmark") : L("Lesezeichen hinzufügen", "Add bookmark"))
                }
                // Like the shield in desktop browsers: what the protection does on this site.
                if browser.address != nil {
                    #if os(macOS)
                    Button {
                        if !showsProtection {
                            siteConnection = nil
                            session.showsDownloads = false
                        }
                        showsProtection.toggle()
                    } label: {
                        Label(L("Schutz auf dieser Seite", "Protection on this site"), systemImage: "shield.lefthalf.filled")
                            .labelStyle(.iconOnly)
                            .frame(width: 32, height: 30)
                            .blockedBadge(browser.protectionLog.count)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(protectionSummary)
                    .help(L("Schutz auf dieser Seite", "Protection on this site"))
                    .tint(browser.filteringAllowed ? .accentColor : .secondary)
                    .popover(isPresented: $showsProtection, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(browser.address?.host ?? "").font(.headline).lineLimit(1)
                            Toggle(L("Werbe- und Trackerschutz", "Ads and Tracker Protection"), isOn: Bindable(browser).filteringAllowed)
                                .toggleStyle(.switch)
                                .disabled(!browser.canChangeSiteFiltering)
                            Text(protectionSummary).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            Divider()
                            Menu(L("Website-Optionen", "Site Options")) { siteSettings }
                            Button(L("Website-Ausnahmen …", "Website Exceptions …")) {
                                showsProtection = false
                                session.settingsPane = .websites
                                openSettings()
                            }
                        }
                        .padding(16)
                        .frame(width: 290)
                    }
                    #endif
                }
            } else {
                #if os(iOS)
                if horizontalSizeClass == .regular {
                    if browser.hasCommittedPage {
                        small(L("Lesemodus", "Reader Mode"), "doc.plaintext", action: showReader)
                    }
                    if browser.address != nil {
                        let marked = session.library.isBookmarked(browser.address)
                        Button(action: toggleBookmark) {
                            Label(marked ? L("Lesezeichen entfernen", "Remove bookmark") : L("Lesezeichen hinzufügen", "Add bookmark"),
                                  systemImage: marked ? "star.fill" : "star")
                                .labelStyle(.iconOnly)
                                .frame(width: 44, height: 44)
                                .contentShape(.rect)
                        }
                        .tint(marked ? .accentColor : .secondary)
                        mobileProtectionButton
                    }
                }
                #endif
                if browser.isLoading {
                    small(L("Laden abbrechen", "Stop loading"), "xmark") { browser.webView.stopLoading() }
                } else if browser.address != nil {
                    small(L("Neu laden", "Reload"), "arrow.clockwise") { browser.reload() }
                }
            }
        }
        .padding(.leading, 12)
        #if os(macOS)
        .padding(.trailing, 4)
        #endif
        .frame(minHeight: isMac ? 30 : 44)
        #if os(macOS)
        .background(Color.browserControlFill, in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    browser.isPrivate ? Color.purple.opacity(editing ? 0.9 : 0.55)
                        : (editing ? Color.accentColor : Color.browserSeparator.opacity(0.5)),
                    lineWidth: editing ? 2 : 1
                )
                .allowsHitTesting(false)
        }
        #else
        // Purple marks a private tab, as in other browsers.
        .background(browser.isPrivate ? AnyShapeStyle(Color.purple.opacity(0.14)) : AnyShapeStyle(Color.browserControlFill),
                    in: .rect(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    browser.isPrivate ? Color.purple.opacity(editing ? 0.85 : 0.45)
                        : (editing ? Color.accentColor : Color.browserSeparator.opacity(0.5)),
                    lineWidth: editing ? 1.5 : 0.5
                )
                .allowsHitTesting(false)
        }
        #endif
        .popover(item: $siteConnection, arrowEdge: .bottom) { SiteConnectionView(connection: $0) }
    }

    private func noticeRow(_ notice: Notice) -> some View {
        HStack {
            Label(notice.text, systemImage: notice.symbol)
                .lineLimit(2)
            Spacer()
            if let failure = notice.failedConnection, let details = browser.failedSiteConnectionDetails(failure) {
                Button(L("Details", "Details")) { siteConnection = details }
                    .accessibilityLabel(L("Verbindungsdetails", "Connection Details"))
                    .fontWeight(.semibold)
            } else if let action = notice.action {
                Button(action.title) { action.run() }
                    .fontWeight(.semibold)
            } else if let url = notice.url {
                Button(L("Öffnen", "Open"), systemImage: "arrow.up.right") { browser.open(url) }
                    .fontWeight(.semibold)
            }
        }
        .font(.footnote)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(reduceTransparency ? AnyShapeStyle(Color.browserSecondaryBackground) : AnyShapeStyle(.regularMaterial))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func icon(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol).iconFrame() }
            #if os(macOS)
            .buttonStyle(MacChromeButtonStyle())
            #endif
            .help(title)
    }

    private func historyButton(backward: Bool) -> some View {
        let tab = browser
        let enabled = backward ? tab.canGoBack : tab.canGoForward
        return icon(backward ? L("Zurück", "Back") : L("Vorwärts", "Forward"),
                    backward ? "chevron.backward" : "chevron.forward") {
            if backward { tab.goBack() } else { tab.webView.goForward() }
        }
        .disabled(!enabled)
        .contextMenu {
            if enabled {
                let list = backward ? Array(tab.webView.backForwardList.backList.reversed()) : tab.webView.backForwardList.forwardList
                ForEach(Array(list.prefix(12)), id: \.self) { item in
                    Button(item.title ?? item.url.host ?? item.url.absoluteString) { tab.webView?.go(to: item) }
                }
            }
        }
    }

    private func small(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(width: isMac ? 30 : 44, height: isMac ? 30 : 44)
                .contentShape(.rect)
        }
        #if os(macOS)
        .buttonStyle(MacChromeButtonStyle())
        #endif
        .tint(.secondary)
        .help(title)
    }
}

#if os(macOS)
private struct TabMiddleClick: NSViewRepresentable {
    let close: () -> Void

    func makeNSView(context: Context) -> MiddleClickView { MiddleClickView() }

    func updateNSView(_ view: MiddleClickView, context: Context) { view.close = close }

    final class MiddleClickView: NSView {
        var close: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard NSApp.currentEvent?.type == .otherMouseDown, NSApp.currentEvent?.buttonNumber == 2 else { return nil }
            return super.hitTest(point)
        }

        override func otherMouseDown(with event: NSEvent) {}

        override func otherMouseUp(with event: NSEvent) {
            if event.buttonNumber == 2, bounds.contains(convert(event.locationInWindow, from: nil)) { close?() }
        }
    }
}

struct MacChromeButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary.opacity(0.6))
            .background(hovering && isEnabled ? Color.primary.opacity(configuration.isPressed ? 0.13 : 0.07) : .clear,
                        in: .rect(cornerRadius: 6))
            .onHover { hovering = $0 }
    }
}
#endif

private extension View {
    /// The count of native browser policy decisions on the current page.
    func blockedBadge(_ count: Int) -> some View {
        overlay(alignment: .topTrailing) {
            if count > 0 {
                Text(count > 99 ? "99+" : "\(count)")
                    .font(.system(size: 9, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 3)
                    .background(.red, in: .capsule)
                    .accessibilityHidden(true)
            }
        }
    }

    /// The title stays for VoiceOver.
    func iconFrame() -> some View {
        labelStyle(.iconOnly)
            #if os(macOS)
            .frame(width: ContentView.chromeButtonSize, height: ContentView.chromeButtonSize)
            #else
            .frame(width: 44, height: 44)
            #endif
            .contentShape(.rect)
    }
}

/// The licences of the app and everything it bundles or downloads, from `Resources/licenses.txt` (shared with Android).
private struct LicensesView: View {
    @Environment(\.dismiss) private var dismiss
    private let text = Bundle.main.url(forResource: "licenses", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(.footnote)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(L("Lizenzen", "Licenses"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("Fertig", "Done")) { dismiss() } }
            }
        }
    }
}

#if os(macOS)
private struct MacAddressField: NSViewRepresentable {
    let session: Session
    let tab: Browser
    let request: Int
    let focus: Focus
    @Binding var text: String
    @Binding var editing: Bool
    let completion: String?

    @MainActor final class Focus {
        weak var field: NSTextField?
        weak var pending: Browser?
        var handled = 0

        func apply(_ request: Int, in session: Session, to tab: Browser) {
            guard session.addressRequests == request, session.current === tab, !session.isProfileHidden,
                  let field, let window = field.window, window === session.nativeWindow, window.isKeyWindow,
                  window.attachedSheet == nil, window.makeFirstResponder(field) else { return }
            handled = request
            field.currentEditor()?.selectAll(nil)
        }
    }

    final class Field: NSTextField, NSTextFieldDelegate {
        var owner: MacAddressField?

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            owner?.editing = true
            return true
        }

        func controlTextDidChange(_ notification: Notification) {
            owner?.text = stringValue
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            owner?.editing = false
        }
    }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.placeholderString = L("Adresse oder Suche", "Address or search")
        field.delegate = field
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        field.owner = self
        focus.field = field
        if field.stringValue != text {
            field.stringValue = text
            if let completion, let editor = field.currentEditor() as? NSTextView {
                let start = completion.utf16.count
                editor.setSelectedRange(NSRange(location: start, length: text.utf16.count - start))
            }
        }
        guard request != focus.handled else { return }
        focus.pending = tab
        // Wait until AppKit has detached the previous page before moving the insertion point.
        DispatchQueue.main.async {
            guard request != focus.handled, focus.pending === tab else { return }
            focus.apply(request, in: session, to: tab)
        }
    }

    static func dismantleNSView(_ field: Field, coordinator: ()) {
        field.owner = nil
    }
}

private struct WebViewHost: NSViewRepresentable {
    let webView: WKWebView
    var isHidden = false
    var session: Session? = nil
    var onShow: ((WKWebView) -> Void)? = nil

    func makeNSView(context: Context) -> Host { Host() }

    func updateNSView(_ host: Host, context: Context) {
        host.onShow = onShow
        host.bind(session: session)
        host.show(webView, hidden: isHidden)
    }

    static func dismantleNSView(_ host: Host, coordinator: ()) {
        host.onShow = nil
        host.page = nil
        host.unbindSession()
        for view in host.subviews {
            view.isHidden = false
            view.removeFromSuperview()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Host, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class Host: NSView {
        weak var page: WKWebView?
        private weak var boundSession: Session?
        var onShow: ((WKWebView) -> Void)?
        private var hidesAll = false

        func bind(session: Session?) {
            guard boundSession !== session else { return }
            unbindSession()
            boundSession = session
            session?.attachRegularWebView = { [weak self] view in
                self?.show(view, hidden: false)
            }
        }

        func unbindSession() {
            boundSession?.attachRegularWebView = nil
            boundSession = nil
        }

        func show(_ webView: WKWebView, hidden: Bool = false) {
            page = webView
            hidesAll = hidden
            attach()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        private func attach() {
            guard let window else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            if hidesAll {
                if let responder = window.firstResponder as? NSView, responder.isDescendant(of: self) {
                    window.makeFirstResponder(nil)
                }
                for view in subviews where !view.isHidden { view.isHidden = true }
                return
            }
            guard let page else { return }
            if page.superview !== self {
                page.autoresizingMask = [.width, .height]
                page.frame = bounds
                page.isHidden = false
                addSubview(page)
            } else {
                if page.frame != bounds { page.frame = bounds }
                if page.isHidden { page.isHidden = false }
            }
            onShow?(page)
            if let responder = window.firstResponder as? NSView, responder.isDescendant(of: self),
               responder !== page, !responder.isDescendant(of: page) {
                window.makeFirstResponder(nil)
            }
            for view in subviews where view !== page && !view.isHidden {
                view.isHidden = true
            }
        }
    }
}
#else
private struct SafariSignInView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

private struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView
    var isHidden = false
    var session: Session? = nil

    func makeUIView(context: Context) -> Host { Host() }

    func updateUIView(_ host: Host, context: Context) {
        host.bind(session: session)
        host.show(webView, hidden: isHidden)
    }

    static func dismantleUIView(_ host: Host, coordinator: ()) {
        host.page = nil
        host.unbindSession()
        for view in host.subviews {
            view.isHidden = false
            view.removeFromSuperview()
        }
    }

    final class Host: UIView {
        weak var page: WKWebView?
        private weak var boundSession: Session?
        private var hidesAll = false

        func bind(session: Session?) {
            guard boundSession !== session else { return }
            unbindSession()
            boundSession = session
            session?.attachRegularWebView = { [weak self] view in
                self?.show(view, hidden: false)
            }
        }

        func unbindSession() {
            boundSession?.attachRegularWebView = nil
            boundSession = nil
        }

        func show(_ webView: WKWebView, hidden: Bool = false) {
            page = webView
            hidesAll = hidden
            attach()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let page, page.superview === self, page.frame != bounds {
                page.frame = bounds
            }
        }

        private func attach() {
            guard window != nil else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            if hidesAll {
                for view in subviews where !view.isHidden { view.isHidden = true }
                return
            }
            guard let page else { return }
            if page.superview !== self {
                page.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                page.frame = bounds
                page.isHidden = false
                addSubview(page)
            } else {
                if page.frame != bounds { page.frame = bounds }
                if page.isHidden { page.isHidden = false }
            }
            for view in subviews where view !== page && !view.isHidden {
                view.isHidden = true
            }
        }
    }
}
#endif
