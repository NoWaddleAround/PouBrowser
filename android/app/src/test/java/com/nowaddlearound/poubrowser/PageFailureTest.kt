package com.nowaddlearound.poubrowser

import android.webkit.WebViewClient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PageFailureTest {
    @Test fun mapsWebViewErrorCodesToReasons() {
        assertEquals(PageFailure.Reason.OFFLINE, PageFailure.reasonForWebViewError(WebViewClient.ERROR_CONNECT))
        assertEquals(PageFailure.Reason.OFFLINE, PageFailure.reasonForWebViewError(WebViewClient.ERROR_IO))
        assertEquals(PageFailure.Reason.OFFLINE, PageFailure.reasonForWebViewError(WebViewClient.ERROR_PROXY_AUTHENTICATION))
        assertEquals(PageFailure.Reason.HOST_NOT_FOUND, PageFailure.reasonForWebViewError(WebViewClient.ERROR_HOST_LOOKUP))
        assertEquals(PageFailure.Reason.TIMEOUT, PageFailure.reasonForWebViewError(WebViewClient.ERROR_TIMEOUT))
        assertEquals(PageFailure.Reason.CERTIFICATE, PageFailure.reasonForWebViewError(WebViewClient.ERROR_FAILED_SSL_HANDSHAKE))
        assertNull(PageFailure.reasonForWebViewError(WebViewClient.ERROR_UNKNOWN))
        assertEquals(PageFailure.Reason.CERTIFICATE, PageFailure.reasonForSsl())
        assertEquals(PageFailure.Reason.CRASHED, PageFailure.reasonForCrash())
    }

    @Test fun retryOnReconnectOnlyForOfflineGetRequests() {
        assertTrue(PageFailure(reason = PageFailure.Reason.OFFLINE, url = "https://example.test/", userMethod = "GET").retryOnReconnect)
        assertTrue(PageFailure(reason = PageFailure.Reason.OFFLINE, url = "https://example.test/", userMethod = "get").retryOnReconnect)
        assertFalse(PageFailure(reason = PageFailure.Reason.OFFLINE, url = "https://example.test/", userMethod = "POST").retryOnReconnect)
        assertFalse(PageFailure(reason = PageFailure.Reason.OFFLINE, url = "https://example.test/", userMethod = null).retryOnReconnect)
        assertFalse(PageFailure(reason = PageFailure.Reason.TIMEOUT, url = "https://example.test/", userMethod = "GET").retryOnReconnect)
        assertFalse(PageFailure(reason = PageFailure.Reason.HOST_NOT_FOUND, url = "https://example.test/", userMethod = "GET").retryOnReconnect)
        assertFalse(PageFailure(reason = PageFailure.Reason.CERTIFICATE, url = "https://example.test/", userMethod = "GET").retryOnReconnect)
        assertFalse(PageFailure(reason = PageFailure.Reason.CRASHED, url = "https://example.test/", userMethod = "GET").retryOnReconnect)
    }

    @Test fun defaultIdsAreUniqueAndFlagsDefaultSafely() {
        val first = PageFailure(reason = PageFailure.Reason.OFFLINE, url = "https://example.test/")
        val second = PageFailure(reason = PageFailure.Reason.OFFLINE, url = "https://example.test/")
        assertNotEquals(first.id, second.id)
        assertFalse(first.replacesCommittedPage)
        assertNull(first.userMethod)
    }
}
