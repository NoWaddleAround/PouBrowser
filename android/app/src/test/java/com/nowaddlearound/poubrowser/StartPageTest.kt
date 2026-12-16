package com.nowaddlearound.poubrowser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class StartPageTest {
    @Test fun tilesUseBookmarksOrVisitRankAndStayHiddenInPrivateTabs() {
        val bookmarks = listOf(Page("https://saved.example/", "Saved", 1))
        val recent = Page("https://recent.example/", "Recent", 3, visits = 1)
        val frequent = Page("https://frequent.example/", "Frequent", 2, visits = 4)
        val history = listOf(recent, frequent)

        assertEquals(bookmarks, startPageTiles(bookmarks, history, showShortcuts = true, isPrivate = false))
        assertEquals(listOf(frequent, recent), startPageTiles(emptyList(), history, showShortcuts = true, isPrivate = false))
        assertEquals(emptyList<Page>(), startPageTiles(bookmarks, history, showShortcuts = false, isPrivate = false))
        assertEquals(emptyList<Page>(), startPageTiles(bookmarks, history, showShortcuts = true, isPrivate = true))
        assertEquals(emptyList<Page>(), startPageTiles(emptyList(), history, showShortcuts = true, isPrivate = true))
        assertEquals(bookmarks, startPageTiles(bookmarks, history, showShortcuts = true, isPrivate = false))
    }

    @Test fun effectiveShortcutsPreferCustomQuickLinksThenBookmarksThenHistory() {
        val saved = Page("https://saved.example/", "Saved", 1L)
        val frequent = Page("https://frequent.example/", "Frequent", 2L, visits = 5)
        val recent = Page("https://recent.example/", "Recent", 3L, visits = 1)
        val custom = listOf(QuickLink(Page("https://custom.example/", "Custom", 4L), fromHistory = false))

        assertEquals(custom, effectiveStartPageShortcuts(custom, listOf(saved), listOf(recent, frequent)))
        assertEquals(emptyList<QuickLink>(), effectiveStartPageShortcuts(emptyList(), listOf(saved), listOf(recent)))

        val fromBookmarks = effectiveStartPageShortcuts(null, listOf(saved), listOf(recent, frequent))
        assertEquals(listOf(saved), fromBookmarks.map { it.page })
        assertFalse(fromBookmarks.single().fromHistory)

        val fromHistory = effectiveStartPageShortcuts(null, emptyList(), listOf(recent, frequent))
        assertEquals(listOf(frequent, recent), fromHistory.map { it.page })
        assertTrue(fromHistory.all { it.fromHistory })
    }

    @Test fun normalizeQuickLinkUrlAcceptsHostsAndRejectsSearches() {
        assertEquals("https://example.com/", normalizeQuickLinkUrl("example.com")?.toString())
        assertEquals("http://localhost:8080/", normalizeQuickLinkUrl("localhost:8080")?.toString())
        assertEquals("https://ruhe.example/path", normalizeQuickLinkUrl("https://ruhe.example/path")?.toString())
        assertNull(normalizeQuickLinkUrl("hello world"))
        assertNull(normalizeQuickLinkUrl("javascript:alert(1)"))
        assertNull(normalizeQuickLinkUrl("   "))
    }
}
