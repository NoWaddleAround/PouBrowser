package com.nowaddlearound.poubrowser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TrackingProtectionTest {
    @Test fun storedValuesRoundTripAndUnknownDefaultsToBalanced() {
        for (mode in TrackingProtection.entries) {
            assertEquals(mode, TrackingProtection.fromStored(mode.stored))
            assertTrue(mode.label().isNotBlank())
            assertTrue(mode.summary().isNotBlank())
        }
        assertEquals(TrackingProtection.BALANCED, TrackingProtection.fromStored(null))
        assertEquals(TrackingProtection.BALANCED, TrackingProtection.fromStored("unknown"))
    }

    @Test fun rulesMatchProtectionLevels() {
        assertEquals(
            TrackingProtection.Rules(lists = false, cookies = false, scripts = false),
            TrackingProtection.SYSTEM.rules(),
        )
        assertEquals(
            TrackingProtection.Rules(lists = true, cookies = false, scripts = false),
            TrackingProtection.BASIC.rules(),
        )
        assertEquals(
            TrackingProtection.Rules(lists = true, cookies = true, scripts = false),
            TrackingProtection.BALANCED.rules(),
        )
        assertEquals(
            TrackingProtection.Rules(lists = true, cookies = true, scripts = true),
            TrackingProtection.STRICT.rules(),
        )
    }

    @Test fun privatePopupUnfilteredAndCookieExceptionsApplyCorrectly() {
        // Private tabs always enable lists (unless siteUnfiltered) and always block third-party cookies.
        assertEquals(
            TrackingProtection.Rules(lists = true, cookies = true, scripts = false),
            TrackingProtection.SYSTEM.rules(isPrivate = true, permitsThirdPartyCookies = true),
        )
        assertEquals(
            TrackingProtection.Rules(lists = false, cookies = true, scripts = false),
            TrackingProtection.STRICT.rules(isPrivate = true, siteUnfiltered = true, permitsThirdPartyCookies = true),
        )
        // Strict disables third-party script blocking in popups and on unfiltered sites.
        assertFalse(TrackingProtection.STRICT.rules(isPopup = true).scripts)
        assertFalse(TrackingProtection.STRICT.rules(siteUnfiltered = true).scripts)
        // Per-site third-party cookie exception works in regular tabs for balanced & strict.
        assertFalse(TrackingProtection.BALANCED.rules(permitsThirdPartyCookies = true).cookies)
        assertFalse(TrackingProtection.STRICT.rules(permitsThirdPartyCookies = true).cookies)
    }
}
