package com.nowaddlearound.poubrowser

import android.Manifest
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.Bundle
import android.os.PersistableBundle
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.InputDevice
import android.view.MotionEvent
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.net.http.SslError
import android.webkit.ConsoleMessage
import android.webkit.HttpAuthHandler
import android.webkit.JavascriptInterface
import android.webkit.SslErrorHandler
import android.webkit.CookieManager
import android.webkit.GeolocationPermissions
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.URLUtil
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewDatabase
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.Navigation
import androidx.webkit.NavigationListener
import androidx.webkit.ProfileStore
import androidx.webkit.ScriptHandler
import androidx.webkit.WebSettingsCompat
import androidx.webkit.WebStorageCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import androidx.webkit.WebViewRenderProcess
import androidx.webkit.WebViewRenderProcessClient
import okhttp3.HttpUrl
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.io.ByteArrayInputStream
import java.text.NumberFormat
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

internal class BrowserSession(
    private val context: Context,
    private val blocker: TrackerBlocker,
    private val events: Events,
    val profile: BrowserProfile,
) {
    interface Events {
        fun pageChanged()
        /** `lasting`: no timer; stays until tapped, replaced or the tab opens another page. */
        fun notice(text: String, destination: HttpUrl? = null, lasting: Boolean = false)
        fun clearNotice()
        fun showFullscreen(view: View, callback: WebChromeClient.CustomViewCallback)
        fun hideFullscreen()
        /** `link` or `image` (an image to save) or both, from a long press. */
        fun showLinkActions(link: HttpUrl?, image: HttpUrl? = null)
        /** A long press on a video or audio player; `kind` is "video" or "audio". */
        fun showMediaActions(kind: String, url: HttpUrl)
        /** A link led to a file the page cannot show (zip, pdf, apk): ask before saving it. */
        fun offerDownload(url: HttpUrl, name: String) {}
        /** An `<input type=file>`; true when a picker opened and `done` will be called. */
        fun pickFiles(params: WebChromeClient.FileChooserParams, done: ValueCallback<Array<Uri>?>): Boolean = false
        /** The count of requests stopped on the tab in front changed. */
        fun blockedChanged() {}
        /** A tab's console lines or requests for the developer tools changed. */
        fun devChanged() {}
        /** `navigator.share()` from the page in front, right after the user's own tap. */
        fun share(text: String, title: String?) {}
        /** Ask for site consent when needed and obtain the permission from Android. */
        fun askSitePermission(origin: String, what: String, permissions: Array<String>, needsConsent: Boolean,
                              isCurrent: () -> Boolean, done: (Boolean) -> Unit) = done(false)
        fun sitePermissionInvalidated() {}
        fun showFailedConnectionDetails() {}
        /** A notice whose button runs `run` instead of opening an address. */
        fun noticeAction(text: String, action: String, lasting: Boolean = false, run: () -> Unit) = notice(text)
        /** HTTP sign-in of a router, NAS or intranet page: the user's name and password, or null. */
        fun askLogin(host: String, realm: String, done: (Pair<String, String>?) -> Unit) = done(null)
        /** The page in front hangs: true to end its process. */
        fun askUnresponsive(done: (Boolean) -> Unit) = done(false)
        /** A tab's sound started or stopped. */
        fun mediaChanged() {}
        /** The pointer hovered or focused a link (empty string when cleared). */
        fun hoverLinkChanged(url: String) {}
        /** Called right before a tab's WebView is destroyed. */
        fun tabDisposed(view: WebView) {}
    }

    enum class WipeResult { COMPLETE, PARTIAL, SAVE_FAILED }

    class Tab internal constructor(
        address: HttpUrl? = null,
        var title: String = "",
        var scroll: Int = 0,
        /** A private tab's WebView profile, shared by all open private tabs: cleared when the last one closes. */
        val profile: String? = null,
    ) {
        val id: String = UUID.randomUUID().toString()
        @Volatile var address = address
        var groupId: String? = null
            internal set
        var isPinned = false
            internal set
        val isPrivate get() = profile != null
        val host get() = address?.host?.removePrefix("www.")
        val label get() = title.ifBlank { host ?: L("Neuer Tab", "New tab") }

        private var cachedBitmap: Bitmap? = null
        var preview: ByteArray? = null
            set(value) {
                field = value
                cachedBitmap = null
            }

        internal fun thumbnail(): Bitmap? {
            cachedBitmap?.let { return it }
            val bytes = preview ?: return null
            return BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.also { cachedBitmap = it }
        }

        var progress = 100
        var webView: WebView? = null
            internal set
        internal var defaultUserAgent: String = ""
        internal var history: Bundle? = null
        @Volatile internal var committed: HttpUrl? = null
        internal var permissionDocument: Any? = null
        internal var certificateErrorOrigin: WebsiteOrigin? = null
        internal var connectionCommitted = false
        internal var pendingScroll: Int? = null
        internal var trustedChain = false
        internal var crashed = false
        internal var started = false
        /** The main frame failed to load: its error page stays out of the history. */
        internal var failed = false
        /** The link or form the finger last touched, as the page script reported it. */
        internal var tapped: HttpUrl? = null
        internal var tappedForm = false
        internal var tappedAt = 0L
        /** The last finger down on the view: media.js reports count only right after one. */
        internal var touchedAt = 0L
        internal var sharedAt = 0L
        /** When media.js last reported a press on a player. */
        internal var mediaAt = 0L
        /** The tab whose tapped popup this tab is: kept alive for `window.opener`, selected again on close. */
        internal var opener: Tab? = null
        internal val recordsBrowsingActivity get() = !isPrivate && opener == null

        /** The page the tab is loading or showing: what its requests are judged against. */
        @Volatile internal var requested: HttpUrl? = null
        /** Wildcard scripts (`*`: Dark Reader and global generic CSS) kept across cross-site navigations. */
        internal val globalScripts = ArrayList<ScriptHandler>()
        internal var globalScriptsFor: String? = null
        /** Host-scoped scripts (`https://example.com`) swapped when moving between origins. */
        internal val originScripts = ArrayList<ScriptHandler>()
        internal var originScriptsFor: String? = null
        internal val frames: MutableSet<String> = ConcurrentHashMap.newKeySet()
        /** Requests the filter lists dropped on the page now open. */
        internal val blocked = AtomicInteger()
        /** The dead page the archive notice is about. */
        internal var archiveFor: HttpUrl? = null
        /** "Hide element" waits for the tap that picks the element. */
        internal var picking = false
        /** "Inspect element" waits for the tap that picks the element. */
        internal var inspecting = false
        internal var elementInspector: ElementInspector? = null
        internal var passwordFill: PasswordFill? = null
        internal var lastInspectMenu = 0L
        /** Developer tools: the page's console (main thread only) and the WebView's network events (any thread). */
        internal val console = DevConsole()
        internal val network = DevNetworkLog()
        /** Goes up when developer tools data changes, so the panel redraws only then. */
        internal val devVersion = AtomicInteger()

        internal fun freshTap() = tapped?.takeIf { SystemClock.uptimeMillis() - tappedAt < 3000 }

        /** Frames that played sound on the page now open, and whether each still plays; the last one gets the video tools. */
        internal val media = HashMap<JavaScriptReplyProxy, Boolean>()
        internal var mediaFrame: JavaScriptReplyProxy? = null
        val playing get() = media.values.any { it }
        val hasMedia get() = mediaFrame != null
        var muted = false
            internal set
        /** The http address this tab tried over https first (HTTPS-First); null once a page loaded. */
        internal var upgradedFrom: HttpUrl? = null
        internal var askedUnresponsive = false
        internal var reloadWhenGone = false
        internal var crashCount = 0
        var keepsAwake: Boolean = false
        var returnTabId: String? = null
        var pageFailure: PageFailure? = null
        var hoverLink: String = ""

        internal fun rememberOpener(opener: Tab?) {
            if (opener == null || opener === this) return
            // Regular tabs never remember a private tab as their return target.
            if (!isPrivate && opener.isPrivate) return
            returnTabId = opener.id
        }
    }

    private val mainThread = Handler(Looper.getMainLooper())
    private val badgeUpdatePending = AtomicBoolean()
    private val devUpdatePending = AtomicBoolean()

    private fun scheduleDevUpdate(tab: Tab) {
        tab.devVersion.incrementAndGet()
        if (!devUpdatePending.compareAndSet(false, true)) return
        mainThread.post {
            devUpdatePending.set(false)
            events.devChanged()
        }
    }

    private fun addConsole(tab: Tab, entry: DevEntry) {
        tab.console.append(entry)
        scheduleDevUpdate(tab)
    }

    /** Any thread: `shouldInterceptRequest` runs on WebView's network threads. */
    private fun addRequestEvent(
        tab: Tab, view: WebView, request: WebResourceRequest, kind: DevNetworkLog.Kind, code: Int? = null,
        type: Int = if (request.isForMainFrame) FilterEngine.DOCUMENT else TrackerBlocker.typeOf(request),
    ) {
        if (tab.network.record(view, kind, request.url.toString(), request.method, type, code)) scheduleDevUpdate(tab)
    }

    private fun attachNavigationDiagnostics(tab: Tab, view: WebView) {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.NAVIGATION_LISTENER)) return
        runCatching {
            WebViewCompat.addNavigationListener(view, object : NavigationListener {
                override fun onNavigationRedirected(navigation: Navigation) {
                    if (tab.network.record(view, DevNetworkLog.Kind.REDIRECT, navigation.url, type = FilterEngine.DOCUMENT)) {
                        scheduleDevUpdate(tab)
                    }
                }

                override fun onNavigationCompleted(navigation: Navigation) {
                    if (navigation.isSameDocument) return
                    val status = navigation.statusCode.takeIf { it in 100..599 } ?: return
                    if (tab.network.record(view, DevNetworkLog.Kind.NAVIGATION_RESPONSE, navigation.url,
                            type = FilterEngine.DOCUMENT, code = status)) {
                        scheduleDevUpdate(tab)
                    }
                }
            })
        }
    }

    private fun scheduleBlockedBadge() {
        if (!badgeUpdatePending.compareAndSet(false, true)) return
        mainThread.post {
            badgeUpdatePending.set(false)
            events.blockedChanged()
        }
    }

    private val app = context.applicationContext as PouBrowserApp
    private val preferences = profile.preferences(context, "browser")
    private val icons = profile.files(context, "icons")
    private val regularWebProfile = profile.webViewName?.let(app::webProfile)
    private var permissionSelection = Any()
    val library = Library(context, profile)
    private val groups = TabGroups(preferences.getString("tabGroups", null))
    var startupMode: StartupMode = StartupMode.fromStored(preferences.getString("startupMode", null))
        set(value) {
            field = value
            preferences.edit().putString("startupMode", value.stored).apply()
        }
    var startupAddress: String = preferences.getString("startupAddress", "").orEmpty()
        set(value) {
            field = value
            preferences.edit().putString("startupAddress", value).apply()
        }
    var pinsStayOnDomain: Boolean = preferences.getBoolean("pinsStayOnDomain", true)
        set(value) {
            field = value
            preferences.edit().putBoolean("pinsStayOnDomain", value).apply()
        }
    private val roster = when (startupMode) {
        StartupMode.START_PAGE -> mutableListOf(Tab())
        StartupMode.ADDRESS -> mutableListOf(Tab(address = BrowserPolicy.webUrl(startupAddress.trim())))
        StartupMode.PREVIOUS -> SavedTabs.restore(preferences.getString("tabs", null), groups)
    }
    private val recent = mutableListOf<Tab>()
    private val closed = ClosedTabs(preferences.getString("closedTabs", null))
    private val diagnostics = ArrayDeque<String>()
    private val browserScript = readAsset("browser.js")
    private val captionScript = readAsset("captions.js")
    private val mediaScript = readAsset("media.js")
    private val privacyScript by lazy { pageWrapped(readAsset("privacy.js")) }
    private val consentScript by lazy { pageWrapped(readAsset("autoconsent.js")) }
    /** Sites the user let load over http after https failed; for this app run only, as in Chrome. */
    private val httpSites = mutableSetOf<String>()
    /** Sites whose cookie banner was already reported in this app run. */
    private val cookieNotices = mutableSetOf<String>()
    val downloads = app.downloads(profile)
    private val pickScript by lazy { readAsset("pick.js") }
    private val inspectScript by lazy { readAsset("inspect.js") }
    private val elementInspectorScript by lazy { readAsset("inspector.js") }
    private val passwordFillScript by lazy { readAsset("password-fill.js") }
    private val sourceClient by lazy { okhttp3.OkHttpClient() }
    private val documentStart = WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)
    // With both, the page script reports tapped links. Older WebViews fall back to "any touch counts".
    private val tapReports = documentStart && WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)
    private val scriptlessSites = preferences.getStringSet("scriptless", emptySet()).orEmpty().toMutableSet()
    private val desktopSites = preferences.getStringSet("desktop", emptySet()).orEmpty().toMutableSet()
    private val forgetSites = preferences.getStringSet("forget", emptySet()).orEmpty().toMutableSet()
    /** Sites where a tapped popup (Google, PayPal sign-in) opens as a tab that keeps `window.opener`. */
    private val popupSites = preferences.getStringSet("popups", emptySet()).orEmpty().toMutableSet()
    // Sites where the user switched the ad blocker off because the site refuses to work with one.
    // Popups and forced redirects stay blocked there.
    private val unfilteredSites: MutableSet<String> =
        ConcurrentHashMap.newKeySet<String>().apply { addAll(preferences.getStringSet("unfiltered", emptySet()).orEmpty()) }
    /** Sites the user blocked: nothing loads from them or their subdomains. Read from request threads. */
    private val blockedSites: MutableSet<String> =
        ConcurrentHashMap.newKeySet<String>().apply { addAll(preferences.getStringSet("blockedSites", emptySet()).orEmpty()) }
    val thirdPartyCookieExceptions: MutableSet<String> =
        ConcurrentHashMap.newKeySet<String>().apply { addAll(preferences.getStringSet("thirdPartyCookieExceptions", emptySet()).orEmpty()) }
    var trackingProtection: TrackingProtection = TrackingProtection.fromStored(preferences.getString("trackingProtection", null))
        set(value) {
            if (field == value) return
            field = value
            preferences.edit().putString("trackingProtection", value.stored).apply()
            for (tab in roster) {
                val view = tab.webView ?: continue
                val rules = protectionRules(tab, tab.address)
                cookiesOf(tab)?.setAcceptThirdPartyCookies(view, !rules.cookies)
            }
            reload()
        }

    val tabs: List<Tab> get() = roster
    val tabGroups: List<TabGroup> get() = groups.all
    var splitTab: Tab? = null
        private set
    val canViewHistory: Boolean get() = !current.isPrivate && current.opener == null
    private var spareWebView: WebView? = null
    private val spareRunnable = Runnable { prewarmSpareWebView() }
    private var savePending = false
    private val saveRunnable = Runnable {
        savePending = false
        save()
    }
    /** A site list changed here, by its part name in the sync file. */
    var syncChanged: (String) -> Unit = {}
    val scriptlessList get() = scriptlessSites.sorted()
    val unfilteredList get() = unfilteredSites.sorted()
    val popupList get() = popupSites.sorted()
    val blockedList get() = blockedSites.sorted()
    val recentlyClosed: List<ClosedTab> get() = if (current.isPrivate) emptyList() else closed.latest.filter(::canReopen)
    val hasClosedTabs: Boolean get() = recentlyClosed.isNotEmpty()
    var current = roster[preferences.getInt("current", 0).coerceIn(roster.indices)]
        private set
    val activeView get() = current.webView ?: makeWebView(current)
    val log get() = diagnostics.joinToString("\n")
    val supportsFullWipe get() = WebViewFeature.isFeatureSupported(WebViewFeature.DELETE_BROWSING_DATA)
    val supportsPrivate = app.supportsProfiles
    /** Picking needs the page to report the tap, keeping it hidden needs document-start scripts. */
    val supportsHiding get() = tapReports
    var showsStartPageShortcuts = preferences.getBoolean("showsStartPageShortcuts", true)
        set(value) {
            field = value
            preferences.edit().putBoolean("showsStartPageShortcuts", value).apply()
        }
    /** Repaints web pages in dark colours with the Dark Reader library. */
    var darkPages = preferences.getBoolean("dark", false)
        set(value) {
            field = value
            preferences.edit().putBoolean("dark", value).apply()
            discardSpareWebView()
            reload()
        }
    /** Answers cookie banners with "reject" (DuckDuckGo's autoconsent). */
    var rejectCookies = preferences.getBoolean("rejectCookies", true)
        set(value) {
            field = value
            preferences.edit().putBoolean("rejectCookies", value).apply()
            discardSpareWebView()
            reload()
        }
    /** Tries https before http, as Chrome's "Always use secure connections". */
    var httpsOnly = preferences.getBoolean("httpsOnly", true)
        set(value) {
            field = value
            preferences.edit().putBoolean("httpsOnly", value).apply()
        }
    var pipEnabled = preferences.getBoolean("pip", true)
        set(value) {
            field = value
            preferences.edit().putBoolean("pip", value).apply()
        }
    /** All requests the filter lists ever dropped; saved with the tabs. */
    private val totalBlocked = AtomicLong(preferences.getLong("blocked", 0))
    val blockedTotal get() = totalBlocked.get()
    val searchSettings = SearchSettings(preferences.getString("searchSettings", null), preferences.getString("search", null)) {
        preferences.edit().putString("searchSettings", it).apply()
    }

    init {
        // Keep the selected object even if the stored rows need partitioning.
        roster.sortByDescending { it.isPinned }
        recent.add(current)
    }

    fun scheduleSpareWebView(delayMs: Long = 500L) {
        mainThread.removeCallbacks(spareRunnable)
        if (spareWebView != null) return
        mainThread.postDelayed(spareRunnable, delayMs)
    }

    private fun prewarmSpareWebView() {
        if (spareWebView != null) return
        spareWebView = WebView(context).apply {
            setBackgroundColor(context.getColor(R.color.surface))
        }
    }

    fun takeSpareWebView(tab: Tab): WebView? {
        val view = spareWebView ?: return null
        spareWebView = null
        return view
    }

    fun discardSpareWebView() {
        mainThread.removeCallbacks(spareRunnable)
        spareWebView?.destroy()
        spareWebView = null
    }

    fun scheduleSave() {
        if (savePending) return
        savePending = true
        mainThread.postDelayed(saveRunnable, 250L)
    }

    fun flushPendingSave() {
        if (!savePending) return
        savePending = false
        mainThread.removeCallbacks(saveRunnable)
        save()
    }

    fun showSplit(with: Tab?) {
        if (with == null || with !in roster || with === current || with.isPrivate || with.opener != null ||
            current.isPrivate || current.opener != null
        ) {
            closeSplit()
            return
        }
        splitTab = with
        (with.webView ?: makeWebView(with)).onResume()
        events.pageChanged()
    }

    fun closeSplit() {
        val split = splitTab ?: return
        split.webView?.onPause()
        splitTab = null
        events.pageChanged()
    }

    fun select(tab: Tab) {
        if (tab !in roster) return
        if (splitTab === tab || tab.isPrivate || tab.opener != null) {
            splitTab?.takeIf { it !== tab }?.webView?.onPause()
            splitTab = null
        }
        if (current !== tab) {
            permissionSelection = Any()
            remember(current)
            current.elementInspector?.show(null)
            cancelLegacyInspection()
            cancelHidePicker()
            current.webView?.onPause()
            current = tab
            events.clearNotice()   // a lasting notice ("Load anyway") belongs to the tab it came from
            events.hoverLinkChanged(tab.hoverLink)
        }
        recent.remove(tab)
        recent.add(0, tab)
        activeView.onResume()
        recent.drop(3).forEach(::park)
        scheduleSave()
        events.pageChanged()
    }

    fun newTab(groupId: String? = null) {
        val tab = Tab().apply { this.groupId = groups[groupId]?.id }
        roster.add(TabOrder.insertionFor(roster, tab), tab)
        select(tab)
    }

    fun duplicateTab(source: Tab): Tab? {
        val address = source.address ?: return null
        if (refused(source, address)) return null
        return TabOrder.duplicate(roster, source)
    }

    fun canGroup(tab: Tab) = tab in roster && TabOrder.canPin(tab) && !tab.isPinned

    fun setPinned(tab: Tab, pinned: Boolean): Boolean {
        if (!TabOrder.setPinned(roster, tab, pinned)) return false
        save()
        events.pageChanged()
        return true
    }

    fun moveTab(tab: Tab, target: Tab): Boolean {
        if (!TabOrder.move(roster, tab, target)) return false
        save()
        events.pageChanged()
        return true
    }

    fun createGroup(tab: Tab, name: String): Boolean {
        if (!canGroup(tab)) return false
        val group = groups.create(name) ?: return false
        assignGroup(tab, group.id)
        return true
    }

    fun assignGroup(tab: Tab, groupId: String?) {
        if (!canGroup(tab) || (groupId != null && groups[groupId] == null) || tab.groupId == groupId) return
        tab.groupId = groupId
        save()
        events.pageChanged()
    }

    fun renameGroup(groupId: String, name: String): Boolean {
        if (!groups.rename(groupId, name)) return false
        closed.updateGroup(groupId, groups[groupId])
        save()
        events.pageChanged()
        return true
    }

    fun ungroup(groupId: String) {
        if (groups[groupId] == null) return
        roster.filter { it.groupId == groupId }.forEach { it.groupId = null }
        closed.updateGroup(groupId, null)
        save()
        events.pageChanged()
    }

    fun newPrivateTab() = select(Tab(profile = privateProfile()).also(roster::add))

    /** As in Chrome Incognito: one sign-in for all open private tabs, a fresh profile after the last one closes. */
    private var privateSession: String? = null

    private fun privateProfile() = privateSession ?: ("private-" + UUID.randomUUID()).also { privateSession = it }

    fun openInNewTab(rawUrl: HttpUrl, inBackground: Boolean = false) {
        val cleaned = BrowserPolicy.cleanUrl(rawUrl)
        if (refused(current, cleaned)) return
        // A link out of a private tab stays private.
        val tab = Tab(address = cleaned, profile = current.profile?.let { privateProfile() }).apply {
            groupId = current.groupId
            rememberOpener(current)
        }
        val insertAt = TabOrder.insertionAfter(roster, current)
        roster.add(insertAt, tab)
        if (inBackground) {
            save()
            events.pageChanged()
            events.notice(L("Im Hintergrund geöffnet · ", "Opened in background · ") + cleaned.host)
        } else {
            select(tab)
        }
    }

    val canShareTabs: Boolean get() = current.recordsBrowsingActivity

    fun tabsForSharing(): List<HttpUrl> {
        if (!canShareTabs) return emptyList()
        return roster.filter { it.recordsBrowsingActivity }.mapNotNull { it.address }
            .filter(::allowsRetainingAddress)
    }

    fun allowsRetainingAddress(url: HttpUrl) = allowsRetainingAddress(url, blockedSites, forgetSites)

    fun historyImportFilter(): (HttpUrl) -> Boolean {
        val blocked = blockedSites.toSet()
        val forgotten = forgetSites.toSet()
        return { url -> allowsRetainingAddress(url, blocked, forgotten) }
    }

    private fun allowsRetainingAddress(url: HttpUrl, blocked: Set<String>, forgotten: Set<String>): Boolean =
        BrowserPolicy.blockedSite(url.host, blocked) == null && BrowserPolicy.site(url) !in forgotten

    fun openSharedTab(url: HttpUrl) {
        if (canShareTabs && allowsRetainingAddress(url)) openInNewTab(url)
    }

    fun openSharedTabs(urls: List<String>) {
        if (!canShareTabs) return
        val valid = urls.mapNotNull { BrowserPolicy.webUrl(it)?.let(BrowserPolicy::cleanUrl) }
            .filter(::allowsRetainingAddress)
        if (valid.isEmpty()) return
        var first: Tab? = null
        var insertAt = TabOrder.insertionAfter(roster, current)
        for (url in valid) {
            val tab = Tab(address = url).apply {
                groupId = current.groupId
                rememberOpener(current)
            }
            roster.add(insertAt++, tab)
            if (first == null) first = tab
        }
        first?.let(::select)
    }

    fun duplicateTabs(): List<Tab> = TabOrder.duplicateTabs(
        tabs = roster,
        current = current,
        isPrivate = { it.isPrivate },
        isTemporaryPopup = { it.opener != null },
        isPinned = { it.isPinned },
        urlOf = { it.address?.toString() },
    )

    fun closeDuplicateTabs(): Int {
        val targets = duplicateTabs()
        if (targets.isEmpty()) return 0
        val sites = linkedSetOf<String>()
        for (tab in targets.asReversed()) {
            removeClosedTab(tab, roster.indexOf(tab))?.let(sites::add)
        }
        save()
        events.pageChanged()
        for (site in sites) forgetAfterLastTab(site, current.profile)
        return targets.size
    }

    fun openExternal(raw: String?) {
        val url = raw?.let(BrowserPolicy::webUrl)?.let(BrowserPolicy::cleanUrl) ?: return
        if (current.address == null) open(url)
        else openInNewTab(url, inBackground = false)
    }

    fun close(tab: Tab) {
        val index = roster.indexOf(tab)
        if (index < 0) return
        val site = removeClosedTab(tab, index)
        if (roster.isEmpty()) roster.add(Tab())
        if (current === tab) {
            val target = tab.opener?.takeIf { it in roster }
                ?: tab.returnTabId?.let { id -> roster.firstOrNull { it.id == id } }
                ?: roster[index.coerceAtMost(roster.lastIndex)]
            select(target)
        } else {
            save()
            events.pageChanged()
        }
        if (site != null) forgetAfterLastTab(site, tab.profile)
    }

    fun closeOtherTabs(keep: Tab, confirmed: List<Tab>) {
        val requested = confirmed.toHashSet()
        val targets = TabOrder.otherTabsToClose(roster, keep).filter(requested::contains)
        if (targets.isEmpty()) return
        val sites = linkedSetOf<String>()
        for (tab in targets.asReversed()) {
            removeClosedTab(tab, roster.indexOf(tab))?.let(sites::add)
        }
        select(keep)
        for (site in sites) forgetAfterLastTab(site, keep.profile)
    }

    private fun removeClosedTab(tab: Tab, index: Int): String? {
        remember(tab)
        val site = tab.address?.let(BrowserPolicy::site)
        if (site !in forgetSites && blockedSite(tab.address?.host) == null) {
            val state = if (tab.recordsBrowsingActivity) {
                tab.webView?.let { view -> Bundle().takeIf { view.saveState(it) != null } } ?: tab.history
            } else null
            closed.record(tab, groups[tab.groupId], index, navigationState = state)
        }
        discard(tab)
        return site
    }

    private fun forgetAfterLastTab(site: String, tabProfile: String?) {
        if (site in forgetSites && roster.none { it.profile == tabProfile && it.address?.let(BrowserPolicy::site) == site })
            forget(site, tabProfile)
    }

    /** Takes a tab out for good; the last private tab takes the private cookies and storage with it. */
    private fun discard(tab: Tab) {
        if (splitTab === tab) splitTab = null
        roster.remove(tab)
        recent.remove(tab)
        dispose(tab)
        val profile = tab.profile ?: return
        if (roster.any { it.profile == profile }) return
        if (privateSession == profile) {
            privateSession = null
            downloads.forgetPrivate()
        }
        clearProfile(profile)
    }

    /** WebView keeps every profile it loaded until the app ends: the data goes now, the profile at the next start. */
    private fun clearProfile(name: String) {
        val profile = runCatching { ProfileStore.getInstance().getProfile(name) }.getOrNull() ?: return
        profile.cookieManager.removeAllCookies { profile.cookieManager.flush() }
        profile.geolocationPermissions.clearAll()
        profile.webStorage.deleteAllData()
        if (WebViewFeature.isFeatureSupported(WebViewFeature.DELETE_BROWSING_DATA)) WebStorageCompat.deleteBrowsingData(profile.webStorage) {}
    }

    /** Deletes a site's cookies, storage and history and closes its tabs. Bookmarks and site settings stay. */
    fun iconFile(host: String) = icons.resolve("$host.png")

    fun forget(site: String) = forget(site, current.profile)

    private fun forget(site: String, privateName: String?) {
        val privateProfile = privateName?.let { ProfileStore.getInstance().getProfile(it) ?: return }
        val cookies = privateProfile?.cookieManager ?: regularCookies()
        val storage = privateProfile?.webStorage ?: regularStorage()
        val hosts = mutableSetOf(site, "www.$site")
        for (tab in roster.toList()) {
            if (tab.profile != privateName) continue
            tab.network.forget(site)
            tab.console.clear()
            scheduleDevUpdate(tab)
            val url = tab.address ?: continue
            if (BrowserPolicy.site(url) != site) continue
            hosts += url.host
            discard(tab)
        }
        if (privateName == null) {
            icons.listFiles()?.filter { it.nameWithoutExtension.let { host -> host == site || host.endsWith(".$site") } }
                ?.forEach { it.delete() }
            for (page in library.history) BrowserPolicy.webUrl(page.url)?.takeIf { BrowserPolicy.site(it) == site }?.let { hosts += it.host }
            library.removeSite(site)
            closed.removeWhere { it.url?.let(BrowserPolicy::site) == site }
        }
        for (host in hosts) for (scheme in listOf("https", "http")) {
            storage.deleteOrigin("$scheme://$host")
            for (cookie in BrowserPolicy.expiringCookies(cookies.getCookie("$scheme://$host"), host, site))
                cookies.setCookie("https://$host", cookie)
        }
        cookies.flush()
        // deleteOrigin leaves localStorage alone, and cookies on paths or unseen subdomains stay above: newer WebViews get those too.
        if (WebViewFeature.isFeatureSupported(WebViewFeature.DELETE_BROWSING_DATA))
            WebStorageCompat.deleteBrowsingDataForSite(storage, site) {}
        if (roster.isEmpty()) roster.add(Tab())
        if (current !in roster) select(recent.firstOrNull() ?: roster.last())
        else {
            save()
            events.pageChanged()
        }
        events.notice(L("$site vergessen", "$site forgotten"))
    }

    private fun canReopen(item: ClosedTab) = blockedSite(item.url?.host) == null && item.url?.let(BrowserPolicy::site) !in forgetSites

    fun reopenClosedTab(id: String? = null): Boolean {
        val wanted = recentlyClosed.firstOrNull { id == null || it.id == id } ?: return false
        val item = closed.take(wanted.id) ?: return false
        val tab = Tab(item.url, item.title, item.scroll).apply {
            isPinned = item.pinnedIndex != null
            if (!isPinned) groupId = item.group?.let(groups::restore)
            history = item.navigationState
        }
        item.navigationState = null
        roster.add(TabOrder.insertionFor(roster, tab, item.pinnedIndex), tab)
        select(tab)
        return true
    }

    fun clearHistory(range: HistoryRange): Boolean {
        val cutoff = range.cutoff(System.currentTimeMillis())
        if (!library.clearHistory(cutoff)) return false
        val previous = preferences.getString("closedTabs", null)
        val tabsCleared = closed.clearSince(cutoff) { saved ->
            if (preferences.edit().putString("closedTabs", saved).commit()) true
            else {
                preferences.edit().putString("closedTabs", previous).apply()
                false
            }
        }
        if (cutoff == null) {
            for (tab in roster) if (!tab.isPrivate) {
                tab.network.clear()
                tab.console.clear()
                scheduleDevUpdate(tab)
            }
        }
        events.pageChanged()
        return tabsCleared
    }

    fun openInput(value: String) {
        val shortcut = searchSettings.shortcut(value.trim())
        val address = if (shortcut != null) shortcut.first.url(shortcut.second)
            else BrowserPolicy.destination(value, searchSettings.selected)
        if (address != null) {
            current.crashed = false
            load(current, activeView, address)
        } else if (value.isNotBlank()) {
            events.notice(L("Ungültige Web- oder Suchadresse", "Invalid web or search address"))
        }
    }

    fun open(url: HttpUrl) {
        current.crashed = false
        load(current, activeView, BrowserPolicy.cleanUrl(url))
    }

    fun reload() {
        val url = current.address ?: return
        current.pageFailure = null
        if (current.crashed || activeView.url == null) {
            current.crashed = false
            load(current, activeView, url)
        } else {
            current.trustedChain = true
            current.connectionCommitted = false
            prepare(current, activeView, url)
            activeView.reload()
            changed(current)
        }
    }

    fun canDismissPageFailure(tab: Tab): Boolean =
        tab.pageFailure?.let { !it.replacesCommittedPage } == true && tab.committed != null

    fun clearPageFailure(tab: Tab) {
        if (tab.pageFailure == null) return
        tab.pageFailure = null
        changed(tab)
    }

    fun goBack(): Boolean {
        if (canDismissPageFailure(current)) {
            clearPageFailure(current)
            return true
        }
        if (!activeView.canGoBack()) return false
        goHistory(-1)
        return true
    }

    fun goHistory(offset: Int) {
        val view = activeView
        val entries = view.copyBackForwardList()
        val position = entries.currentIndex + offset
        if (position !in 0 until entries.size) return
        val url = BrowserPolicy.webUrl(entries.getItemAtIndex(position).url) ?: return
        current.trustedChain = true
        prepare(current, view, url)
        view.goBackOrForward(offset)
    }

    fun scriptsAllowed(url: HttpUrl?): Boolean = url == null || BrowserPolicy.site(url) !in scriptlessSites

    fun filteringAllowed(url: HttpUrl?): Boolean = url == null || BrowserPolicy.site(url) !in unfilteredSites

    fun canChangeSiteFiltering(tab: Tab): Boolean =
        tab.address != null && (tab.isPrivate || trackingProtection != TrackingProtection.SYSTEM)

    fun permitsThirdPartyCookies(site: String): Boolean = site in thirdPartyCookieExceptions

    fun setThirdPartyCookiesAllowed(allowed: Boolean, site: String) {
        val changed = if (allowed) thirdPartyCookieExceptions.add(site) else thirdPartyCookieExceptions.remove(site)
        if (!changed) return
        preferences.edit().putStringSet("thirdPartyCookieExceptions", thirdPartyCookieExceptions.toSet()).apply()
        if (current.address?.let(BrowserPolicy::site) == site) reload()
    }

    private fun protectionRules(tab: Tab, url: HttpUrl?): TrackingProtection.Rules {
        val site = url?.let(BrowserPolicy::site)
        val siteUnfiltered = site != null && site in unfilteredSites
        val permitsCookies = site != null && permitsThirdPartyCookies(site)
        return trackingProtection.rules(
            isPrivate = tab.isPrivate,
            isPopup = tab.opener != null,
            siteUnfiltered = siteUnfiltered,
            permitsThirdPartyCookies = permitsCookies,
        )
    }

    fun desktopAllowed(url: HttpUrl?): Boolean = url != null && BrowserPolicy.site(url) in desktopSites

    fun forgetsWhenClosed(url: HttpUrl?): Boolean = url != null && BrowserPolicy.site(url) in forgetSites

    fun toggleForgetWhenClosed() {
        val site = current.address?.let(BrowserPolicy::site) ?: return
        if (!forgetSites.add(site)) forgetSites.remove(site)
        else if (closed.removeWhere { it.url?.let(BrowserPolicy::site) == site }) save()
        preferences.edit().putStringSet("forget", forgetSites.toSet()).apply()
    }

    /** CSS selectors of the elements the user hid on a site. */
    fun hidden(url: HttpUrl?): Set<String> = url?.let { preferences.getStringSet("hidden." + BrowserPolicy.site(it), null) }.orEmpty()

    /** The next tap on the page hides what it lands on; pick.js reports the element's selector. */
    fun pickElement() {
        current.elementInspector?.stopPicking()
        cancelLegacyInspection()
        current.picking = true
        activeView.evaluateJavascript(pickScript, null)
    }

    fun cancelHidePicker() {
        val tab = current
        if (!tab.picking) return
        tab.picking = false
        tab.webView?.evaluateJavascript("globalThis.__pouCancelHide?.()", null)
        events.clearNotice()
    }

    /** The next tap on the page writes the element's path, size and HTML into the console. False without page scripts. */
    fun inspectElement(): Boolean {
        val tab = current
        val view = tab.webView ?: return false
        if (!tapReports || !view.settings.javaScriptEnabled) return false
        cancelHidePicker()
        tab.inspecting = true
        addConsole(tab, DevEntry("info", L("Element antippen …", "Tap an element …")))
        view.evaluateJavascript(inspectScript, null)
        return true
    }

    fun cancelLegacyInspection() {
        val tab = current
        if (!tab.inspecting) return
        tab.inspecting = false
        tab.webView?.evaluateJavascript("globalThis.__pouCancelInspect?.()", null)
    }

    /** Runs typed JavaScript in the page, like Chrome's console (native, so the page's CSP does not stop it). */
    fun evaluate(code: String) {
        val tab = current
        val view = tab.webView ?: return
        val generation = tab.console.evaluationGeneration
        addConsole(tab, DevEntry("input", code))
        if (!view.settings.javaScriptEnabled) {
            addConsole(tab, DevEntry("error", L("JavaScript ist auf dieser Seite aus", "JavaScript is off on this site")))
            return
        }
        // A try statement's value is its block's last value, so statements and `var` work as in a console.
        // Syntax errors never get here: the page's console reports them.
        view.evaluateJavascript("try {\n$code\n} catch (error) { ({ $EVAL_ERROR: String(error && error.stack || error) }) }") { result ->
            if (tab.webView !== view || tab.console.evaluationGeneration != generation) return@evaluateJavascript
            val error = runCatching { JSONObject(result).opt(EVAL_ERROR) as? String }.getOrNull()
            addConsole(tab, if (error != null) DevEntry("error", error) else DevEntry("result", result.orEmpty().take(4000)))
        }
    }

    fun clearConsole() {
        current.console.clear()
        scheduleDevUpdate(current)
    }

    fun clearNetworkLog() {
        current.network.clear()
        scheduleDevUpdate(current)
    }

    /** The front page as the server sends it, fetched again with the tab's cookies; else its current DOM. */
    fun pageSource(done: (String) -> Unit) {
        val tab = current
        val view = tab.webView
        val url = tab.address
        if (view == null || url == null) return done("")
        val agent = view.settings.userAgentString
        val cookie = cookiesOf(tab)?.getCookie(url.toString())
        Thread {
            val text = runCatching {
                val request = okhttp3.Request.Builder().url(url.newBuilder().fragment(null).build()).header("User-Agent", agent)
                    .apply { if (cookie != null) header("Cookie", cookie) }.build()
                sourceClient.newCall(request).execute().use { if (it.isSuccessful) it.peekBody(8L shl 20).string() else null }
            }.getOrNull()
            mainThread.post {
                if (text != null) done(text)
                else if (tab.webView === view && view.settings.javaScriptEnabled)
                    view.evaluateJavascript("'<!-- DOM -->\\n' + document.documentElement.outerHTML") { result ->
                        done(runCatching { JSONTokener(result).nextValue() as String }.getOrDefault(""))
                    }
                else done("")
            }
        }.start()
    }

    fun restoreHidden() {
        val url = current.address ?: return
        preferences.edit().remove("hidden." + BrowserPolicy.site(url)).apply()
        reload()
    }

    /** Text size in percent for a site, 100 unless the user changed it. */
    fun zoom(url: HttpUrl?): Int = url?.let { preferences.getInt("zoom." + BrowserPolicy.site(it), 100) } ?: 100

    /** `step` in percent; 0 goes back to 100 %. */
    fun changeZoom(step: Int) {
        val url = current.address ?: return
        val value = if (step == 0) 100 else (zoom(url) + step).coerceIn(50, 300)
        val key = "zoom." + BrowserPolicy.site(url)
        preferences.edit().apply { if (value == 100) remove(key) else putInt(key, value) }.apply()
        activeView.settings.textZoom = value
    }

    fun toggleFiltering() {
        val url = current.address ?: return
        val site = BrowserPolicy.site(url)
        if (!unfilteredSites.add(site)) unfilteredSites.remove(site)
        preferences.edit().putStringSet("unfiltered", unfilteredSites.toSet()).apply()
        syncChanged("unfilteredSites")
        reload()
    }

    fun allowFiltering(site: String) {
        unfilteredSites.remove(site)
        preferences.edit().putStringSet("unfiltered", unfilteredSites.toSet()).apply()
        syncChanged("unfilteredSites")
        if (current.address?.let(BrowserPolicy::site) == site) reload()
    }

    private fun blockedSite(host: String?) = host?.let { BrowserPolicy.blockedSite(it, blockedSites) }

    /** Adds `site` to the block list and closes its tabs. */
    fun blockSite(site: String) {
        blockedSites.add(site)
        preferences.edit().putStringSet("blockedSites", blockedSites.toSet()).apply()
        syncChanged("blockedSites")
        for (tab in roster.toList()) if (blockedSite(tab.address?.host) != null) discard(tab)
        closed.removeWhere { blockedSite(it.url?.host) != null }
        // A shared cache clear also affects the other profiles.
        if (!app.profiles.hasNamedProfiles) current.webView?.clearCache(false)
        if (roster.isEmpty()) roster.add(Tab())
        if (current !in roster) select(recent.firstOrNull() ?: roster.last())
        else {
            save()
            events.pageChanged()
        }
        events.notice(L("$site gesperrt", "$site blocked"))
    }

    fun unblockSite(site: String) {
        blockedSites.remove(site)
        preferences.edit().putStringSet("blockedSites", blockedSites.toSet()).apply()
        syncChanged("blockedSites")
    }

    /** The site lists by their part name in the sync file, with the preference that holds each. */
    private fun siteList(part: String) = when (part) {
        "blockedSites" -> blockedSites to "blockedSites"
        "unfilteredSites" -> unfilteredSites to "unfiltered"
        "scriptlessSites" -> scriptlessSites to "scriptless"
        else -> null
    }

    fun sites(part: String) = siteList(part)?.first?.sorted().orEmpty()

    /** A list taken over from the sync file; it counts from the next page load on. */
    fun replaceSites(part: String, sites: List<String>) {
        val (set, key) = siteList(part) ?: return
        set.retainAll(sites.toSet())
        set.addAll(sites)
        preferences.edit().putStringSet(key, set.toSet()).apply()
        if (part == "blockedSites" && closed.removeWhere { !canReopen(it) }) save()
    }

    /** Stops a page load to a blocked site, with a notice when `tab` is in front. */
    private fun refused(tab: Tab, url: HttpUrl, view: WebView? = tab.webView, method: String? = null): Boolean {
        val site = blockedSite(url.host) ?: return false
        if (view != null && tab.network.record(view, DevNetworkLog.Kind.BLOCKED_SITE, url.toString(),
                method = method, type = FilterEngine.DOCUMENT)) {
            scheduleDevUpdate(tab)
        }
        record("Gesperrte Seite blockiert · " + url.host)
        if (tab === current) events.notice(L("Gesperrte Seite: $site", "Blocked site: $site"))
        return true
    }

    fun popupsAllowed(url: HttpUrl?): Boolean = url != null && BrowserPolicy.site(url) in popupSites

    fun togglePopups() {
        val url = current.address ?: return
        setPopups(BrowserPolicy.site(url), allowed = !popupsAllowed(url))
    }

    /** The page script learns of the change only in a new web view: the site's tabs get theirs, history kept. */
    fun setPopups(site: String, allowed: Boolean) {
        val changed = if (allowed) popupSites.add(site) else popupSites.remove(site)
        if (!changed) return
        preferences.edit().putStringSet("popups", popupSites.toSet()).apply()
        // The mark is fixed when a web view is made: on allowing, every tab may still go to the site later.
        val affected = if (allowed) roster.toList() else roster.filter { it.address?.let(BrowserPolicy::site) == site }
        affected.forEach(::park)
        if (current in affected) select(current)
    }

    fun toggleScripts() {
        val url = current.address ?: return
        setScripts(BrowserPolicy.site(url), allowed = !scriptsAllowed(url))
    }

    fun setScripts(site: String, allowed: Boolean) {
        val changed = if (allowed) scriptlessSites.remove(site) else scriptlessSites.add(site)
        if (!changed) return
        preferences.edit().putStringSet("scriptless", scriptlessSites.toSet()).apply()
        syncChanged("scriptlessSites")
        for (tab in roster) {
            if (tab === current || tab.address?.let(BrowserPolicy::site) != site) continue
            remember(tab)
            tab.history = null
            dispose(tab)
        }
        if (current.address?.let(BrowserPolicy::site) == site) reload()
    }

    fun toggleDesktop() {
        val url = current.address ?: return
        val site = BrowserPolicy.site(url)
        if (!desktopSites.add(site)) desktopSites.remove(site)
        preferences.edit().putStringSet("desktop", desktopSites.toSet()).apply()
        reload()
    }

    fun save() {
        savePending = false
        mainThread.removeCallbacks(saveRunnable)
        remember(current)
        val saved = SavedTabs.capture(roster, current, groups)
        preferences.edit().putString("tabs", saved.tabs).putString("tabGroups", saved.groups)
            .putString("closedTabs", closed.encode())
            .putInt("current", saved.current)
            .putLong("blocked", totalBlocked.get()).apply()
    }

    fun trim() {
        discardSpareWebView()
        for (tab in roster) {
            tab.preview = null
            if (tab !== current && tab !== splitTab && !tab.playing && !tab.keepsAwake) park(tab)
        }
    }

    /** Clears cookies, web storage, cache and geolocation permissions for this profile without wiping tabs, bookmarks or history. */
    fun clearWebsiteData(onDone: () -> Unit) {
        if (!app.profiles.hasNamedProfiles) current.webView?.clearCache(true)
        (regularWebProfile?.geolocationPermissions ?: GeolocationPermissions.getInstance()).clearAll()
        val storage = regularStorage()
        if (WebViewFeature.isFeatureSupported(WebViewFeature.DELETE_BROWSING_DATA)) {
            WebStorageCompat.deleteBrowsingData(storage) { onDone() }
        } else {
            storage.deleteAllData()
            val cookies = regularCookies()
            cookies.removeAllCookies {
                cookies.flush()
                onDone()
            }
        }
    }

    fun wipe(onComplete: (WipeResult) -> Unit) {
        discardSpareWebView()
        splitTab = null
        if (!supportsFullWipe && !app.profiles.hasNamedProfiles) activeView.clearCache(true)
        roster.toList().forEach(::discard)
        diagnostics.clear()
        val historyCleared = library.clearHistory()
        icons.deleteRecursively()
        closed.clear()
        groups.retain(emptySet())
        recent.clear()
        roster.clear()
        current = Tab()
        roster.add(current)
        recent.add(current)
        val stateCleared = preferences.edit().remove("tabs").remove("tabGroups").remove("current").remove("closedTabs").commit() && historyCleared
        (regularWebProfile?.geolocationPermissions ?: GeolocationPermissions.getInstance()).clearAll()
        if (regularWebProfile == null) WebViewDatabase.getInstance(context).clearHttpAuthUsernamePassword()
        val storage = regularStorage()
        if (WebViewFeature.isFeatureSupported(WebViewFeature.DELETE_BROWSING_DATA)) {
            WebStorageCompat.deleteBrowsingData(storage) {
                onComplete(if (stateCleared) WipeResult.COMPLETE else WipeResult.SAVE_FAILED)
            }
        } else {
            storage.deleteAllData()
            val cookies = regularCookies()
            cookies.removeAllCookies {
                cookies.flush()
                onComplete(if (stateCleared) WipeResult.PARTIAL else WipeResult.SAVE_FAILED)
            }
        }
    }

    fun destroy() {
        flushPendingSave()
        discardSpareWebView()
        splitTab = null
        roster.forEach(::dispose)
        downloads.forgetPrivate()
        privateSession?.let(::clearProfile)
        privateSession = null
    }

    private fun readAsset(name: String) = context.assets.open(name).bufferedReader().use { it.readText() }

    private inner class PageBridge(private val tab: Tab) {
        @JavascriptInterface
        fun hover(href: String) {
            val clean = href.take(2048)
            mainThread.post {
                if (tab.hoverLink == clean) return@post
                tab.hoverLink = clean
                if (tab === current) events.hoverLinkChanged(clean)
            }
        }
    }

    fun bindWebProfile(view: WebView, tab: Tab) {
        // WebView must be bound before it is configured or loads a page.
        val webProfile = tab.profile?.let(app::webProfile) ?: regularWebProfile
        if (webProfile != null) WebViewCompat.setProfile(view, webProfile.name)
        val rules = protectionRules(tab, tab.address)
        (webProfile?.cookieManager ?: CookieManager.getInstance()).setAcceptThirdPartyCookies(view, !rules.cookies)
    }

    private fun makeWebView(tab: Tab): WebView {
        val view = takeSpareWebView(tab) ?: WebView(context)
        view.setBackgroundColor(context.getColor(R.color.surface))
        bindWebProfile(view, tab)
        view.addJavascriptInterface(PageBridge(tab), "PouBrowser")
        if (tab.muted && WebViewFeature.isFeatureSupported(WebViewFeature.MUTE_AUDIO)) {
            WebViewCompat.setAudioMuted(view, true)
        }
        tab.webView = view
        tab.network.attach(view)
        attachNavigationDiagnostics(tab, view)
        if (!tab.isPrivate && tab.opener == null && PasswordFill.supported()) {
            tab.passwordFill = runCatching {
                PasswordFill(view, passwordFillScript, mainThread) { tab.webView === view }
            }.getOrNull()
        }
        if (ElementInspector.supported()) {
            tab.elementInspector = runCatching {
                ElementInspector(view, elementInspectorScript, isAttached = { tab.webView === view },
                    canInspect = { tab === current && tab.webView === view && view.settings.javaScriptEnabled },
                    currentOrigin = {
                        tab.committed?.takeIf { tab.connectionCommitted && !tab.failed }
                            ?.let(WebsiteOrigin::from)
                            ?.takeIf { it == WebsiteOrigin.from(view.url?.let(BrowserPolicy::webUrl)) }
                    },
                    changed = { scheduleDevUpdate(tab) },
                    openContextMenu = {
                        tab.lastInspectMenu = SystemClock.uptimeMillis()
                        val hit = view.hitTestResult
                        val address = hit.extra?.let(BrowserPolicy::webUrl)
                        when (hit.type) {
                            WebView.HitTestResult.SRC_ANCHOR_TYPE -> events.showLinkActions(address)
                            WebView.HitTestResult.IMAGE_TYPE, WebView.HitTestResult.SRC_IMAGE_ANCHOR_TYPE ->
                                events.showLinkActions(null, address)
                            else -> events.showLinkActions(null)
                        }
                    })
            }.getOrNull()
        }
        tab.defaultUserAgent = view.settings.userAgentString
        view.settings.apply {
            javaScriptEnabled = scriptsAllowed(tab.address)
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            safeBrowsingEnabled = true
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(true)
            setSupportZoom(true)
            builtInZoomControls = true
            displayZoomControls = false
            mediaPlaybackRequiresUserGesture = true
        }
        // Payment apps (Google Pay and others) for PaymentRequest, as in Chrome; they show their own confirmation.
        if (WebViewFeature.isFeatureSupported(WebViewFeature.PAYMENT_REQUEST)) WebSettingsCompat.setPaymentRequestEnabled(view.settings, true)
        BrowserPasskeys.configure(view)
        configureDesktop(tab, view, tab.address)
        if (tapReports) {
            WebViewCompat.addWebMessageListener(view, "pouTap", setOf("*")) { _, message, _, _, _ ->
                val data = runCatching { JSONObject(message.data.orEmpty()) }.getOrNull() ?: return@addWebMessageListener
                if (data.has("popup")) {
                    if (tab === current) {
                        record("Popup blockiert")
                        events.notice(L("Popup blockiert", "Popup blocked"), BrowserPolicy.webUrl(data.optString("popup")))
                    }
                    return@addWebMessageListener
                }
                tab.tapped = BrowserPolicy.webUrl(data.optString("url"))
                tab.tappedForm = data.optBoolean("form")
                tab.tappedAt = SystemClock.uptimeMillis()
            }
            WebViewCompat.addWebMessageListener(view, "pouPick", setOf("*")) { _, message, _, mainFrame, _ ->
                val selector = message.data.orEmpty()
                if (selector.startsWith("inspect:")) {
                    if (tab.inspecting && mainFrame) {
                        tab.inspecting = false
                        addConsole(tab, DevEntry("element", selector.removePrefix("inspect:").take(5000)))
                    }
                    return@addWebMessageListener
                }
                val url = tab.address
                // Only the pick the user started counts: page scripts can call this too.
                if (!tab.picking || !mainFrame || url == null || selector.isBlank() || selector.length > 1000) return@addWebMessageListener
                tab.picking = false
                preferences.edit().putStringSet("hidden." + BrowserPolicy.site(url), hidden(url) + selector).apply()
                if (tab === current) events.clearNotice()
            }
            WebViewCompat.addWebMessageListener(view, "pouMedia", setOf("*")) { _, message, _, _, _ ->
                // Page scripts can post here too: only a report right after the user's own press opens the dialog.
                if (tab !== current || SystemClock.uptimeMillis() - tab.touchedAt > 3000) return@addWebMessageListener
                tab.mediaAt = SystemClock.uptimeMillis()
                val data = runCatching { JSONObject(message.data.orEmpty()) }.getOrNull() ?: return@addWebMessageListener
                val url = BrowserPolicy.webUrl(data.optString("url"))
                if (data.optBoolean("stream") || url == null) events.notice(L("Dieses Video ist ein Stream und lässt sich nicht als Datei laden",
                    "This video is a stream and can't be saved as a file"))
                else events.showMediaActions(if (data.optString("kind") == "audio") "audio" else "video", url)
            }
            WebViewCompat.addDocumentStartJavaScript(view, mediaScript, setOf("*"))
            // WebView has no Web Share; Chrome hands it to Android's share sheet. Main frame only, after a tap.
            WebViewCompat.addWebMessageListener(view, "pouShare", setOf("*")) { _, message, sourceOrigin, mainFrame, _ ->
                val origin = BrowserPolicy.webUrl(sourceOrigin.toString())?.let(BrowserPolicy::permissionOrigin)
                if (!mainFrame || tab.webView !== view || SystemClock.uptimeMillis() - tab.touchedAt > 5000
                    || !isFrontOrigin(tab, origin)) return@addWebMessageListener
                val raw = message.data?.takeIf { it.length <= 20_000 } ?: return@addWebMessageListener
                val data = runCatching { JSONObject(raw) }.getOrNull() ?: return@addWebMessageListener
                val url = data.optString("url").takeIf { BrowserPolicy.webUrl(it) != null }.orEmpty()
                val text = listOf(data.optString("text"), url).filter { it.isNotBlank() }.joinToString("\n")
                if (text.isNotEmpty() && tab.sharedAt != tab.touchedAt) {
                    tab.sharedAt = tab.touchedAt
                    events.share(text.take(10_000), data.optString("title").take(250))
                }
            }
            WebViewCompat.addDocumentStartJavaScript(view, SHARE_SCRIPT, setOf("*"))
            // privacy.js and autoconsent.js report here. Pages can post too: both only show a notice.
            WebViewCompat.addWebMessageListener(view, "pouPrivacy", setOf("*")) { _, message, _, _, _ ->
                if (tab !== current) return@addWebMessageListener
                val data = message.data.orEmpty()
                val text = data.substringAfter('\n', "").take(100_000)
                when (data.substringBefore('\n')) {
                    "clipboard" -> if (text.isNotBlank()) events.noticeAction(
                        L("Seite hat den kopierten Text verändert", "Page changed the copied text"), L("Original kopieren", "Copy original"),
                        lasting = true,
                    ) {
                        context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("Text", text))
                        events.notice(L("Original kopiert", "Original copied"))
                    }
                    "cookies" -> {
                        val site = tab.address?.let(BrowserPolicy::site) ?: return@addWebMessageListener
                        if (cookieNotices.add(site)) {
                            record("Cookie-Banner abgelehnt · $site")
                            events.notice(L("Cookie-Banner abgelehnt", "Cookie banner rejected"))
                        }
                    }
                }
            }
            // Which frames play sound, for the video tools, mute and the media notification.
            WebViewCompat.addWebMessageListener(view, "pouPlay", setOf("*")) { _, message, _, _, frame ->
                val data = runCatching { JSONObject(message.data.orEmpty()) }.getOrNull() ?: return@addWebMessageListener
                if (data.has("answer")) {
                    if (tab === current) videoAnswer(data.optString("answer"))
                    return@addWebMessageListener
                }
                val playing = data.optBoolean("play")
                tab.media[frame] = playing
                if (playing) {
                    tab.mediaFrame = frame
                    if (tab.muted && !supportsNativeTabMute) runCatching { frame.postMessage("[\"mute\",true]") }
                }
                events.mediaChanged()
            }
            WebViewCompat.addDocumentStartJavaScript(view, PLAY_SCRIPT, setOf("*"))
        }
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_VIEW_RENDERER_CLIENT_BASIC_USAGE)) {
            WebViewCompat.setWebViewRenderProcessClient(view, object : WebViewRenderProcessClient() {
                override fun onRenderProcessUnresponsive(view: WebView, renderer: WebViewRenderProcess?) {
                    if (tab !== current || tab.webView !== view || tab.askedUnresponsive) return
                    tab.askedUnresponsive = true
                    record("Seite reagiert nicht · " + tab.host.orEmpty())
                    events.askUnresponsive { end ->
                        if (end && tab.askedUnresponsive && tab.webView === view) {
                            tab.reloadWhenGone = true
                            if (renderer?.terminate() != true) tab.reloadWhenGone = false
                        }
                        tab.askedUnresponsive = false
                    }
                }

                override fun onRenderProcessResponsive(view: WebView, renderer: WebViewRenderProcess?) {
                    tab.askedUnresponsive = false
                }
            })
        }
        if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
            // Before browser.js, which reads and removes the mark before any page script runs.
            val popupOrigins = popupSites.flatMap { listOf("https://$it", "https://*.$it", "http://$it", "http://*.$it") }
            if (popupOrigins.isNotEmpty())
                runCatching { WebViewCompat.addDocumentStartJavaScript(view, "window.__pouPopups = true;", popupOrigins.toSet()) }
            WebViewCompat.addDocumentStartJavaScript(view, browserScript, setOf("*"))
            WebViewCompat.addDocumentStartJavaScript(view, captionScript, setOf("*"))
        }
        view.setOnTouchListener { _, event ->
            if (event.actionMasked == MotionEvent.ACTION_DOWN) tab.touchedAt = SystemClock.uptimeMillis()
            false
        }
        view.setOnGenericMotionListener { _, event ->
            if (event.actionMasked == MotionEvent.ACTION_BUTTON_PRESS && event.actionButton == MotionEvent.BUTTON_SECONDARY &&
                event.isFromSource(InputDevice.SOURCE_MOUSE) && tab === current
            ) tab.elementInspector?.noteSecondaryClick()
            false
        }
        view.setOnLongClickListener {
            val hit = view.hitTestResult
            val type = hit.type
            val extra = hit.extra?.let(BrowserPolicy::webUrl)
            // A link around a data: or blob: image still has a link to offer.
            if (type !in linkAndImageHits || extra == null && type != WebView.HitTestResult.SRC_IMAGE_ANCHOR_TYPE) return@setOnLongClickListener false
            val pressed = tab.touchedAt
            // A press on a video or audio player leaves WebView's previous hit in place. media.js reports those
            // presses 550 ms after the touch: wait for it, so an old link or image does not answer for the player.
            view.postDelayed({
                if (tab !== current || tab.webView !== view || tab.mediaAt >= pressed || tab.lastInspectMenu >= pressed) return@postDelayed
                when (type) {
                    WebView.HitTestResult.SRC_ANCHOR_TYPE -> events.showLinkActions(extra)
                    WebView.HitTestResult.IMAGE_TYPE -> events.showLinkActions(null, extra)
                    // `extra` is the image here; the link's own address comes from requestFocusNodeHref.
                    else -> view.requestFocusNodeHref(Handler(Looper.getMainLooper()) { message ->
                        val link = message.data.getString("url")?.let(BrowserPolicy::webUrl)
                        if (tab === current && (link != null || extra != null)) events.showLinkActions(link, extra)
                        true
                    }.obtainMessage())
                }
            }, if (tapReports && view.settings.javaScriptEnabled) 350L else 0L)
            // Not consumed: a consumed long press cancels the page's touch, and media.js would never report.
            false
        }
        view.webViewClient = NavigationClient(tab)
        view.webChromeClient = ChromeClient(tab, view)
        // Asked every time: a page alone must not fill the Downloads folder.
        view.setDownloadListener { url, _, disposition, mime, _ ->
            val target = BrowserPolicy.webUrl(url)
            if (tab === current && target != null) events.offerDownload(target, URLUtil.guessFileName(url, disposition, mime))
            else events.notice(L("Dateidownload blockiert", "File download blocked"))
        }
        tab.pendingScroll = tab.scroll.takeIf { it > 0 }
        val saved = tab.history
        tab.history = null
        // Not before the ad blocker has read its lists: otherwise the page open at launch loads unfiltered.
        tab.started = false
        blocker.whenReady {
            view.post {
                // `started`: the user already sent this view somewhere else while it waited.
                if (tab.webView !== view || tab.crashed || tab.started) return@post
                val address = tab.address ?: return@post
                prepare(tab, view, address)
                if (saved == null || view.restoreState(saved) == null) load(tab, view, address)
            }
        }
        return view
    }

    /** Saves `url` with the front tab's cookies, User-Agent and page as Referer. */
    fun downloadMedia(url: HttpUrl, audioOnly: Boolean, name: String? = null) {
        val tab = current
        val view = tab.webView ?: return
        val page = tab.committed
        val referrer = page?.takeIf { it.host == url.host && it.scheme == url.scheme && it.port == url.port }
            ?.newBuilder()?.fragment(null)?.query(null)?.build()?.toString()
        val allows = downloadPolicy(page)
        if (!allows(url)) {
            events.notice(L("Unsicherer Download blockiert", "Unsafe download blocked"))
            return
        }
        val cookieManager = cookiesOf(tab)
        val source = MediaDownloads.Source(url, view.settings.userAgentString, referrer, page) { target ->
            cookieManager?.getCookie(target.toString())
        }
        val item = if (audioOnly) downloads.downloadAudio(source, tab.isPrivate, allows)
            else downloads.download(source, name, tab.isPrivate, allows)
        if (item == null) events.notice(L("Drei Downloads laufen bereits", "Three downloads are already running"))
        else events.notice(L("Download gestartet: ${item.name}", "Download started: ${item.name}"))
    }

    fun resumeDownload(item: MediaDownloads.Item): Boolean =
        item.isPrivate == current.isPrivate && downloads.resume(item, ::downloadPolicy)

    private fun downloadPolicy(page: HttpUrl?): (HttpUrl) -> Boolean {
        val blocked = blockedSites.toSet()
        val allowedHttp = httpSites.toSet()
        val requireHttps = httpsOnly
        val useFilters = filteringAllowed(page)
        val filters = blocker
        return { target ->
            BrowserPolicy.blockedSite(target.host, blocked) == null &&
                (!requireHttps || target.isHttps || BrowserPolicy.httpsFirst(target) == null || BrowserPolicy.site(target) in allowedHttp) &&
                (!useFilters || !filters.blocksPage(target, page))
        }
    }

    private fun regularCookies() = regularWebProfile?.cookieManager ?: CookieManager.getInstance()
    private fun regularStorage() = regularWebProfile?.webStorage ?: WebStorage.getInstance()

    private fun cookiesOf(tab: Tab) = if (tab.profile == null) regularCookies()
        else runCatching { ProfileStore.getInstance().getProfile(tab.profile)?.cookieManager }.getOrNull()

    private fun load(tab: Tab, view: WebView, requested: HttpUrl) {
        val url = httpsFirst(tab, requested)
        if (refused(tab, url, view, method = "GET")) return
        tab.pageFailure = null
        rememberAddress(tab, url)
        tab.trustedChain = true
        tab.started = true
        tab.connectionCommitted = false
        prepare(tab, view, url)
        view.loadUrl(url.toString(), mapOf("Sec-GPC" to "1"))
        changed(tab)
        save()
    }

    private fun configureScripts(view: WebView, url: HttpUrl) {
        view.settings.javaScriptEnabled = scriptsAllowed(url)
    }

    private fun configureDesktop(tab: Tab, view: WebView, url: HttpUrl?) {
        val desktop = desktopAllowed(url)
        view.settings.apply {
            if (tab.defaultUserAgent.isNotEmpty()) {
                userAgentString = if (desktop) DESKTOP_USER_AGENT else tab.defaultUserAgent
            }
            useWideViewPort = desktop
            loadWithOverviewMode = desktop
        }
    }

    /**
     * Gets the view ready for a page before it loads: the JavaScript and Desktop switches, plus the scripts
     * that must run ahead of the page's own. Wildcard scripts (`*`: Dark Reader, generic CSS) stay registered
     * across cross-site clicks, while host-specific scripts swap per origin.
     */
    private fun prepare(tab: Tab, view: WebView, url: HttpUrl) {
        // Invalidate pending answers even when a history step stays in the same document.
        if (tab.permissionDocument != null) tab.permissionDocument = Any()
        tab.certificateErrorOrigin = null
        configureScripts(view, url)
        configureDesktop(tab, view, url)
        view.settings.textZoom = zoom(url)
        tab.requested = url
        val rules = protectionRules(tab, url)
        cookiesOf(tab)?.setAcceptThirdPartyCookies(view, !rules.cookies)
        if (!documentStart) return
        val filtered = rules.lists
        val plan = if (filtered) blocker.planScripts(url) else null
        val useWildcard = plan?.useWildcardGeneric == true

        val wantedGlobal = "$useWildcard|$darkPages|${blocker.version}|$filtered|$rejectCookies"
        if (wantedGlobal != tab.globalScriptsFor) {
            tab.globalScriptsFor = wantedGlobal
            tab.globalScripts.forEach(ScriptHandler::remove)
            tab.globalScripts.clear()
            if (darkPages) {
                runCatching { WebViewCompat.addDocumentStartJavaScript(view, blocker.darkScript, setOf("*")) }
                    .getOrNull()?.let(tab.globalScripts::add)
            }
            if (useWildcard) {
                runCatching { WebViewCompat.addDocumentStartJavaScript(view, blocker.genericScript(), setOf("*")) }
                    .getOrNull()?.let(tab.globalScripts::add)
            }
            // Every frame of a protected page: ping links, fingerprint noise, clipboard watch, cookie banners.
            if (filtered && tapReports) {
                for (script in listOfNotNull(privacyScript, RTC_SCRIPT, consentScript.takeIf { rejectCookies }))
                    runCatching { WebViewCompat.addDocumentStartJavaScript(view, script, setOf("*")) }
                        .getOrNull()?.let(tab.globalScripts::add)
            }
        }

        val origin = TrackerBlocker.origin(url)
        val hiding = BrowserPolicy.hidingCss(hidden(url))
        val wantedOrigin = "$origin|$filtered|${blocker.version}|${hiding.hashCode()}"
        if (wantedOrigin != tab.originScriptsFor) {
            tab.originScriptsFor = wantedOrigin
            tab.originScripts.forEach(ScriptHandler::remove)
            tab.originScripts.clear()
            tab.frames.clear()
            val origins = setOf(origin)
            if (hiding.isNotEmpty()) {
                runCatching { WebViewCompat.addDocumentStartJavaScript(view, blocker.styleScript(hiding), origins) }
                    .getOrNull()?.let(tab.originScripts::add)
            }
            if (plan != null) {
                plan.customGenericOriginScript?.let { script ->
                    runCatching { WebViewCompat.addDocumentStartJavaScript(view, script, origins) }
                        .getOrNull()?.let(tab.originScripts::add)
                }
                plan.originPageScript?.let { script ->
                    runCatching { WebViewCompat.addDocumentStartJavaScript(view, script, origins) }
                        .getOrNull()?.let(tab.originScripts::add)
                }
            }
        }
    }

    private fun rememberAddress(tab: Tab, url: HttpUrl) {
        if (tab.address == url) return
        tab.address = url
        tab.title = ""
        tab.preview = null
        tab.scroll = 0
        tab.pendingScroll = null
    }

    private fun remember(tab: Tab) {
        if (tab.pendingScroll == null) tab.webView?.let { tab.scroll = it.scrollY }
    }

    private fun restorePosition(tab: Tab, view: WebView, url: HttpUrl, target: Int, previous: Int, attempts: Int) {
        if (tab.webView !== view || tab.address != url || tab.pendingScroll != target) return
        val moved = view.scrollY != previous
        if (!moved) view.scrollTo(0, target)
        val now = view.scrollY
        if (moved || now >= target - 2 || attempts == 1) {
            tab.pendingScroll = null
            tab.scroll = now
            save()
        } else view.postDelayed({ restorePosition(tab, view, url, target, now, attempts - 1) }, 250)
    }

    private fun park(tab: Tab) {
        val view = tab.webView ?: return
        // Parking either side destroys the live window.opener connection; keep active media, awake and split tabs alive.
        if (tab.opener != null || roster.any { it.opener === tab } || tab.playing || tab.keepsAwake || tab === splitTab) return
        remember(tab)
        val state = Bundle()
        if (view.saveState(state) != null) tab.history = state
        dispose(tab)
    }

    private fun dispose(tab: Tab) {
        val view = tab.webView ?: return
        tab.permissionDocument = null
        tab.connectionCommitted = false
        tab.certificateErrorOrigin = null
        tab.hoverLink = ""
        tab.webView = null
        tab.network.detach(view)
        scheduleDevUpdate(tab)
        tab.passwordFill?.resetDocument()
        tab.passwordFill = null
        tab.elementInspector?.resetDocument()
        tab.elementInspector = null
        tab.inspecting = false
        if (tab.media.isNotEmpty()) {
            tab.media.clear()
            tab.mediaFrame = null
            events.mediaChanged()
        }
        tab.globalScripts.clear()
        tab.globalScriptsFor = null
        tab.originScripts.clear()
        tab.originScriptsFor = null
        events.tabDisposed(view)
        (view.parent as? ViewGroup)?.removeView(view)
        view.destroy()
    }

    private fun changed(tab: Tab) {
        if (tab === current) events.pageChanged()
    }

    private fun showCertificateFailure(tab: Tab, text: String) {
        if (tab !== current) return
        val failure = tab.certificateErrorOrigin
        if (failure == null) {
            events.notice(text)
        } else {
            events.noticeAction(text, L("Details", "Details"), lasting = true) {
                if (tab === current && tab.certificateErrorOrigin === failure) events.showFailedConnectionDetails()
            }
        }
    }

    private fun record(message: String) {
        if (diagnostics.size == 200) diagnostics.removeFirst()
        diagnostics.addLast(message)
    }

    /** A dead page may live on at the Internet Archive. Not for the archive itself. */
    private fun offerArchive(tab: Tab, raw: String): Boolean {
        val url = BrowserPolicy.webUrl(raw) ?: return false
        // The web archive has no copy of pages on this device or the home network.
        if (tab !== current || BrowserPolicy.site(url) == "archive.org" || BrowserPolicy.isLocal(url.host)) return false
        val archived = BrowserPolicy.webUrl("https://web.archive.org/web/2/" + url.newBuilder().fragment(null).build()) ?: return false
        tab.archiveFor = url
        record("Seite nicht erreichbar · " + url.host)
        events.notice(L("Seite nicht erreichbar – Archiv-Version?", "Page unavailable – archived copy?"), archived, lasting = true)
        return true
    }

    /** The https address to load instead of `url`, or `url` itself. */
    private fun httpsFirst(tab: Tab, url: HttpUrl): HttpUrl {
        if (!httpsOnly || BrowserPolicy.site(url) in httpSites) return url
        val secure = BrowserPolicy.httpsFirst(url) ?: return url
        tab.upgradedFrom = url
        return secure
    }

    /** https did not work for the page the user wanted over http: say so, and offer it unencrypted. */
    private fun httpsFailed(tab: Tab, view: WebView) {
        val plain = tab.upgradedFrom ?: return
        tab.upgradedFrom = null
        tab.failed = true
        record("Keine sichere Verbindung · " + plain.host)
        if (tab !== current) return
        events.noticeAction(
            L("${plain.host} bietet keine sichere Verbindung", "${plain.host} has no secure connection"),
            L("Trotzdem laden (unsicher)", "Load anyway (not secure)"), lasting = true,
        ) {
            if (tab.webView !== view) return@noticeAction
            httpSites += BrowserPolicy.site(plain)
            load(tab, view, plain)
        }
    }

    /** Video tools for the frame that played last: `speed`, `seek` (seconds) or `boost` (factor). */
    fun videoAction(action: String, value: Double) {
        val tab = current
        val call = JSONArray().put(action).put(value).toString()
        val frame = tab.mediaFrame
        if (frame != null) runCatching { frame.postMessage(call) }.onFailure { videoAnswer("none") }
        else tab.webView?.evaluateJavascript("window.pouVideo ? pouVideo(...$call) : 'none'") { result ->
            if (tab === current) videoAnswer(runCatching { JSONTokener(result).nextValue() as String }.getOrDefault("none"))
        }
    }

    private fun videoAnswer(answer: String) {
        val number = NumberFormat.getNumberInstance().apply { maximumFractionDigits = 2 }
        val value = answer.substringAfter(':', "").toDoubleOrNull()
        events.notice(when {
            answer.startsWith("speed:") && value != null -> L("Tempo ", "Speed ") + number.format(value) + "×"
            answer.startsWith("seek:") && value != null -> (if (value > 0) "+" else "−") + number.format(kotlin.math.abs(value)) + " s"
            answer.startsWith("boost:") && value != null -> L("Lautstärke ", "Volume ") + number.format(value * 100) + " %"
            answer == "boost-foreign" -> L("Lauter geht hier nicht: Ton kommt von fremdem Server", "Can't boost: sound comes from another server")
            else -> L("Kein Video gefunden", "No video found")
        })
    }

    val supportsNativeTabMute get() = WebViewFeature.isFeatureSupported(WebViewFeature.MUTE_AUDIO)
    val canToggleTabMute get() = current.webView != null && (supportsNativeTabMute || current.hasMedia || current.muted)

    /** Mutes the WebView, with media element control on older providers. */
    fun toggleMute() {
        val tab = current
        val view = tab.webView ?: return
        val muted = !tab.muted
        val notice = if (WebViewFeature.isFeatureSupported(WebViewFeature.MUTE_AUDIO)) {
            WebViewCompat.setAudioMuted(view, muted)
            if (muted) L("Tab stumm", "Tab muted") else L("Ton an", "Sound on")
        } else {
            if (!tab.hasMedia && !tab.muted) return
            val call = "[\"mute\",$muted]"
            for (frame in tab.media.keys) runCatching { frame.postMessage(call) }
            if (muted) L("Medien stumm", "Media muted") else L("Medienton an", "Media sound on")
        }
        tab.muted = muted
        events.notice(notice)
    }

    /** The tab whose sound the media notification controls: one that plays, else the last one that did. */
    val mediaTab: Tab? get() = roster.firstOrNull { it.playing } ?: recent.firstOrNull { it.hasMedia && it in roster }

    /** Play or pause from the notification or the lock screen. */
    fun togglePlayback() {
        val frame = mediaTab?.let { tab -> tab.media.entries.firstOrNull { it.value }?.key ?: tab.mediaFrame } ?: return
        runCatching { frame.postMessage("[\"toggle\",0]") }
    }

    fun pausePlayback() {
        for (tab in roster) for ((frame, playing) in tab.media) if (playing) runCatching { frame.postMessage("[\"pause\",0]") }
    }

    fun editablePermissionOrigin(): String? = current.takeUnless { it.isPrivate }
        ?.committed?.let(BrowserPolicy::permissionOrigin)?.takeIf { permissionGuard(current, it) != null }

    fun passwordFillTarget(): PasswordFillTarget? {
        val tab = current
        val committed = tab.committed ?: return null
        val view = tab.webView ?: return null
        val url = view.url ?: return null
        val site = VaultLogin.allowedOrigin(committed) ?: return null
        val origin = BrowserPolicy.permissionOrigin(committed) ?: return null
        val sameDocument = permissionGuard(tab, origin) ?: return null
        return tab.passwordFill?.target(site, url) {
            sameDocument() && !tab.isPrivate && tab.opener == null && tab.connectionCommitted &&
                tab.webView === view && view.url == url && view.settings.javaScriptEnabled &&
                blockedSite(committed.host) == null
        }
    }

    fun siteConnectionPage(): SiteConnectionPage? {
        val tab = current
        val address = tab.address
        val origin = WebsiteOrigin.from(address) ?: tab.certificateErrorOrigin ?: return null
        val visible = tab.webView?.url?.let(BrowserPolicy::webUrl)?.let(WebsiteOrigin::from)
        return SiteConnectionPage(tab, address, origin, tab.permissionDocument, visible,
            tab.progress < 100 || !tab.connectionCommitted, tab.failed, tab.certificateErrorOrigin)
    }

    fun siteConnectionDetails(failedNavigation: Boolean = false): SiteConnectionDetails? {
        val page = siteConnectionPage() ?: return null
        if (failedNavigation) return SiteConnectionDetails(page, page.certificateErrorOrigin ?: return null, null)
        val canRead = page.origin.usesHttps && !page.failed && page.certificateErrorOrigin != page.origin && page.document != null &&
            page.origin.isCurrentDocument(WebsiteOrigin.from(page.tab.committed), page.visibleOrigin, page.loading)
        val certificate = if (canRead) page.tab.webView?.certificate?.let(SiteConnectionDetails.Certificate::read) else null
        return SiteConnectionDetails(page, page.origin, certificate)
    }

    fun permissionOrigins(): List<String> = SitePermissions.origins(preferences.all)

    fun permissionChoice(origin: String, permission: SitePermission): PermissionChoice =
        SitePermissions.choice(preferences.all, origin, permission)

    fun setPermissionChoice(origin: String, permission: SitePermission, choice: PermissionChoice) {
        if (BrowserPolicy.webUrl(origin)?.let(BrowserPolicy::permissionOrigin) != origin) return
        val previous = permissionChoice(origin, permission)
        if (choice == previous) return
        val key = SitePermissions.key(origin, permission)
        preferences.edit().apply {
            if (choice == PermissionChoice.ASK) remove(key) else putString(key, choice.name)
        }.apply()
        if (previous != PermissionChoice.ALLOW && choice != PermissionChoice.BLOCK) return
        // Destroy the matching documents to end active capture even if a reload cannot reach the server.
        val affected = roster.filter { tab ->
            tab.webView != null && (!tab.isPrivate || choice == PermissionChoice.BLOCK) &&
                tab.committed?.let(BrowserPolicy::permissionOrigin) == origin
        }
        affected.forEach(::park)
        if (current in affected) events.pageChanged()
    }

    private fun isFrontOrigin(tab: Tab, origin: String?): Boolean =
        origin != null && tab === current && tab.committed?.let(BrowserPolicy::permissionOrigin) == origin

    private fun permissionGuard(tab: Tab, origin: String): (() -> Boolean)? {
        val document = tab.permissionDocument ?: return null
        val view = tab.webView ?: return null
        val selection = permissionSelection
        val isCurrent = {
            selection === permissionSelection && tab.permissionDocument === document && !tab.failed && isFrontOrigin(tab, origin) &&
                view.url?.let(BrowserPolicy::webUrl)?.let(BrowserPolicy::permissionOrigin) == origin
        }
        return isCurrent.takeIf { it() }
    }

    private fun requestSitePermission(tab: Tab, origin: String, permissions: List<SitePermission>, what: String,
                                      androidPermissions: Array<String>, isCurrent: () -> Boolean, done: (Boolean) -> Unit) {
        fun choice() = SitePermissions.requestChoice(preferences.all, origin, permissions, tab.isPrivate)
        val decision = choice()
        if (decision == PermissionChoice.BLOCK) return done(false)
        val needsConsent = decision == PermissionChoice.ASK
        events.askSitePermission(origin, what, androidPermissions, needsConsent, isCurrent) { allowed ->
            done(allowed && isCurrent() && when (choice()) {
                PermissionChoice.BLOCK -> false
                PermissionChoice.ASK -> needsConsent
                PermissionChoice.ALLOW -> true
            })
        }
    }

    private inner class NavigationClient(private val tab: Tab) : androidx.webkit.WebViewClientCompat() {
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            if (!request.isForMainFrame && request.url.toString() == "about:blank") return false
            val url = BrowserPolicy.webUrl(request.url.toString())
            if (url == null) {
                if (request.isForMainFrame && tab === current) {
                    record("App-Weiterleitung blockiert")
                    events.notice(L("App-Weiterleitung blockiert", "App redirect blocked"))
                }
                return true
            }
            if (request.isForMainFrame && refused(tab, url, view, request.method)) return true
            if (!request.isForMainFrame) return false
            if (url.encodedPath.lowercase().endsWith(".ics")) {
                addRequestEvent(tab, view, request, DevNetworkLog.Kind.BLOCKED_CALENDAR)
                if (tab === current) {
                    record("Kalender-Datei blockiert · " + url.host)
                    events.notice(L("Kalender-Datei blockiert · ", "Calendar file blocked · ") + url.host)
                }
                return true
            }
            val from = tab.committed ?: tab.address
            // A touch alone is no proof: ad scripts send the tab away from inside the tap handler. Where the
            // page script can report it, the navigation must go to the link or form that was touched.
            val hasGesture = request.hasGesture() && tab === current && view.hasWindowFocus() &&
                (!tapReports || !scriptsAllowed(from) ||
                    tab.freshTap()?.let { BrowserPolicy.sameTarget(it, url, tab.tappedForm) } == true)
            if (!BrowserPolicy.allowsNavigation(from, url, hasGesture, request.isRedirect, tab.trustedChain)) {
                addRequestEvent(tab, view, request, DevNetworkLog.Kind.BLOCKED_NAVIGATION)
                if (tab === current) {
                    record("Weiterleitung blockiert · " + url.host)
                    events.notice(L("Weiterleitung blockiert · ", "Redirect blocked · ") + url.host, url)
                }
                return true
            }
            // A popup's first page counts as opened from its opener, for the filter lists' `$popup` rules.
            if (protectionRules(tab, from).lists && blocker.blocksPage(url, from ?: tab.opener?.let { it.committed ?: it.address })) {
                addRequestEvent(tab, view, request, DevNetworkLog.Kind.BLOCKED_FILTER)
                if (tab === current) {
                    record("Von Filterliste blockiert · " + url.host)
                    events.notice(L("Von Filterliste blockiert · ", "Blocked by a filter list · ") + url.host, url)
                }
                return true
            }
            if (tab.isPinned && pinsStayOnDomain && hasGesture && !request.isRedirect &&
                from != null && BrowserPolicy.site(from) != BrowserPolicy.site(url)
            ) {
                openInNewTab(url, inBackground = false)
                return true
            }
            // An https page that sends back to http of the same host has no secure version.
            val upgraded = tab.upgradedFrom
            if (request.isRedirect && upgraded != null && url.scheme == "http" && url.host == upgraded.host && BrowserPolicy.site(url) !in httpSites) {
                addRequestEvent(tab, view, request, DevNetworkLog.Kind.BLOCKED_NAVIGATION)
                httpsFailed(tab, view)
                return true
            }
            if (!request.isRedirect) tab.upgradedFrom = null
            httpsFirst(tab, url).takeIf { it != url }?.let {
                load(tab, view, it)
                return true
            }
            if (hasGesture && !request.isRedirect && request.method.equals("GET", ignoreCase = true)) {
                val cleaned = BrowserPolicy.cleanUrl(url)
                if (cleaned != url) {
                    load(tab, view, cleaned)
                    return true
                }
            }
            if (!request.isRedirect) tab.trustedChain = hasGesture
            prepare(tab, view, url)
            return false
        }

        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            // Blocked sites first, whatever the ad blocker switch says. Main frames get here on reload and history too.
            blockedSite(request.url.host)?.let { site ->
                view.post {
                    if (tab.webView !== view) return@post
                    record("Gesperrte Seite blockiert · " + request.url.host)
                    if (request.isForMainFrame && tab === current) events.notice(L("Gesperrte Seite: $site", "Blocked site: $site"))
                }
                addRequestEvent(tab, view, request, DevNetworkLog.Kind.BLOCKED_SITE)
                return WebResourceResponse(
                    "text/plain", "UTF-8", 403, "Forbidden",
                    mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(byteArrayOf()),
                )
            }
            // WebView skips shouldOverrideUrlLoading for POST. A 204 leaves the existing document in place.
            if (request.isForMainFrame && request.method.equals("POST", ignoreCase = true)) {
                val from = tab.committed ?: tab.address
                val to = BrowserPolicy.webUrl(request.url.toString())
                if (to == null || !BrowserPolicy.allowsNavigation(from, to, request.hasGesture(), false, false)) {
                    addRequestEvent(tab, view, request, DevNetworkLog.Kind.BLOCKED_FORM)
                    view.post {
                        if (tab === current && tab.webView === view) {
                            record("Formular-Weiterleitung blockiert")
                            events.notice(L("Formular-Weiterleitung blockiert", "Form redirect blocked"))
                        }
                    }
                    return WebResourceResponse(
                        "text/plain", "UTF-8", 204, "No Content",
                        mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(byteArrayOf()),
                    )
                }
            }
            val page = if (request.isForMainFrame) BrowserPolicy.webUrl(request.url.toString())?.also { tab.requested = it }
                else tab.requested ?: tab.committed ?: tab.address
            val rules = protectionRules(tab, page)
            val filtered = rules.lists && !request.isForMainFrame
            val type = if (request.isForMainFrame) FilterEngine.DOCUMENT else TrackerBlocker.typeOf(request)
            if (rules.scripts && !request.isForMainFrame && (type and FilterEngine.SCRIPT) != 0 && page != null) {
                val requestUrl = BrowserPolicy.webUrl(request.url.toString())
                if (requestUrl != null && BrowserPolicy.site(requestUrl) != BrowserPolicy.site(page)) {
                    addRequestEvent(tab, view, request, DevNetworkLog.Kind.BLOCKED_FILTER, type = type)
                    tab.blocked.incrementAndGet()
                    totalBlocked.incrementAndGet()
                    scheduleBlockedBadge()
                    return WebResourceResponse(
                        "application/javascript", "UTF-8", 204, "No Content",
                        mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(byteArrayOf()),
                    )
                }
            }
            // An embedded frame (a video player, an ad) gets the rules for its own host before it loads.
            if (documentStart && filtered && type == FilterEngine.FRAME) {
                val frame = BrowserPolicy.webUrl(request.url.toString())
                if (frame != null && tab.frames.add(TrackerBlocker.origin(frame))) view.post {
                    if (tab.webView !== view) return@post
                    val script = blocker.frameScript(frame) ?: return@post
                    runCatching { WebViewCompat.addDocumentStartJavaScript(view, script, setOf(TrackerBlocker.origin(frame))) }
                        .getOrNull()?.let(tab.originScripts::add)
                }
            }
            if (request.isForMainFrame) {
                tab.blocked.set(0)
                scheduleBlockedBadge()
            }
            val blocked = if (filtered) blocker.intercept(request, page, type) else null
            addRequestEvent(tab, view, request,
                if (blocked == null) DevNetworkLog.Kind.REQUEST else DevNetworkLog.Kind.BLOCKED_FILTER, type = type)
            if (blocked != null) {
                tab.blocked.incrementAndGet()
                totalBlocked.incrementAndGet()
                scheduleBlockedBadge()
            }
            return blocked
        }

        override fun onPageStarted(view: WebView, url: String, favicon: android.graphics.Bitmap?) {
            if (tab.webView !== view) return
            tab.permissionDocument = null
            tab.connectionCommitted = false
            tab.passwordFill?.resetDocument()
            tab.elementInspector?.resetDocument()
            val target = BrowserPolicy.webUrl(url) ?: return changed(tab)
            prepare(tab, view, target)
            if (tab.media.isNotEmpty() || tab.mediaFrame != null) {
                tab.media.clear()
                tab.mediaFrame = null
                events.mediaChanged()
            }
            tab.inspecting = false
            tab.console.navigate()
            scheduleDevUpdate(tab)
            if (tab.picking) {
                tab.picking = false
                if (tab === current) events.clearNotice()
            }
            tab.archiveFor?.let {
                if (it == target) return@let
                tab.archiveFor = null
                if (tab === current) events.clearNotice()
            }
            tab.failed = false
            tab.pageFailure = null
            if (tab.hoverLink.isNotEmpty()) {
                tab.hoverLink = ""
                if (tab === current) events.hoverLinkChanged("")
            }
            tab.progress = 0
            changed(tab)
        }

        override fun onPageCommitVisible(view: WebView, url: String) {
            if (tab.webView !== view) return
            val target = BrowserPolicy.webUrl(url) ?: return
            tab.network.allowSiteForNewDocument(view, BrowserPolicy.site(target))
            tab.connectionCommitted = true
            tab.committed = target
            tab.console.invalidateEvaluation()
            if (!tab.failed && tab.permissionDocument == null) tab.permissionDocument = Any()
            rememberAddress(tab, target)
            tab.trustedChain = false
            tab.elementInspector?.refreshPerformance()
            changed(tab)
        }

        override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) {
            if (tab.webView !== view) return
            val target = BrowserPolicy.webUrl(url) ?: return
            if (tab.committed?.let { BrowserPolicy.site(it) == BrowserPolicy.site(target) } == true) {
                rememberAddress(tab, target)
                changed(tab)
            }
        }

        override fun onPageFinished(view: WebView, url: String) {
            val target = BrowserPolicy.webUrl(url) ?: return
            if (view.url != url || tab.webView !== view) return
            tab.committed = target
            if (!tab.failed && tab.permissionDocument == null) tab.permissionDocument = Any()
            rememberAddress(tab, target)
            tab.trustedChain = false
            tab.title = view.title.orEmpty().take(250)
            tab.progress = 100
            if (!tab.failed) {
                tab.upgradedFrom = null
                tab.crashCount = 0
            }
            if (!tab.failed && tab.recordsBrowsingActivity) library.visited(target, tab.title)
            tab.elementInspector?.refreshPerformance()
            if (!documentStart && scriptsAllowed(target)) {
                view.evaluateJavascript(browserScript, null)
                view.evaluateJavascript(captionScript, null)
            }
            val scroll = tab.pendingScroll
            if (scroll != null) view.postVisualStateCallback(0, object : WebView.VisualStateCallback() {
                override fun onComplete(requestId: Long) {
                    restorePosition(tab, view, target, scroll, 0, 4)
                }
            })
            changed(tab)
            save()
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: androidx.webkit.WebResourceErrorCompat) {
            if (tab.webView !== view) return
            if (!WebViewFeature.isFeatureSupported(WebViewFeature.WEB_RESOURCE_ERROR_GET_CODE)) return
            addRequestEvent(tab, view, request, DevNetworkLog.Kind.LOAD_ERROR, error.errorCode)
            if (!request.isForMainFrame) return
            tab.failed = true
            if (error.errorCode == ERROR_FAILED_SSL_HANDSHAKE) {
                tab.certificateErrorOrigin = WebsiteOrigin.from(BrowserPolicy.webUrl(request.url.toString()))
                tab.upgradedFrom = null
                tab.pageFailure = PageFailure(
                    reason = PageFailure.reasonForSsl(),
                    url = request.url.toString(),
                    userMethod = request.method,
                    replacesCommittedPage = tab.committed == null,
                )
                showCertificateFailure(tab, L("Sichere Verbindung fehlgeschlagen", "Secure connection failed"))
                changed(tab)
                return
            }
            if (tab.upgradedFrom?.host == request.url.host && request.url.scheme == "https") return httpsFailed(tab, view)
            PageFailure.reasonForWebViewError(error.errorCode)?.let { reason ->
                tab.pageFailure = PageFailure(
                    reason = reason,
                    url = request.url.toString(),
                    userMethod = request.method,
                    replacesCommittedPage = tab.committed == null,
                )
            }
            if (tab !== current) return
            tab.trustedChain = false
            record("Ladefehler " + error.errorCode + " · " + request.url.host.orEmpty())
            val gone = error.errorCode == ERROR_HOST_LOOKUP || error.errorCode == ERROR_CONNECT
            if (!gone || !offerArchive(tab, request.url.toString()))
                events.notice(L("Seite konnte nicht geladen werden", "The page could not be loaded"))
            changed(tab)
        }

        override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
            if (tab.webView !== view) return
            addRequestEvent(tab, view, request, DevNetworkLog.Kind.HTTP_ERROR, response.statusCode)
            if (request.isForMainFrame && (response.statusCode == 404 || response.statusCode == 410))
                offerArchive(tab, request.url.toString())
        }

        override fun onReceivedHttpAuthRequest(view: WebView, handler: HttpAuthHandler, host: String, realm: String) {
            if (tab !== current) return handler.cancel()
            events.askLogin(host, realm) { login ->
                if (login != null && tab.webView === view) handler.proceed(login.first, login.second) else handler.cancel()
            }
        }

        /** Reject invalid certificates for both pages and subresources. */
        override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
            handler.cancel()
            if (tab.webView !== view) return
            if (tab.network.record(view, DevNetworkLog.Kind.TLS_ERROR, error.url, code = error.primaryError)) scheduleDevUpdate(tab)
            val url = BrowserPolicy.webUrl(error.url)
            val requested = tab.requested
            // This callback also covers subresources. Attribute an error only to the exact pending main request.
            val failure = WebsiteOrigin.forPendingCertificateError(url, requested, tab.connectionCommitted)
            if (failure != null) {
                tab.certificateErrorOrigin = failure
                tab.pageFailure = PageFailure(
                    reason = PageFailure.reasonForSsl(),
                    url = error.url.orEmpty(),
                    replacesCommittedPage = tab.committed == null,
                )
                changed(tab)
            }
            val upgraded = tab.upgradedFrom
            if (url != null && upgraded?.host == url.host) tab.upgradedFrom = null
            if (tab !== current || url == null || (url.host != requested?.host && url.host != upgraded?.host)) return
            val reason = when (error.primaryError) {
                SslError.SSL_EXPIRED -> L("Das Zertifikat ist abgelaufen.", "The certificate has expired.")
                SslError.SSL_IDMISMATCH -> L("Das Zertifikat gilt für eine andere Adresse.", "The certificate is for another address.")
                SslError.SSL_NOTYETVALID -> L("Das Zertifikat gilt noch nicht.", "The certificate is not valid yet.")
                SslError.SSL_DATE_INVALID -> L("Das Datum des Zertifikats ist ungültig.", "The certificate's date is invalid.")
                SslError.SSL_UNTRUSTED -> L("Das Zertifikat stammt von keiner vertrauenswürdigen Stelle.", "The certificate is not from a trusted authority.")
                else -> L("Das Zertifikat ist ungültig.", "The certificate is invalid.")
            }
            record("Zertifikatsfehler · " + url.host)
            val text = L("Verbindung blockiert", "Connection blocked") + " · ${url.host}\n" + reason
            if (failure == null) events.notice(text) else showCertificateFailure(tab, text)
        }

        override fun onSafeBrowsingHit(view: WebView, request: WebResourceRequest, threatType: Int, callback: androidx.webkit.SafeBrowsingResponseCompat) {
            if (WebViewFeature.isFeatureSupported(WebViewFeature.SAFE_BROWSING_RESPONSE_BACK_TO_SAFETY)) {
                callback.backToSafety(false)
                addRequestEvent(tab, view, request, DevNetworkLog.Kind.BLOCKED_SAFE_BROWSING)
            } else super.onSafeBrowsingHit(view, request, threatType, callback)
            if (tab === current && request.isForMainFrame) {
                events.notice(L("Gefährliche Website blockiert", "Dangerous website blocked"))
            }
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            val reload = tab.reloadWhenGone
            tab.reloadWhenGone = false
            tab.askedUnresponsive = false
            tab.crashed = true
            tab.crashCount += 1
            tab.trustedChain = false
            dispose(tab)
            if (reload && tab.crashCount <= 1 && tab === current) {
                mainThread.post { if (tab === current) reload() }
                return true
            }
            tab.pageFailure = PageFailure(
                reason = PageFailure.reasonForCrash(),
                url = tab.address?.toString().orEmpty(),
                replacesCommittedPage = true,
            )
            if (tab === current) {
                events.hideFullscreen()
                events.notice(L("Seitenprozess beendet. Tippe auf Neu laden.", "The page's process ended. Tap Reload."))
                changed(tab)
            }
            return true
        }
    }

    private inner class ChromeClient(private val tab: Tab, private val ownerView: WebView) : WebChromeClient() {
        private var cancelLocation: (() -> Unit)? = null
        private val cancelMedia = java.util.IdentityHashMap<PermissionRequest, () -> Unit>()

        override fun onProgressChanged(view: WebView, newProgress: Int) {
            tab.progress = newProgress
            changed(tab)
        }

        /** Site icons for the start page tiles. */
        override fun onReceivedIcon(view: WebView, icon: Bitmap) {
            if (tab.webView !== view || !tab.recordsBrowsingActivity || tab.failed) return
            val host = view.url?.let(BrowserPolicy::webUrl)?.host?.removePrefix("www.") ?: return
            runCatching {
                val file = iconFile(host)
                file.parentFile?.mkdirs()
                file.outputStream().use { icon.compress(Bitmap.CompressFormat.PNG, 100, it) }
            }
        }

        override fun onReceivedTitle(view: WebView, title: String) {
            if (tab.webView !== view) return
            tab.title = title.take(250)
            if (!tab.failed && tab.recordsBrowsingActivity) {
                view.url?.let(BrowserPolicy::webUrl)?.let { library.retitle(it, tab.title) }
            }
            changed(tab)
        }

        override fun onCreateWindow(view: WebView, isDialog: Boolean, isUserGesture: Boolean, message: android.os.Message): Boolean {
            // Allowed site: a tapped popup becomes a tab right after this one, in the opener's profile (a private
            // opener's too: private tabs share theirs, so the sign-in reaches the opener).
            if (tab === current && isUserGesture && popupsAllowed(tab.address)) {
                val popup = Tab(profile = tab.profile).also { it.opener = tab }
                roster.add(TabOrder.insertionAfter(roster, tab), popup)
                val child = makeWebView(popup)
                (message.obj as WebView.WebViewTransport).webView = child
                message.sendToTarget()
                record("Popup erlaubt")
                select(popup)
                return true
            }
            if (tab === current) {
                record("Popup blockiert")
                // A tapped link that wanted a new window can still be opened on purpose.
                events.notice(L("Popup blockiert", "Popup blocked"), tab.freshTap()?.takeIf { isUserGesture && !tab.tappedForm })
            }
            return false
        }

        /** `window.close()` from a popup this app opened. */
        override fun onCloseWindow(window: WebView) {
            if (tab.webView === window) close(tab)
        }

        override fun onGeolocationPermissionsShowPrompt(origin: String, callback: GeolocationPermissions.Callback) {
            if (cancelLocation != null) return callback.invoke(origin, false, false)
            val source = BrowserPolicy.webUrl(origin)?.let(BrowserPolicy::permissionOrigin)
                ?: return callback.invoke(origin, false, false)
            val isCurrent = permissionGuard(tab, source) ?: return callback.invoke(origin, false, false)
            var canceled = false
            cancelLocation = {
                canceled = true
                events.sitePermissionInvalidated()
            }
            val location = arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
            requestSitePermission(tab, source, listOf(SitePermission.LOCATION), L("deinen Standort", "your location"),
                location, { !canceled && isCurrent() }) { allowed ->
                if (!canceled) {
                    cancelLocation = null
                    callback.invoke(origin, allowed, false)
                }
            }
        }

        override fun onGeolocationPermissionsHidePrompt() {
            val cancel = cancelLocation
            cancelLocation = null
            cancel?.invoke()
        }

        // DRM (Netflix, Spotify) without asking; camera and microphone after the user and Android allowed them.
        override fun onPermissionRequest(request: PermissionRequest) {
            val drm = PermissionRequest.RESOURCE_PROTECTED_MEDIA_ID
            val camera = PermissionRequest.RESOURCE_VIDEO_CAPTURE in request.resources
            val microphone = PermissionRequest.RESOURCE_AUDIO_CAPTURE in request.resources
            val origin = BrowserPolicy.webUrl(request.origin.toString())?.let(BrowserPolicy::permissionOrigin) ?: return request.deny()
            val isCurrent = permissionGuard(tab, origin) ?: return request.deny()
            val requested = listOfNotNull(SitePermission.CAMERA.takeIf { camera }, SitePermission.MICROPHONE.takeIf { microphone })
            fun answer(allowed: Boolean) {
                val granted = listOfNotNull(
                    // Not in private tabs: the DRM device ID would tie the private visit to the normal ones.
                    drm.takeIf { it in request.resources && !tab.isPrivate && isCurrent() },
                    PermissionRequest.RESOURCE_VIDEO_CAPTURE.takeIf { allowed && camera },
                    PermissionRequest.RESOURCE_AUDIO_CAPTURE.takeIf { allowed && microphone },
                )
                // Throws when the page already went away and WebView answered the request itself.
                runCatching { if (granted.isEmpty()) request.deny() else request.grant(granted.toTypedArray()) }
            }
            if (requested.isEmpty()) return answer(false)
            val what = when {
                camera && microphone -> L("deine Kamera und dein Mikrofon", "your camera and microphone")
                camera -> L("deine Kamera", "your camera")
                else -> L("dein Mikrofon", "your microphone")
            }
            val needed = listOfNotNull(Manifest.permission.CAMERA.takeIf { camera }, Manifest.permission.RECORD_AUDIO.takeIf { microphone })
            var canceled = false
            cancelMedia[request] = {
                canceled = true
                events.sitePermissionInvalidated()
            }
            requestSitePermission(tab, origin, requested, what, needed.toTypedArray(), { !canceled && isCurrent() }) { allowed ->
                cancelMedia.remove(request)
                if (!canceled) answer(allowed)
            }
        }

        override fun onPermissionRequestCanceled(request: PermissionRequest) {
            cancelMedia.remove(request)?.invoke()
        }

        override fun onShowFileChooser(view: WebView, done: ValueCallback<Array<Uri>?>, params: FileChooserParams) =
            tab === current && events.pickFiles(params, done)

        override fun onConsoleMessage(message: ConsoleMessage): Boolean {
            if (tab.webView !== ownerView) return false
            val level = when (message.messageLevel()) {
                ConsoleMessage.MessageLevel.ERROR -> "error"
                ConsoleMessage.MessageLevel.WARNING -> "warn"
                ConsoleMessage.MessageLevel.DEBUG -> "debug"
                else -> "log"
            }
            val place = if (level == "error" || level == "warn") {
                val file = message.sourceId().substringBefore('#').substringBefore('?').substringAfterLast('/').take(512)
                " (${file.ifEmpty { "?" }}:${message.lineNumber()})"
            } else ""
            addConsole(tab, DevEntry(level, message.message().take(4000) + place))
            return false
        }

        override fun onShowCustomView(view: View, callback: CustomViewCallback) {
            if (tab === current) events.showFullscreen(view, callback) else callback.onCustomViewHidden()
        }

        override fun onHideCustomView() {
            if (tab === current) events.hideFullscreen()
        }
    }

    /** A shared page script with its app-side names, which no page and no other site can read. */
    private fun pageWrapped(file: String) = "(() => {\nconst pouKey = \"$SESSION_KEY\";\n" +
        "const pouTell = (kind, text) => { try { pouPrivacy.postMessage(kind + \"\\n\" + text); } catch (e) {} };\n$file\n})();"

    companion object {
        fun copyLocalLink(context: Context, text: String): Boolean {
            val manager = context.getSystemService(ClipboardManager::class.java) ?: return false
            val clip = ClipData.newPlainText("Link", text).apply {
                description.extras = PersistableBundle().apply {
                    putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
                }
            }
            manager.setPrimaryClip(clip)
            return true
        }

        /** Seeds the fingerprint noise: new at every app start, so sites cannot link visits across runs either. */
        private val SESSION_KEY = UUID.randomUUID().toString().replace("-", "")
        /**
         * WebRTC in Android's WebView hands pages the phone's own network address (192.168.…) as a "host" candidate,
         * where Chrome shows a random name.local. Those candidates are dropped from the events and the descriptions;
         * calls still connect over the public and relay candidates.
         * shortcut: getStats() still lists them; patch it too if a fingerprinting test reads it.
         */
        private val RTC_SCRIPT = """
            (() => {
              const Peer = window.RTCPeerConnection;
              if (!Peer || Peer.__pouHosts) return;
              const raw = line => {
                const parts = String(line || '').split(' ');
                const at = parts.indexOf('typ');
                return at > 0 && parts[at + 1] === 'host' && !/\.local${'$'}/i.test(parts[at - 2] || '');
              };
              const clean = description => !description || !description.sdp ? description : new RTCSessionDescription({
                type: description.type, sdp: description.sdp.split(/\r\n/).filter(line => !(line.startsWith('a=candidate:') && raw(line))).join('\r\n'),
              });
              const Hidden = function (...args) {
                const peer = new Peer(...args);
                peer.addEventListener('icecandidate', event => { if (event.candidate && raw(event.candidate.candidate)) event.stopImmediatePropagation(); });
                return peer;
              };
              Hidden.prototype = Peer.prototype;
              Object.setPrototypeOf(Hidden, Peer);
              Object.defineProperty(Hidden, '__pouHosts', { value: true });
              for (const name of ['localDescription', 'currentLocalDescription', 'pendingLocalDescription']) {
                const own = Object.getOwnPropertyDescriptor(Peer.prototype, name);
                if (own && own.get) Object.defineProperty(Peer.prototype, name, { get() { return clean(own.get.call(this)); }, configurable: true });
              }
              window.RTCPeerConnection = Hidden;
              if (window.webkitRTCPeerConnection) window.webkitRTCPeerConnection = Hidden;
            })();
        """.trimIndent()
        /** Reports playing and paused players to the app and runs its video tools, mute and play/pause in that frame. */
        private val PLAY_SCRIPT = """
            (() => {
              const port = window.pouPlay;
              if (!port) return;
              try { delete window.pouPlay; } catch (_) {}
              let muted = false, last = null;
              const send = data => { try { port.postMessage(JSON.stringify(data)); } catch (_) {} };
              const players = () => [...document.querySelectorAll('video, audio')];
              addEventListener('play', event => {
                const media = event.composedPath()[0];
                if (!(media instanceof HTMLMediaElement)) return;
                last = media;
                if (muted) media.muted = true;
                send({ play: true });
              }, true);
              for (const type of ['pause', 'ended']) addEventListener(type, event => {
                if (event.composedPath()[0] instanceof HTMLMediaElement) send({ play: players().some(media => !media.paused) || (last && !last.paused) });
              }, true);
              port.onmessage = event => {
                const [action, value] = JSON.parse(event.data);
                if (action === 'mute') {
                  muted = value;
                  for (const media of players().concat(last ? [last] : [])) media.muted = value;
                } else if (action === 'toggle') {
                  if (last) last.paused ? last.play().catch(() => {}) : last.pause();
                } else if (action === 'pause') {
                  if (last) last.pause();
                } else {
                  send({ answer: typeof window.pouVideo === 'function' ? window.pouVideo(action, value) : 'none' });
                }
              };
            })();
        """.trimIndent()
        private val linkAndImageHits = setOf(
            WebView.HitTestResult.SRC_ANCHOR_TYPE, WebView.HitTestResult.IMAGE_TYPE, WebView.HitTestResult.SRC_IMAGE_ANCHOR_TYPE,
        )
        /** The key under which `evaluate` returns a thrown error. */
        private const val EVAL_ERROR = "__pouEvalError"
        private val SHARE_SCRIPT = """
            const send = window.pouShare;
            try { delete window.pouShare; } catch (_) {}
            if (window === top && !navigator.share && send) {
              navigator.share = function (data) {
                data = data || {};
                if (data.files && data.files.length) return Promise.reject(new DOMException('Files cannot be shared', 'NotAllowedError'));
                if (!navigator.userActivation.isActive) return Promise.reject(new DOMException('Needs a tap', 'NotAllowedError'));
                const url = data.url ? new URL(data.url, location.href).href : '';
                if (!url && !data.text && !data.title) return Promise.reject(new TypeError('Nothing to share'));
                send.postMessage(JSON.stringify({ title: String(data.title || ''), text: String(data.text || ''), url: url }));
                return Promise.resolve();
              };
              navigator.canShare = function (data) { return !!data && !(data.files && data.files.length) && !!(data.url || data.text || data.title); };
            }
        """.trimIndent()
        private const val DESKTOP_USER_AGENT =
            "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    }
}
