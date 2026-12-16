package com.nowaddlearound.poubrowser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class SiteIconCacheTest {
    @get:Rule val temp = TemporaryFolder()

    @Test fun originNormalizesSchemeHostAndPort() {
        val cache = SiteIconCache(temp.newFolder("origins"))
        assertEquals("https://example.com:443", cache.origin("https://Example.COM/path?a=1#frag"))
        assertEquals("http://example.com:80", cache.origin("http://EXAMPLE.com/page"))
        assertEquals("https://example.com:8443", cache.origin("https://example.com:8443/x"))
        assertNull(cache.origin(null))
        assertNull(cache.origin("file:///tmp/a.png"))
        assertNull(cache.origin("javascript:alert(1)"))
    }

    @Test fun darkPixelsLuminanceThresholdAndAlphaFilter() {
        val cache = SiteIconCache(temp.newFolder("dark"))
        val opaqueBlack = IntArray(16 * 16) { 0xFF000000.toInt() }
        val opaqueWhite = IntArray(16 * 16) { 0xFFFFFFFF.toInt() }
        val transparentBlack = IntArray(16 * 16) { 0x40000000 } // alpha 64 <= 128 -> ignored
        val darkBlue = IntArray(16 * 16) { 0xFF0000AA.toInt() } // lum = 0.0722 * (170/255) = 0.048 < 0.22
        val brightGreen = IntArray(16 * 16) { 0xFF00CC00.toInt() } // lum = 0.7152 * 0.8 = 0.572 >= 0.22

        assertTrue(cache.isDarkPixels(opaqueBlack))
        assertFalse(cache.isDarkPixels(opaqueWhite))
        assertFalse(cache.isDarkPixels(transparentBlack))
        assertTrue(cache.isDarkPixels(darkBlue))
        assertFalse(cache.isDarkPixels(brightGreen))
    }

    @Test fun persistsToDiskEnforcesCapsAndSupportsRemoval() {
        val dir = temp.newFolder("store")
        val cache = SiteIconCache(dir)
        val smallPng = byteArrayOf(1, 2, 3, 4)

        assertTrue(cache.putPng("https://a.example/one", smallPng, timeMs = 1000L))
        assertTrue(cache.putPng("https://sub.b.example/two", smallPng, timeMs = 2000L))
        assertTrue(cache.putPng("https://c.example/three", smallPng, timeMs = 3000L))
        assertFalse(cache.putPng("https://big.example/", ByteArray(20_001) { 1 }))
        assertFalse(cache.putPng("https://empty.example/", ByteArray(0)))
        cache.awaitPendingWrites()

        // Reload from disk in a fresh instance
        val reloaded = SiteIconCache(dir)
        assertEquals(3, reloaded.size())
        assertTrue(reloaded.containsOrigin("https://a.example/other-path"))
        assertTrue(reloaded.containsOrigin("https://sub.b.example/"))

        reloaded.removeOrigin("https://a.example/x")
        assertFalse(reloaded.containsOrigin("https://a.example/"))

        reloaded.removeSite("b.example")
        assertFalse(reloaded.containsOrigin("https://sub.b.example/"))
        assertTrue(reloaded.containsOrigin("https://c.example/"))

        reloaded.clearSince(2500L)
        assertEquals(0, reloaded.size())

        reloaded.putPng("https://d.example/", smallPng, timeMs = 4000L)
        reloaded.clearAll()
        reloaded.awaitPendingWrites()
        assertEquals(0, SiteIconCache(dir).size())
    }

    @Test fun evictsOldestWhenExceeding256Entries() {
        val cache = SiteIconCache(temp.newFolder("lru"))
        val png = byteArrayOf(9, 8, 7)
        for (i in 0 until 260) {
            assertTrue(cache.putPng("https://site$i.example/", png, timeMs = i.toLong()))
        }
        assertEquals(256, cache.size())
        assertFalse(cache.containsOrigin("https://site0.example/"))
        assertFalse(cache.containsOrigin("https://site3.example/"))
        assertTrue(cache.containsOrigin("https://site4.example/"))
        assertTrue(cache.containsOrigin("https://site259.example/"))
    }
}
