package com.nowaddlearound.poubrowser

import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** Bounded in-memory observations from the tab's currently attached WebView. */
internal class DevNetworkLog {
    enum class Kind {
        REQUEST, REDIRECT, NAVIGATION_RESPONSE, HTTP_ERROR, LOAD_ERROR, TLS_ERROR,
        BLOCKED_SITE, BLOCKED_FILTER, BLOCKED_FORM, BLOCKED_NAVIGATION, BLOCKED_CALENDAR, BLOCKED_SAFE_BROWSING,
    }

    data class Event(val kind: Kind, val url: String, val method: String?, val type: Int, val code: Int?)

    enum class Filter(val german: String, val english: String) {
        ALL("Alle", "All"), REQUESTS("Anfragen", "Requests"), RESPONSES("Antworten", "Responses"),
        REDIRECTS("Weiterleitungen", "Redirects"), ERRORS("Fehler", "Errors"), BLOCKED("Blockiert", "Blocked");

        fun includes(event: Event): Boolean = when (this) {
            ALL -> true
            REQUESTS -> event.kind == Kind.REQUEST
            RESPONSES -> event.kind == Kind.NAVIGATION_RESPONSE || event.kind == Kind.HTTP_ERROR
            REDIRECTS -> event.kind == Kind.REDIRECT
            ERRORS -> when (event.kind) {
                Kind.HTTP_ERROR, Kind.LOAD_ERROR, Kind.TLS_ERROR -> true
                Kind.NAVIGATION_RESPONSE -> (event.code ?: 0) >= 400
                else -> false
            }
            BLOCKED -> when (event.kind) {
                Kind.BLOCKED_SITE, Kind.BLOCKED_FILTER, Kind.BLOCKED_FORM, Kind.BLOCKED_NAVIGATION,
                Kind.BLOCKED_CALENDAR, Kind.BLOCKED_SAFE_BROWSING -> true
                else -> false
            }
        }
    }

    data class Snapshot(val events: List<Event>, val limited: Boolean)

    private var attached: Any? = null
    private val events = ArrayDeque<Event>()
    private val forgottenSites = mutableSetOf<String>()
    private var limited = false

    @Synchronized fun attach(source: Any) {
        attached = source
        clear()
        forgottenSites.clear()
    }

    @Synchronized fun detach(source: Any) {
        if (attached !== source) return
        attached = null
        clear()
        forgottenSites.clear()
    }

    @Synchronized fun clear() {
        events.clear()
        limited = false
    }

    @Synchronized fun forget(site: String): Boolean {
        if (attached == null) return false
        forgottenSites.add(site)
        return events.removeAll { event -> event.url.toHttpUrlOrNull()?.let(BrowserPolicy::site) == site }
    }

    @Synchronized fun allowSiteForNewDocument(source: Any, site: String) {
        if (attached === source) forgottenSites.remove(site)
    }

    @Synchronized fun snapshot() = Snapshot(events.reversed(), limited)

    @Synchronized fun record(
        source: Any, kind: Kind, rawUrl: String, method: String? = null,
        type: Int = FilterEngine.UNKNOWN, code: Int? = null,
    ): Boolean {
        if (attached !== source || rawUrl.length > 8192 || rawUrl.any { it.isISOControl() || it == '\\' }) return false
        val url = rawUrl.toHttpUrlOrNull() ?: return false
        if (forgottenSites.isNotEmpty() && BrowserPolicy.site(url) in forgottenSites) return false
        val safeUrl = url.newBuilder().username("").password("").query(null).fragment(null).build().toString()
        if (events.size == LIMIT) {
            events.removeFirst()
            limited = true
        }
        events.addLast(Event(kind, safeUrl, method?.takeIf { it.length <= 24 && methodName.matches(it) }, type, code))
        return true
    }

    companion object {
        const val LIMIT = 500
        private val methodName = Regex("[A-Za-z0-9!#$%&'*+.^_`|~-]+")
    }
}
