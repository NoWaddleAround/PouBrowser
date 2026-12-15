import WebKit

/// Breaks the strong reference `WKUserContentController.add(_:name:)` keeps on its message handler.
final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: Browser?
    init(_ target: Browser? = nil) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            guard let target, target.webView === message.webView else { return }
            target.received(message)
        }
    }
}

/// What all tabs share: the blocker, the log, the JavaScript switches and the list of tabs itself.
@MainActor @Observable
final class Session: NSObject {
    let blocker = Blocker.shared
    let profile: BrowserProfile
    let windowID: UUID?
    var defaults: UserDefaults { profile.defaults }
    private var windowSuffix: String { windowID.map { ".window." + $0.uuidString } ?? "" }
    private(set) var tabs = [Browser]()
    private(set) var current: Browser!
    private(set) var hasRegularTab = true
    var hasVisibleRegularTab: Bool { hasRegularTab }
    private func refreshRegularTabFlag() {
        let next = !isProfileHidden && current?.isPrivate == false && current?.isTemporaryPopup == false
        if hasRegularTab != next { hasRegularTab = next }
    }
    var closedTabs: [ClosedTab] {
        #if os(macOS)
        guard hasVisibleRegularTab else { return [] }
        #else
        guard current?.isPrivate == false, !isProfileHidden else { return [] }
        #endif
        return profile.closedTabs.entries.filter(canReopen)
    }
    private(set) var isProfileHidden = false
    private(set) var thirdPartyCookieExceptions: Set<String>
    private(set) var tabGroups: [BrowserTabGroup]
    /// Tabs in the order they were last looked at. Only the first few keep a live page: on an
    /// iPhone 13 every open page costs memory, and iOS ends pages and the app when it runs short.
    @ObservationIgnored private var recent = [Browser]()
    #if os(macOS)
    private static let awake = 12   // a Mac has the memory
    var showsProfiles = false
    @ObservationIgnored weak var nativeWindow: NSWindow?
    @ObservationIgnored var attachRegularWebView: ((WKWebView) -> Void)?
    @ObservationIgnored var tabTiming: (tab: ObjectIdentifier, event: String, start: TimeInterval)?
    @ObservationIgnored var suggestionTiming: TimeInterval?
    @ObservationIgnored private var memoryPressureSource: DispatchSourceMemoryPressure?
    @ObservationIgnored private var spareWebView: (webView: WKWebView, controller: WKUserContentController, handler: WeakMessageHandler)?
    @ObservationIgnored private var spareTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSave: DispatchWorkItem?
    var windowNumber: Int?
    var readerRequests = 0
    var pinsStayOnDomain: Bool {
        didSet { defaults.set(pinsStayOnDomain, forKey: "pinsStayOnDomain") }
    }
    var settingsPane: MacBrowserSettings.Pane = .general
    enum StartupMode: String { case previous, startPage, address }
    var startupMode: StartupMode {
        didSet { defaults.set(startupMode.rawValue, forKey: "startupMode") }
    }
    var startupAddress: String {
        didSet { defaults.set(startupAddress, forKey: "startupAddress") }
    }
    var youtubeAutoplay: Bool {
        didSet {
            defaults.set(youtubeAutoplay, forKey: "youtubeAutoplay")
            for tab in tabs where Browser.isDesktopYouTube(tab.address) { tab.refreshPlaybackPreference() }
        }
    }
    #else
    private static let awake = 3
    var safariSignIn: URL?
    private(set) var externalNavigationRevision = UUID()
    var closesInactiveTabs: Int {
        didSet { defaults.set(closesInactiveTabs, forKey: "closesInactiveTabs") }
    }
    #endif

    /// Sites where the user switched JavaScript off. No script means no popup, but many pages then show less.
    private(set) var scriptlessSites: Set<String>

    /// Sites where the user switched the ad blocker off, because the site refuses to work with one
    /// (proxer.me). Popups and forced redirects stay blocked there.
    private(set) var unfilteredSites: Set<String>

    /// Sites where the user asked for the desktop edition (useful for YouTube background playback or desktop layouts).
    private(set) var desktopSites: Set<String>

    /// Repaints web pages in dark colours with the Dark Reader library. Tabs take the change when they
    /// load next, so hidden ones are put to sleep and the one in front reloads.
    var darkPages: Bool {
        didSet {
            defaults.set(darkPages, forKey: "darkPages")
            log("DUNKLE SEITEN \(darkPages ? "an" : "aus")")
            #if os(macOS)
            discardSpareWebView()
            #endif
            for tab in tabs where tab !== current { tab.sleep() }
            current?.reload()
        }
    }

    /// On: videos may float (picture-in-picture) and do so when the app is left. Off: no video ever
    /// floats, only its sound goes on. Each tab picks the change up when it is next in front.
    /// DuckDuckGo's autoconsent answers cookie banners with "reject" (`Resources/autoconsent.js`).
    var rejectsCookies: Bool {
        didSet {
            defaults.set(rejectsCookies, forKey: "rejectsCookies")
            log("COOKIE-BANNER ABLEHNEN \(rejectsCookies ? "an" : "aus")")
            #if os(macOS)
            discardSpareWebView()
            #endif
            current?.reload()
        }
    }
    /// Pages load over HTTPS; WebKit warns before falling back to HTTP. Local addresses are exempt.
    var httpsOnly: Bool {
        get { profile.httpsOnly }
        set {
            guard profile.httpsOnly != newValue else { return }
            profile.httpsOnly = newValue
            log("NUR HTTPS \(newValue ? "an" : "aus")")
        }
    }
    /// Sites whose cookie banner was answered this app session: the notice shows once per site.
    var cookieSites: Set<String> = []
    /// Sites the user opened over plain HTTP from the HTTPS warning page, until the app quits.
    var httpHosts: Set<String> = []

    var floatsVideo: Bool {
        didSet {
            defaults.set(floatsVideo, forKey: "floatsVideo")
            log("BILD-IN-BILD \(floatsVideo ? "an" : "aus")")
            current?.activate()
        }
    }

    /// What pages tried and what the guard decided, kept in the background so a popup that gets through
    /// can be traced afterwards. Shared from the menu; "Alles löschen" removes it.
    var logFile: URL { profile.folder.appending(path: "Ruhe-Protokoll" + windowSuffix + ".txt") }
    private static let timestampFormatter = ISO8601DateFormatter()
    @ObservationIgnored private var logLines = [String]()
    @ObservationIgnored private var logFlushTask: Task<Void, Never>?
    /// Bookmarks and history.
    var library: Library { profile.library }
    /// Page zoom per site (1 = 100 %).
    private(set) var zooms: [String: Double]
    /// Sites that never load: pages, popups, redirects, frames and everything embedded from them.
    var blockedSites: Set<String> { profile.id == nil ? blocker.blockedSites : profile.blockedSites }
    /// A long-pressed video or audio file waiting for the user's choice, and a finished download for the share sheet.
    var mediaOffer: MediaOffer?
    var sharedFile: SharedFile?
    @ObservationIgnored lazy var privateDownloads = DownloadList(folder: Browser.downloadFolder(profileID: profile.id))
    var downloads: DownloadList { current?.isPrivate == true ? privateDownloads : profile.downloads }
    var downloadDataStore: WKWebsiteDataStore? { current?.isPrivate == true ? privateStore : profile.websiteDataStore }
    var showsDownloads = false
    var showsTabSearch = false
    var showsLibrary = false
    /// Mac: no bars until the pointer touches the top edge (Zen's compact mode).
    var compact: Bool {
        didSet { defaults.set(compact, forKey: "compact") }
    }
    /// Mac: the tabs in a column on the left instead of a strip on top.
    var verticalTabs: Bool {
        didSet { defaults.set(verticalTabs, forKey: "verticalTabs") }
    }
    /// Mac split view: two tabs side by side, left and right. Empty when off.
    var split: [Browser] = [] {
        didSet {
            #if os(macOS)
            for pane in oldValue where pane !== current && !split.contains(where: { $0 === pane }) {
                pane.dismissMacContextMenu()
            }
            #endif
        }
    }
    var splitRatio = 0.5
    /// The page an ⌥-click previews over the tab, until it is closed or kept as a tab.
    var glance: Browser?
    /// All private tabs share one store, as in Chrome's incognito window: gone with the last private tab.
    @ObservationIgnored private var privateStore: WKWebsiteDataStore?
    /// Where the library sheet opens: the menu's "Gesamtverlauf" (⌘Y) and "HTML-Datei …" want more than bookmarks.
    @ObservationIgnored var libraryPage = LibraryView.Page.bookmarks
    func openLibrary(_ page: LibraryView.Page) {
        #if os(macOS)
        guard page != .history || hasVisibleRegularTab else { return }
        #endif
        libraryPage = page
        showsLibrary = true
    }

