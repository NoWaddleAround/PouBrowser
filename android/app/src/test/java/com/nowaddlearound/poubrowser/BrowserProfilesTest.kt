package com.nowaddlearound.poubrowser

import java.util.UUID
import org.junit.Assert.*
import org.junit.Test

class BrowserProfilesTest {
    private val id = UUID.fromString("c6f34298-659d-4c85-9721-bf86634222e8")

    @Test fun defaultKeepsExistingStoresAndNamedProfilesUseStableSeparateKeys() {
        val standard = BrowserProfile.Default
        val work = BrowserProfile(id, "Work")
        val other = BrowserProfile(UUID.randomUUID(), "Other")
        assertEquals("browser", standard.storageName("browser"))
        assertEquals("icons", standard.dataPath("icons"))
        assertNull(standard.webViewName)
        assertEquals("profile-$id", work.webViewName)
        assertEquals("browser.profile-$id", work.storageName("browser"))
        assertEquals("profiles/$id/icons", work.dataPath("icons"))
        assertNotEquals(work.storageName("sync"), other.storageName("sync"))
    }

    @Test fun catalogRestoresOnlyKnownProfilesAndPreservesValidEntries() {
        val work = BrowserProfile(id, "Work")
        val stored = BrowserProfiles.encode(listOf(work))
        val profiles = BrowserProfiles.decode(stored.dropLast(1) + ",null,{\"id\":\"invalid\",\"name\":\"Bad\"}]")
        assertEquals(listOf(work), profiles)
        assertEquals(work, BrowserProfiles.selection(id.toString(), profiles))
        assertNull(BrowserProfiles.selection(UUID.randomUUID().toString(), profiles))
        assertNull(BrowserProfiles.selection(id.toString(), BrowserProfiles.decode("invalid catalog")))
        assertEquals(BrowserProfile.Default, BrowserProfiles.selection(null, profiles))
        assertNull(BrowserProfiles.availableName(" work ", profiles))
        assertNull(BrowserProfiles.availableName("Default Profile", profiles))
        assertNull(BrowserProfiles.availableName("new\nline", profiles))
        assertEquals("Personal", BrowserProfiles.availableName(" Personal ", profiles))
    }
}
