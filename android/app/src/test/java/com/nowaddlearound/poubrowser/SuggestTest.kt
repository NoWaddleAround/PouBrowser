package com.nowaddlearound.poubrowser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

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

    @get:Rule val temp = TemporaryFolder()

    @Test fun suggestEntriesSupportsFilterPrefixesAndBarePrefix() {
        val tab = Page("https://tabs.example/", "Open Tab", 100L)
        val bookmark = Page("https://book.example/", "Saved Book", 200L)
        val hist = Page("https://hist.example/", "History Page", 300L, visits = 5)

        val bareTabs = suggestEntries("%", listOf(bookmark), listOf(hist), listOf(tab), nowMs = 1000L)
        assertEquals(listOf("https://tabs.example/"), bareTabs.map { it.page.url })
        assertTrue(bareTabs.single().isOpenTab)

        val bareTabsSpace = suggestEntries("% ", listOf(bookmark), listOf(hist), listOf(tab), nowMs = 1000L)
        assertEquals(listOf("https://tabs.example/"), bareTabsSpace.map { it.page.url })

        val bareBookmarks = suggestEntries("* ", listOf(bookmark), listOf(hist), listOf(tab), nowMs = 1000L)
        assertEquals(listOf("https://book.example/"), bareBookmarks.map { it.page.url })
        assertTrue(bareBookmarks.single().isBookmarked)

        val bareHistory = suggestEntries("^ ", listOf(bookmark), listOf(hist), listOf(tab), nowMs = 1000L)
        assertEquals(listOf("https://hist.example/"), bareHistory.map { it.page.url })

        val filteredTabs = suggestEntries("% open", listOf(bookmark), listOf(hist), listOf(tab), nowMs = 1000L)
        assertEquals(listOf("https://tabs.example/"), filteredTabs.map { it.page.url })
    }

    @Test fun suggestEntriesRanksByRelevanceFrecencyAdaptiveAndMarksOpenTabs() {
        val dayMs = 86_400_000L
        val now = 20_000L * dayMs
        val exact = Page("https://news.example/", "Daily", now - 10 * dayMs, visits = 1)
        val urlPrefix = Page("https://news.example.org/world", "World", now, visits = 20)
        val titlePrefix = Page("https://other.example/", "News.example digest", now, visits = 50)
        val contains = Page("https://archive.example/news.example", "Archive", now, visits = 100)

        val ranked = suggestEntries(
            query = "news.example",
            bookmarks = listOf(urlPrefix),
            history = listOf(contains, titlePrefix, urlPrefix, exact),
            openTabs = listOf(exact),
            nowMs = now,
        )
        assertEquals(
            listOf(exact.url, urlPrefix.url, titlePrefix.url, contains.url),
            ranked.map { it.page.url },
        )
        assertTrue(ranked[0].isOpenTab)
        assertFalse(ranked[0].isBookmarked)
        assertFalse(ranked[1].isOpenTab)
        assertTrue(ranked[1].isBookmarked)

        // Frecency: 10 visits 60 days ago (10 * 0.25 = 2.5) loses to 4 visits today (4.0)
        val stale = Page("https://blog.example/old", "Blog", now - 60 * dayMs, visits = 10)
        val fresh = Page("https://blog.example/new", "Blog", now, visits = 4)
        val frecencyRanked = suggestEntries("blog.example", emptyList(), listOf(stale, fresh), emptyList(), nowMs = now)
        assertEquals(listOf(fresh.url, stale.url), frecencyRanked.map { it.page.url })

        // Adaptive input history overrides frecency within the same relevance tier
        val store = InputHistoryStore(File(temp.root, "input-history.json"))
        store.record("blog.example", stale.url, nowMs = now)
        val adaptiveRanked = suggestEntries(
            "blog.example",
            emptyList(),
            listOf(stale, fresh),
            emptyList(),
            nowMs = now,
            adaptiveScore = store::score,
        )
        assertEquals(listOf(stale.url, fresh.url), adaptiveRanked.map { it.page.url })
    }

    @Test fun inputHistoryStoreDecaysPrunesCapsAndPersists() {
        val dayMs = 86_400_000L
        val file = File(temp.root, "ih.json")
        val store = InputHistoryStore(file)
        val day1000 = 1000L * dayMs

        // Short prefix (< 2 chars) ignored
        store.record("g", "https://github.com/", day1000)
        assertEquals(0, store.prefixCount())

        // Exact prefix gets 2x boost, shorter prefix gets 1x boost
        store.record("git", "https://github.com/", day1000)
        assertEquals(2.0, store.score("git", "https://github.com/", 1000), 1e-6)
        assertEquals(1.0, store.score("gi", "https://github.com/", 1000), 1e-6)

        // After 100 days: 1.0 * 0.975^100 = 0.0795 < 0.1 -> pruned to 0
        assertEquals(0.0, store.score("git", "https://github.com/", 1100), 1e-6)

        // Max 5 URLs per prefix
        for (i in 1..7) store.record("docs", "https://docs$i.example/", day1000)
        assertEquals(5, store.urlCountFor("docs"))

        // Persisted to disk
        val reloaded = InputHistoryStore(file)
        assertEquals(2.0, reloaded.score("git", "https://github.com/", 1000), 1e-6)

        // Prune removes matching URL
        reloaded.prune { it == "https://github.com/" }
        assertEquals(0.0, reloaded.score("git", "https://github.com/", 1000), 1e-6)
    }

    @Test fun addressCompletionExcludesQueriesFragmentsAndSignInPaths() {
        val entries = listOf(
            Page("https://example.com/login", "Login", 1L),
            Page("https://example.com/oauth/authorize", "Auth", 2L),
            Page("https://example.com/search?q=hi", "Search", 3L),
            Page("https://example.com/docs#top", "Docs", 4L),
            Page("https://www.example.com/Docs/Guide", "Guide", 5L),
        )
        assertEquals(
            "Exa" + "mple.com/Docs/Guide" to "https://www.example.com/Docs/Guide",
            addressCompletion("Exa", entries),
        )
        // Path portion is case-sensitive
        assertNull(addressCompletion("example.com/docs/", entries))
        assertEquals(
            "example.com/Docs/Guide" to "https://www.example.com/Docs/Guide",
            addressCompletion("example.com/Docs/", entries),
        )
    }

    @Test fun matchesLibrarySearchChecksUrlTitleBareAndFolder() {
        val page = Page("https://www.kotlinlang.org/docs", "Kotlin Docs", 1L, folder = listOf("Dev", "Languages"))
        assertTrue(page.matchesLibrarySearch("kotlinlang"))
        assertTrue(page.matchesLibrarySearch("https://www.kotlinlang"))
        assertTrue(page.matchesLibrarySearch("docs"))
        assertTrue(page.matchesLibrarySearch("languages"))
        assertFalse(page.matchesLibrarySearch("rust"))
    }
}