    /// Counts requests to put the cursor in the address field (⌘L, ⌘T from the menu).
    var addressRequests = 0
    /// The page source the user asked to see.
    var viewedSource: PageSource?
    /// Mac: the bookmarks under the address field (⌘⇧B), as in Chrome.
    var showsBookmarksBar: Bool {
        didSet { defaults.set(showsBookmarksBar, forKey: "showsBookmarksBar") }
    }
    var passwords: Passwords { profile.passwords }
    var sync: Sync { profile.sync }
    /// A sign-in a page just sent, waiting for "Passwort speichern?".
    var passwordOffer: Credential?
    private(set) var passwordInteractionRevision = UUID()

    func endPasswordInteraction() {
        if passwordOffer != nil { passwordOffer = nil }
        passwordInteractionRevision = UUID()
        current?.clearNavigationActivation()
    }

    var acceptsPasswordInteraction: Bool {
        guard !isProfileHidden else { return false }
        #if os(macOS)
        guard let nativeWindow else { return false }
        return nativeWindow.isKeyWindow || nativeWindow.attachedSheet?.isKeyWindow == true
        #else
        return true
        #endif
    }
    /// The open part of the developer tools, nil while they are closed.
    var devTools: DevPane?
    /// Sites whose data is deleted when their last tab closes.
    private(set) var forgetSites: Set<String>
    /// Elements the user hid ("Element ausblenden"), as CSS selectors per site.
    private(set) var hiddenElements: [String: [String]]
    /// Web extensions the user added; every tab's web view gets their controller.
    var extensions: Extensions { profile.extensions }

