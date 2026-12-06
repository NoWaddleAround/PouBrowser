package com.nowaddlearound.poubrowser

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DevToolsTest {
    @Test fun networkLogSeparatesRequestsFromFailuresAndRedactsAddresses() {
        val log = DevNetworkLog()
        val page = Any()
        log.attach(page)
        val url = "https://name:password@example.test:8443/path?key=private#hidden"
        assertTrue(log.record(page, DevNetworkLog.Kind.REQUEST, url, method = "POST", type = FilterEngine.XHR))
        assertTrue(log.record(page, DevNetworkLog.Kind.HTTP_ERROR, url, method = "POST", code = 404))
        assertTrue(log.record(page, DevNetworkLog.Kind.REDIRECT, "https://example.test:8443/final"))
        assertFalse(log.record(page, DevNetworkLog.Kind.REQUEST, "data:text/html,private"))
        val events = log.snapshot().events
        assertEquals(listOf(DevNetworkLog.Kind.REDIRECT, DevNetworkLog.Kind.HTTP_ERROR, DevNetworkLog.Kind.REQUEST),
            events.map { it.kind })
        assertEquals("https://example.test:8443/path", events[1].url)
        assertEquals(404, events[1].code)
        assertNull(events[2].code)
        assertEquals("POST", events[2].method)
        assertEquals(FilterEngine.XHR, events[2].type)
        log.record(page, DevNetworkLog.Kind.REQUEST, "https://other.example.net/resource")
        assertTrue(log.forget("example.test"))
        assertEquals(listOf("https://other.example.net/resource"), log.snapshot().events.map { it.url })
        assertFalse(log.record(page, DevNetworkLog.Kind.HTTP_ERROR, "https://example.test/late", code = 404))
        assertTrue(log.record(page, DevNetworkLog.Kind.REQUEST, "https://other.example.net/next"))
        log.allowSiteForNewDocument(Any(), "example.test")
        assertFalse(log.record(page, DevNetworkLog.Kind.REQUEST, "https://example.test/late"))
        log.allowSiteForNewDocument(page, "example.test")
        assertTrue(log.record(page, DevNetworkLog.Kind.REQUEST, "https://example.test/reopened"))
    }

    @Test fun networkFiltersSeparateHttpFailuresFromBlockedRequests() {
        fun event(kind: DevNetworkLog.Kind, code: Int? = null) =
            DevNetworkLog.Event(kind, "https://example.test/fixture", "GET", FilterEngine.DOCUMENT, code)
        val request = event(DevNetworkLog.Kind.REQUEST)
        val redirect = event(DevNetworkLog.Kind.REDIRECT)
        val success = event(DevNetworkLog.Kind.NAVIGATION_RESPONSE, 200)
        val failure = event(DevNetworkLog.Kind.NAVIGATION_RESPONSE, 404)
        val resourceError = event(DevNetworkLog.Kind.HTTP_ERROR, 500)
        val tlsError = event(DevNetworkLog.Kind.TLS_ERROR, 3)
        val blocked = event(DevNetworkLog.Kind.BLOCKED_FILTER)
        val events = listOf(request, redirect, success, failure, resourceError, tlsError, blocked)

        assertEquals(events, events.filter(DevNetworkLog.Filter.ALL::includes))
        assertEquals(listOf(request), events.filter(DevNetworkLog.Filter.REQUESTS::includes))
        assertEquals(listOf(redirect), events.filter(DevNetworkLog.Filter.REDIRECTS::includes))
        assertEquals(listOf(success, failure, resourceError), events.filter(DevNetworkLog.Filter.RESPONSES::includes))
        assertEquals(listOf(failure, resourceError, tlsError), events.filter(DevNetworkLog.Filter.ERRORS::includes))
        assertEquals(listOf(blocked), events.filter(DevNetworkLog.Filter.BLOCKED::includes))
    }

    @Test fun networkEventsExpireWithTheirWebViewAndStayBounded() {
        val log = DevNetworkLog()
        val old = Any()
        val new = Any()
        log.attach(old)
        for (index in 1..501) {
            assertTrue(log.record(old, DevNetworkLog.Kind.REQUEST, "https://example.test/$index"))
        }
        val full = log.snapshot()
        assertTrue(full.limited)
        assertEquals(500, full.events.size)
        assertEquals("https://example.test/501", full.events.first().url)
        assertEquals("https://example.test/2", full.events.last().url)
        log.clear()
        assertTrue(log.snapshot().events.isEmpty())
        assertFalse(log.snapshot().limited)
        log.detach(old)
        assertFalse(log.record(old, DevNetworkLog.Kind.LOAD_ERROR, "https://example.test/", code = -2))
        log.attach(new)
        assertFalse(log.record(old, DevNetworkLog.Kind.HTTP_ERROR, "https://example.test/", code = 500))
        assertTrue(log.record(new, DevNetworkLog.Kind.NAVIGATION_RESPONSE, "https://example.test/", code = 200))
        log.detach(old)
        assertEquals(200, log.snapshot().events.single().code)
        log.record(new, DevNetworkLog.Kind.REQUEST, "https://example.test/script", method = "POST\nsecret")
        assertNull(log.snapshot().events.first().method)
    }

    @Test fun performanceKeepsBoundedMeasurementsForTheInspectedOrigin() {
        val origin = requireNotNull(WebsiteOrigin.from(BrowserPolicy.webUrl("https://example.test:8443")))
        val slow = JSONObject().put("url", "https://example.test:8443/slow").put("start", 0).put("duration", 80)
            .put("status", 200).put("bytes", 1024).put("protocol", "h2").put("initiator", "fetch")
        val image = JSONObject().put("url", "https://another.test/image.png").put("start", 25).put("duration", 9)
            .put("status", 0).put("bytes", 0).put("protocol", "bogus\u202e")
        val query = JSONObject(slow.toString()).put("url", "https://example.test:8443/slow?key=dummy")
        val user = JSONObject(slow.toString()).put("url", "https://name:secret@example.test/slow")
        val badDuration = JSONObject(slow.toString()).put("duration", "-1")
        val data = JSONObject().put("origin", origin.address).put("navigation", JSONObject().put("load", 120))
            .put("resources", JSONArray(listOf(image, query, user, badDuration, slow)))
        val snapshot = requireNotNull(InspectorPerformance.read(data, origin))
        assertEquals(120L, snapshot.load)
        assertNull(snapshot.firstContentfulPaint)
        assertEquals(listOf("https://example.test:8443/slow", "https://another.test/image.png"), snapshot.resources.map { it.url })
        assertEquals(200, snapshot.resources.first().status)
        assertEquals(1024L, snapshot.resources.first().bytes)
        assertNull(snapshot.resources.last().status)
        assertEquals(0L, snapshot.resources.last().bytes)
        assertEquals("", snapshot.resources.last().protocol)
        assertNull(InspectorPerformance.read(data.put("origin", "https://example.test"), origin))
        data.put("origin", origin.address).put("resources", JSONArray(List(101) { slow }))
        val capped = requireNotNull(InspectorPerformance.read(data, origin))
        assertEquals(100, capped.resources.size)
        assertTrue(capped.limited)
    }

    @Test fun sourceIsOneEscapedSpanPerLine() {
        val html = DevTools.sourceHtml("<p>a & b</p>\n\n<script>x</script>")
        val body = html.substringAfter("<pre>").substringBefore("</pre>")
        assertEquals("<span>&lt;p>a &amp; b&lt;/p></span><span></span><span>&lt;script>x&lt;/script></span>", body)
        assertTrue("counter(line)" in html)
    }

    @Test fun typeNames() {
        assertEquals("image", DevTools.typeName(FilterEngine.IMAGE))
        assertEquals("document", DevTools.typeName(FilterEngine.DOCUMENT))
        assertEquals("–", DevTools.typeName(FilterEngine.UNKNOWN))
    }

    @Test fun elementsDecodeSelectionAndBoundTheTree() {
        val rows = JSONArray()
        for (index in 1..520) rows.put(JSONObject().put("id", index).put("label", "p").put("depth", 100))
        val detail = JSONObject().put("id", 1).put("html", "<p>").put("box", JSONArray(listOf(40, 20, 2, 3)))
            .put("computed", JSONArray(listOf(JSONObject().put("name", "display").put("value", "grid"))))
        val snapshot = ElementSnapshot.read(JSONObject().put("rows", rows).put("detail", detail))
        assertEquals(501, snapshot.rows.size)
        assertEquals(ElementRow(1, "p", 80), snapshot.rows.first())
        assertEquals(listOf(40, 20, 2, 3), snapshot.detail?.box)
        assertEquals(listOf(ElementProperty("display", "grid")), snapshot.detail?.computed)
    }

    @Test fun elementsDecodeMatchedCSSAndItsLimits() {
        val declaration = JSONObject().put("name", "color").put("value", "green").put("important", true)
        val rule = JSONObject().put("selector", "button").put("source", "example.test/site.css")
            .put("declarations", JSONArray(List(25) { declaration }))
        val styles = JSONObject().put("rules", JSONArray(List(25) { rule })).put("limited", true)
        val detail = ElementSnapshot.detail(JSONObject().put("styles", styles))

        assertTrue(detail.styles.limited)
        assertEquals(24, detail.styles.rules.size)
        assertEquals(ElementStyles.Rule("button", "example.test/site.css", List(24) { "color: green !important" }),
            detail.styles.rules.first())
    }

    @Test fun storageAcceptsOnlyNamesAndLimitsEntries() {
        val storage = InspectorStorage.read(JSONObject()
            .put("ticket", "a".repeat(32)).put("origin", "https://example.test:8443")
            .put("local", JSONArray(listOf("theme", "a".repeat(1025), JSONObject().put("value", "not a name"))))
            .put("session", JSONArray(List(101) { "entry" }))
            .put("databases", JSONArray(listOf("a".repeat(1200)))))!!
        assertEquals("https://example.test:8443", storage.origin.address)
        assertEquals(listOf("theme"), storage.local)
        assertEquals(100, storage.session.size)
        assertEquals(listOf("a".repeat(1024)), storage.databases)
        assertTrue(storage.caches.isEmpty())
    }
}
