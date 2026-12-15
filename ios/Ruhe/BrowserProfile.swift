import SwiftUI
import WebKit

@MainActor @Observable
final class BrowserProfile {
    private static let main = BrowserProfile(id: nil)
    private static var named = [UUID: BrowserProfile]()
    static var lastFocusedWindow: Session? { main.activeWindow }

    #if os(macOS)
    static var hasActiveDownloads: Bool {
        ([main] + Array(named.values)).contains { profile in
            profile.downloads.items.contains(where: \.isActive) ||
                profile.openWindows.contains { $0.privateDownloads.items.contains(where: \.isActive) }
        }
    }

    static func flushPendingSaves() {
        for profile in [main] + Array(named.values) {
            for window in profile.openWindows { window.flushPendingSave() }
        }
    }
    #endif

    static func profile(_ id: UUID?) -> BrowserProfile {
        guard let id else { return main }
        if let profile = named[id] { return profile }
        let profile = BrowserProfile(id: id)
        named[id] = profile
        return profile
    }

    let id: UUID?
    let defaults: UserDefaults
    let folder: URL
    let library: Library
    let closedTabs: ClosedTabs
    let passwords: Passwords
    let sync: Sync
    let websiteData: ProfileWebsiteData
    var websiteDataStore: WKWebsiteDataStore { websiteData.store }
    private(set) var blockedSites: Set<String>
    var httpsOnly: Bool {
        didSet { defaults.set(httpsOnly, forKey: "httpsOnly") }
    }
    var searchSettings: SearchSettings {
        didSet { defaults.set(searchSettings.encoded, forKey: "searchSettings") }
    }
    var sitePermissions: SitePermissionRules {
        didSet { defaults.set(sitePermissions.stored, forKey: "sitePermissionRules") }
    }
    #if os(macOS)
    var trackingProtection: TrackingProtection {
        didSet { defaults.set(trackingProtection.rawValue, forKey: "trackingProtection") }
    }
    var showsTabPreviews: Bool {
        didSet {
            defaults.set(showsTabPreviews, forKey: "showsTabPreviews")
            if !showsTabPreviews {
                for window in openWindows { window.tabs.forEach { $0.discardHoverPreview() } }
            }
        }
    }
    #endif
    @ObservationIgnored private let windows = NSHashTable<Session>.weakObjects()
    @ObservationIgnored private var windowOrder = [UUID?]()
    #if os(macOS)
    private(set) var windowListRevision = 0
    @ObservationIgnored private var windowListUpdatePending = false
    #endif
    @ObservationIgnored weak var focusedWindow: Session?
    private weak var activeWindow: Session?
    @ObservationIgnored lazy var extensions = Extensions(profile: self)
    @ObservationIgnored lazy var downloads = DownloadList(folder: Browser.downloadFolder(profileID: id), defaults: defaults)
    @ObservationIgnored private let controllers = NSHashTable<WKUserContentController>.weakObjects()
    @ObservationIgnored private var userRules: WKContentRuleList?
    @ObservationIgnored private var preparedSites: Set<String>?

    private init(id: UUID?) {
        self.id = id
        let bundleID = Bundle.main.bundleIdentifier ?? "PouBrowser"
        let base = URL.applicationSupportDirectory.appending(path: bundleID)
        if let id {
            defaults = UserDefaults(suiteName: bundleID + ".profile." + id.uuidString)!
            folder = base.appending(path: "Profiles").appending(path: id.uuidString)
            websiteData = ProfileWebsiteData(store: WKWebsiteDataStore(forIdentifier: id))
        } else {
            defaults = .standard
            folder = base
            websiteData = ProfileWebsiteData(store: .default())
        }
        library = Library(folder: folder, defaults: defaults)
        closedTabs = ClosedTabs(defaults: defaults)
        passwords = Passwords(profileID: id)
        sync = Sync(defaults: defaults, profileID: id)
        blockedSites = Set(defaults.stringArray(forKey: "blockedSites") ?? [])
        httpsOnly = defaults.object(forKey: "httpsOnly") as? Bool ?? true
        searchSettings = SearchSettings(data: defaults.data(forKey: "searchSettings"), legacySelection: defaults.string(forKey: "searchEngine"))
        sitePermissions = SitePermissionRules(saved: defaults.dictionary(forKey: "sitePermissionRules") as? [String: [String: String]],
                                              legacyBlocks: defaults.dictionary(forKey: "deniedSitePermissions") as? [String: [String]] ?? [:])
        #if os(macOS)
        trackingProtection = TrackingProtection(storedValue: defaults.string(forKey: "trackingProtection"))
        showsTabPreviews = defaults.object(forKey: "showsTabPreviews") as? Bool ?? true
        #endif
        library.changed = { [weak sync = self.sync] in sync?.changed(.bookmarks) }
        passwords.changed = { [weak sync = self.sync] scope in sync?.changed(.init(credentialScope: scope)) }
    }

