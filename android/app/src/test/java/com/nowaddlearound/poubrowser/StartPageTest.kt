package com.nowaddlearound.poubrowser

import org.junit.Assert.assertEquals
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
}