    init(profileID: UUID? = nil, windowID: UUID? = nil) {
        let profile = BrowserProfile.profile(profileID)
        let defaults = profile.defaults
        self.profile = profile
        self.windowID = windowID
        thirdPartyCookieExceptions = Set(defaults.stringArray(forKey: "thirdPartyCookieExceptions") ?? [])
        let suffix = windowID.map { ".window." + $0.uuidString } ?? ""
        tabGroups = defaults.data(forKey: "tabGroups" + suffix)
            .flatMap { try? JSONDecoder().decode([BrowserTabGroup].self, from: $0) } ?? []
        #if os(macOS)
        startupMode = defaults.string(forKey: "startupMode").flatMap(StartupMode.init(rawValue:))
            ?? (defaults.object(forKey: "restoresTabs") as? Bool == false ? .startPage : .previous)
        startupAddress = defaults.string(forKey: "startupAddress") ?? ""
        youtubeAutoplay = defaults.object(forKey: "youtubeAutoplay") as? Bool ?? true
        pinsStayOnDomain = defaults.object(forKey: "pinsStayOnDomain") as? Bool ?? true
        #else
        closesInactiveTabs = defaults.integer(forKey: "closesInactiveTabs")
        #endif
        scriptlessSites = Set(defaults.stringArray(forKey: "scriptlessSites") ?? [])
        unfilteredSites = Set(defaults.stringArray(forKey: "unfilteredSites") ?? [])
        desktopSites = Set(defaults.stringArray(forKey: "desktopSites") ?? [])
        darkPages = defaults.bool(forKey: "darkPages")
        rejectsCookies = defaults.object(forKey: "rejectsCookies") as? Bool ?? true
        floatsVideo = defaults.object(forKey: "floatsVideo") as? Bool ?? true
        zooms = defaults.dictionary(forKey: "pageZoom") as? [String: Double] ?? [:]
        compact = defaults.bool(forKey: "compact")
        verticalTabs = defaults.bool(forKey: "verticalTabs")
        showsBookmarksBar = defaults.object(forKey: "showsBookmarksBar") as? Bool ?? true
        forgetSites = Set(defaults.stringArray(forKey: "forgetSites") ?? [])
        hiddenElements = defaults.dictionary(forKey: "hiddenElements") as? [String: [String]] ?? [:]
        popupSites = Set(defaults.stringArray(forKey: "popupSites") ?? [])
        super.init()
        logLines = (try? String(contentsOf: logFile, encoding: .utf8))?.components(separatedBy: "\n") ?? []
        blocker.register(self)
        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.memoryIsLow() }
        }
        #else
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.memoryIsLow() }
        }
        pressure.resume()
        memoryPressureSource = pressure
        #endif

        #if os(macOS)
        let savedTabs = startupMode == .previous ? defaults.array(forKey: "tabs" + windowSuffix) as? [[String: Any]] : nil
        #else
        let savedTabs = defaults.array(forKey: "tabs" + windowSuffix) as? [[String: Any]]
        #endif
        var saved = (savedTabs ?? []).map {
            (
                url: ($0["url"] as? String).flatMap(URL.init),
                title: $0["title"] as? String,
                scroll: $0["scroll"] as? Double ?? 0,
                pinned: $0["pinned"] as? Bool ?? false,
                lastSelected: $0["lastSelected"] as? Date ?? .now,
                group: ($0["group"] as? String).flatMap(UUID.init(uuidString:)),
                cleansAddress: $0["cleansAddress"] as? Bool ?? true
            )
        }
        var index = defaults.integer(forKey: "currentTab" + windowSuffix)
        // `-lastURL <address>` as a launch argument opens that page (see Scripts/popup-test). The key also
        // holds the open page of an install from before tabs.
        if windowID == nil, let url = defaults.string(forKey: "lastURL").flatMap(URL.init) {
            saved.append((url, nil, defaults.double(forKey: "lastScroll"), false, .now, nil, true))
            index = saved.count - 1
            defaults.removeObject(forKey: "lastURL")
        }
        #if os(macOS)
        if saved.isEmpty, startupMode == .address, let url = BrowserLink.address(startupAddress) {
            saved.append((url, nil, 0, false, .now, nil, true))
        }
        #endif
        let savedGroupIDs = Set(tabGroups.map(\.id))
        tabs = saved.map {
            let tab = Browser(session: self, url: $0.url, title: $0.title, scroll: $0.scroll, cleansDeferredURL: $0.cleansAddress)
            tab.isPinned = $0.pinned
            tab.lastSelectedAt = $0.lastSelected
            if !$0.pinned, let id = $0.group, savedGroupIDs.contains(id) { tab.groupID = id }
            return tab
        }
        if tabs.isEmpty { tabs = [Browser(session: self)] }
        removeEmptyGroups()
        select(tabs[min(max(index, 0), tabs.count - 1)])
        #if os(macOS)
        scheduleSpareWebView()
        #endif
    }

    #if os(macOS)
    deinit {
        memoryPressureSource?.cancel()
    }
    #endif

    /// What a tab's pages get at document start. Popup sites keep the real `window.open`.
    func pageScripts(allowingPopups: Bool = false) -> [WKUserScript] {
        let scripts = (allowingPopups ? Self.baseScripts.map { $0 === Self.pageUserScript ? Self.popupPageUserScript : $0 } : Self.baseScripts)
            + (darkPages ? [Self.darkScript] : []) + [Browser.navigationActivationScript, ElementInspector.script]
        #if os(macOS)
        return scripts + [Self.desktopPageScript]
        #else
        return scripts
        #endif
    }

    #if os(macOS)
    private static let desktopPageScript = WKUserScript(source: """
        (() => {
            const tell = value => webkit.messageHandlers.desktopPage.postMessage(value);
            addEventListener('pointerdown', event => { if (event.isTrusted) tell('focus'); }, true);
            if (window !== window.top) return;
            addEventListener('wheel', event => { if (event.isTrusted) tell('scrollInput'); }, { passive: true });
            addEventListener('keydown', event => {
                if (event.isTrusted && ['ArrowDown', 'ArrowUp', 'Home', 'End', 'PageUp', 'PageDown', ' '].includes(event.key)) tell('scrollInput');
            }, true);
            let pending = false;
            addEventListener('scroll', () => {
                if (pending) return;
                pending = true;
                setTimeout(() => { pending = false; tell(window.scrollY); }, 100);
            }, { passive: true });
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)
    #endif

    /// Random per app start, so the fingerprint noise of `privacy.js` differs per site and per start. Pages never see it.
    private static let privacyKey = UUID().uuidString
    /// `privacy.js` and `autoconsent.js` run in the page's world (they change its functions) and report through "privacy".
    private static func privacyScript(_ name: String) -> WKUserScript {
        let body = Bundle.main.url(forResource: name, withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        return WKUserScript(source: """
            (() => {
            const pouKey = "\(privacyKey)";
            const pouTell = (kind, text) => { try { webkit.messageHandlers.privacy.postMessage(kind + "\\n" + text); } catch (error) {} };
            \(body)
            })();
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }
    static let privacyUserScript = privacyScript("privacy")
    static let cookieUserScript = privacyScript("autoconsent")

    private static let pageUserScript = WKUserScript(source: Browser.pageScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    private static let popupPageUserScript = WKUserScript(
        source: Browser.pageScript.replacingOccurrences(of: "const allowPopups = false", with: "const allowPopups = true"),
        injectionTime: .atDocumentStart, forMainFrameOnly: false)

    /// Dark Reader (MIT licence, `Resources/darkreader.js` from the npm package `darkreader`), kept
    /// inside a function so pages do not get a `DarkReader` object of their own to find.
    private static let darkScript: WKUserScript = {
        let library = Bundle.main.url(forResource: "darkreader", withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let source = """
            (() => {
                const exports = {}, module = {};
                \(library)
                try {
                    exports.setFetchMethod(window.fetch);
                    exports.enable({ brightness: 100, contrast: 95, sepia: 0 });
                } catch (error) {}
            })();
            """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)
    }()

    /// The scripts every page gets. The media script goes first: its listener must hear "hidden"
    /// before the page script silences it.
    static let baseScripts =
        (off("noMediaScript") ? [] : [WKUserScript(
            source: Browser.mediaScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)])
        + [Browser.downloadScript, Browser.passwordScript,
           WKUserScript(source: Browser.hoverScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)]
        + (off("noPageScript") ? [] : [pageUserScript])
        + (off("logErrors") ? [WKUserScript(source: diagnosisScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)] : [])

    /// Diagnosis (`-logErrors YES`): script errors of every frame and, after a while, the state of its videos.
    private static let diagnosisScript = """
        (() => {
            const tell = text => { try { webkit.messageHandlers.tap.postMessage('[DIAGNOSE ' + location.hostname + '] ' + text); } catch (error) {} };
            addEventListener('error', event => {
                if (event.message) tell('Fehler: ' + event.message + ' @ ' + (event.filename || '').slice(-60) + ':' + event.lineno);
                else if (event.target && event.target.tagName) tell('Laden gescheitert: ' + event.target.tagName + ' ' + String(event.target.src || event.target.href || '').slice(0, 120));
            }, true);
            addEventListener('unhandledrejection', event => tell('Abgelehnt: ' + String(event.reason && (event.reason.stack || event.reason.message) || event.reason).slice(0, 300)));
            addEventListener('click', event => {
                const describe = e => e.tagName + (e.id ? '#' + e.id : '') + (e.className && e.className.baseVal === undefined ? '.' + String(e.className).trim().replace(/\\s+/g, '.') : '')
                    + '[' + getComputedStyle(e).position + ' z' + getComputedStyle(e).zIndex + ' pe:' + getComputedStyle(e).pointerEvents + ' op:' + getComputedStyle(e).opacity + ' kinder:' + e.children.length + ']';
                tell('Klick ' + (event.isTrusted ? 'echt' : 'Skript') + ' Stapel: ' + document.elementsFromPoint(event.clientX, event.clientY).slice(0, 6).map(describe).join(' > '));
            }, true);
            const wrapped = fetch;
            window.fetch = function (input, options) {
                const address = String(input && input.url || input).slice(0, 110);
                return wrapped.apply(this, arguments).then(
                    response => { tell('fetch ' + response.status + ' ' + address); return response; },
                    error => { tell('fetch GESCHEITERT ' + address + ' ' + error); throw error; });
            };
            const open = XMLHttpRequest.prototype.open;
            XMLHttpRequest.prototype.open = function (method, address) {
                this.addEventListener('loadend', () => tell('xhr ' + this.status + ' ' + String(address).slice(0, 110)));
                return open.apply(this, arguments);
            };
            setTimeout(() => {
                if (location.hostname.includes('krussdomi')) tell('Geladen: ' + performance.getEntriesByType('resource').map(e => e.name.replace(/^https:\\/\\//, '').slice(0, 60)).join(' , ').slice(0, 1500));
                const videos = [...document.querySelectorAll('video')].map(v =>
                    'bereit ' + v.readyState + ' netz ' + v.networkState + ' fehler ' + (v.error ? v.error.code : '-') + ' quelle ' + String(v.currentSrc || v.src).slice(0, 80)
                    + ' spuren ' + [...v.textTracks].map(t => t.kind + '/' + t.mode + '/' + (t.cues ? t.cues.length : '-') + '/' + t.language).join(','));
                tell('Stand: ' + videos.length + ' Videos [' + videos.join(' | ') + '] sw ' + ('serviceWorker' in navigator) + ' mse ' + (typeof MediaSource) + '/' + (typeof ManagedMediaSource) + ' text: ' + (document.body ? document.body.innerText.replace(/\\s+/g, ' ').slice(0, 120) : ''));
            }, 12000);
        })();
        """

    /// Debug launch arguments that switch one protection off (or a diagnosis on) to find what breaks a page;
    /// `Scripts/video-check.sh` drives them. Off: `-noLists`, `-noPageRules`, `-noPageScript`,
    /// `-noMediaScript`, `-noAgent`, `-autoplay` (no tap needed for sound), `-plainConfig` (web view
    /// without our settings), `-plainPolicy` (no navigation rules), `-plain` (both). On:
    /// `-logErrors` (script errors, network calls, video state per frame).
    nonisolated static func off(_ part: String) -> Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: part)
        #else
        false
        #endif
    }

    /// Each tab has its own controller, because the filter scripts differ from page to page.
    func makeController(for tab: Browser) -> WKUserContentController {
        makeController(handler: WeakMessageHandler(tab), isPrivate: tab.isPrivate, isTemporaryPopup: tab.isTemporaryPopup)
    }

    func makeController(handler weakHandler: WeakMessageHandler, isPrivate: Bool, isTemporaryPopup: Bool) -> WKUserContentController {
        let controller = WKUserContentController()
        controller.add(weakHandler, name: "popup")
        controller.add(weakHandler, name: "tap")
        controller.add(weakHandler, contentWorld: .defaultClient, name: "navigationActivation")
        controller.add(weakHandler, contentWorld: .defaultClient, name: "media")
        controller.add(weakHandler, contentWorld: .defaultClient, name: "download")
        controller.add(weakHandler, name: "devConsole")
        controller.add(weakHandler, name: "privacy")
        if !isPrivate, !isTemporaryPopup { controller.add(weakHandler, contentWorld: .defaultClient, name: "password") }
        controller.add(weakHandler, contentWorld: .defaultClient, name: "hover")
        controller.add(weakHandler, contentWorld: ElementInspector.world, name: "inspectTarget")
        controller.add(weakHandler, contentWorld: ElementInspector.world, name: "clipboardOriginal")
        #if os(macOS)
        controller.add(weakHandler, contentWorld: ElementInspector.world, name: "browserContextMenu")
        controller.add(weakHandler, contentWorld: .defaultClient, name: "desktopPage")
        #endif
        profile.attach(to: controller)
        #if os(macOS)
        if !isPrivate, !isTemporaryPopup, !Self.off("plain"), !Self.off("plainConfig"), !Self.off("noLists") {
            let rules = profile.trackingProtection.rules(isPrivate: false, isPopup: false, siteUnfiltered: false, permitsThirdPartyCookies: false)
            blocker.setThirdPartyCookieProtection(on: controller, enabled: rules.cookies)
            blocker.setThirdPartyScriptProtection(on: controller, enabled: rules.scripts)
        }
        #endif
        return controller
    }

    #if os(macOS)
    func scheduleSpareWebView(delay: Duration = .milliseconds(500)) {
        spareTask?.cancel()
        guard spareWebView == nil, !isProfileHidden, !Self.off("plain"), !Self.off("plainConfig"),
              profile.focusedWindow === self || (profile.focusedWindow == nil && windowID == nil) else { return }
        spareTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.spareWebView == nil, !self.isProfileHidden,
                  self.profile.focusedWindow === self || (self.profile.focusedWindow == nil && self.windowID == nil) else { return }
            let prepared = Browser.makeSpareWebView(in: self)
            self.spareWebView = prepared
            prepared.webView.evaluateJavaScript("0", in: nil, in: .defaultClient)
        }
    }

    func takeSpareWebView(for tab: Browser) -> (WKWebView, WKUserContentController)? {
        guard !tab.isPrivate, !tab.isTemporaryPopup, !Self.off("plain"), !Self.off("plainConfig") else { return nil }
        guard let prepared = spareWebView else {
            scheduleSpareWebView(delay: .milliseconds(300))
            return nil
        }
        spareWebView = nil
        prepared.handler.target = tab
        scheduleSpareWebView(delay: .milliseconds(300))
        return (prepared.webView, prepared.controller)
    }

    func discardSpareWebView() {
        spareTask?.cancel()
        spareTask = nil
        guard let prepared = spareWebView else { return }
        spareWebView = nil
        prepared.handler.target = nil
        prepared.webView.removeFromSuperview()
        prepared.controller.removeAllScriptMessageHandlers(from: ElementInspector.world)
        prepared.controller.removeAllScriptMessageHandlers()
        prepared.controller.removeAllUserScripts()
        prepared.controller.removeAllContentRuleLists()
    }

    var duplicateTabs: [Browser] {
        let wantsPrivate = current?.isPrivate == true
        var seen = Set<URL>()
        var duplicates = [Browser]()
        // Prefer keeping the active tab first, then earlier tabs in order.
        if let active = current, active.isPrivate == wantsPrivate, !active.isTemporaryPopup,
           let url = BrowserLink.webURL(active.address) {
            seen.insert(url)
        }
        for tab in tabs where tab !== current && tab.isPrivate == wantsPrivate && !tab.isTemporaryPopup {
            guard let url = BrowserLink.webURL(tab.address) else { continue }
            if !seen.insert(url).inserted, !tab.isPinned {
                duplicates.append(tab)
            }
        }
        return duplicates
    }

    @discardableResult
    func closeDuplicateTabs() -> Int {
        let targets = duplicateTabs
        for tab in targets { close(tab) }
        return targets.count
    }
    #endif

    func showSource() {
        let tab = current!
        Task { viewedSource = await tab.pageSource() }
    }

    // MARK: Tabs

    func privateDataStore() -> WKWebsiteDataStore {
        if let privateStore { return privateStore }
        let store = WKWebsiteDataStore.nonPersistent()
        privateStore = store
        return store
    }

    /// `tab` beside the tab in front. Picking a tab outside the pair ends the split.
    func showSplit(with tab: Browser) {
        guard tab !== current else { return }
        tab.activate()
        split = [current, tab]
    }

    /// Previews `url` over the page; `keepGlance` turns it into a tab.
    func openGlance(_ url: URL, from source: Browser? = nil) {
        guard let origin = source ?? current else { return }
        let wasPrivate = glance?.isPrivate == true
        glance?.retire()
        let tab = Browser(session: self, url: Browser.cleanURL(url), isPrivate: origin.isPrivate)
        if !tab.isPrivate { tab.groupID = origin.groupID }
        tab.activate()
        glance = tab
        if wasPrivate { discardPrivateSessionIfUnused() }
    }

    func closeGlance() {
        let wasPrivate = glance?.isPrivate == true
        glance?.retire()
        glance = nil
        if wasPrivate { discardPrivateSessionIfUnused() }
    }

    private func discardPrivateSessionIfUnused() {
        guard !tabs.contains(where: \.isPrivate), glance?.isPrivate != true else { return }
        privateStore = nil
        privateDownloads.discardPrivate()
        if sharedFile?.isPrivate == true { sharedFile = nil }
    }

    func keepGlance() {
        guard let tab = glance else { return }
        glance = nil
        let groupAnchor = tab.groupID.flatMap { group in tabs.lastIndex { $0.groupID == group } }
        if groupAnchor == nil { tab.groupID = nil }
        let anchor = groupAnchor ?? tabs.firstIndex(of: current) ?? (tabs.count - 1)
        tabs.insert(tab, at: insertionIndex(after: anchor, for: tab))
        if !tab.isPrivate { extensions.controller.didOpenTab(tab) }
        select(tab)
    }

    func select(_ tab: Browser) {
        #if os(macOS)
        if MacBrowserPerformance.isEnabled, current != nil, current !== tab,
           tabTiming?.tab != ObjectIdentifier(tab) {
            tabTiming = (ObjectIdentifier(tab), "tab-switch", ProcessInfo.processInfo.systemUptime)
        }
        if profile.showsTabPreviews, let previous = current, previous !== tab {
            previous.capturePreview()
        }
        #endif
        tab.activate()   // first, so the tab in front always has its web view
        let previous = current
        current = tab
        refreshRegularTabFlag()
        if previous !== tab {
            previous?.clearNavigationActivation()
            #if os(macOS)
            previous?.dismissMacContextMenu()
            // New tabs already request focus at creation. Returning to a start page needs it again.
            if tab.address == nil, !tab.isTemporaryPopup, !tab.hasCommittedPage, !tab.showsFindBar,
               recent.contains(where: { $0 === tab }) {
                addressRequests += 1
            }
            #else
            previous?.dismissWebPrompt()
            #endif
            previous?.elementInspector.cancel(previous?.webView)
            endPasswordInteraction()
        }
        tab.lastSelectedAt = .now
        if !split.isEmpty, !split.contains(where: { $0 === tab }) { split = [] }
        // Extensions do not see private tabs.
        if previous !== tab, !tab.isPrivate {
            extensions.controller.didActivateTab(tab, previousActiveTab: previous?.isPrivate == true ? nil : previous)
        }
        recent.removeAll { $0 === tab }
        recent.insert(tab, at: 0)
        for old in recent.dropFirst(Self.awake) where !old.isPlaying && !old.keepsAwake && !split.contains(where: { $0 === old }) { old.sleep() }
        #if os(macOS)
        for old in recent.dropFirst(24) where old.hoverPreviewImage != nil { old.discardHoverPreview() }
        scheduleSave()
        #else
        save()
        #endif
    }

    func selectAdjacentTab(by offset: Int) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === current }) else { return }
        select(tabs[(index + tabs.count + offset) % tabs.count])
    }

    func renameGroup(_ id: UUID, to input: String) {
        guard let name = BrowserTabGroup.validatedName(input) else { return }
        updateGroup(id) { $0.name = name }
    }

    func toggleGroup(_ id: UUID) {
        updateGroup(id) { $0.collapsed.toggle() }
    }

    private func updateGroup(_ id: UUID, _ change: (inout BrowserTabGroup) -> Void) {
        guard let index = tabGroups.firstIndex(where: { $0.id == id }) else { return }
        change(&tabGroups[index])
        let updated = tabGroups[index]
        profile.closedTabs.updateGroup(id, in: windowID, with: updated)
        saveTabGroups()
    }

    func createGroup(with selected: [Browser], name input: String) {
        guard selected.contains(where: { canGroup($0) && tabs.contains($0) }),
              let name = BrowserTabGroup.validatedName(input) else { return }
        let group = BrowserTabGroup(id: UUID(), name: name)
        tabGroups.append(group)
        assignGroup(group.id, to: selected)
    }

    func canPin(_ tab: Browser) -> Bool { !tab.isPrivate && !tab.isTemporaryPopup }

    func canGroup(_ tab: Browser) -> Bool { canPin(tab) && !tab.isPinned }

    func assignGroup(_ id: UUID?, to selected: [Browser]) {
        guard id == nil || tabGroups.contains(where: { $0.id == id }) else { return }
        let selection = Set(selected)
        var moving = tabs.filter { selection.contains($0) && canGroup($0) && $0.groupID != id }
        guard !moving.isEmpty else { return }
        if id == nil { moving.reverse() }
        for tab in moving {
            guard let from = tabs.firstIndex(of: tab) else { continue }
            let oldIndex = tabs[..<from].count { !$0.isPrivate }
            let previousGroup = tab.groupID
            tabs.remove(at: from)
            tab.groupID = id
            let anchor = id.flatMap { group in tabs.lastIndex { $0.groupID == group } }
                ?? previousGroup.flatMap { group in tabs.lastIndex { $0.groupID == group } }
            let insertion = anchor.map { $0 + 1 } ?? min(from, tabs.count)
            tabs.insert(tab, at: insertion)
            if insertion != from { extensions.controller.didMoveTab(tab, from: oldIndex, in: self) }
        }
        removeEmptyGroups()
        saveTabGroups()
        save()
    }

    func ungroup(_ id: UUID) {
        for tab in tabs where tab.groupID == id { tab.groupID = nil }
        profile.closedTabs.updateGroup(id, in: windowID, with: nil)
        removeEmptyGroups()
        save()
    }

    func canMoveTab(_ tab: Browser, toward destination: Browser) -> Bool {
        tab !== destination && !tab.isTemporaryPopup && !destination.isTemporaryPopup &&
            tab.isPrivate == destination.isPrivate && tab.isPinned == destination.isPinned && tab.groupID == destination.groupID
    }

    func adjacentTab(to tab: Browser, by offset: Int, among visible: [Browser]? = nil) -> Browser? {
        let candidates = visible ?? tabs
        let peers = candidates.filter { $0 === tab || canMoveTab(tab, toward: $0) }
        guard let index = peers.firstIndex(where: { $0 === tab }), peers.indices.contains(index + offset) else { return nil }
        return peers[index + offset]
    }

    func moveTab(_ tab: Browser, toward destination: Browser) -> Bool {
        guard canMoveTab(tab, toward: destination) else { return false }
        let slots = tabs.indices.filter { tabs[$0] === tab || canMoveTab(tab, toward: tabs[$0]) }
        var peers = slots.map { tabs[$0] }
        guard let from = peers.firstIndex(of: tab), let to = peers.firstIndex(of: destination) else { return false }
        let publicIndex = tabs[..<slots[from]].count { !$0.isPrivate }
        peers.remove(at: from)
        peers.insert(tab, at: to)
        var ordered = tabs
        for (slot, peer) in zip(slots, peers) { ordered[slot] = peer }
        tabs = ordered
        if !tab.isPrivate { extensions.controller.didMoveTab(tab, from: publicIndex, in: self) }
        save()
        return true
    }

    private func saveTabGroups() {
        defaults.set(try? JSONEncoder().encode(tabGroups), forKey: "tabGroups" + windowSuffix)
    }

    private func removeEmptyGroups() {
        let used = Set(tabs.compactMap(\.groupID))
        let count = tabGroups.count
        tabGroups.removeAll { !used.contains($0.id) }
        if tabGroups.count != count { saveTabGroups() }
    }

    private func memoryIsLow() {
        log("SPEICHER knapp, verdeckte Tabs schlafen")
        #if os(macOS)
        discardSpareWebView()
        #endif
        for tab in tabs where (tab !== current || isProfileHidden) && !tab.isPlaying && !tab.keepsAwake &&
            tab.activeDownloads.isEmpty && !split.contains(where: { $0 === tab }) {
            tab.sleep()
        }
        for tab in tabs { tab.discardPreview() }
    }

    func newPrivateTab() { newTab(isPrivate: true) }

    func newTab(isPrivate: Bool = false, after source: Browser? = nil) {
        #if os(macOS)
        let started = MacBrowserPerformance.isEnabled ? ProcessInfo.processInfo.systemUptime : nil
        #endif
        let tab = Browser(session: self, isPrivate: isPrivate)
        #if os(macOS)
        tab.rememberOpener(source ?? current)
        #endif
        if let source, let index = tabs.firstIndex(where: { $0 === source }) {
            tab.groupID = isPrivate ? nil : source.groupID
            tabs.insert(tab, at: insertionIndex(after: index, for: tab))
        } else {
            tabs.append(tab)
        }
        if !isPrivate { extensions.controller.didOpenTab(tab) }
        #if os(macOS)
        if let started { tabTiming = (ObjectIdentifier(tab), "new-tab", started) }
        #endif
        select(tab)
    }

    @discardableResult
    func openInNewTab(_ url: URL, inBackground: Bool = false, isPrivate: Bool? = nil, from source: Browser? = nil,
                      cleaning: Bool = true) -> Browser {
        let destination = cleaning ? Browser.cleanURL(url) : url
        let origin = source ?? current
        // A link out of a private tab stays private.
        let tab = Browser(session: self, url: destination, isPrivate: isPrivate ?? origin?.isPrivate ?? false,
                          cleansDeferredURL: cleaning)
        #if os(macOS)
        tab.rememberOpener(origin)
        #endif
        if !tab.isPrivate && isPrivate == nil { tab.groupID = origin?.groupID }
        if let currentIndex = tabs.firstIndex(where: { $0 === origin }) {
            tabs.insert(tab, at: insertionIndex(after: currentIndex, for: tab))
        } else {
            tabs.append(tab)
        }
        if !tab.isPrivate { extensions.controller.didOpenTab(tab) }
        if inBackground {
            save()
            origin?.show(L("Im Hintergrund geöffnet: ", "Opened in background: ") + (destination.host ?? ""), symbol: "plus.square.on.square")
        } else {
            select(tab)
        }
        return tab
    }

    private func insertionIndex(after index: Int, for tab: Browser) -> Int {
        if let sourceGroup = tabs[index].groupID, tab.groupID != sourceGroup,
           let last = tabs.lastIndex(where: { $0.groupID == sourceGroup }) {
            return last + 1
        }
        return max(index + 1, tabs.count { $0.isPinned })
    }

    func openExternal(_ url: URL) {
        guard let destination = BrowserLink.webURL(url) else { return }
        let canReuse = current.address == nil && !current.isTemporaryPopup && !current.isPinned
        #if os(iOS)
        if canReuse {
            current.dismissWebPrompt()
            endPasswordInteraction()
            current.open(destination, cleaning: false)
        } else {
            openInNewTab(destination, cleaning: false)
        }
        externalNavigationRevision = UUID()
        #else
        if canReuse {
            endPasswordInteraction()
            current.open(destination)
        } else {
            openInNewTab(destination)
        }
        #endif
    }

    func close(_ tab: Browser) { remove(tab, forgetAfterClosing: true) }

    private func remove(_ tab: Browser, forgetAfterClosing: Bool) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        let site = Browser.site(tab.address)
        if forgetAfterClosing, site.map({ !forgetSites.contains($0) && !blockedSites.contains($0) }) != false {
            let group = tabGroups.first { $0.id == tab.groupID }
            let entry = ClosedTab(url: tab.address, title: tab.title, scroll: tab.scrollY, group: group,
                                  pinnedIndex: tab.isPinned ? index : nil, windowID: windowID,
                                  cleansAddress: tab.cleansDeferredURL, closedAt: .now)
            #if os(macOS)
            var closed = entry
            closed.navigation = tab.closedTabNavigation()
            profile.closedTabs.record(closed, isPrivate: tab.isPrivate, isPopup: tab.isTemporaryPopup)
            #else
            profile.closedTabs.record(entry, isPrivate: tab.isPrivate, isPopup: tab.isTemporaryPopup)
            #endif
        }
        tabs.remove(at: index)
        removeEmptyGroups()
        recent.removeAll { $0 === tab }
        if split.contains(where: { $0 === tab }) { split = [] }
        tab.retire()
        if tab.isPrivate { discardPrivateSessionIfUnused() }
        if !tab.isPrivate { extensions.controller.didCloseTab(tab, windowIsClosing: false) }
        if tabs.isEmpty { tabs = [Browser(session: self)] }
        if tab === current {
            #if os(macOS)
            let returnID = tab.popupOpener?.dragID ?? tab.returnTabID
            select(tabs.first { $0.dragID == returnID } ?? tabs[min(index, tabs.count - 1)])
            #else
            let opener = tab.popupOpener
            select(opener.flatMap { parent in tabs.first { $0 === parent } } ?? tabs[min(index, tabs.count - 1)])
            #endif
        } else { save() }
        let windows = tab.isPrivate ? [self] : profile.openWindows + [self]
        if forgetAfterClosing, let site, forgetSites.contains(site),
           !windows.contains(where: { window in
               window.tabs.contains { $0.isPrivate == tab.isPrivate && Browser.site($0.address) == site }
           }) {
            let privateBrowsing = tab.isPrivate
            let store = privateStore
            if privateBrowsing && store == nil { return }
            Task {
                guard !privateBrowsing || privateStore === store else { return }
                await forget(site: site, privateBrowsing: privateBrowsing)
            }
        }
    }

    #if os(macOS)
    func closeWindow() {
        flushPendingSave()
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        discardSpareWebView()
        attachRegularWebView = nil
        profile.close(self)
        for tab in tabs { tab.retire() }
        closeGlance()
        current = nil
        recent = []
        split = []
        tabs = []
        discardPrivateSessionIfUnused()
    }

    func canMoveToWindow(_ tab: Browser) -> Bool {
        !tab.isPrivate && !tab.isTemporaryPopup && !hasPopup(from: tab) && tab.activeDownloads.isEmpty
    }

    func move(_ tab: Browser, to destination: Session) {
        guard destination !== self, destination.profile === profile, canMoveToWindow(tab),
              let index = tabs.firstIndex(of: tab) else { return }
        let publicIndex = tabs[..<index].count { !$0.isPrivate }
        tabs.remove(at: index)
        recent.removeAll { $0 === tab }
        if split.contains(where: { $0 === tab }) { split = [] }
        tab.groupID = nil
        removeEmptyGroups()
        let wasCurrent = current === tab
        if tabs.isEmpty { tabs = [Browser(session: self)] }
        tab.elementInspector.cancel(tab.webView)
        tab.session = destination
        let insertion = tab.isPinned ? destination.tabs.count { $0.isPinned } : destination.tabs.count
        destination.tabs.insert(tab, at: insertion)
        extensions.controller.didMoveTab(tab, from: publicIndex, in: self)
        if wasCurrent {
            current = nil
            select(tabs[min(index, tabs.count - 1)])
        } else {
            save()
        }
        destination.select(tab)
        destination.nativeWindow?.makeKeyAndOrderFront(nil)
    }
    #endif

    func hasPopup(from opener: Browser) -> Bool {
        tabs.contains { $0.popupOpener === opener }
    }

    /// "Seite vergessen": closes the site's tabs and deletes what it stored (cookies, storage, caches) and its history.
    func forget(site: String, privateBrowsing: Bool = false) async {
        guard let store = privateBrowsing ? privateStore : profile.websiteDataStore else { return }
        let windows = privateBrowsing ? [self] : profile.openWindows + [self]
        for window in windows {
            for tab in window.tabs where tab.isPrivate == privateBrowsing {
                tab.devConsole.clear()
                if Browser.site(tab.address) == site { window.remove(tab, forgetAfterClosing: false) }
            }
        }
        #if os(macOS)
        var historyCleared = true
        #endif
        if !privateBrowsing {
            profile.closedTabs.remove { Browser.site($0.url) == site }
            #if os(macOS)
            historyCleared = library.forgetHistory(of: site)
            #else
            library.forgetHistory(of: site)
            #endif
        }
        (privateBrowsing ? privateDownloads : profile.downloads).invalidateRetries(for: site)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types).filter {
            $0.displayName == site || $0.displayName.hasSuffix("." + site)
        }
        await store.removeData(ofTypes: types, for: records)
        #if os(macOS)
        guard historyCleared else {
            current?.show(L("Der Verlauf dieser Website konnte nicht vollständig gelöscht werden.",
                            "This website's history could not be fully cleared."), symbol: "exclamationmark.triangle")
            return
        }
        #endif
        if !privateBrowsing { log("VERGESSEN \(site): \(records.count) Datensätze") }
        current?.show(L("\(site) vergessen", "\(site) forgotten"), symbol: "checkmark.circle.fill")
    }

    func setSitePermissions(_ choices: [SitePermission: SitePermissionChoice], on origin: String) {
        guard !isProfileHidden else { return }
        let previous = profile.sitePermissions
        var updated = previous
        let supported = choices.filter { SitePermission.supported.contains($0.key) }
        guard updated.set(supported, on: origin), updated != previous else { return }
        profile.sitePermissions = updated
        for window in [self] + profile.openWindows.filter({ $0 !== self }) {
            func needsReplacement(_ tab: Browser) -> Bool {
                tab.retainsPermissionContext(for: origin) &&
                    updated.changes(previous, for: origin, privateBrowsing: tab.isPrivate || tab.isTemporaryPopup)
            }
            if let glance = window.glance, needsReplacement(glance) { window.closeGlance() }
            let affected = Set(window.tabs.filter(needsReplacement))
            // WebKit can reuse same-origin approvals on reload, so replace the affected WebViews.
            let popups = window.tabs.filter { popup in
                guard popup.isTemporaryPopup else { return false }
                var ancestor: Browser? = popup
                while let tab = ancestor {
                    if affected.contains(tab) { return true }
                    ancestor = tab.popupOpener
                }
                return false
            }
            for popup in popups.reversed() {
                window.remove(popup, forgetAfterClosing: false)
            }
            for tab in affected where window.tabs.contains(tab) {
                tab.webView?.setCameraCaptureState(.none)
                tab.webView?.setMicrophoneCaptureState(.none)
                tab.sleep()
                if tab === window.current || window.split.contains(tab) { tab.activate() }
            }
        }
    }

    func setThirdPartyCookiesAllowed(_ allowed: Bool, for site: String) {
        var exceptions = Set(defaults.stringArray(forKey: "thirdPartyCookieExceptions") ?? [])
        if allowed { exceptions.insert(site) } else { exceptions.remove(site) }
        defaults.set(exceptions.sorted(), forKey: "thirdPartyCookieExceptions")
        thirdPartyCookieExceptions = exceptions
        for window in profile.openWindows {
            if window !== self { window.thirdPartyCookieExceptions = exceptions }
            for tab in window.tabs where Browser.site(tab.address) == site && tab.webView != nil { tab.reload() }
        }
    }

    func setBlocked(_ blocked: Bool, site: String) {
        if profile.id == nil {
            blocker.setBlocked(blocked, site: site)
        } else {
            var sites = profile.blockedSites
            if blocked { sites.insert(site) } else { sites.remove(site) }
            profile.replaceBlocked(sites)
            Task { await profile.prepareBlockList() }
        }
        if blocked { profile.closedTabs.remove { Browser.site($0.url) == site } }
        sync.changed(.blockedSites)
    }

    /// "Seite sperren": on the block list, and its open tabs close.
    func block(site: String) {
        setBlocked(true, site: site)
        for window in (profile.openWindows.isEmpty ? [self] : profile.openWindows) {
            for tab in window.tabs where Browser.site(tab.address) == site { window.remove(tab, forgetAfterClosing: false) }
        }
        log("GESPERRT \(site)")
        current.show(L("\(site) gesperrt", "\(site) blocked"), symbol: "nosign")
    }

    func setForget(_ on: Bool, site: String) {
        if on { forgetSites.insert(site) } else { forgetSites.remove(site) }
        defaults.set(Array(forgetSites), forKey: "forgetSites")
        for window in profile.openWindows where window !== self { window.forgetSites = forgetSites }
        if on { profile.closedTabs.remove { Browser.site($0.url) == site } }
    }

    func hide(_ selector: String, on site: String) {
        hiddenElements[site, default: []].append(selector)
        defaults.set(hiddenElements, forKey: "hiddenElements")
    }

    func restoreHidden(on site: String) {
        hiddenElements[site] = nil
        defaults.set(hiddenElements, forKey: "hiddenElements")
    }

    /// Pinned tabs move to the front, unpinned ones right after the last pinned tab.
    func setPinned(_ tab: Browser, _ pinned: Bool) {
        guard canPin(tab), tab.isPinned != pinned, let index = tabs.firstIndex(of: tab) else { return }
        let publicIndex = tabs[..<index].count { !$0.isPrivate }
        tabs.remove(at: index)
        tab.isPinned = pinned
        if pinned { tab.groupID = nil }
        let insertion = tabs.count { $0.isPinned }
        tabs.insert(tab, at: insertion)
        if insertion != index { extensions.controller.didMoveTab(tab, from: publicIndex, in: self) }
        removeEmptyGroups()
        save()
    }

    func bookmarkAllTabs() -> Int? {
        library.importBookmarks(tabs.filter { !$0.isPrivate && !$0.isTemporaryPopup }
            .compactMap { tab in tab.address.map { Library.Entry(url: $0, title: tab.label, date: .now) } })
    }

    var canShareTabs: Bool { hasVisibleRegularTab }

    var tabsForSharing: [URL] {
        guard canShareTabs else { return [] }
        return tabs.filter { !$0.isPrivate && !$0.isTemporaryPopup }
            .compactMap(\.address).filter(allowsRetainingAddress)
    }

    func allowsRetainingAddress(_ url: URL) -> Bool {
        guard let site = Browser.site(url) else { return false }
        return !blockedSites.contains(site) && !forgetSites.contains(site)
    }

    func openSharedTab(_ url: URL) {
        guard canShareTabs, allowsRetainingAddress(url) else { return }
        _ = openInNewTab(url, isPrivate: false)
    }

    #if os(macOS)
    func openSharedTabs(_ urls: [URL]) {
        guard canShareTabs else { return }
        let opened = urls.filter(allowsRetainingAddress).map { Browser(session: self, url: $0) }
        guard let first = opened.first else { return }
        tabs.append(contentsOf: opened)
        for tab in opened { extensions.controller.didOpenTab(tab) }
        select(first)
    }
    #endif

    private func canReopen(_ entry: ClosedTab) -> Bool {
        guard let site = Browser.site(entry.url) else { return entry.url == nil }
        return !blockedSites.contains(site) && !forgetSites.contains(site)
    }

    @discardableResult
    func reopenClosedTab(id: UUID? = nil) -> Bool {
        guard let wanted = closedTabs.last(where: { id == nil || $0.id == id }),
              let last = profile.closedTabs.take(id: wanted.id) else { return false }
        #if os(macOS)
        if let home = profile.openWindows.first(where: { $0.windowID == last.windowID && $0.current?.isPrivate == false }), home !== self {
            home.reopen(last)
            home.nativeWindow?.makeKeyAndOrderFront(nil)
            return true
        }
        #endif
        reopen(last)
        return true
    }

    private func reopen(_ entry: ClosedTab) {
        var last = entry
        if let group = last.group, last.windowID != windowID {
            let local = BrowserTabGroup(id: UUID(), name: group.name, collapsed: group.collapsed)
            if !profile.openWindows.contains(where: { $0.windowID == last.windowID }) {
                profile.closedTabs.transferGroup(group.id, from: last.windowID, to: windowID, as: local)
            }
            last.group = local
        }
        let tab = Browser(session: self, url: last.url, title: last.title, scroll: last.scroll, cleansDeferredURL: last.cleansAddress ?? true)
        #if os(macOS)
        tab.restoreClosedTabNavigation(last.navigation)
        #endif
        tab.isPinned = last.pinnedIndex != nil
        if !tab.isPinned { tab.groupID = BrowserTabGroup.restore(last.group, into: &tabGroups) }
        let anchor = tab.groupID.flatMap { group in tabs.lastIndex { $0.groupID == group } }
        let insertion = last.pinnedIndex.map { min($0, tabs.count(where: \.isPinned)) } ?? anchor.map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: insertion)
        if last.group != nil { saveTabGroups() }
        extensions.controller.didOpenTab(tab)
        select(tab)
    }

    /// Remembers the open tabs and reading positions for the next start, which may come sooner than
    /// the user thinks: iOS ends apps in the background when memory runs short.
    #if os(macOS)
    func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingSave = nil
                self?.save()
            }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
    }

    func flushPendingSave() {
        guard pendingSave != nil else { return }
        save()
    }
    #endif

    func save() {
        #if os(macOS)
        pendingSave?.cancel()
        pendingSave = nil
        #endif
        let kept = tabs.filter { !$0.isPrivate && !$0.isTemporaryPopup }
        defaults.set(kept.map {
            [
                "url": $0.address?.absoluteString ?? "",
                "title": String(($0.title ?? "").prefix(250)),
                "scroll": $0.scrollY,
                "pinned": $0.isPinned,
                "lastSelected": $0.lastSelectedAt,
                "group": $0.groupID?.uuidString ?? "",
                "cleansAddress": $0.cleansDeferredURL,
            ]
        }, forKey: "tabs" + windowSuffix)
        defaults.set(kept.firstIndex { $0 === (current?.popupOpener ?? current) } ?? max(kept.count - 1, 0), forKey: "currentTab" + windowSuffix)
    }

    #if os(iOS)
    func setProfileHidden(_ hidden: Bool) {
        guard isProfileHidden != hidden else { return }
        isProfileHidden = hidden
        if hidden {
            current?.dismissWebPrompt()
            save()
            flushLogNow()
            closeGlance()
            profile.close(self)
            endPasswordInteraction()
            mediaOffer = nil
            safariSignIn = nil
            devTools = nil
        }
        for tab in tabs {
            guard let view = tab.webView else { continue }
            if hidden {
                tab.clearNavigationActivation()
                tab.elementInspector.cancel(view)
                tab.allowsExternalInspection = false
                view.closeAllMediaPresentations {}
                view.setCameraCaptureState(.none, completionHandler: nil)
                view.setMicrophoneCaptureState(.none, completionHandler: nil)
            }
            view.setAllMediaPlaybackSuspended(hidden, completionHandler: nil)
        }
    }
    #endif

    func appBecameActive() {
        guard current != nil, !isProfileHidden else { return }
        if profile.openWindows.contains(self) { profile.focus(self) } else { profile.open(self) }
        #if os(iOS)
        if [1, 7, 30].contains(closesInactiveTabs),
           let cutoff = Calendar.current.date(byAdding: .day, value: -closesInactiveTabs, to: .now) {
            for tab in tabs where tab !== current && !tab.isPinned && !tab.isPrivate && !tab.isPlaying
                && !tab.isTemporaryPopup && !hasPopup(from: tab) && tab.activeDownloads.isEmpty && tab.lastSelectedAt < cutoff {
                close(tab)
            }
        }
        #endif
        let switches = ["noLists", "noPageRules", "noPageScript", "noMediaScript", "autoplay", "noAgent", "plain",
                        "plainConfig", "plainPolicy", "logErrors"].filter(Self.off)
        log("APP aktiv" + (switches.isEmpty ? "" : " · Schalter: " + switches.joined(separator: ", ")))
        current.activate()
        current.returned()
        Task { await sync.run() }
    }

    /// The moment the app starts to leave the screen: later than this iOS no longer lets a video start floating.
    func appIsLeaving() {
        guard !isProfileHidden else { return }
        for tab in tabs { tab.clearNavigationActivation() }
        glance?.clearNavigationActivation()
        log("APP wird verlassen")
        #if os(macOS)
        flushPendingSave()
        #endif
        current?.leaving(floating: floatsVideo)
    }

    func appWentToBackground() {
        log("APP im Hintergrund")
        flushLogNow()
        save()
    }

    // MARK: Shared state

    /// The sync's newer copy of a site list.
    func replaceSites(_ part: Sync.Part, with sites: Set<String>) {
        switch part {
        case .unfilteredSites:
            unfilteredSites = sites
            defaults.set(Array(unfilteredSites), forKey: "unfilteredSites")
            for window in profile.openWindows where window !== self { window.unfilteredSites = unfilteredSites }
        case .scriptlessSites:
            scriptlessSites = sites
            defaults.set(Array(scriptlessSites), forKey: "scriptlessSites")
            for window in profile.openWindows where window !== self { window.scriptlessSites = scriptlessSites }
        case .blockedSites:
            if profile.id == nil {
                blocker.replaceBlocked(sites)
            } else {
                profile.replaceBlocked(sites)
                Task { await profile.prepareBlockList() }
            }
            profile.closedTabs.remove { entry in Browser.site(entry.url).map(sites.contains) == true }
        default: break
        }
    }

    func setFiltering(allowed: Bool, on site: String) {
        if allowed { unfilteredSites.remove(site) } else { unfilteredSites.insert(site) }
        defaults.set(Array(unfilteredSites), forKey: "unfilteredSites")
        for window in profile.openWindows where window !== self {
            window.unfilteredSites = unfilteredSites
            if Browser.site(window.current?.address) == site { window.current.reload() }
        }
        sync.changed(.unfilteredSites)
        log("WERBEBLOCKER \(allowed ? "an" : "aus") für \(site)")
    }

    /// Sites where page popups open as tabs (sign-in windows).
    private(set) var popupSites: Set<String>

    func setPopups(allowed: Bool, on site: String) {
        let changed = allowed ? popupSites.insert(site).inserted : popupSites.remove(site) != nil
        guard changed else { return }
        defaults.set(Array(popupSites), forKey: "popupSites")
        log("POPUPS \(allowed ? "erlaubt" : "blockiert") für \(site)")
        for window in profile.openWindows {
            if window !== self { window.popupSites = popupSites }
            for tab in window.tabs where Browser.site(tab.address) == site { tab.refreshPopupPreference() }
        }
    }

    /// A popup from `opener` as a tab right after it, in front. Its web view comes from WebKit's configuration.
    func openPopup(from opener: Browser, with configuration: WKWebViewConfiguration, popup: BrowserPopup) -> WKWebView {
        let tab = Browser(session: self, isPrivate: opener.isPrivate)
        let view = tab.adopt(configuration, popup: popup, opener: opener)
        let anchor = tabs.firstIndex(of: opener) ?? (tabs.count - 1)
        tabs.insert(tab, at: insertionIndex(after: anchor, for: tab))
        if !tab.isPrivate { extensions.controller.didOpenTab(tab) }
        select(tab)
        return view
    }

    func setScripts(allowed: Bool, on site: String) {
        let changed = allowed ? scriptlessSites.remove(site) != nil : scriptlessSites.insert(site).inserted
        guard changed else { return }
        defaults.set(Array(scriptlessSites), forKey: "scriptlessSites")
        sync.changed(.scriptlessSites)
        log("JAVASCRIPT \(allowed ? "an" : "aus") für \(site)")
        for window in profile.openWindows {
            if window !== self { window.scriptlessSites = scriptlessSites }
            for tab in window.tabs where Browser.site(tab.address) == site && tab.webView != nil { tab.reload() }
        }
    }

    func zoom(on site: String?) -> Double { site.flatMap { zooms[$0] } ?? 1 }

    /// Steps of 10 % between 50 and 300 %; nil goes back to 100 %.
    func setZoom(_ level: Double?, on site: String) {
        zooms[site] = level.map { min(max(($0 * 10).rounded() / 10, 0.5), 3) }
        if zooms[site] == 1 { zooms[site] = nil }
        defaults.set(zooms, forKey: "pageZoom")
    }

    func setDesktop(enabled: Bool, on site: String) {
        if enabled { desktopSites.insert(site) } else { desktopSites.remove(site) }
        defaults.set(Array(desktopSites), forKey: "desktopSites")
        log("DESKTOP-SEITE \(enabled ? "an" : "aus") für \(site)")
    }

    func log(_ entry: String) {
        logLines.append("\(Self.timestampFormatter.string(from: .now)) \(entry.prefix(600))")
        if logLines.count > 1000 { logLines.removeFirst(logLines.count - 1000) }
        guard logFlushTask == nil else { return }
        logFlushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            self?.flushLogNow()
        }
    }

    func flushLogNow() {
        logFlushTask?.cancel()
        logFlushTask = nil
        guard !logLines.isEmpty else { return }
        let snapshot = logLines.joined(separator: "\n")
        let destination = logFile
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? snapshot.write(to: destination, atomically: true, encoding: .utf8)
            // The log used to sit in Documents, which the Files app (and the Mac's ~/Documents) shows.
            try? FileManager.default.removeItem(at: URL.documentsDirectory.appending(path: "Ruhe-Protokoll.txt"))
        }
    }

    /// Cookies, cache, site storage, history, all tabs and the log. Filter lists and the JavaScript
    /// switches stay: they are settings.
    func wipe() async {
        let historyCleared = profile.clearHistory()
        profile.downloads.invalidateRetries()
        for window in (profile.openWindows.isEmpty ? [self] : profile.openWindows) {
            window.resetWindow()
        }
        await profile.websiteData.clear()
        if profile.id == nil { URLCache.shared.removeAllCachedResponses() }
        if historyCleared {
            current?.show(L("Alles gelöscht: Cookies, Cache, Verlauf und alle Tabs", "Everything cleared: cookies, cache, history and all tabs"), symbol: "checkmark.circle.fill")
        } else {
            current?.show(L("Der Verlauf konnte nicht dauerhaft gelöscht werden.", "The history could not be removed from storage."),
                          symbol: "exclamationmark.triangle.fill")
        }
    }

    private func resetWindow() {
        #if os(macOS)
        discardSpareWebView()
        #endif
        logFlushTask?.cancel()
        logFlushTask = nil
        logLines = []
        try? FileManager.default.removeItem(at: logFile)
        tabs.forEach { $0.retire() }
        recent = []
        split = []
        closeGlance()
        httpHosts = []
        cookieSites = []
        tabs = [Browser(session: self)]   // new web views are the only way to drop the back/forward history
        discardPrivateSessionIfUnused()
        removeEmptyGroups()
        select(tabs[0])
    }

}

/// Extensions see the normal tabs in this profile's window.
extension Session: WKWebExtensionWindow {
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { tabs.filter { !$0.isPrivate } }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { current.isPrivate ? nil : current }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }
}
