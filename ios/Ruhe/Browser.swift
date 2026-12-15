import AVFoundation
import CoreLocation
import PublicSuffixList
#if os(macOS)
import AppKit
import Network
#else
import UIKit
#endif
import WebKit

struct Notice: Equatable {
    let id = UUID()
    var text: String
    var symbol = "hand.raised.fill"
    /// What was blocked, so the user can still open it on purpose.
    var url: URL?
    /// A button of its own instead of "Open".
    var action: (title: String, run: @MainActor () -> Void)?
    var failedConnection: WebsiteOrigin?

    static func == (a: Notice, b: Notice) -> Bool { a.id == b.id }
}

/// One tab: its web view plus the rules that keep pages from opening popups, hijacking the tab or
/// jumping into other apps. A tab can sleep: then it has no web view and no page process, only its
/// address, history and reading position.
@MainActor @Observable
final class Browser: NSObject, WKNavigationDelegate, WKUIDelegate {
    @ObservationIgnored var session: Session
    /// Nil while the tab sleeps. The tab in front always has one.
    private(set) var webView: WKWebView!
    private(set) var url: URL?
    private(set) var title: String?
    private(set) var progress = 0.0
    private(set) var isLoading = false
    private var webCanGoBack = false
    var canGoBack: Bool {
        #if os(macOS)
        if canDismissPageFailure { return true }
        #endif
        return webCanGoBack
    }
    private(set) var canGoForward = false
    private(set) var notice: Notice?
    private(set) var preview: Data?
    /// Cached decoded thumbnail so `TabOverview` and tab-wake overlays never decode JPEG bytes on the UI thread.
    private(set) var previewImage: BrowserImage?
    /// True once the current web view has committed a document (used to fade out the wake snapshot cleanly).
    private(set) var hasCommittedPage = false
    /// False when an HTTPS document loads insecure subresources (mixed content).
    private(set) var hasOnlySecureContent = true
    /// Keeps this tab awake past the normal awake limit and memory-pressure sleep (RAM-only).
    var keepsAwake = false
    /// A video has played on this page, so the picture-in-picture button has something to act on.
    private(set) var hasVideo = false
    #if os(macOS)
    static let webViewDidAttach = Notification.Name("PouBrowser.webViewDidAttach")
    let dragID = UUID()
    private(set) var pageFailure: MacPageFailure?
    @ObservationIgnored private var macNavigation: WKNavigation?
    @ObservationIgnored private var nextMacRequest: URLRequest?
    @ObservationIgnored private var macRequest: URLRequest?
    @ObservationIgnored private var reconnectAttempt: URL?
    private var hoverPreviewAddress: URL?
    private(set) var hoverPreviewImage: BrowserImage?
    @ObservationIgnored private var hoverPreviewRevision: UUID?
    @ObservationIgnored private var hoverPreviewScrollY = 0.0
    var hoverPreview: BrowserImage? {
        guard !isPrivate, !isTemporaryPopup, !isLoading, let address, address == hoverPreviewAddress else { return nil }
        return hoverPreviewImage
    }
    var hoverPreviewTitle: String {
        if let pageTitle = webView?.title, !pageTitle.isEmpty, hasCommittedPage, !isLoading { return pageTitle }
        if webView == nil, !label.isEmpty { return label }
        return address?.host ?? L("Neuer Tab", "New Tab")
    }
    var showsFindBar = false {
        didSet {
            if !showsFindBar {
                findMatch = nil
                findMatchCount = nil
                findRequest = nil
            }
        }
    }
    var findText = "" {
        didSet {
            guard findText != oldValue else { return }
            findMatch = nil
            findMatchCount = nil
            if showsFindBar, !findText.isEmpty { find(.forward) }
        }
    }
    var findMatch: Bool?
    var findMatchCount: Int?
    var findFocusRequest = 0
    @ObservationIgnored var findRequest: UUID?
    @ObservationIgnored private var scrollRestoreTask: Task<Void, Never>?
    #endif
    /// Native policy decisions on the current document, kept only in the open tab.
    private(set) var protectionLog = BrowserProtectionLog()

    @ObservationIgnored private var observations = [NSKeyValueObservation]()
    @ObservationIgnored private var previewRequest: UUID?
    @ObservationIgnored private var controller: WKUserContentController!
    /// Frame hosts that already got their filter script on the page in front.
    @ObservationIgnored private var frameHosts = Set<String>()
    @ObservationIgnored private var hasExtendedCSSLoaded = false
    /// Whether the page in front is filtered: its frames follow it.
    @ObservationIgnored private var pageFiltered = true
    /// Page the user is on. A script may not leave its site on its own.
    @ObservationIgnored private var committed: URL?
    private var certificateErrorOrigin: WebsiteOrigin?
    private(set) var navigationRevision = UUID()
    @ObservationIgnored private var recentNavigationActivation: BrowserLink.Activation?
    #if os(macOS)
    @ObservationIgnored private var activeMacContextMenu: NSMenu?
    @ObservationIgnored private var macContextMenuRevision = UUID()
    #endif
    /// A main-frame load has started and not yet shown its page.
    @ObservationIgnored private var loading = false
    /// That load was started by the user, so its server redirects may leave the site.
    @ObservationIgnored private var chainTrusted = false
    /// Where the user's own load is going until its page shows, to restart it after a script hijacked it.
    @ObservationIgnored private var userTarget: URL?
    @ObservationIgnored private var restarting = false
    /// The next main-frame navigation is ours (address bar, "Öffnen", restore).
    @ObservationIgnored private var ownLoad = false
    @ObservationIgnored private var last = (user: false, cross: false, url: URL?.none)
    @ObservationIgnored private var popup: BrowserPopup?
    @ObservationIgnored private(set) weak var popupOpener: Browser?
    #if os(macOS)
    @ObservationIgnored private(set) var returnTabID: UUID?

    func rememberOpener(_ opener: Browser?) {
        // Only a private tab may remember a private origin. Never expose a WebKit opener.
        guard let opener, opener.session === session, isPrivate || !opener.isPrivate else { return }
        returnTabID = opener.dragID
    }
    #endif
    var isTemporaryPopup: Bool { popup != nil }

    /// Where the user's finger last left the page. Only finger scrolling counts: WebKit resets the
    /// offset by itself when the page's process goes away.
    @ObservationIgnored private(set) var scrollY = 0.0
    /// The bars slide away while the reader scrolls down and come back on the first bit of scrolling up.
    private(set) var barsHidden = false
    /// How far the finger has scrolled in one direction, and when the bars last moved.
    @ObservationIgnored private var travel = 0.0
    @ObservationIgnored private var lastY = 0.0
    @ObservationIgnored private var barsMoved = Date.distantPast
    /// Reading position to return to once the reloading page has finished.
    @ObservationIgnored private var pendingScroll: Double?
    /// A tab restored at launch loads only when the user comes to it.
    private var deferred: URL?
    @ObservationIgnored private(set) var cleansDeferredURL: Bool
    /// iOS ended the page's process while the tab was hidden.
    @ObservationIgnored private var needsReload = false

    /// Whether this tab's web view was created with picture-in-picture allowed. WebKit reads that once.
    @ObservationIgnored private var builtFloating = true
    /// The address last asked for, for a tab whose process dies before its first page shows.
    @ObservationIgnored private var requested: URL?
    @ObservationIgnored private var openRequest: UUID?
    @ObservationIgnored private var staysUntilLoad = false
    @ObservationIgnored private var crashes = 0
    @ObservationIgnored private var lastCrash = Date.distantPast

    /// The tab's sound is off (Chrome's "Tab stummschalten"); kept when the tab sleeps and wakes.
    private(set) var isMuted = false

    /// Developer tools (`DevTools.swift`): console lines of the page in front.
    var devConsole = DevConsole()
    let elementInspector = ElementInspector()
    @ObservationIgnored var capturesConsole = false
    @ObservationIgnored private var recentCopy: (text: String, time: TimeInterval)?
    #if os(iOS)
    @ObservationIgnored private var cancelPresentedWebPrompt: (() -> Void)?
    #endif
    var allowsExternalInspection = false {
        didSet { webView?.isInspectable = allowsExternalInspection && !isPrivate && !isTemporaryPopup }
    }

    /// Downloads that still use this tab's WebKit session.
    @ObservationIgnored var activeDownloads = Set<UUID>()
    /// Pinned tabs stay at the front of the strip, small, without a close button (as in Chrome).
    var isPinned = false
    var groupID: UUID?
    @ObservationIgnored var lastSelectedAt = Date.now

    /// Frame whose video played last, to reach that video when the app leaves the screen.
    @ObservationIgnored private var mediaFrame: WKFrameInfo?

    /// Back/forward list and page state of a sleeping tab.
    @ObservationIgnored private var state: Any?
    #if os(macOS)
    @ObservationIgnored private var sleepingHistory: [URL] = []
    @ObservationIgnored private var sleepingHistoryGeneration: Int?
    #endif
    /// A hidden tab that plays sound is not put to sleep.
    private(set) var isPlaying = false

    private static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// The address to remember for this tab, loaded or not yet.
    var address: URL? {
        #if os(macOS)
        if let pageFailure { return pageFailure.url }
        #endif
        return url ?? deferred ?? requested
    }

    #if os(macOS)
    var chromeWebStoreItem: ChromeWebStore.Item? {
        guard session.current === self, !session.isProfileHidden, !isPrivate, !isTemporaryPopup,
              hasCommittedPage, !loading, !isLoading, let url, let view = webView, !view.isLoading,
              view.url == url, let origin = WebsiteOrigin(url), WebsiteOrigin(committed) == origin else { return nil }
        return ChromeWebStore.Item(page: url)
    }
    #endif
    var label: String {
        if let title, !title.isEmpty { return title }
        return address?.host?.replacing(/^www\./, with: "") ?? L("Neuer Tab", "New tab")
    }

    private func scriptsAllowed(on url: URL?) -> Bool {
        !session.scriptlessSites.contains(Self.site(url) ?? "")
    }

    private func popupsAllowed(on url: URL?) -> Bool {
        session.popupSites.contains(Self.site(url) ?? "")
    }

    private func filteringAllowed(on url: URL?) -> Bool {
        !session.unfilteredSites.contains(Self.site(url) ?? "")
    }

    private func desktopAllowed(on url: URL?) -> Bool {
        session.desktopSites.contains(Self.site(url) ?? "")
    }

    /// The ad blocker for the site in front: filter lists, hidden ad areas and script rules.
    var filteringAllowed: Bool {
        get {
            #if os(macOS)
            return canChangeSiteFiltering && filteringAllowed(on: address)
            #else
            return filteringAllowed(on: address)
            #endif
        }
        set {
            #if os(macOS)
            guard canChangeSiteFiltering else { return }
            #endif
            guard let site = Self.site(address) else { return }
            session.setFiltering(allowed: newValue, on: site)
            reload()
        }
    }

    #if os(macOS)
    var canChangeSiteFiltering: Bool { session.profile.trackingProtection.rules(isPrivate: isPrivate).lists }
    #endif

    /// Real popup windows for sign-ins (Google, PayPal, 3-D Secure). They open as a tab and keep `window.opener`.
    var popupsAllowed: Bool {
        get { popupsAllowed(on: address) }
        set {
            guard let site = Self.site(address) else { return }
            session.setPopups(allowed: newValue, on: site)
        }
    }

    var scriptsAllowed: Bool {
        get { scriptsAllowed(on: address) }
        set {
            guard let site = Self.site(address) else { return }
            session.setScripts(allowed: newValue, on: site)
        }
    }

    /// Page zoom of the site in front (1 = 100 %).
    var zoom: Double { session.zoom(on: Self.site(address)) }

    /// `step` +0.1 or -0.1; nil resets to 100 %. Applies now and to every later page of the site.
    func changeZoom(by step: Double?) {
        guard let site = Self.site(address) else { return }
        session.setZoom(step.map { zoom + $0 }, on: site)
        webView?.pageZoom = zoom
    }

    var desktopMode: Bool {
        get { desktopAllowed(on: address) }
        set {
            guard let site = Self.site(address) else { return }
            session.setDesktop(enabled: newValue, on: site)
            applyUserAgent(for: address)
            reload()
        }
    }

    /// A private tab keeps cookies and storage in memory only, records no history and is not restored.
    let isPrivate: Bool
    /// Mac: the link under the pointer, shown at the bottom left.
    var hoverLink = ""
    /// alert/confirm/prompt shown on this page. Pages that loop them get no more after a few.
    @ObservationIgnored var dialogs = 0

    init(session: Session, url: URL? = nil, title: String? = nil, scroll: Double = 0, isPrivate: Bool = false,
         cleansDeferredURL: Bool = true) {
        self.session = session
        self.isPrivate = isPrivate
        self.cleansDeferredURL = cleansDeferredURL
        super.init()
        deferred = url   // the web view comes when the tab is first looked at
        if let title, !title.isEmpty { self.title = title }
        scrollY = scroll
    }

    // MARK: Actions