    var openWindows: [Session] {
        let live = Dictionary(windows.allObjects.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        return windowOrder.compactMap { live[$0] }
    }

    func windowIndex(for windowID: UUID?) -> Int? {
        windowOrder.firstIndex(of: windowID)
    }

    #if os(macOS)
    func otherWindows(excluding current: Session) -> [Session] {
        _ = windowListRevision
        return openWindows.filter { $0 !== current }
    }

    private func scheduleWindowListSync() {
        guard !windowListUpdatePending else { return }
        windowListUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.windowListUpdatePending = false
                let ordered = self.openWindows
                for (index, session) in ordered.enumerated() {
                    if session.windowNumber != index { session.windowNumber = index }
                }
                self.windowListRevision &+= 1
            }
        }
    }
    #endif

    func clearHistory(_ range: HistoryRange = .all) -> Bool {
        let cutoff = range.cutoff(at: .now)
        guard library.clearHistory(since: cutoff) else { return false }
        closedTabs.clear(since: cutoff)
        if cutoff == nil {
            for window in openWindows {
                for tab in window.tabs where !tab.isPrivate { tab.devConsole.clear() }
            }
        }
        return true
    }

    func open(_ window: Session) {
        guard !windows.contains(window) else { return }
        windows.add(window)
        if !windowOrder.contains(window.windowID) { windowOrder.append(window.windowID) }
        extensions.controller.didOpenWindow(window)
        focus(window)
        #if os(macOS)
        scheduleWindowListSync()
        #endif
    }

    func focus(_ window: Session) {
        #if os(macOS)
        guard window.nativeWindow?.isKeyWindow == true,
              focusedWindow !== window || Self.main.activeWindow !== window else { return }
        let previous = focusedWindow
        #endif
        focusedWindow = window
        Self.main.activeWindow = window
        sync.session = window
        extensions.controller.didFocusWindow(window)
        #if os(macOS)
        if previous !== window {
            previous?.discardSpareWebView()
            window.scheduleSpareWebView()
        }
        #endif
    }

    func close(_ window: Session) {
        guard windows.contains(window) else { return }
        windows.remove(window)
        windowOrder.removeAll { $0 == window.windowID }
        extensions.controller.didCloseWindow(window)
        if focusedWindow === window {
            focusedWindow = openWindows.first
            sync.session = focusedWindow
        }
        if Self.lastFocusedWindow === window { Self.main.activeWindow = focusedWindow }
        #if os(macOS)
        scheduleWindowListSync()
        #endif
    }

    func attach(to controller: WKUserContentController) {
        Blocker.shared.attach(to: controller, usesDefaultBlocks: id == nil)
        if id != nil {
            controllers.add(controller)
            userRules.map(controller.add)
        }
    }

    func replaceBlocked(_ sites: Set<String>) {
        blockedSites = sites
        defaults.set(sites.sorted(), forKey: "blockedSites")
    }

    var needsBlockListPreparation: Bool { id != nil && preparedSites != blockedSites }

    func prepareBlockList() async {
        guard let id, needsBlockListPreparation else { return }
        let sites = blockedSites
        let rules = sites.sorted().map { site in
            let domain = NSRegularExpression.escapedPattern(for: site)
            return ["trigger": ["url-filter": "^[a-z]+://([^/:]*\\.)?" + domain + "[/:?#]"], "action": ["type": "block"]]
        }
        var replacement: WKContentRuleList?
        if !rules.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: rules),
           let json = String(data: data, encoding: .utf8) {
            replacement = try? await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "profile-blocked-" + id.uuidString, encodedContentRuleList: json
            )
            guard replacement != nil else { return }
        }
        guard sites == blockedSites else { return }
        for controller in controllers.allObjects {
            userRules.map(controller.remove)
            replacement.map(controller.add)
        }
        userRules = replacement
        preparedSites = sites
    }
}
