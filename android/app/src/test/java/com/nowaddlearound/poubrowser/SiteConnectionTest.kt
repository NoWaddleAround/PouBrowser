package com.nowaddlearound.poubrowser

import org.junit.Assert.*
import org.junit.Test

class SiteConnectionTest {
    @Test fun originIdentifiesProtocolAndPortWithoutPathsOrSecrets() {
        fun origin(raw: String) = WebsiteOrigin.from(BrowserPolicy.webUrl(raw))
        val standard = origin("https://Bücher.example:443/a?secret=hidden#anchor")!!
        assertEquals("https://xn--bcher-kva.example", standard.address)
        assertEquals(standard, origin("https://XN--BCHER-KVA.EXAMPLE/"))
        assertEquals("http://[::1]:8090", origin("http://[::1]:8090/a")?.address)
        assertNull(origin("https://user:pass@example.com/"))
        val differentPort = origin("https://xn--bcher-kva.example:8443/")!!
        assertTrue(standard.isCurrentDocument(standard, standard, loading = false))
        assertFalse(standard.isCurrentDocument(differentPort, standard, loading = false))
        assertFalse(standard.isCurrentDocument(standard, differentPort, loading = false))
        assertFalse(standard.isCurrentDocument(standard, standard, loading = true))
    }

    @Test fun certificateLabelsRemoveDisplayControls() {
        assertEquals("ABCDEF", WebsiteOrigin.certificateLabel("A\u202eBC\nDEF"))
    }

    @Test fun onlyAnExactPendingMainUrlCanReceiveAnUnscopedCertificateError() {
        val requested = BrowserPolicy.webUrl("https://example.com:8443/page?category=abc#start")
        fun failure(raw: String, committed: Boolean = false) =
            WebsiteOrigin.forPendingCertificateError(BrowserPolicy.webUrl(raw), requested, committed)
        assertEquals("https://example.com:8443", failure("https://example.com:8443/page?category=abc")?.address)
        assertNull(failure("https://example.com:8443/page?category=abc", committed = true))
        assertNull(failure("https://example.com:8443/other"))
        assertNull(failure("https://example.com:8443/page?category=other"))
        assertNull(failure("https://example.com/page?category=abc"))
    }
}