    func go(_ input: String, inNewTab: Bool = false) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let settings = session.profile.searchSettings
        let address: URL?
        let cleaning: Bool
        if let shortcut = settings.shortcut(for: text) {
            address = shortcut.engine.url(for: shortcut.query)
            cleaning = false
        } else if let url = Self.typedAddress(for: text) {
            address = url
            cleaning = true
        } else {
            address = settings.selected.url(for: text)
            cleaning = false
        }
        if let address {
            #if os(macOS)
            if inNewTab {
                session.openInNewTab(address, from: self, cleaning: cleaning)
                return
            }
            #endif
            open(address, cleaning: cleaning)
        } else {
            show(L("Die Suchanfrage passt nicht zur Suchadresse.", "The search term does not fit the search address."))
        }
    }

    func open(_ rawURL: URL, cleaning: Bool = true) {
        #if os(macOS)
        reconnectAttempt = nil
        #endif
        loadAddress(rawURL, cleaning: cleaning)
    }

    private func loadAddress(_ rawURL: URL, cleaning: Bool) {
        guard let view = webView else { return }
        #if os(macOS)
        if pageFailure != nil {
            clearPageFailure()
        }
        #endif
        clearNavigationActivation()
        let token = UUID()
        openRequest = token
        let targetURL = cleaning ? Self.cleanURL(rawURL) : rawURL
        cleansDeferredURL = cleaning
        ownLoad = true
        notice = nil
        pendingScroll = nil
        deferred = nil
        needsReload = false
        requested = targetURL
        applyUserAgent(for: targetURL)
        if (session.blocker.isReady || Session.off("noLists")) && !session.profile.needsBlockListPreparation {
            view.load(URLRequest(url: targetURL))
        } else {
            Task { [weak self, weak view] in
                guard let self else { return }
                if !Session.off("noLists") { await self.session.blocker.waitUntilReady() }
                await self.session.profile.prepareBlockList()
                guard let view, self.webView === view, self.openRequest == token, self.requested == targetURL else { return }
                self.ownLoad = true
                view.load(URLRequest(url: targetURL))
            }
        }
    }

    /// The tab comes to the front: load what was put off while it was hidden.
    func activate() {
        if webView == nil {
            wake()
            return
        }
        #if os(iOS)
        if builtFloating != session.floatsVideo, !isTemporaryPopup, !session.hasPopup(from: self) {
            // WebKit reads that setting only when a web view is created: swap in a new one.
            if !session.floatsVideo { webView?.closeAllMediaPresentations {} }
            sleep()
            wake()
            return
        }
        #endif
        if let url = deferred {
            let position = scrollY
            open(url, cleaning: cleansDeferredURL)
            pendingScroll = position
        } else if needsReload {
            needsReload = false
            webView.reload()
        }
    }

    /// A web view that is dropped goes on playing its sound unless it is told to stop.
    func retire() {
        #if os(macOS)
        dismissMacContextMenu()
        webView?.removeFromSuperview()
        macNavigation = nil
        macRequest = nil
        nextMacRequest = nil
        #else
        dismissWebPrompt()
        #endif
        previewRequest = nil
        openRequest = nil
        recentNavigationActivation = nil
        devConsole.invalidateEvaluation()
        protectionLog = BrowserProtectionLog()
        elementInspector.cancel(webView)
        elementInspector.reset()
        allowsExternalInspection = false
        webView?.pauseAllMediaPlayback()
        webView?.closeAllMediaPresentations {}
        webView?.stopLoading()
        webView?.navigationDelegate = nil   // its dying process must not report into the tab's new view
        webView?.uiDelegate = nil
        controller?.removeAllScriptMessageHandlers(from: ElementInspector.world)
        controller?.removeAllScriptMessageHandlers()
        controller?.removeAllUserScripts()
        controller?.removeAllContentRuleLists()
        controller = nil
    }

    /// Gives up the web view and with it the page's process and memory.
    func sleep() {
        guard webView != nil, !isTemporaryPopup, !session.hasPopup(from: self) else { return }
        if url != nil { state = webView.interactionState }
        #if os(macOS)
        sleepingHistory = navigationURLs(in: webView)
        sleepingHistoryGeneration = session.library.historyDeletionGeneration
        #endif
        if deferred == nil { deferred = url }
        retire()
        observations = []
        webView = nil
        url = nil
        committed = nil
        hasCommittedPage = false
        hasOnlySecureContent = true
        isPlaying = false
        log("TAB schläft: \(label)")
    }

    #if os(macOS)
    func closedTabNavigation() -> (state: Any, historyGeneration: Int)? {
        guard !isPrivate, !isTemporaryPopup else { return nil }
        let generation = session.library.historyDeletionGeneration
        let urls: [URL]
        let interaction: Any?
        if let webView {
            urls = navigationURLs(in: webView)
            interaction = webView.interactionState
        } else {
            guard sleepingHistoryGeneration == generation else { return nil }
            urls = sleepingHistory
            interaction = state
        }
        guard let interaction, urls.count > 1, urls.allSatisfy({ url in
            guard BrowserLink.webURL(url) != nil, let site = Self.site(url) else { return false }
            return !session.blockedSites.contains(site) && !session.forgetSites.contains(site)
        }) else { return nil }
        return (interaction, generation)
    }

    private func navigationURLs(in view: WKWebView) -> [URL] {
        let list = view.backForwardList
        guard let current = list.currentItem else { return [] }
        return (list.backList + [current] + list.forwardList).map(\.url)
    }

    func restoreClosedTabNavigation(_ navigation: (state: Any, historyGeneration: Int)?) {
        if let navigation, navigation.historyGeneration == session.library.historyDeletionGeneration {
            state = navigation.state
        }
    }
    #endif

    private func wake() {
        makeWebView()
        let position = scrollY
        if let state {
            self.state = nil
            requested = deferred
            deferred = nil
            applyUserAgent(for: requested)
            pendingScroll = position
            if (session.blocker.isReady || Session.off("noLists")) && !session.profile.needsBlockListPreparation {
                webView.interactionState = state   // brings back the back/forward list and loads the page
            } else {
                #if os(macOS)
                let revision = navigationRevision
                #endif
                Task { [weak self] in
                    guard let self else { return }
                    if !Session.off("noLists") { await self.session.blocker.waitUntilReady() }
                    await self.session.profile.prepareBlockList()
                    guard let view = self.webView, view.url == nil else { return }
                    #if os(macOS)
                    guard self.navigationRevision == revision else { return }
                    #endif
                    view.interactionState = state
                }
            }
        } else if let url = deferred {
            #if os(macOS)
            if session.current === self, !isPrivate, !isTemporaryPopup, session.split.isEmpty, let view = webView {
                session.attachRegularWebView?(view)
            }
            #endif
            open(url, cleaning: cleansDeferredURL)
            pendingScroll = position
        } else {
            // Prewarm the WebContent process on an idle start tab without changing its URL or history.
            #if os(macOS)
            // Give the address field time to take focus before WebKit starts the process.
            let revision = navigationRevision
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self, weak view = webView] in
                guard let self, let view, self.webView === view, self.session.current === self,
                      self.navigationRevision == revision, self.address == nil, !view.isLoading else { return }
                view.evaluateJavaScript("0", in: nil, in: .defaultClient)
            }
            #else
            webView.evaluateJavaScript("0", in: nil, in: .defaultClient)
            #endif
        }
    }

    func reload() {
        guard let webView else { return }
        #if os(macOS)
        if let failure = pageFailure {
            if failure.reason == .crashed, failure.url == committed, webView.reload() != nil { return }
            open(failure.url, cleaning: false)
            return
        }
        #endif
        if webView.url == nil, let address {
            let position = scrollY
            open(address, cleaning: cleansDeferredURL)
            pendingScroll = position
        } else {
            webView.reload()
        }
    }

    func goBack() {
        #if os(macOS)
        if canDismissPageFailure {
            clearPageFailure()
            return
        }
        #endif
        webView?.goBack()
    }

    #if os(macOS)
    private var canDismissPageFailure: Bool {
        guard let failure = pageFailure, failure.replacesCommittedPage, let committed else { return false }
        return webView?.backForwardList.currentItem?.url == committed
    }

    private func clearPageFailure() {
        hasCommittedPage = canDismissPageFailure
        pageFailure = nil
        certificateErrorOrigin = nil
        navigationRevision = UUID()
        notice = nil
    }

    func retryWhenNetworkReturns(_ failure: MacPageFailure) async {
        guard failure.retryOnReconnect, !isTemporaryPopup else { return }
        let updates = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { updates.continuation.yield($0.status == .satisfied) }
        monitor.start(queue: .global(qos: .utility))
        defer { monitor.cancel(); updates.continuation.finish() }

        var wasOffline = false
        for await online in updates.stream {
            guard !Task.isCancelled, pageFailure == failure, session.current === self, !session.isProfileHidden,
                  webView?.window?.isKeyWindow != false else { return }
            if !online { wasOffline = true }
            if online, wasOffline || reconnectAttempt != failure.url {
                // Start a GET through the normal policy. WebKit reload can submit a form again.
                reconnectAttempt = failure.url
                loadAddress(failure.url, cleaning: false)
                return
            }
        }
    }
    #endif

    func refreshPopupPreference() {
        guard webView != nil, !isTemporaryPopup, !session.hasPopup(from: self) else { return }
        if session.current === self { reload() } else { needsReload = true }
    }

    func findInPage() {
        guard let webView, hasCommittedPage else { return }
        #if os(macOS)
        showsFindBar = true
        findFocusRequest &+= 1
        #else
        webView.findInteraction?.presentFindNavigator(showingReplace: false)
        #endif
    }

    /// Keep a small, in-memory preview even if the tab's web view goes to sleep.
    func capturePreview() {
        guard let webView, webView.window != nil, committed != nil, !webView.bounds.isEmpty else { return }
        #if os(macOS)
        let owner = session
        guard owner.profile.showsTabPreviews, owner.current === self, !isPrivate, !isTemporaryPopup,
              hasCommittedPage, !loading, !webView.isLoading, !isLoading, let page = BrowserLink.webURL(webView.url),
              page == address else { return }
        let revision = navigationRevision
        guard hoverPreviewImage == nil || hoverPreviewAddress != page || hoverPreviewRevision != revision ||
              abs(scrollY - hoverPreviewScrollY) >= 20 else { return }
        let capturedScrollY = scrollY
        let ownerID = ObjectIdentifier(owner)
        #endif
        let request = UUID()
        previewRequest = request
        let config = WKSnapshotConfiguration()
        let bounds = webView.bounds
        config.rect = CGRect(origin: .zero, size: .init(width: bounds.width, height: min(bounds.height, bounds.width * 0.75)))
        config.snapshotWidth = 180
        config.afterScreenUpdates = false
        webView.takeSnapshot(with: config) { [weak self, weak webView] image, _ in
            guard let self, self.previewRequest == request else { return }
            self.previewRequest = nil
            #if os(macOS)
            guard ObjectIdentifier(self.session) == ownerID, self.session.profile.showsTabPreviews,
                  self.navigationRevision == revision, let webView, self.webView === webView,
                  self.address == page, webView.url == page, let image else { return }
            self.hoverPreviewImage = image
            self.hoverPreviewAddress = page
            self.hoverPreviewRevision = revision
            self.hoverPreviewScrollY = capturedScrollY
            #else
            if let image, let data = image.jpegData(compressionQuality: 0.7) {
                self.preview = data
                self.previewImage = image
            }
            #endif
        }
    }

    func discardPreview() {
        previewRequest = nil
        preview = nil
        previewImage = nil
        #if os(macOS)
        discardHoverPreview()
        #endif
    }

    #if os(macOS)
    func discardHoverPreview() {
        previewRequest = nil
        hoverPreviewAddress = nil
        hoverPreviewImage = nil
        hoverPreviewRevision = nil
        hoverPreviewScrollY = 0
    }
    #endif

    /// Tells the page's video that the app is leaving the screen, so the pause iOS is about to cause gets undone.
    func leaving(floating: Bool) {
        #if os(macOS)
        // The Mac pauses nothing when another app comes to the front: no pause to undo, no full screen to close.
        if floating { runInMediaFrame("ruheFloat()") }
        #else
        if !floating { webView?.closeAllMediaPresentations {} }
        runInMediaFrame(floating ? "ruheLeaving(); ruheFloat()" : "ruheLeaving()")
        #endif
    }
    func returned() { runInMediaFrame("ruheBack(); ruheLand()") }
    /// Shows the track and jumps to a line of dialogue, so a screenshot can prove it is drawn.
    private static let subtitleTest = """
        ruheSubtitles(true); setTimeout(() => {
            const cue = shown && shown.cues && [...shown.cues].find(cue => cue.startTime > 150);
            if (!cue) return tell('Test: keine Zeile gefunden');
            playing.currentTime = cue.startTime + 0.2;
            tell('Test: springe zu ' + Math.round(cue.startTime) + ' s, Zeile: ' + cue.text.slice(0, 50) + ' · Spuren: '
                + [...playing.textTracks].map(track => track.kind + '/' + track.mode + '/' + (track.cues ? track.cues.length : '-')).join(', '));
        }, 2000)
        """

    /// The picture-in-picture button. Asked for while the app is in front, which iOS accepts more
    /// readily than a request made in the moment of leaving.
    func toggleFloat() {
        // `-testSubtitles YES`: the button shows the subtitle track in the page, for simulators without picture-in-picture.
        runInMediaFrame(Session.off("testSubtitles") ? Self.subtitleTest : "ruheToggleFloat()")
    }

    /// `pouVideo` from `Resources/media.js`, in the frame whose video played last (else the page itself).
    func videoTool(_ action: String, _ value: Double) {
        guard let webView else { return }
        Task {
            let answer = try? await webView.callAsyncJavaScript("return pouVideo(action, value)", arguments: ["action": action, "value": value],
                                                                in: mediaFrame, contentWorld: .defaultClient) as? String
            let parts = (answer ?? "none").split(separator: ":")
            let number = parts.count > 1 ? Double(parts[1]) ?? 0 : 0
            switch parts.first {
            case "speed": show(L("Tempo ", "Speed ") + number.formatted() + "×", symbol: "speedometer")
            case "seek": show((number > 0 ? "+" : "") + number.formatted() + " s", symbol: "goforward")
            case "boost": show(L("Lautstärke ", "Volume ") + "\(Int(number * 100)) %", symbol: "speaker.wave.3")
            case "boost-foreign": show(L("Lauter geht hier nicht: Ton kommt von fremdem Server", "Can't boost: sound comes from another server"),
                                       symbol: "speaker.slash")
            default: show(L("Kein Video gefunden", "No video found"), symbol: "play.slash")
            }
        }
    }

    /// Chrome's and Safari's "Copy link to highlight": the address with a text fragment (`#:~:text=`) of the selection.
    func copyHighlightLink() {
        guard let webView, let page = address else { return }
        Task {
            let selected = (try? await webView.evaluateJavaScript("String(getSelection())", in: nil, contentWorld: .defaultClient) as? String) ?? ""
            guard let link = Self.highlightLink(page, selected) else {
                return show(L("Erst Text auf der Seite markieren", "Select text on the page first"), symbol: "character.cursor.ibeam")
            }
            copyToClipboard(link.absoluteString)
            show(L("Link zur Textstelle kopiert", "Link to highlight copied"), symbol: "link")
        }
    }

    /// The whole text when short, else its first and last five words (`start,end`). `-`, `,` and `&` are escaped too.
    nonisolated static func highlightLink(_ page: URL, _ selected: String) -> URL? {
        let words = selected.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return nil }
        let encode = { (text: String) in
            text.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "-,&#=?+")))
                ?? text
        }
        let fragment = words.count <= 10 && selected.count <= 300
            ? encode(words.joined(separator: " "))
            : encode(words.prefix(5).joined(separator: " ")) + "," + encode(words.suffix(5).joined(separator: " "))
        var components = URLComponents(url: page, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return components?.url.flatMap { URL(string: $0.absoluteString + "#:~:text=" + fragment) }
    }

    private func runInMediaFrame(_ call: String) {
        guard let mediaFrame, let webView else { return }
        webView.evaluateJavaScript(call, in: mediaFrame, in: .defaultClient)
    }

    /// Private tabs leave no trace: the log is a file on disk.
    func log(_ entry: String) { if !isPrivate, !isTemporaryPopup { session.log(entry) } }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        if let webView { Self.mute(webView, muted) }
    }

    /// WebKit's own page mute (`_setPageMuted:`, private, checked first; 1 = audio muted), as Safari uses it.
    private static func mute(_ view: WKWebView, _ muted: Bool) {
        typealias SetMuted = @convention(c) (AnyObject, Selector, UInt) -> Void
        let selector = NSSelectorFromString("_setPageMuted:")
        guard view.responds(to: selector) else { return }
        unsafeBitCast(view.method(for: selector), to: SetMuted.self)(view, selector, muted ? 1 : 0)
    }

    nonisolated static func destination(for text: String, engine: SearchEngine = SearchEngine.all[0]) -> URL? {
        typedAddress(for: text).map(cleanURL) ?? engine.url(for: text)
    }

    private nonisolated static func typedAddress(for text: String) -> URL? {
        // "localhost:8080" has no dot but is an address; it is served without TLS.
        let local = text.lowercased().hasPrefix("localhost")
        if !text.contains(" "), text.contains(".") || text.contains("://") || local,
           let url = URL(string: text.contains("://") ? text : (local ? "http://" : "https://") + text), url.host != nil {
            return url
        }
        return nil
    }

    /// Strips known ad and campaign click-ID parameters while leaving login/OAuth callbacks untouched.
    nonisolated static func cleanURL(_ url: URL) -> URL {
        if let target = unwrapped(url) { return cleanURL(target) }
        #if os(macOS)
        let url = desktopYouTubeURL(url)
        #endif
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.query != nil,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems, !items.isEmpty else { return url }
        guard !BrowserLink.isSignInPath(components.path) else { return url }
        let filtered = items.filter { !BrowserLink.trackingParameters.contains($0.name.lowercased()) }
        guard filtered.count != items.count else { return url }
        components.queryItems = filtered.isEmpty ? nil : filtered
        return components.url ?? url
    }

    #if os(macOS)
    /// Old tabs and shared mobile links should open the same video in the Mac player.
    private nonisolated static func desktopYouTubeURL(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.host?.lowercased() == "m.youtube.com",
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              parts.user == nil, parts.password == nil, parts.port == nil else { return url }
        parts.scheme = "https"
        parts.host = "www.youtube.com"
        if let items = parts.percentEncodedQueryItems {
            let filtered = items.filter { !($0.name == "ra" && $0.value == "m") && !($0.name == "app" && $0.value == "m") }
            parts.percentEncodedQueryItems = filtered.isEmpty ? nil : filtered
        }
        return parts.url ?? url
    }
    #endif

    /// The home network and this device, which mostly have no HTTPS: localhost, LAN addresses, `.local`, single names.
    nonisolated static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return true }
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") || !host.contains(".") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") || host == "::1" }
        return parts[0] == 10 || parts[0] == 127 || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 169 && parts[1] == 254)
    }

    /// Link wrappers that only bounce to the real address and log the click (Brave's "debouncing").
    nonisolated static func unwrapped(_ url: URL) -> URL? {
        guard let host = url.host?.lowercased(), let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let path = components.path.lowercased()
        let names: [String]
        if bare.hasPrefix("google.") && path == "/url" { names = ["q", "url"] }
        else if (bare == "l.facebook.com" || bare == "lm.facebook.com") && path == "/l.php" { names = ["u"] }
        else if bare == "l.instagram.com" { names = ["u"] }
        else if bare == "out.reddit.com" { names = ["url"] }
        else if (bare == "youtube.com" || bare == "m.youtube.com") && path == "/redirect" { names = ["q"] }
        else if bare.hasSuffix(".safelinks.protection.outlook.com") { names = ["url"] }
        else if bare == "steamcommunity.com" && path.hasPrefix("/linkfilter") { names = ["url", "u"] }
        else if bare == "vk.com" && path == "/away.php" { names = ["to"] }
        else if bare == "slack-redir.net" && path == "/link" { names = ["url"] }
        else { return nil }
        let value = names.lazy.compactMap { name in components.queryItems?.first { $0.name == name }?.value }.first
        return value.flatMap { BrowserLink.webURL(URL(string: $0)) }
    }

    /// Registrable domain ("bbc.co.uk" for "www.bbc.co.uk"): the unit a script may not leave by itself.
    nonisolated static func site(_ url: URL?) -> String? {
        guard let host = url?.host?.lowercased() else { return nil }
        return PublicSuffixList.effectiveTLDPlusOne(host) ?? host
    }

    // MARK: Setup

    private func applyUserAgent(for targetURL: URL?) {
        #if os(iOS)
        guard !Session.off("noAgent"), !Session.off("plain"), !Session.off("plainConfig") else { return }
        webView?.customUserAgent = desktopAllowed(on: targetURL) ? Self.desktopUserAgent : nil
        #endif
    }

    /// A popup the page opened: its web view must be built from WebKit's configuration, which ties it to the opener.
    func adopt(_ configuration: WKWebViewConfiguration, popup: BrowserPopup, opener: Browser) -> WKWebView {
        self.popup = popup
        popupOpener = opener
        makeWebView(using: configuration)
        return webView
    }

    #if os(macOS)
    static func makeSpareWebView(in session: Session) -> (webView: WKWebView, controller: WKUserContentController, handler: WeakMessageHandler) {
        let config = WKWebViewConfiguration()
        let handler = WeakMessageHandler(nil)
        let controller = session.makeController(handler: handler, isPrivate: false, isTemporaryPopup: false)
        session.pageScripts().forEach(controller.addUserScript)
        config.userContentController = controller
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = Session.off("autoplay") ? [] : .audio
        config.webExtensionController = session.extensions.controller
        config.preferences.isElementFullscreenEnabled = true
        if !Session.off("noAgent") {
            let systemVersion = ProcessInfo.processInfo.operatingSystemVersion
            let browserVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
            config.applicationNameForUserAgent =
                "Version/\(systemVersion.majorVersion).\(systemVersion.minorVersion) Safari/605.1.15 PouBrowser/\(browserVersion)"
        }
        config.websiteDataStore = session.profile.websiteDataStore
        config.upgradeKnownHostsToHTTPS = true
        config.preferences.isFraudulentWebsiteWarningEnabled = true
        if #available(macOS 27, *), !Session.off("plain"), !Session.off("plainConfig"), !Session.off("plainPolicy") {
            config.defaultWebpagePreferences.globalPrivacyControlEnabled = true
        }
        let view = ContextMenuWebView(frame: .zero, configuration: config)
        view.allowsMagnification = true
        return (view, controller, handler)
    }
    #endif

    private func makeWebView(using given: WKWebViewConfiguration? = nil) {
        #if os(macOS)
        let view: WKWebView
        if given == nil, let spare = session.takeSpareWebView(for: self) {
            view = spare.0
            controller = spare.1
            builtFloating = session.floatsVideo
        } else {
            var config = given ?? WKWebViewConfiguration()
            controller = session.makeController(for: self)
            session.pageScripts().forEach(controller.addUserScript)
            config.userContentController = controller
            config.preferences.javaScriptCanOpenWindowsAutomatically = false
            // Sound needs a tap, as in Safari. Asking a tap for every video (`.all`) also keeps players from
            // loading any video data, and one that waits for that data never shows its play button (kaa.to).
            config.mediaTypesRequiringUserActionForPlayback = Session.off("autoplay") ? [] : .audio
            // Private tabs get their own throwaway storage and no extensions, which could read along.
            // A popup keeps its opener's configuration. A regular tab opts in to this profile's extensions.
            if given == nil && !isPrivate {
                config.webExtensionController = session.extensions.controller
            }
            builtFloating = session.floatsVideo
            // Players then fill the screen with their own controls and subtitles, as in Safari on the Mac.
            config.preferences.isElementFullscreenEnabled = true
            // Mac Safari's tail, so sites serve their desktop pages.
            if !Session.off("noAgent") {
                let systemVersion = ProcessInfo.processInfo.operatingSystemVersion
                let browserVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
                config.applicationNameForUserAgent =
                    "Version/\(systemVersion.majorVersion).\(systemVersion.minorVersion) Safari/605.1.15 PouBrowser/\(browserVersion)"
            }
            if given == nil && (Session.off("plain") || Session.off("plainConfig")) {   // diagnosis: a web view with nothing of ours but the log
                config = WKWebViewConfiguration()
                controller = session.makeController(for: self)
                controller.removeAllContentRuleLists()
                session.pageScripts().forEach(controller.addUserScript)
                config.userContentController = controller
            }
            if given == nil { config.websiteDataStore = isPrivate ? session.privateDataStore() : session.profile.websiteDataStore }
            config.upgradeKnownHostsToHTTPS = true
            config.preferences.isFraudulentWebsiteWarningEnabled = true
            if #available(macOS 27, *), !Session.off("plain"), !Session.off("plainConfig"), !Session.off("plainPolicy") {
                config.defaultWebpagePreferences.globalPrivacyControlEnabled = true
            }
            let created = ContextMenuWebView(frame: .zero, configuration: config)
            created.allowsMagnification = true
            view = created
        }
        #else
        var config = given ?? WKWebViewConfiguration()
        controller = session.makeController(for: self)
        session.pageScripts().forEach(controller.addUserScript)
        config.userContentController = controller
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = Session.off("autoplay") ? [] : .audio
        config.allowsInlineMediaPlayback = true
        if given == nil && !isPrivate {
            config.webExtensionController = session.extensions.controller
        }
        config.allowsPictureInPictureMediaPlayback = session.floatsVideo
        builtFloating = session.floatsVideo
        if !Session.off("noAgent") { config.applicationNameForUserAgent = "Version/\(UIDevice.current.systemVersion) Mobile/15E148 Safari/604.1" }
        if given == nil && (Session.off("plain") || Session.off("plainConfig")) {
            config = WKWebViewConfiguration()
            controller = session.makeController(for: self)
            controller.removeAllContentRuleLists()
            session.pageScripts().forEach(controller.addUserScript)
            config.userContentController = controller
        }
        if given == nil { config.websiteDataStore = isPrivate ? session.privateDataStore() : session.profile.websiteDataStore }
        config.upgradeKnownHostsToHTTPS = true
        config.preferences.isFraudulentWebsiteWarningEnabled = true
        let view = WKWebView(frame: .zero, configuration: config)
        #endif
        if session.isProfileHidden { view.setAllMediaPlaybackSuspended(true, completionHandler: nil) }
        view.isInspectable = allowsExternalInspection && !isPrivate && !isTemporaryPopup
        if isMuted { Self.mute(view, true) }
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        #if os(iOS)
        view.isFindInteractionEnabled = true
        // Split view: selecting a pane keeps its toolbar and page actions in sync.
        let click = UITapGestureRecognizer(target: self, action: #selector(clickedIntoView))
        click.cancelsTouchesInView = false
        click.delegate = self
        view.addGestureRecognizer(click)
        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.address != nil {
                self.reload()
            } else {
                refresh.endRefreshing()
            }
        }, for: .valueChanged)
        view.scrollView.refreshControl = refresh
        #endif

        observations = [
            watch(view, \.url) { browser, newURL in
                #if os(macOS)
                if browser.url != nil, browser.url != newURL { browser.discardHoverPreview() }
                #endif
                browser.url = newURL
                if !browser.isPrivate { browser.session.extensions.controller.didChangeTabProperties(.URL, for: browser) }
            },
            watch(view, \.title) { browser, newTitle in
                if let newTitle, !newTitle.isEmpty {
                    browser.title = newTitle
                    if !browser.isPrivate, !browser.isTemporaryPopup, let page = browser.webView?.url {
                        browser.session.library.visited(page, title: newTitle, countsAsVisit: false)
                    }
                }
                if !browser.isPrivate { browser.session.extensions.controller.didChangeTabProperties(.title, for: browser) }
            },
            watch(view, \.estimatedProgress) { $0.progress = $1 },
            watch(view, \.isLoading) { browser, loading in
                browser.isLoading = loading
                if !browser.isPrivate { browser.session.extensions.controller.didChangeTabProperties(.loading, for: browser) }
                #if os(iOS)
                if !loading { browser.webView?.scrollView.refreshControl?.endRefreshing() }
                #endif
            },
            watch(view, \.canGoBack) { $0.webCanGoBack = $1 },
            watch(view, \.canGoForward) { $0.canGoForward = $1 },
            watch(view, \.hasOnlySecureContent) { $0.hasOnlySecureContent = $1 },
        ]
        #if os(iOS)
        observations.append(view.scrollView.observe(\.contentOffset) { [weak self] scroll, _ in
                MainActor.assumeIsolated {
                    self?.moveBars(with: scroll)
                }
        })
        #endif
        committed = nil
        hasCommittedPage = false
        hasOnlySecureContent = true
        protectionLog = BrowserProtectionLog()
        loading = false
        mediaFrame = nil
        hasVideo = false
        isPlaying = false
        webView = view
    }

    private func watch<Value>(
        _ view: WKWebView, _ path: KeyPath<WKWebView, Value> & Sendable, _ set: @escaping (Browser, Value) -> Void
    ) -> NSKeyValueObservation {
        view.observe(path, options: [.initial, .new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                if let self { set(self, view[keyPath: path]) }
            }
        }
    }

    /// `lasting` notices tell the user what to do about the page in front and stay until it is loaded again.
    func show(_ text: String, _ url: URL? = nil, symbol: String = "hand.raised.fill", lasting: Bool = false,
              action: (title: String, run: @MainActor () -> Void)? = nil, failedConnection: WebsiteOrigin? = nil) {
        let shown = Notice(text: text, symbol: symbol, url: url, action: action, failedConnection: failedConnection)
        notice = shown
        staysUntilLoad = lasting
        if !session.isProfileHidden { AccessibilityNotification.Announcement(text).post() }
        if lasting { return }
        Task {
            try? await Task.sleep(for: .seconds(6))
            if notice?.id == shown.id { notice = nil }
        }
    }

    // MARK: Reading position

    /// iOS ends the page's process, or the whole app, when memory runs short in the background. That
    /// cannot be switched off, so the page comes back where the user was reading.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        #if os(macOS)
        dismissMacContextMenu()
        discardHoverPreview()
        #endif
        log("SEITENPROZESS von iOS beendet")
        pendingScroll = scrollY
        navigationRevision = UUID()
        devConsole.invalidateEvaluation()
        hasCommittedPage = false
        protectionLog = BrowserProtectionLog()
        // A page that dies again right after each reload would otherwise reload forever.
        crashes = Date.now.timeIntervalSince(lastCrash) < 30 ? crashes + 1 : 1
        lastCrash = .now
        if committed == nil { deferred = requested }   // nothing to reload yet: load the address again
        guard crashes < 3 else {
            deferred = committed ?? requested   // keeps the address in the bar, so "Neu laden" has something to load
            log("SEITE stürzt wiederholt ab, kein weiteres Neuladen")
            #if os(macOS)
            if let url = BrowserLink.webURL(deferred ?? address) {
                deferred = nil
                needsReload = false
                showPageFailure(.crashed, at: url)
                return
            }
            #endif
            show(L("Die Seite stürzt immer wieder ab. Neu laden versucht es noch einmal.", "This page keeps crashing. Reload tries once more."), symbol: "exclamationmark.triangle.fill")
            return
        }
        // Reloading a hidden page would only get the new process ended again: wait until it is looked at.
        needsReload = true
        #if os(macOS)
        let isActive = NSApp.isActive
        #else
        let isActive = UIApplication.shared.applicationState == .active
        #endif
        if isActive, !session.isProfileHidden, session.current === self { activate() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        #if os(macOS)
        if self.webView === webView {
            title = webView.title?.isEmpty == false ? webView.title : nil
            if hoverPreviewImage == nil { capturePreview() }
            if showsFindBar, !findText.isEmpty { find(.forward) }
        }
        #endif
        session.save()
        if !isPrivate, !isTemporaryPopup, let page = webView.url {
            session.library.visited(page, title: webView.title, countsAsVisit: true)
            if BrowserLink.webURL(page) != nil, session.library.icon(for: page) == nil {
                #if os(macOS)
                let library = session.library
                let deletion = library.historyDeletionGeneration
                #endif
                Task { [weak self, weak webView] in
                    guard let self, let webView, webView.url == page,
                          let icon = await PageIcon.load(from: webView), webView.url == page,
                          self.webView === webView else { return }
                    #if os(macOS)
                    guard self.session.library === library, library.historyDeletionGeneration == deletion,
                          Self.site(page).map(self.session.blockedSites.contains) != true else { return }
                    #endif
                    self.session.library.setIcon(icon, for: page)
                }
            }
        }
        guard let target = pendingScroll else { return }
        pendingScroll = nil
        guard target > 0, let page = webView.url else { return }
        scrollY = target
        log("LESESTELLE wiederhergestellt bei \(Int(target))")
        restoreScroll(to: target, on: page, tries: 60)
    }

    /// Images arrive after the page counts as loaded, so the page is too short at first: keep moving
    /// down as it grows, until the position is reached or the user takes over.
    private func restoreScroll(to target: Double, on page: URL, tries: Int) {
        #if os(macOS)
        guard let webView, webView.url == page else { return }
        scrollRestoreTask?.cancel()
        scrollRestoreTask = Task { [weak self, weak webView] in
            for _ in 0...tries {
                guard !Task.isCancelled, let webView, self?.webView === webView, webView.url == page else { return }
                let reached = try? await webView.callAsyncJavaScript(
                    "window.scrollTo(0, target); return window.scrollY >= target - 1",
                    arguments: ["target": target], contentWorld: .defaultClient) as? Bool
                guard reached == false else { return }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        #else
        guard let webView, webView.url == page, !webView.scrollView.isTracking else { return }
        let scroll = webView.scrollView
        let reachable = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: min(target, max(reachable, 0))), animated: false)
        guard reachable < target, tries > 0 else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            restoreScroll(to: target, on: page, tries: tries - 1)
        }
        #endif
    }

    // MARK: Popup and redirect guard

    // webkit-extension: pages of installed extensions, such as their settings page.
    private static let webSchemes: Set = ["http", "https", "about", "blob", "data", "webkit-extension"]
    private static let userActions: Set<WKNavigationType> = [
        .linkActivated, .formSubmitted, .formResubmitted, .backForward, .reload,
    ]
    /// WebKit's "allow, but never hand the link to an installed app" (allow + 2), the value Firefox and
    /// DuckDuckGo on iOS use too. Plain `.allow` lets a tapped link jump into the App Store or another app.
    #if os(iOS)
    private static let allowInBrowser =
        WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow
    #else
    private static let allowInBrowser: WKNavigationActionPolicy = .allow
    #endif

    private static let typeNames: [WKNavigationType: String] = [
        .linkActivated: "Link", .formSubmitted: "Formular", .formResubmitted: "Formular erneut",
        .backForward: "Zurück/Vor", .reload: "Neu laden", .other: "Skript/Sonstiges",
    ]

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard self.webView === webView else { return (.cancel, preferences) }
        if Session.off("plain") || Session.off("plainPolicy") { return (.allow, preferences) }
        let targetURL = action.request.url
        preferences.allowsContentJavaScript = scriptsAllowed(on: targetURL)
        #if os(macOS)
        preferences.preferredContentMode = .desktop
        if #available(macOS 27, *), !Session.off("plainConfig") {
            preferences.globalPrivacyControlEnabled = true
        }
        #else
        preferences.preferredContentMode = desktopAllowed(on: targetURL) ? .desktop : .recommended
        #endif
        if session.httpsOnly, let targetURL, targetURL.scheme?.lowercased() == "http", let site = Self.site(targetURL), !Self.isLocal(targetURL) {
            // Loading the same http address again while WebKit's warning page shows it is that page's "Continue".
            // It counts for the whole site, so its subdomains do not ask again.
            if !ownLoad, action.navigationType == .other, webView.url?.scheme == "http", webView.url?.host == targetURL.host,
               session.httpHosts.insert(site).inserted {
                log("NUR HTTPS: HTTP erlaubt für \(site)")
            }
            if !session.httpHosts.contains(site) {
                preferences.preferredHTTPSNavigationPolicy = .userMediatedFallbackToHTTP   // WebKit's own warning page
            }
        }
        let policy = decide(action)
        #if os(macOS)
        if policy != .cancel && policy != .download {
            if session.youtubeAutoplay, action.targetFrame?.isMainFrame == true, Self.isDesktopYouTube(targetURL) {
                Self.allowYouTubeAutoplay(preferences)
            }
            installFilterScript(for: action)
        }
        #else
        if policy != .cancel { installFilterScript(for: action) }
        #endif
        return (policy, preferences)
    }

    #if os(macOS)
    nonisolated static func isDesktopYouTube(_ url: URL?) -> Bool {
        guard let url, let host = BrowserPopup.secureHost(url), url.port == nil || url.port == 443 else { return false }
        return host == "www.youtube.com" || host == "youtube.com"
    }

    func refreshPlaybackPreference() {
        if !isTemporaryPopup, !session.hasPopup(from: self), webView != nil { reload() }
    }

    /// YouTube starts its player asynchronously after a video is opened.
    private static func allowYouTubeAutoplay(_ preferences: WKWebpagePreferences) {
        let setter = NSSelectorFromString("_setAutoplayPolicy:")
        guard preferences.responds(to: setter) else { return }
        typealias SetPolicy = @convention(c) (AnyObject, Selector, Int) -> Void
        let allow = 1 // _WKWebsiteAutoplayPolicyAllow
        unsafeBitCast(preferences.method(for: setter), to: SetPolicy.self)(preferences, setter, allow)
    }
    #endif

    #if os(macOS)
    private func updateTrackingRules(for url: URL) {
        let rules = session.profile.trackingProtection.rules(
            isPrivate: isPrivate, isPopup: isTemporaryPopup, siteUnfiltered: !filteringAllowed(on: url),
            permitsThirdPartyCookies: Self.site(url).map(session.thirdPartyCookieExceptions.contains) == true)
        pageFiltered = rules.lists
        session.blocker.setLists(on: controller, enabled: rules.lists)
        session.blocker.setThirdPartyCookieProtection(on: controller, enabled: rules.cookies)
        session.blocker.setThirdPartyScriptProtection(on: controller, enabled: rules.scripts)
    }
    #endif

    /// Scripts are set before the document exists, so they run ahead of everything the page loads.
    private func installFilterScript(for action: WKNavigationAction) {
        guard let url = action.request.url, let target = action.targetFrame,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        if target.isMainFrame {
            applyUserAgent(for: url)
            webView?.pageZoom = session.zoom(on: Self.site(url))
            #if os(macOS)
            updateTrackingRules(for: url)
            #else
            pageFiltered = filteringAllowed(on: url)
            session.blocker.setLists(on: controller, enabled: pageFiltered)
            session.blocker.setThirdPartyCookieProtection(on: controller,
                enabled: isPrivate || Self.site(url).map(session.thirdPartyCookieExceptions.contains) != true)
            #endif
        }
        let rules = Session.off("noPageRules") || !pageFiltered ? nil : session.blocker.pageRules
        if target.isMainFrame {
            controller.removeAllUserScripts()
            session.pageScripts(allowingPopups: popupsAllowed(on: url)).forEach(controller.addUserScript)
            if pageFiltered { controller.addUserScript(Session.privacyUserScript) }
            if session.rejectsCookies, filteringAllowed(on: url) { controller.addUserScript(Session.cookieUserScript) }
            if let selectors = Self.site(url).flatMap({ session.hiddenElements[$0] }), !selectors.isEmpty {
                controller.addUserScript(Self.hidingScript(selectors))
            }
            if capturesConsole { controller.addUserScript(Self.consoleScript) }
            frameHosts = []
            hasExtendedCSSLoaded = false
            if let match = rules?.match(for: url) {
                log("REGELN \(url.host ?? ""): \(match.summary)")
                appendMatchScripts(match, forMainFrameOnly: true, rules: rules)
            }
        } else if let host = url.host, frameHosts.insert(host).inserted {
            log("FRAME \(host)")
            guard let match = rules?.match(for: url, top: committed) else { return }
            log("REGELN \(host) (Frame): \(match.summary)")
            // An embedded player or ad frame. Its script also lands in the page itself, where the host check ends it.
            appendMatchScripts(match, forMainFrameOnly: false, rules: rules)
        }
    }

    private func appendMatchScripts(_ match: PageRules.Match, forMainFrameOnly: Bool, rules: PageRules?) {
        if match.needsExtendedCSS, !hasExtendedCSSLoaded, let library = rules?.extendedCSSLibraryScript {
            hasExtendedCSSLoaded = true
            controller.addUserScript(library)
        }
        if let pageSource = match.pageSource {
            controller.addUserScript(
                WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: forMainFrameOnly, in: .page))
        }
        if let styleSource = match.styleSource {
            controller.addUserScript(
                WKUserScript(source: styleSource, injectionTime: .atDocumentStart, forMainFrameOnly: forMainFrameOnly, in: .defaultClient))
        }
    }

    private func recordProtection(_ reason: BrowserProtectionLog.Event.Reason, _ url: URL?) {
        guard hasCommittedPage, !session.isProfileHidden, !isTemporaryPopup else { return }
        protectionLog.record(reason, url)
    }

    @objc func clickedIntoView() {
        if session.current !== self, session.split.contains(where: { $0 === self }) { session.select(self) }
    }

    func clearNavigationActivation() { recentNavigationActivation = nil }

    private var acceptsNavigationInput: Bool {
        guard !session.isProfileHidden, session.current === self || session.glance === self ||
            session.split.contains(where: { $0 === self }) else { return false }
        #if os(macOS)
        return NSApp.isActive && webView?.window?.isKeyWindow == true
        #else
        return webView?.window?.windowScene?.activationState == .foregroundActive
        #endif
    }

    private func navigationSource(in frame: WKFrameInfo) -> URL? {
        guard let webView, frame.webView === webView, let source = BrowserLink.webURL(frame.request.url),
              let origin = WebsiteOrigin(source) else { return nil }
        let reported = frame.securityOrigin
        let scheme = reported.protocol.lowercased()
        let port = reported.port == 0 ? (scheme == "https" ? 443 : 80) : reported.port
        let brackets = CharacterSet(charactersIn: "[]")
        guard scheme == (origin.usesHTTPS ? "https" : "http"), port == origin.port,
              reported.host.lowercased().trimmingCharacters(in: brackets) == origin.host.trimmingCharacters(in: brackets) else { return nil }
        return source
    }

    private func consumeActivation(for action: WKNavigationAction, target: URL, requiringLink: Bool) -> Bool {
        let frame: WKFrameInfo? = action.sourceFrame
        guard acceptsNavigationInput, let frame, let source = navigationSource(in: frame),
              let activation = recentNavigationActivation,
              activation.matches(source: source, mainFrame: frame.isMainFrame, target: target,
                                 requireLink: requiringLink, revision: navigationRevision,
                                 now: ProcessInfo.processInfo.systemUptime) else { return false }
        clearNavigationActivation()
        return true
    }

    private func decide(_ action: WKNavigationAction) -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        let toMainFrame = action.targetFrame?.isMainFrame ?? true
        guard Self.webSchemes.contains(url.scheme?.lowercased() ?? "") else {
            recordProtection(.externalApp, url)
            // itms-apps:, tg:, intent: and the like would leave the browser.
            log("BLOCKIERT App-Schema \(toMainFrame ? "" : "im Frame ")\(url.absoluteString)")
            if toMainFrame { show(L("App-Weiterleitung blockiert: ", "App redirect blocked: ") + (url.scheme ?? "")) }
            return .cancel
        }
        if let site = Self.site(url), session.blockedSites.contains(site) {
            recordProtection(.blockedSite, url)
            log("BLOCKIERT gesperrte Seite \(toMainFrame ? "" : "im Frame ")\(url.absoluteString)")
            if toMainFrame { show(L("Gesperrte Seite: ", "Blocked site: ") + site, symbol: "nosign") }
            return .cancel
        }
        // ⌘-click or the middle button: the link in a tab behind (⇧ brings it to the front). ⌥-click: a preview
        // card over the page. Only real clicks: a page's synthetic click with modifier keys does nothing here.
        if let destination = BrowserLink.newTabDestination(url, method: action.request.httpMethod,
                                                           isLink: action.navigationType == .linkActivated) {
            let flags = action.modifierFlags
            #if os(macOS)
            let middleClick = action.buttonNumber == 2
            let optionClick = flags.contains(.option)
            #else
            let middleClick = action.buttonNumber.contains(.button(3))
            let optionClick = flags.contains(.alternate)
            #endif
            let click = BrowserLink.clickDestination(command: flags.contains(.command), shift: flags.contains(.shift),
                                                     middle: middleClick, option: optionClick)
            if click != .current, consumeActivation(for: action, target: destination, requiringLink: true) {
                switch click {
                case .foregroundTab, .backgroundTab:
                    log("NEUER TAB per ⌘-Klick: \(url.absoluteString)")
                    session.openInNewTab(destination, inBackground: click == .backgroundTab, from: self)
                    return .cancel
                case .preview:
                    log("VORSCHAU per ⌥-Klick: \(url.absoluteString)")
                    session.openGlance(destination, from: self)
                    return .cancel
                case .current: break
                }
            }
        }

        if action.targetFrame == nil, action.shouldPerformDownload {
            let supported = BrowserLink.webURL(url) != nil || ["blob", "data"].contains(url.scheme?.lowercased() ?? "")
            return supported && consumeActivation(for: action, target: url, requiringLink: true) ? .download : .cancel
        }
        // No target frame means a new window: createWebViewWith decides. Frames inside the page may load freely.
        guard let target = action.targetFrame, target.isMainFrame else { return .allow }

        if interceptAuthenticationNavigation(to: url) { return .cancel }

        if staysUntilLoad {
            staysUntilLoad = false
            notice = nil
        }
        let sourceFrame: WKFrameInfo? = action.sourceFrame
        let fromMainFrame = sourceFrame?.isMainFrame == true
        let user = ownLoad || (fromMainFrame && Self.userActions.contains(action.navigationType))
        ownLoad = false

        if user { userTarget = restarting ? nil : url }
        restarting = false
        let cross = committed != nil && Self.site(url) != Self.site(committed)
        last = (user, cross, url)

        // A script or an embedded frame sends the tab to another site: the forced redirect ad pages use.
        let popupRedirect = popup != nil && fromMainFrame
        let blocked = cross && !user && !popupRedirect && !(loading && chainTrusted)
        log("""
            \(blocked ? "BLOCKIERT" : "ERLAUBT") Navigation \(Self.typeNames[action.navigationType] ?? "?")\
            \(user ? ", vom Nutzer" : "")\(cross ? ", fremde Seite" : "")\(fromMainFrame ? "" : ", aus Frame")\
            \(loading ? ", während Laden" : ""): \(url.absoluteString)
            """)
        if blocked {
            blockRedirect(to: url)
            return .cancel
        }
        if action.shouldPerformDownload { return .download }   // <a download>
        #if os(macOS)
        // Keep pinned tabs on their own domain when clicking an external link; redirects stay untouched.
        if isPinned, session.pinsStayOnDomain, user, fromMainFrame, action.navigationType == .linkActivated,
           let currentSite = Self.site(address), let nextSite = Self.site(url), currentSite != nextSite {
            session.openInNewTab(url, inBackground: false, from: self)
            return .cancel
        }
        #endif
        // Strip tracking parameters from the user's own GET link taps. Only after the guard: `open` marks
        // the new load as the user's, so a frame's or script's link must never get here.
        if user, fromMainFrame, action.navigationType == .linkActivated,
           (action.request.httpMethod ?? "GET").uppercased() == "GET" {
            let cleaned = Self.cleanURL(url)
            if cleaned != url {
                open(cleaned)
                return .cancel
            }
        }
        #if os(macOS)
        if user, url != reconnectAttempt { reconnectAttempt = nil }
        nextMacRequest = user && action.request.httpMethod?.uppercased() == "GET" ? action.request : nil
        #endif
        return Self.allowInBrowser
    }

    #if os(iOS)
    /// Only the finger counts, and not the moment after the bars moved: the page changes size then,
    /// which shifts the position too and would bring the bars straight back at the end of a page.
    private func moveBars(with scroll: UIScrollView) {
        let y = scroll.contentOffset.y
        let step = y - lastY
        lastY = y
        if scroll.isDragging || scroll.isDecelerating { scrollY = y }   // the reading position, kept for the way back
        guard y > 0 else { return showBars() }
        guard scroll.isDragging, barsMoved.timeIntervalSinceNow < -0.4 else {
            travel = 0
            return
        }
        travel = (step > 0) == (travel > 0) ? travel + step : step
        if travel < -8 {
            showBars()
        } else if travel > 40, y > 150, !barsHidden, !UIAccessibility.isVoiceOverRunning {
            // Further down than the bars are tall: the page grows by their height when they go, and a
            // short page must not land back at the top, where they return. VoiceOver keeps the buttons in reach.
            barsHidden = true
            barsMoved = .now
        }
    }
    #else
    func updateScrollPosition(_ position: Double) {
        if pendingScroll == nil, position.isFinite, position >= 0 { scrollY = position }
    }
    #endif

    private func showBars() {
        travel = 0
        guard barsHidden else { return }
        barsHidden = false
        barsMoved = .now
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard self.webView === webView else { return }
        navigationRevision = UUID()
        #if os(macOS)
        dismissMacContextMenu()
        discardHoverPreview()
        macNavigation = navigation
        macRequest = nextMacRequest
        nextMacRequest = nil
        findMatch = nil
        #endif
        recentNavigationActivation = nil
        certificateErrorOrigin = nil
        recentCopy = nil
        elementInspector.cancel(webView)
        elementInspector.reset()
        #if os(macOS)
        scrollRestoreTask?.cancel()
        #endif
        showBars()
        // Server redirects never arrive here, new navigations do. One that got through above as a
        // "redirect" of the user's load is a script hijacking that load.
        if !isTemporaryPopup && loading && last.cross && !last.user {
            webView.stopLoading()
            loading = false
            log("BLOCKIERT Skript kapert laufendes Laden: \(last.url?.absoluteString ?? "")")
            blockRedirect(to: last.url)
            return
        }
        loading = true
        #if os(macOS)
        pageFailure = nil
        #endif
        chainTrusted = last.user
        devConsole.invalidateEvaluation()
    }

    private func blockRedirect(to url: URL?) {
        recordProtection(.redirect, url)
        show(L("Weiterleitung blockiert: ", "Redirect blocked: ") + (url?.host ?? ""), url)
        // A script that navigates over the user's own load makes WebKit drop that load, even when the
        // script's navigation is refused. Restart it, once: a page that keeps hijacking must not loop us.
        guard let target = userTarget else { return }
        userTarget = nil
        Task {
            guard let webView else { return }
            ownLoad = true
            restarting = true
            webView.load(URLRequest(url: target))
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard self.webView === webView else { return }
        #if os(macOS)
        dismissMacContextMenu()
        #endif
        certificateErrorOrigin = nil
        loading = false
        userTarget = nil
        hoverLink = ""
        if pendingScroll == nil { scrollY = 0 }   // a new page starts at the top
        mediaFrame = nil
        hasVideo = false
        dialogs = 0
        protectionLog = BrowserProtectionLog()
        devConsole.navigate()
        if committed != webView.url { discardPreview() }
        committed = webView.url
        hasCommittedPage = committed != nil
        if session.current === self, let offer = session.passwordOffer, !offer.canFill(committed) {
            session.passwordOffer = nil
        }
        log("SEITE \(webView.url?.absoluteString ?? "")")
        session.save()
    }

    /// Calendar spam: a page hands over an .ics file and iOS offers to subscribe to a calendar full of ads.
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard self.webView === webView else { return .cancel }
        let url = response.response.url
        if response.isForMainFrame, let url {
            if let site = Self.site(url), session.blockedSites.contains(site) {
                recordProtection(.blockedSite, url)
                return .cancel
            }
            if interceptAuthenticationNavigation(to: url) { return .cancel }
        }
        // A bot check (Cloudflare) answers 403 or 503 and needs JavaScript to pass: without it the page stays white.
        if response.isForMainFrame, !scriptsAllowed(on: url),
           [403, 503].contains((response.response as? HTTPURLResponse)?.statusCode ?? 0) {
            log("HINWEIS Sicherheitsprüfung braucht JavaScript: \(url?.host ?? "")")
            show(L("Die Seite prüft den Browser und braucht dafür JavaScript. Im Zahnrad einschalten.", "This page is checking the browser and needs JavaScript for that. Switch it on in the gear menu."),
                 symbol: "exclamationmark.triangle.fill", lasting: true)
        }
        if response.isForMainFrame, let url, [404, 410].contains((response.response as? HTTPURLResponse)?.statusCode ?? 0) {
            offerArchive(of: url)
        }
        if response.response.mimeType == "text/calendar" || url?.pathExtension.lowercased() == "ics" {
            recordProtection(.calendar, url)
            log("BLOCKIERT Kalender-Datei: \(url?.absoluteString ?? "")")
            show(L("Kalender-Datei blockiert: ", "Calendar file blocked: ") + (url?.host ?? ""))
            return .cancel
        }
        // A file the page cannot show (zip, dmg, apk) or one sent as an attachment. The navigation to it
        // already passed the redirect guard, so it is the user's.
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        if response.isForMainFrame, !response.canShowMIMEType || disposition.lowercased().hasPrefix("attachment") {
            return .download
        }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        started(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        #if os(macOS)
        if navigationResponse.isForMainFrame, self.webView === webView, let committed, webView.url == committed {
            updateTrackingRules(for: committed)
        }
        #endif
        started(download)
    }

    private func started(_ download: WKDownload) {
        log("DOWNLOAD Datei \(download.originalRequest?.url?.host() ?? "")")
        trackDownload(download)
        show(L("Lädt …", "Downloading …"), symbol: "arrow.down.circle")
    }

    /// The page called `window.close()`. WebKit allows that only in windows a script opened.
    func webViewDidClose(_ webView: WKWebView) {
        log("POPUP schließt sich")
        session.close(self)
    }

    // MARK: alert, confirm, prompt

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await dialog(message, frame: frame, cancel: false)
    }

    var committedPermissionOrigin: String? {
        guard session.current === self, !session.isProfileHidden, hasCommittedPage, !loading,
              let view = webView, view.window?.isKeyWindow == true,
              let origin = SitePermission.origin(committed), origin == SitePermission.origin(view.url) else { return nil }
        return origin
    }

    func retainsPermissionContext(for origin: String) -> Bool {
        guard let webView else { return false }
        return [committed, webView.url].contains { SitePermission.origin($0) == origin }
    }

    private func sitePermission(_ origin: WKSecurityOrigin, frame: WKFrameInfo, for view: WKWebView,
                                permissions: [SitePermission]) -> WKPermissionDecision {
        guard webView === view, frame.isMainFrame,
              let requested = SitePermission.origin(scheme: origin.protocol, host: origin.host, port: origin.port),
              requested == committedPermissionOrigin else { return .deny }
        switch session.profile.sitePermissions.decision(for: permissions, on: requested, privateBrowsing: isPrivate || isTemporaryPopup) {
        case .ask: return .prompt
        case .allow:
            let system = permissions.map(systemPermission)
            if system.contains(.block) { return .deny }
            return system.contains(.ask) ? .prompt : .grant
        case .block: return .deny
        }
    }

    private func systemPermission(_ permission: SitePermission) -> SitePermissionChoice {
        if permission == .location {
            switch CLLocationManager().authorizationStatus {
            case .authorizedAlways: return .allow
            #if os(iOS)
            case .authorizedWhenInUse: return .allow
            #endif
            case .notDetermined: return .ask
            case .denied, .restricted: return .block
            @unknown default: return .block
            }
        }
        switch AVCaptureDevice.authorizationStatus(for: permission == .camera ? .video : .audio) {
        case .authorized: return .allow
        case .notDetermined: return .ask
        case .denied, .restricted: return .block
        @unknown default: return .block
        }
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        let permissions: [SitePermission]
        switch type {
        case .camera: permissions = [.camera]
        case .microphone: permissions = [.microphone]
        case .cameraAndMicrophone: permissions = [.camera, .microphone]
        @unknown default: return .deny
        }
        return sitePermission(origin, frame: frame, for: webView, permissions: permissions)
    }

    @available(macOS 27.0, iOS 27.0, *)
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo) async -> WKPermissionDecision {
        sitePermission(origin, frame: frame, for: webView, permissions: [.location])
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await dialog(message, frame: frame, cancel: true) != nil
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        await dialog(prompt, frame: frame, cancel: true, field: defaultText ?? "")
    }

    /// The text field's content (or "") for OK, nil for Cancel or when no dialog may show.
    private func dialog(_ message: String, frame: WKFrameInfo, cancel: Bool, field: String? = nil) async -> String? {
        dialogs += 1
        #if os(macOS)
        guard session.current === self, dialogs <= 5, let window = webView?.window, window.attachedSheet == nil else {
            log("BLOCKIERT Dialog: \(message.prefix(120))")
            return nil
        }
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if cancel { alert.addButton(withTitle: L("Abbrechen", "Cancel")) }
        let input = field.map { NSTextField(string: $0) }
        if let input {
            input.frame.size.width = 280
            alert.accessoryView = input
        }
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return nil }
        return input?.stringValue ?? ""
        #else
        guard dialogs <= 5 else {
            log("BLOCKIERT Dialog: \(message.prefix(120))")
            return nil
        }
        let host = frame.securityOrigin.host
        let alert = UIAlertController(title: host.isEmpty ? nil : host, message: message, preferredStyle: .alert)
        if let field { alert.addTextField { $0.text = field } }
        return await presentWebPrompt(alert) { finish in
            if cancel { alert.addAction(UIAlertAction(title: L("Abbrechen", "Cancel"), style: .cancel) { _ in finish(nil) }) }
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
                finish(alert.map { $0.textFields?.first?.text ?? "" })
            })
        }
        #endif
    }

    /// Router and NAS logins (HTTP 401) ask for credentials. WebKit handles server trust.
    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM:
            if challenge.previousFailureCount < 3, let (user, password) = await askLogin(space) {
                return (.useCredential, URLCredential(user: user, password: password, persistence: isPrivate ? .none : .forSession))
            }
            return (.rejectProtectionSpace, nil)   // shows the server's own 401 page
        default:
            break
        }
        return (.performDefaultHandling, nil)
    }

    private func askLogin(_ space: URLProtectionSpace) async -> (String, String)? {
        let secure = space.receivesCredentialSecurely ? "" : L("\nDie Verbindung ist nicht verschlüsselt.", "\nThe connection is not encrypted.")
        let origin = space.host + (space.realm.map { " · " + $0 } ?? "") + secure
        #if os(macOS)
        guard session.current === self, let window = webView?.window, window.attachedSheet == nil else { return nil }
        let alert = NSAlert()
        alert.messageText = L("Anmelden", "Sign in")
        alert.informativeText = origin
        alert.addButton(withTitle: L("Anmelden", "Sign in"))
        alert.addButton(withTitle: L("Abbrechen", "Cancel"))
        let user = NSTextField(string: "")
        user.placeholderString = L("Benutzername", "Username")
        let password = NSSecureTextField(string: "")
        password.placeholderString = L("Passwort", "Password")
        let inputs = NSStackView(views: [user, password])
        inputs.orientation = .vertical
        inputs.alignment = .leading
        for field in [user, password as NSTextField] { field.widthAnchor.constraint(equalToConstant: 280).isActive = true }
        alert.accessoryView = inputs
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return nil }
        return (user.stringValue, password.stringValue)
        #else
        let alert = UIAlertController(title: L("Anmelden", "Sign in"),
                                      message: origin, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = L("Benutzername", "Username"); $0.textContentType = .username }
        alert.addTextField { $0.placeholder = L("Passwort", "Password"); $0.isSecureTextEntry = true; $0.textContentType = .password }
        return await presentWebPrompt(alert) { finish in
            alert.addAction(UIAlertAction(title: L("Abbrechen", "Cancel"), style: .cancel) { _ in finish(nil) })
            alert.addAction(UIAlertAction(title: L("Anmelden", "Sign in"), style: .default) { [weak alert] _ in
                finish(alert.map { ($0.textFields?[0].text ?? "", $0.textFields?[1].text ?? "") })
            })
        }
        #endif
    }

    #if os(iOS)
    func dismissWebPrompt() { cancelPresentedWebPrompt?() }

    private func presentWebPrompt<Value: Sendable>(_ alert: UIAlertController,
                                                   actions: (@escaping (Value?) -> Void) -> Void) async -> Value? {
        guard !session.isProfileHidden, session.current === self, cancelPresentedWebPrompt == nil,
              var presenter = webView?.window?.rootViewController else { return nil }
        while let next = presenter.presentedViewController { presenter = next }
        // UIKit drops alerts presented during transitions without running their actions.
        guard presenter.viewIfLoaded?.window != nil, !(presenter is UIAlertController),
              !presenter.isBeingPresented, !presenter.isBeingDismissed else { return nil }
        return await withCheckedContinuation { continuation in
            var completed = false
            let finish: (Value?) -> Void = { [weak self] value in
                guard !completed else { return }
                completed = true
                self?.cancelPresentedWebPrompt = nil
                continuation.resume(returning: value)
            }
            cancelPresentedWebPrompt = { [weak alert] in
                alert?.dismiss(animated: false)
                finish(nil)
            }
            actions(finish)
            presenter.present(alert, animated: true)
        }
    }
    #endif

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard self.webView === webView else { return }
        #if os(macOS)
        if let navigation, let macNavigation, navigation !== macNavigation { return }
        #endif
        failed(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard self.webView === webView else { return }
        #if os(macOS)
        if let navigation, let macNavigation, navigation !== macNavigation { return }
        if let committed, webView.url == committed, !webView.isLoading { updateTrackingRules(for: committed) }
        failed(error, provisional: true)
        #else
        failed(error)
        #endif
    }

    private func failed(_ error: Error, provisional: Bool = false) {
        loading = false
        pendingScroll = nil
        #if os(iOS)
        webView?.scrollView.refreshControl?.endRefreshing()
        #endif
        let error = error as NSError
        log("LADEFEHLER \(error.domain) \(error.code)")
        #if os(macOS)
        if let reason = MacPageFailure.Reason(error),
           let url = BrowserLink.webURL((error.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? last.url ?? address) {
            let request = macNavigation != nil && macRequest?.url == url ? macRequest : nil
            showPageFailure(reason, at: url, userMethod: request?.httpMethod, provisional: provisional)
            if reason == .hostNotFound { offerArchive(of: url, because: error.localizedDescription) }
            return
        }
        #endif
        // -999 and 102 are our own cancellations, already reported by the guard.
        let certificateErrors = [NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
                                 NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
                                 NSURLErrorSecureConnectionFailed]
        if certificateErrors.contains(error.code), let url = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL, let host = url.host {
            let failure = error.domain == NSURLErrorDomain ? WebsiteOrigin(url) : nil
            if error.domain == NSURLErrorDomain {
                certificateErrorOrigin = failure
                navigationRevision = UUID()
            }
            show(L("Verbindung nicht privat: ", "Connection not private: ") + host + " · " + error.localizedDescription,
                 symbol: "exclamationmark.lock.fill", lasting: true, failedConnection: failure)
        } else if [NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost].contains(error.code),
           let url = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL {
            offerArchive(of: url, because: error.localizedDescription)
        } else if error.code != NSURLErrorCancelled && !(error.domain == "WebKitErrorDomain" && error.code == 102) {
            show(error.localizedDescription, symbol: "exclamationmark.triangle.fill")
        }
    }

    #if os(macOS)
    private func showPageFailure(_ reason: MacPageFailure.Reason, at url: URL, userMethod: String? = nil, provisional: Bool = false) {
        if let webView, let window = webView.window,
           let responder = window.firstResponder as? NSView, responder.isDescendant(of: webView) {
            window.makeFirstResponder(nil)
        }
        pageFailure = MacPageFailure(reason: reason, url: url, userMethod: userMethod, replacesCommittedPage: provisional && committed != nil)
        certificateErrorOrigin = reason == .certificate ? WebsiteOrigin(url) : nil
        navigationRevision = UUID()
        hasCommittedPage = false
        notice = nil
        hoverLink = ""
    }
    #endif

    var committedPasswordOrigin: WebsiteOrigin? {
        guard session.current === self, session.acceptsPasswordInteraction, !isTemporaryPopup, hasCommittedPage,
              let origin = Credential.allowedOrigin(committed), origin == Credential.allowedOrigin(webView?.url) else {
            return nil
        }
        return origin
    }

    func siteConnectionDetails() -> SiteConnectionDetails? {
        guard session.current === self, !session.isProfileHidden, let origin = WebsiteOrigin(address) else { return nil }
        if !origin.usesHTTPS { return SiteConnectionDetails(origin: origin, status: .http) }
        if origin == certificateErrorOrigin { return SiteConnectionDetails(origin: origin, status: .certificateError) }
        guard hasCommittedPage, let webView,
              origin.isCurrentDocument(committed: WebsiteOrigin(committed), visible: WebsiteOrigin(webView.url),
                                       loading: isLoading || loading),
              let certificate = SiteConnectionDetails.Certificate(trust: webView.serverTrust) else {
            return SiteConnectionDetails(origin: origin, status: .unconfirmed)
        }
        return SiteConnectionDetails(origin: origin, status: webView.hasOnlySecureContent ? .https : .mixed,
                                     certificate: certificate)
    }

    func failedSiteConnectionDetails(_ origin: WebsiteOrigin) -> SiteConnectionDetails? {
        guard session.current === self, !session.isProfileHidden, certificateErrorOrigin == origin else { return nil }
        return SiteConnectionDetails(origin: origin, status: .certificateError)
    }

    #if os(iOS)
    /// Only a stable, regular web document can be handed to the system to create a Home Screen item.
    func homeScreenWebView(for address: URL) -> WKWebView? {
        guard session.current === self, !session.isProfileHidden, !isPrivate, !isTemporaryPopup,
              hasCommittedPage, !loading, !isLoading, let view = webView, !view.isLoading,
              self.address == address, view.url == address, let origin = WebsiteOrigin(address),
              WebsiteOrigin(committed) == origin, certificateErrorOrigin == nil else { return nil }
        return view
    }
    #endif

    /// A dead page may live on in the Internet Archive; the notice's button opens its latest copy there.
    private func offerArchive(of url: URL, because reason: String? = nil) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != "web.archive.org",
              let archived = URL(string: "https://web.archive.org/web/2/" + url.absoluteString) else { return }
        show((reason.map { $0 + " " } ?? "") + L("Archiv-Version öffnen?", "Open an archived copy?"),
             archived, symbol: "clock.arrow.circlepath", lasting: true)
    }

    // MARK: Context menu & new windows

    private typealias LinkMenuAction = BrowserLink.MenuAction

    private func linkMenuActions(for url: URL) -> [LinkMenuAction] {
        #if os(macOS)
        let canSplit = session.tabs.contains(self) && !isTemporaryPopup
        #else
        let canSplit = false
        #endif
        return LinkMenuAction.available(isPrivate: isPrivate, isBlocked: Self.site(url).map(session.blockedSites.contains) == true,
                                        canSplit: canSplit)
    }

    private func runLinkMenuAction(_ action: LinkMenuAction, for url: URL) {
        guard BrowserLink.webURL(url) != nil, linkMenuActions(for: url).contains(action) else { return }
        switch action {
        case .newTab: session.openInNewTab(url, from: self)
        case .background: session.openInNewTab(url, inBackground: true, from: self)
        case .privateTab: session.openInNewTab(url, isPrivate: true, from: self)
        case .split:
            let other = session.openInNewTab(url, inBackground: true, from: self)
            session.select(self)
            session.showSplit(with: other)
        case .download: download(url, includesReferrer: false)
        case .copyClean: copyToClipboard(Self.cleanURL(url).absoluteString)
        }
    }

    #if os(macOS)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        guard session.current === self, let window = webView.window, window.attachedSheet == nil else { return nil }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }

    private struct ContextMenuHit: Decodable {
        let id: Int
        let x: Double
        let y: Double
        let link: String?
        let image: String?
        let editable: Bool
        let selectedText: Bool
    }

    private func canPresentContextMenu(in view: WKWebView) -> Bool {
        webView === view && NSApp.isActive && view.window?.isKeyWindow == true &&
            view.window?.attachedSheet == nil && !session.isProfileHidden && hasCommittedPage && !loading &&
            (session.current === self || session.glance === self || session.split.contains(where: { $0 === self }))
    }

    private func canUseContextMenu(in view: WKWebView, revision: UUID, token: UUID) -> Bool {
        canPresentContextMenu(in: view) && navigationRevision == revision && macContextMenuRevision == token
    }

    private func receiveContextMenu(_ message: WKScriptMessage) {
        guard message.world == ElementInspector.world, let view = webView as? ContextMenuWebView,
              message.webView === view, message.frameInfo.webView === view,
              canPresentContextMenu(in: view),
              let text = message.body as? String, text.utf8.count <= 80_000,
              let hit = try? JSONDecoder().decode(ContextMenuHit.self, from: Data(text.utf8)),
              hit.id > 0, hit.x.isFinite, hit.y.isFinite else { return }
        let frame = message.frameInfo
        let point: CGPoint
        if let click = view.takeContextClick() {
            point = click
        } else if frame.isMainFrame {
            let zoom = view.pageZoom
            point = CGPoint(x: view.bounds.minX + hit.x * zoom,
                            y: view.isFlipped ? view.bounds.minY + hit.y * zoom : view.bounds.maxY - hit.y * zoom)
        } else if let window = view.window {
            point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        } else { return }
        guard view.bounds.insetBy(dx: -1, dy: -1).contains(point) else { return }

        dismissMacContextMenu()
        let revision = navigationRevision
        let token = macContextMenuRevision
        Task { [weak self, weak view] in
            guard let self, let view, self.canUseContextMenu(in: view, revision: revision, token: token) else { return }
            let menu = self.makeContextMenu(hit, frame: frame, view: view, revision: revision, token: token)
            self.activeMacContextMenu = menu
            menu.popUp(positioning: nil, at: point, in: view)
            if self.activeMacContextMenu === menu { self.activeMacContextMenu = nil }
        }
    }

    func dismissMacContextMenu() {
        macContextMenuRevision = UUID()
        let menu = activeMacContextMenu
        activeMacContextMenu = nil
        menu?.cancelTracking()
    }

    private func makeContextMenu(_ hit: ContextMenuHit, frame: WKFrameInfo, view: WKWebView,
                                 revision: UUID, token: UUID) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: @escaping (Browser, WKWebView) -> Void) {
            let item = NSMenuItem(title: title, action: #selector(runMacContextAction), keyEquivalent: "")
            item.target = self
            item.representedObject = { [weak self, weak view] in
                guard let self, let view, self.canUseContextMenu(in: view, revision: revision, token: token) else { return }
                action(self, view)
            }
            menu.addItem(item)
        }

        // WebKit retains its sandbox-aware link actions in the system menu for subframes.
        let canFollow = frame.isMainFrame && navigationSource(in: frame) != nil
        if let link = hit.link.flatMap({ BrowserLink.webURL(URL(string: $0)) }) {
            for action in linkMenuActions(for: link) where canFollow || action == .copyClean {
                add(action.title) { browser, _ in browser.runLinkMenuAction(action, for: link) }
            }
            add(L("Linkadresse kopieren", "Copy Link Address")) { _, _ in copyToClipboard(link.absoluteString) }
        }
        if let image = hit.image.flatMap({ BrowserLink.webURL(URL(string: $0)) }) {
            if canFollow, Self.site(image).map(session.blockedSites.contains) != true {
                add(L("Bild in neuem Tab öffnen", "Open Image in New Tab")) { browser, _ in
                    browser.runLinkMenuAction(.background, for: image)
                }
                add(L("Bild laden", "Download Image")) { browser, _ in browser.runLinkMenuAction(.download, for: image) }
            }
            add(L("Bildadresse kopieren", "Copy Image Address")) { _, _ in copyToClipboard(image.absoluteString) }
        }
        if hit.selectedText || hit.editable {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            if hit.editable && hit.selectedText {
                add(L("Ausschneiden", "Cut")) { _, view in NSApp.sendAction(#selector(NSText.cut(_:)), to: view, from: nil) }
            }
            if hit.selectedText {
                add(L("Kopieren", "Copy")) { _, view in NSApp.sendAction(#selector(NSText.copy(_:)), to: view, from: nil) }
            }
            if hit.editable {
                add(L("Einsetzen", "Paste")) { _, view in NSApp.sendAction(#selector(NSText.paste(_:)), to: view, from: nil) }
                add(L("Alles auswählen", "Select All")) { _, view in NSApp.sendAction(#selector(NSText.selectAll(_:)), to: view, from: nil) }
            }
        }
        if menu.items.isEmpty, frame.isMainFrame {
            if canGoBack { add(L("Zurück", "Back")) { _, view in view.goBack() } }
            if canGoForward { add(L("Vor", "Forward")) { _, view in view.goForward() } }
            add(L("Neu laden", "Reload")) { browser, _ in browser.reload() }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        add(L("Element untersuchen", "Inspect Element")) { browser, _ in
            if browser.session.glance === browser { browser.session.keepGlance() }
            else if browser.session.current !== browser { browser.session.select(browser) }
            browser.elementInspector.inspectContext(hit.id, frame: frame, browser: browser)
        }
        return menu
    }

    @objc private func runMacContextAction(_ sender: NSMenuItem) {
        (sender.representedObject as? () -> Void)?()
    }
    #endif

    #if os(iOS)
    func webView(
        _ webView: WKWebView, contextMenuConfigurationFor elementInfo: WKContextMenuElementInfo
    ) async -> UIContextMenuConfiguration? {
        let image = BrowserLink.webURL(await pressedImage())
        let saveImage = image.map { image in
            UIAction(title: L("Bild laden", "Download image"), image: UIImage(systemName: "arrow.down.circle")) { [weak self] _ in
                self?.download(image, includesReferrer: false)
            }
        }
        guard let linkURL = BrowserLink.webURL(elementInfo.linkURL) else {
            guard let saveImage else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { suggested in
                UIMenu(children: [UIMenu(options: .displayInline, children: [saveImage])] + suggested)
            }
        }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggested in
            let linkActions = self?.linkMenuActions(for: linkURL).map { action in
                UIAction(title: action.title, image: UIImage(systemName: action.icon)) { [weak self] _ in
                    self?.runLinkMenuAction(action, for: linkURL)
                }
            } ?? []
            let tabGroup = UIMenu(options: .displayInline, children: linkActions + [saveImage].compactMap { $0 })
            return UIMenu(title: linkURL.host ?? "", children: [tabGroup] + suggested)
        }
    }
    #endif

    /// Ad scripts that see `window.open` fail swallow every following tap and try again. So the page gets
    /// a window that does nothing and believes its popup opened; the real URL is reported to `popup`.
    /// Runs apart from the page's own scripts, so a page cannot see or undo it.
    /// The address of the link under the pointer, for the Mac's status pill. Only where there is a pointer.
    static let hoverScript = """
        (() => {
            if (!matchMedia('(hover: hover)').matches) return;
            let shown = '';
            const tell = href => {
                if (href === shown) return;
                shown = href;
                try { webkit.messageHandlers.hover.postMessage(href); } catch (error) {}
            };
            addEventListener('mouseover', event => {
                const link = event.target.closest && event.target.closest('a[href]');
                tell(link ? link.href : '');
            }, true);
            document.addEventListener('mouseleave', () => tell(''));
        })();
        """

    static let mediaScript = """
        let playing = null, leftAt = 0, pausedAt = 0;
        const tell = text => { try { webkit.messageHandlers.media.postMessage(text); } catch (error) {} };
        // iOS pauses a video the moment the app leaves the screen. A pause that comes together with
        // leaving is that and not the user, so play on. A later pause from the lock screen stays.
        // The app announces the leaving itself (ruheLeaving). Not "visibilitychange": that also fires when
        // the user switches tabs, and then a pause they made just before would be undone.
        const resume = () => {
            if (!playing || !playing.paused || Math.abs(leftAt - pausedAt) > 2000) return;
            tell('beim Verlassen pausiert, spielt im Hintergrund weiter');
            playing.play().catch(error => tell('Weiterspielen abgelehnt: ' + error));
        };
        addEventListener('pause', event => {
            if (event.composedPath()[0] !== playing) return;
            pausedAt = Date.now();
            tell('pausiert');
            resume();
        }, true);
        function ruheLeaving() {
            leftAt = Date.now();
            resume();
        }
        function ruheBack() {
            if (playing && leftAt) tell(playing.paused ? 'zurück, Video pausiert' : 'zurück, Video spielt');
            leftAt = 0;
        }
        // For the log: did a video get as far as being playable, or did it fail?
        addEventListener('loadedmetadata', event => {
            const media = event.composedPath()[0];
            if (!(media instanceof HTMLVideoElement)) return;
            if (media === playing) preloadSubtitles(media);
            tell('geladen, ' + Math.round(media.duration) + ' s lang, auf ' + location.hostname);
        }, true);
        addEventListener('error', event => {
            const media = event.composedPath()[0];
            if (media instanceof HTMLMediaElement) tell('Fehler ' + (media.error ? media.error.code + ' ' + media.error.message : '') + ' auf ' + location.hostname);
        }, true);
        addEventListener('play', event => {
            const media = event.composedPath()[0];
            if (!(media instanceof HTMLMediaElement)) return;
            if (media !== playing && playing instanceof HTMLVideoElement) resetSubtitles(!!prepared && !prepared.element);
            playing = media;
            if (media instanceof HTMLVideoElement) preloadSubtitles(media);
            tell('spielt auf ' + location.href);
        }, true);
        addEventListener('emptied', event => {
            if (event.composedPath()[0] === playing) resetSubtitles();
        }, true);
        function ruheFloat(evenPaused) {
            const video = playing;
            if (!(video instanceof HTMLVideoElement) || (video.paused && !evenPaused)
                || video.webkitPresentationMode === 'picture-in-picture') return;
            if (!video.webkitSupportsPresentationMode?.('picture-in-picture')) return tell('Bild-in-Bild hier nicht möglich');
            video.removeAttribute('disablepictureinpicture');
            // Enable the track before making the request, while the page can still render it.
            ruheSubtitles(true);
            clearTimeout(floatTimer);
            floatTimer = setTimeout(() => {
                if (playing === video && video.webkitPresentationMode !== 'picture-in-picture') ruheSubtitles(false);
            }, 2500);
            tell('Bild-in-Bild angefordert');
            video.webkitSetPresentationMode('picture-in-picture');
            setTimeout(watchMode, 1000);
        }
        /// The app's own button.
        function ruheToggleFloat() {
            if (playing && playing.webkitPresentationMode === 'picture-in-picture') ruheLand(); else ruheFloat(true);
        }
        // What iOS really did with the request: the log line above only says it was asked.
        const shownModes = new WeakMap();
        function presentationChanged(media) {
            const mode = media.webkitPresentationMode;
            if ((shownModes.get(media) ?? 'inline') === mode) return;
            shownModes.set(media, mode);
            tell('Darstellung jetzt: ' + mode);
            // Native full screen also takes only the video along, so it needs the native track too.
            if (media === playing) ruheSubtitles(mode !== 'inline');
        }
        addEventListener('webkitpresentationmodechanged', event => {
            const media = event.composedPath()[0];
            if (media instanceof HTMLVideoElement) presentationChanged(media);
        }, true);
        // The page script stops that event for the page; when its listener came first, ours never hears it.
        // Polled only while a video plays or floats, so idle tabs keep no timer.
        let modeTimer = 0;
        const watchMode = () => {
            const on = playing instanceof HTMLVideoElement && (!playing.paused || playing.webkitPresentationMode !== 'inline');
            if (on && !modeTimer) modeTimer = setInterval(() => { if (playing) presentationChanged(playing); watchMode(); }, 500);
            if (!on && modeTimer) { clearInterval(modeTimer); modeTimer = 0; }
        };
        for (const type of ['play', 'pause', 'emptied', 'webkitpresentationmodechanged']) addEventListener(type, () => setTimeout(watchMode), true);

        // Subtitles in picture-in-picture. Players draw subtitles as page elements or ASS canvases over the video,
        // and the floating window takes only the video along. Convert WebVTT, SRT or ASS/SSA subtitle files into a
        // hidden native text track and show it only while the video floats.
        const observedSubtitleFiles = new Set();
        let subtitleFile = null, prepared = null, subtitlesWanted = false;
        let shown = null, restoreSubtitle = null, floatTimer;

        function toWebVTT(raw, url) {
            const path = (() => { try { return new URL(url).pathname.toLowerCase(); } catch (_) { return ''; } })();
            const text = raw.replace(/^\\uFEFF/, '').replace(/\\r\\n?/g, '\\n');
            if (/^WEBVTT(\\s|$)/.test(text)) return text;
            if (path.endsWith('.ass') || path.endsWith('.ssa') || /^\\[Script Info\\]/im.test(text)) {
                const lines = text.split('\\n');
                let format = null;
                const cues = [];
                const stamp = value => {
                    const m = value.trim().match(/^(\\d+):(\\d{2}):(\\d{2})\\.(\\d{2,3})$/);
                    if (!m) return null;
                    const ms = m[4].length === 2 ? m[4] + '0' : m[4];
                    return m[1].padStart(2, '0') + ':' + m[2] + ':' + m[3] + '.' + ms;
                };
                for (const line of lines) {
                    if (/^Format:/i.test(line)) {
                        format = line.slice(7).split(',').map(part => part.trim().toLowerCase());
                        continue;
                    }
                    if (!/^Dialogue:/i.test(line) || !format) continue;
                    const body = line.slice(9).trimStart();
                    const parts = [];
                    let rest = body;
                    for (let i = 0; i < format.length - 1; i++) {
                        const comma = rest.indexOf(',');
                        if (comma < 0) break;
                        parts.push(rest.slice(0, comma));
                        rest = rest.slice(comma + 1);
                    }
                    parts.push(rest);
                    const start = stamp(parts[format.indexOf('start')] || '');
                    const end = stamp(parts[format.indexOf('end')] || '');
                    const rawText = parts[format.indexOf('text')] || '';
                    const cleaned = rawText.replace(/\\{[^}]*\\}/g, '').replace(/\\\\[Nn]/g, '\\n').replace(/\\\\h/g, ' ').trim();
                    if (start && end && cleaned) cues.push(start + ' --> ' + end + '\\n' + cleaned);
                }
                return cues.length ? 'WEBVTT\\n\\n' + cues.join('\\n\\n') + '\\n' : null;
            }
            if (path.endsWith('.srt') || /\\d{2}:\\d{2}:\\d{2},\\d{3}\\s*-->/.test(text)) {
                const converted = text.replace(/(\\d{2}:\\d{2}:\\d{2}),(\\d{3})/g, '$1.$2');
                return 'WEBVTT\\n\\n' + converted;
            }
            return null;
        }

        try {
            new PerformanceObserver(list => {
                const previous = subtitleFile;
                for (const entry of list.getEntries()) {
                    if (!/^https?:\\/\\//i.test(entry.name)) continue;
                    const path = new URL(entry.name).pathname;
                    if (!/\\.(vtt|srt|ass|ssa)$/i.test(path) || /preview|thumb|sprite|storyboard/i.test(path)
                        || observedSubtitleFiles.has(entry.name)) continue;
                    // Fetching the same URL ourselves produces another resource timing entry.
                    observedSubtitleFiles.add(entry.name);
                    subtitleFile = entry.name;
                }
                if (subtitleFile === previous) return;
                if (subtitlesWanted) ruheSubtitles(true);
                else if (playing instanceof HTMLVideoElement) preloadSubtitles(playing);
            }).observe({ type: 'resource', buffered: true });
        } catch (error) {}

        function pageSubtitle(video) {
            const tracks = [...video.textTracks].filter(track => track !== prepared?.element?.track
                && /^(subtitles|captions)$/.test(track.kind));
            // Only a track with lines counts: kaa.lt's player leaves an empty "captions" track showing.
            return tracks.find(track => track.mode === 'showing' && track.cues?.length)
                ?? tracks.find(track => track.mode === 'hidden' && track.cues?.length);
        }
        function preloadSubtitles(video) {
            if (subtitleFile && video.webkitSupportsPresentationMode?.('picture-in-picture') && !pageSubtitle(video))
                prepareSubtitles(video);
        }
        function discardPrepared() {
            if (!prepared) return;
            const { request, element } = prepared;
            prepared = null;
            request.abort();
            if (element) {
                if (shown === element.track) hideSubtitle();
                element.remove();
                URL.revokeObjectURL(element.src);
            }
        }
        function resetSubtitles(keepPendingFile) {
            ruheSubtitles(false);
            discardPrepared();
            if (!keepPendingFile) subtitleFile = null;
        }
        async function prepareSubtitles(video) {
            if (!subtitleFile || prepared?.file === subtitleFile) return;
            discardPrepared();
            const pending = { file: subtitleFile, request: new AbortController(), element: null };
            prepared = pending;
            try {
                const response = await fetch(pending.file, { signal: pending.request.signal });
                if (!response.ok) throw new Error();
                const vtt = toWebVTT(await response.text(), pending.file);
                if (!vtt || prepared !== pending) return;
                const element = document.createElement('track');
                pending.element = element;
                element.kind = 'subtitles';
                element.label = 'Untertitel';
                element.addEventListener('load', () => {
                    if (prepared !== pending) return;
                    tell('Untertitel für Bild-in-Bild: ' + (element.track.cues?.length ?? 0) + ' Zeilen');
                    if (subtitlesWanted) ruheSubtitles(true);
                }, { once: true });
                element.addEventListener('error', () => {
                    if (prepared === pending) tell('Untertitel-Datei nicht lesbar');
                }, { once: true });
                // As a blob, so the track loads whatever the video's cross-origin setting is.
                element.src = URL.createObjectURL(new Blob([vtt], { type: 'text/vtt' }));
                video.appendChild(element);
                element.track.mode = 'hidden';
            } catch (error) {
                if (prepared === pending) tell('Untertitel-Datei nicht lesbar');
            }
        }
        function hideSubtitle() {
            restoreSubtitle?.();
            restoreSubtitle = null;
            shown = null;
        }
        function ruheSubtitles(on) {
            subtitlesWanted = on;
            if (!on) {
                clearTimeout(floatTimer);
                hideSubtitle();
                return;
            }
            const video = playing;
            if (!(video instanceof HTMLVideoElement)) return;
            const native = pageSubtitle(video);
            if (!native) prepareSubtitles(video);
            const track = native ?? prepared?.element?.track;
            if (!track || shown === track) return;
            hideSubtitle();
            shown = track;
            const mode = track.mode;
            const reportCue = () => {
                if (!track.activeCues?.length) return;
                track.removeEventListener('cuechange', reportCue);
                tell('Untertitel-Zeile aktiv');
            };
            track.addEventListener('cuechange', reportCue);
            let attempts = 0;
            const keepShowing = () => {
                if (track.mode !== 'showing' && attempts++ < 20) track.mode = 'showing';
            };
            // A player that manages the tracks may switch it off again: put it back, a limited number of times.
            if (mode !== 'showing') video.textTracks.addEventListener('change', keepShowing);
            restoreSubtitle = () => {
                track.removeEventListener('cuechange', reportCue);
                video.textTracks.removeEventListener('change', keepShowing);
                if (mode !== 'showing') track.mode = mode;
            };
            track.mode = 'showing';
        }
        function ruheLand() {
            if (playing && playing.webkitPresentationMode === 'picture-in-picture') playing.webkitSetPresentationMode('inline');
            else ruheSubtitles(false);
        }
        """

    private static let privacySignalFallback: String = {
        #if os(macOS)
        if #available(macOS 27, *) { return "" }
        #endif
        return "try { Object.defineProperty(navigator, 'globalPrivacyControl', { get: () => true, configurable: true }); } catch (_) {}"
    }()

    static let pageScript = """
        (() => {
            \(privacySignalFallback)

            // A page that hears it got hidden pauses its video; YouTube does. To the page it stays visible.
            for (const name of ['hidden', 'webkitHidden']) Object.defineProperty(document, name, { get: () => false });
            for (const name of ['visibilityState', 'webkitVisibilityState']) {
                Object.defineProperty(document, name, { get: () => 'visible' });
            }
            for (const type of ['visibilitychange', 'webkitvisibilitychange']) {
                document.addEventListener(type, event => event.stopImmediatePropagation(), true);
            }
            // YouTube throws a video back out of picture-in-picture when it hears about the change.
            addEventListener('webkitpresentationmodechanged', event => event.stopImmediatePropagation(), true);

            const allowPopups = false;   // true on sites where the user allowed popups (Session.pageScripts)
            const decoy = new Proxy(function () {}, {
                get: (_, key) => key === 'closed' ? false : key === Symbol.toPrimitive ? () => '' : decoy,
                set: () => true,
                apply: () => decoy,
                construct: () => decoy,
            });
            let tapped = null, tappedAt = 0;
            const nativeOpen = window.open;
            const loginHosts = new Set(\(popupHostsForScript));
            if (!allowPopups) window.open = function (url) {
                try {
                    const target = new URL(url || 'about:blank', location.href);
                    if (target.protocol === 'https:' && !target.port && !target.username && !target.password
                        && loginHosts.has(target.hostname) && navigator.userActivation?.isActive) {
                        return nativeOpen.apply(this, arguments);
                    }
                    webkit.messageHandlers.popup.postMessage(target.href);
                    // An empty layer over the page that answers a tap with a popup is an ad trap (kaa.to puts
                    // one over its video player). Taps fall through it from now on, so the next one reaches
                    // what lies underneath.
                    if (tapped && Date.now() - tappedAt < 1000 && tapped.isConnected
                        && !tapped.closest('a, button, input, select, textarea, label, video') && !tapped.innerText.trim()) {
                        tapped.style.setProperty('pointer-events', 'none', 'important');
                        webkit.messageHandlers.tap.postMessage('Werbe-Ebene abgeschaltet: ' + tapped.tagName);
                    }
                } catch (error) {}
                return decoy;
            };
            for (const type of ['pointerdown', 'touchstart', 'mousedown', 'click']) {
                addEventListener(type, event => {
                    if (event.isTrusted && event.target instanceof Element) { tapped = event.target; tappedAt = Date.now(); }
                }, true);
            }
            // For the log: what each tap really hit. A page-sized link or a click no finger made is an ad trick.
            addEventListener('click', event => {
                try {
                    const hit = event.target, link = hit.closest && hit.closest('a'), box = hit.getBoundingClientRect();
                    // A click no finger made, on a link that wants a new window: how ad scripts open their
                    // redirect page (kaa.to does it on every tap). Real taps go on to the lines below.
                    if (!event.isTrusted && link && link.target && link.target !== '_self') {
                        event.preventDefault();
                        event.stopImmediatePropagation();
                        webkit.messageHandlers.popup.postMessage(link.href);
                        return;
                    }
                    webkit.messageHandlers.tap.postMessage(
                        (event.isTrusted ? 'Finger' : 'vom Skript ausgelöst') + ' auf ' + hit.tagName
                        + ' ' + Math.round(box.width) + 'x' + Math.round(box.height)
                        + (link ? ' Link ' + link.href + (link.target ? ' Ziel ' + link.target : '') : '')
                        + (top === self ? '' : ' im Frame ' + location.href));
                } catch (error) {}
            }, true);
        })();
        """

    private static let popupHostsForScript: String = {
        let hosts = BrowserPopup.Provider.allCases.flatMap(\.hosts).map { "'\($0)'" }.joined(separator: ", ")
        return "[\(hosts)]"
    }()

    static let navigationActivationScript = WKUserScript(source: """
        (() => {
            const report = event => {
                if (!event.isTrusted || !navigator.userActivation?.isActive) return;
                if (event.type === 'auxclick' && event.button !== 1) return;
                if (event.type === 'keydown' && (event.repeat || !['Enter', ' '].includes(event.key))) return;
                const link = event.composedPath().find(node => node instanceof Element &&
                    (node.localName === 'a' || node.localName === 'area'));
                const raw = typeof link?.href === 'string' ? link.href : link?.href?.baseVal;
                let href = '';
                try { if (raw) href = new URL(raw, document.baseURI).href; } catch (_) {}
                webkit.messageHandlers.navigationActivation.postMessage(href);
            };
            for (const type of ['click', 'auxclick', 'keydown']) {
                addEventListener(type, report, true);
            }
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)

    func received(_ message: WKScriptMessage) {
        #if os(macOS)
        if message.name == "browserContextMenu" {
            receiveContextMenu(message)
            return
        }
        #endif
        if message.name == "navigationActivation" {
            guard message.world == .defaultClient, let webView, message.webView === webView, acceptsNavigationInput,
                  let source = navigationSource(in: message.frameInfo),
                  let raw = message.body as? String, raw.utf8.count <= 1_048_576 else { return }
            recentNavigationActivation = BrowserLink.Activation(source: source, mainFrame: message.frameInfo.isMainFrame,
                                                               link: raw.isEmpty ? nil : URL(string: raw),
                                                               revision: navigationRevision, capturedAt: ProcessInfo.processInfo.systemUptime)
            return
        }
        if message.name == "inspectTarget" {
            elementInspector.receive(message, browser: self)
            return
        }
        if message.name == "clipboardOriginal" {
            guard message.frameInfo.isMainFrame, session.current === self, let text = message.body as? String,
                  text.utf8.count <= 400_000 else { return }
            recentCopy = (text, ProcessInfo.processInfo.systemUptime)
            return
        }
        #if os(macOS)
        if message.name == "desktopPage" {
            if message.body as? String == "focus" {
                scrollRestoreTask?.cancel()
                clickedIntoView()
            } else if message.body as? String == "scrollInput" {
                scrollRestoreTask?.cancel()
            } else if message.frameInfo.isMainFrame, let position = message.body as? Double {
                updateScrollPosition(position)
            }
            return
        }
        #endif
        let body = message.body as? String ?? ""
        if message.name == "media" {
            guard message.world == .defaultClient else { return }
            if body.hasPrefix("spielt") {
                mediaFrame = message.frameInfo   // the frame whose video played last is the one to float
                hasVideo = true
                isPlaying = true
            } else if body.hasPrefix("pausiert") {
                isPlaying = false
            }
            log("VIDEO \(body.prefix(500))")
        } else if message.name == "tap" {
            log("TIPP \(body.prefix(300))")
        } else if message.name == "hover" {
            guard message.world == .defaultClient else { return }
            hoverLink = body
        } else if message.name == "password" {
            passwordSubmitted(body, frame: message.frameInfo)
        } else if message.name == "devConsole" {
            guard capturesConsole, body.utf8.count <= 30_000 else { return }
            let data = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: String] ?? [:]
            let level = data["level"] ?? "log"
            guard ["log", "info", "debug", "warn", "error"].contains(level) else { return }
            guard message.webView === webView else { return }
            devConsole.append(level: level, text: data["text"] ?? body)
        } else if message.name == "download" {
            guard message.world == .defaultClient else { return }
            mediaPressed(body)
        } else if message.name == "privacy" {
            guard body.utf8.count <= 400_020 else { return }
            let (kind, text) = body.firstIndex(of: "\n").map { (body[..<$0], String(body[body.index(after: $0)...])) } ?? (body[...], "")
            log("PRIVATSPHÄRE \(kind) \(kind == "clipboard" ? "" : String(text.prefix(300)))")
            guard session.current === self else { return }
            if kind == "clipboard" {
                guard message.frameInfo.isMainFrame, let copy = recentCopy,
                      ProcessInfo.processInfo.systemUptime - copy.time < 1, copy.text == text else { return }
                recentCopy = nil
                show(L("Seite hat den kopierten Text verändert", "Page changed the copied text"), symbol: "doc.on.clipboard",
                     action: (L("Original kopieren", "Copy original"), { copyToClipboard(copy.text) }))
            } else if kind == "cookies", message.frameInfo.isMainFrame, let site = Self.site(committed), session.cookieSites.insert(site).inserted {
                show(L("Cookie-Banner abgelehnt", "Cookie banner rejected"), symbol: "checkmark.shield")
            }
        } else {
            guard message.frameInfo.isMainFrame, body.utf8.count <= 2_048 else { return }
            log("BLOCKIERT window.open aus \(message.frameInfo.request.url?.absoluteString ?? "?"): \(body)")
            popupBlocked(URL(string: body))
        }
    }

    private func popupBlocked(_ url: URL?) {
        if url?.absoluteString == "about:blank", !popupsAllowed(on: committed), let committed,
           let site = Self.site(committed), !isPrivate {
            show(L("Popup auf \(site) blockiert", "Popup blocked on \(site)"), action: (
                L("Popups auf dieser Website erlauben", "Allow popups on this site"),
                { [weak self] in
                    guard let self, self.committed == committed else { return }
                    self.session.setPopups(allowed: true, on: site)
                }
            ))
            return
        }
        if let host = url?.host {
            show(L("Popup blockiert: ", "Popup blocked: ") + host, url)
        } else {
            show(L("Popup blockiert", "Popup blocked"))
        }
    }

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard self.webView === webView else { return nil }
        func denyPopup(_ destination: URL?) {
            recordProtection(.popup, destination)
            popupBlocked(destination)
        }
        guard let url = action.request.url else {
            denyPopup(nil)
            return nil
        }
        let isLink = action.navigationType == .linkActivated
        // Scripted windows also depend on WebKit's own transient-activation check.
        guard action.targetFrame == nil,
              isLink || !webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically,
              url.absoluteString == "about:blank" || BrowserLink.webURL(url) != nil,
              consumeActivation(for: action, target: url, requiringLink: isLink) else {
            denyPopup(url)
            return nil
        }
        if let opener = committed, let openerSite = Self.site(opener),
           !session.blockedSites.contains(openerSite),
           Self.site(url).map({ !session.blockedSites.contains($0) }) ?? true {
            let frame: WKFrameInfo? = action.sourceFrame
            let source = frame?.request.url
            let provider = BrowserPopup.provider(for: url)
            let sourceMatchesOpener = WebsiteOrigin(source).map { $0 == WebsiteOrigin(opener) } ?? false
            let sourceMatchesProvider = provider != nil && BrowserPopup.provider(for: source) == provider
            let recognizedProvider = sourceMatchesOpener || sourceMatchesProvider ? provider : nil
            if recognizedProvider == .google {
                offerGoogleLogin(using: url)
                return nil
            }
            let scope = BrowserPopup(opener: opener, provider: nil)
            if !isLink, sourceMatchesOpener, popupsAllowed(on: opener), scope.allows(url) {
                return session.openPopup(from: self, with: configuration, popup: scope)
            }
            if let recognizedProvider {
                let scope = BrowserPopup(opener: opener, provider: recognizedProvider)
                return session.openPopup(from: self, with: configuration, popup: scope)
            }
        }
        if let destination = BrowserLink.newTabDestination(url, method: action.request.httpMethod, isLink: isLink),
           let site = Self.site(destination), !session.blockedSites.contains(site) {
            session.openInNewTab(destination, from: self)
        } else {
            denyPopup(url)
        }
        return nil
    }

    private func interceptAuthenticationNavigation(to url: URL) -> Bool {
        if BrowserPopup.isGoogleAuthorization(url) || (isTemporaryPopup && BrowserPopup.provider(for: url) == .google) {
            offerGoogleLogin(using: url)
            return true
        }
        if let popup, !popup.allows(url) || (popup.provider == nil && !popupsAllowed(on: popup.opener)) {
            show(L("Weiterleitung des Anmeldefensters blockiert", "Sign-in window redirect blocked"))
            return true
        }
        return false
    }

    private func offerGoogleLogin(using url: URL) {
        let origin = popupOpener ?? self
        let candidate = popup?.opener ?? (ownLoad ? nil : committed)
        let destination = candidate.flatMap { BrowserPopup.secureHost($0) == nil ? nil : $0 } ?? url
        if isTemporaryPopup, origin !== self { session.close(self) }
        #if os(macOS)
        origin.show(
            L("Google-Anmeldung im Standardbrowser starten.", "Start Google sign-in in your default browser."),
            symbol: "person.crop.circle.badge.exclamationmark", lasting: true,
            action: (L("Im Standardbrowser öffnen", "Open in Default Browser"), { [weak origin] in
                let workspace = NSWorkspace.shared
                guard let app = workspace.urlForApplication(toOpen: destination),
                      Bundle(url: app)?.bundleIdentifier != Bundle.main.bundleIdentifier else {
                    origin?.show(L("Wähle Safari oder Brave als Standardbrowser in den Systemeinstellungen.",
                                   "Choose Safari or Brave as the default browser in System Settings."), lasting: true)
                    return
                }
                workspace.open([destination], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            })
        )
        #else
        origin.show(
            L("Google-Anmeldung in der Safari-Ansicht starten.", "Start Google sign-in in the Safari view."),
            symbol: "person.crop.circle.badge.exclamationmark", lasting: true,
            action: (L("Safari-Ansicht öffnen", "Open Safari View"), { [weak origin] in
                origin?.session.safariSignIn = destination
            })
        )
        #endif
    }
}

private extension BrowserLink.MenuAction {
    var title: String {
        switch self {
        case .background: L("Link in neuem Tab öffnen", "Open Link in New Tab")
        case .newTab: L("Link in neuem Tab öffnen und wechseln", "Open Link in New Tab and Switch")
        case .privateTab: L("Link in privatem Tab öffnen", "Open Link in Private Tab")
        case .split: L("Link in geteilter Ansicht öffnen", "Open Link in Split View")
        case .download: L("Verlinkte Datei laden", "Download Linked File")
        case .copyClean: L("Bereinigte Linkadresse kopieren", "Copy Clean Link Address")
        }
    }

    var icon: String {
        switch self {
        case .newTab: "plus.square"
        case .background: "plus.square.on.square"
        case .privateTab: "eye.slash"
        case .split: "rectangle.split.2x1"
        case .download: "arrow.down.circle"
        case .copyClean: "link"
        }
    }
}

#if os(iOS)
extension Browser: UIGestureRecognizerDelegate {
    nonisolated func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
#endif

/// What a web extension sees of a tab. A sleeping tab has no web view until it is woken.
extension Browser: WKWebExtensionTab {
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { session }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { session.tabs.firstIndex { $0 === self } ?? NSNotFound }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    func title(for context: WKWebExtensionContext) -> String? { title }
    func url(for context: WKWebExtensionContext) -> URL? { address }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !isLoading }
    func isPlayingAudio(for context: WKWebExtensionContext) -> Bool { isPlaying }
    func isSelected(for context: WKWebExtensionContext) -> Bool { session.current === self }

    func loadURL(_ url: URL, for context: WKWebExtensionContext) async throws {
        if webView == nil { deferred = url } else { open(url) }
    }
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext) async throws { reload() }
    func goBack(for context: WKWebExtensionContext) async throws { webView?.goBack() }
    func goForward(for context: WKWebExtensionContext) async throws { webView?.goForward() }
    func activate(for context: WKWebExtensionContext) async throws { session.select(self) }
    func close(for context: WKWebExtensionContext) async throws { session.close(self) }
}

#if os(macOS)
private final class ContextMenuWebView: WKWebView {
    private var contextClick: (point: CGPoint, time: TimeInterval)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { NotificationCenter.default.post(name: Browser.webViewDidAttach, object: self) }
    }

    override func rightMouseDown(with event: NSEvent) {
        rememberContextClick(event)
        super.rightMouseDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rememberContextClick(event) }
        else { contextClick = nil }
        super.mouseDown(with: event)
    }

    private func rememberContextClick(_ event: NSEvent) {
        guard !event.modifierFlags.contains(.shift) else { contextClick = nil; return }
        contextClick = (convert(event.locationInWindow, from: nil), ProcessInfo.processInfo.systemUptime)
    }

    func takeContextClick() -> CGPoint? {
        defer { contextClick = nil }
        guard let click = contextClick, ProcessInfo.processInfo.systemUptime - click.time < 0.75 else { return nil }
        return click.point
    }
}
#endif
