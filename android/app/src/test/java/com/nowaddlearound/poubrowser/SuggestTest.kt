package com.nowaddlearound.poubrowser

import org.junit.Assert.assertEquals
import org.junit.Test

class SuggestTest {
    @Test fun privateAddressSuggestionsExcludeProfileBookmarksAndHistory() {
        val saved = Page("https://saved.example/", "Fixture saved", 1)
        val visited = Page("https://visited.example/", "Fixture visited", 2, visits = 4)
        val bookmarks = listOf(saved)
        val history = listOf(visited)

        assertEquals(listOf(saved, visited), suggest("Fixture", bookmarks, history, isPrivate = false))
        assertEquals(emptyList<Page>(), suggest("Fixture", bookmarks, history, isPrivate = true))
        assertEquals(listOf(saved, visited), suggest("Fixture", bookmarks, history, isPrivate = false))
    }

    @Test fun bookmarksFirstThenHistoryByVisitsThenRecency() {
        val bookmarks = listOf(Page("https://www.example.org/", "Kept", 5))
        val history = listOf(
            Page("https://example.com/new", "Example new", 30, visits = 1),
            Page("https://example.com/", "Example", 10, visits = 4),
            Page("https://example.com/old", "Example old", 20, visits = 1),
            Page("https://www.example.org/", "Kept", 40, visits = 9),
            Page("https://wikipedia.org/", "Wikipedia", 50, visits = 7),
        )
        assertEquals(
            listOf("https://www.example.org/", "https://example.com/", "https://example.com/new", "https://example.com/old"),
            suggest("EXA", bookmarks, history, isPrivate = false).map { it.url },
        )
        assertEquals(listOf("https://wikipedia.org/"), suggest("www.wiki", bookmarks, history, isPrivate = false).map { it.url })
        assertEquals(listOf("https://wikipedia.org/"), suggest("pedia", emptyList(), history, isPrivate = false).map { it.url })
        assertEquals(emptyList<Page>(), suggest("  ", bookmarks, history, isPrivate = false))
        val matches = List(9) { Page("https://e$it.com/", "", it.toLong()) }
        assertEquals(6, suggest("e", emptyList(), matches, isPrivate = false).size)
    }
}
