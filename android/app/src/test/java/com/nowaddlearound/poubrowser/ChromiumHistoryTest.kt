package com.nowaddlearound.poubrowser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ChromiumHistoryTest {
    private val lastVisit = 13_348_540_800_000_000L
    private val jan2024 = 1_704_067_200_000L

    @Test fun keepsNewestDistinctAllowedPagesAndChromiumVisitData() {
        val title = "A".repeat(300) + " 👩‍💻"
        val excluded = (1..5100).asSequence().map {
            ChromiumHistory.Row("https://excluded.example/$it", "Filtered", 1, lastVisit + 1000)
        }
        val candidates = excluded + sequenceOf(
            ChromiumHistory.Row("https://example.org/article#section", title, 7, lastVisit),
            ChromiumHistory.Row("https://example.org/article", "Duplicate", 33, lastVisit - 1000),
            ChromiumHistory.Row("file:///local", "Local", 1, lastVisit),
            ChromiumHistory.Row("https://user:secret@example.net/", "Credentials", 1, lastVisit),
            ChromiumHistory.Row("https://@example.net/", "Empty credentials", 1, lastVisit),
            ChromiumHistory.Row("https://future.example/", "Future", 1, Long.MAX_VALUE),
        )
        val pages = ChromiumHistory.pages(candidates, jan2024 + 5000) { it.host != "excluded.example" }
        assertEquals(listOf(Page("https://example.org/article", title, jan2024, 7)), pages)
    }

    @Test fun mergesWithoutReplacingCurrentVisitDataAndKeepsTheNewestThousand() {
        val existing = Page("https://example.org/article", "Current", jan2024 + 1, 2)
        val duplicate = Page("https://example.org/article#section", "Duplicate", jan2024 + 2, 33)
        val imported = (1..1000).map { Page("https://archive.example/$it", "Page $it", jan2024 - it, 1) }
        val merged = mergeHistory(listOf(existing), imported + duplicate)
        assertEquals(1000, merged.size)
        assertEquals(existing, merged.first())
        assertEquals(imported[998], merged.last())
        assertEquals(merged, mergeHistory(merged, imported + duplicate))
    }

    @Test fun acceptsChromiumTablesAndRejectsOtherSchemaExpressions() {
        val schema = """CREATE TABLE "urls"(id INTEGER PRIMARY KEY AUTOINCREMENT,url LONGVARCHAR,title LONGVARCHAR,
            visit_count INTEGER DEFAULT 0 NOT NULL,typed_count INTEGER DEFAULT 0 NOT NULL,
            last_visit_time INTEGER NOT NULL,hidden INTEGER DEFAULT 0 NOT NULL)"""
        assertTrue(ChromiumHistory.isHistoryTable(schema))
        assertFalse(ChromiumHistory.isHistoryTable(schema.replace("title LONGVARCHAR", "title LONGVARCHAR AS (url)")))
        assertFalse(ChromiumHistory.isHistoryTable("CREATE VIEW urls AS SELECT 1"))
    }
}
