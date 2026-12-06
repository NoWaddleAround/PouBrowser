package com.nowaddlearound.poubrowser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class BookmarkFileTest {
    @Test fun emptyFoldersSurviveAnHtmlRoundTrip() {
        val source = BookmarkFile.readHtml("<DL><DT><H3>Saved</H3><DL><DT><H3>Empty &amp; ready</H3><DL></DL></DL></DL>")
        assertEquals(emptyList<Page>(), source.pages)
        assertEquals(listOf(listOf("Saved"), listOf("Saved", "Empty & ready")), source.folders)
        assertEquals(source, BookmarkFile.readHtml(BookmarkFile.write(source.pages, source.folders)))
    }

    @Test fun readsChromeExportWithFolders() {
        val html = """
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <DL><p>
                <DT><H3 ADD_DATE="1700000000">Bookmarks bar</H3>
                <DL><p>
                    <DT><A HREF="https://example.com/a?x=1&amp;y=2" ADD_DATE="1700000001" ICON="data:image/png;base64,AAA">Tom &amp; Jerry</A>
                    <DT><H3>Nest&#101;&#x64;</H3>
                    <DL><p>
                        <DT><a add_date="5" href="http://news.example.org/">News <b>today</b></a>
                    </DL><p>
                </DL><p>
                <DT><A HREF="javascript:alert(1)">Bookmarklet</A>
                <DT><A HREF="https://example.com/a?x=1&amp;y=2">Duplicate</A>
            </DL><p>
        """.trimIndent()
        assertEquals(listOf(
            Page("https://example.com/a?x=1&y=2", "Tom & Jerry", 1_700_000_001_000, folder = listOf("Bookmarks bar")),
            Page("http://news.example.org/", "News today", 5_000, folder = listOf("Bookmarks bar", "Nested")),
        ), BookmarkFile.readHtml(html).pages)
    }

    @Test fun exportReadsBackTheSame() {
        val pages = listOf(
            Page("https://example.com/?q=\"a\"&b=<c>", "A \"quoted\" <title> & more", 1_234_000, folder = listOf("Work & Home", "Links")),
            Page("https://example.org/", "", 0),
        )
        val html = BookmarkFile.write(pages)
        assert(html.startsWith("<!DOCTYPE NETSCAPE-Bookmark-file-1>"))
        assertEquals(listOf(Page("https://example.org/", "https://example.org/", 0), pages[0]), BookmarkFile.readHtml(html).pages)
    }

    @Test fun readsChromiumProfileFolderPaths() {
        val text = """{"roots":{"bookmark_bar":{"name":"Bookmarks bar","children":[
            {"name":"Work","children":[
                {"type":"url","name":"Example","url":"https://example.org/","date_added":"11644473605000000"},
                {"type":"url","url":"file:///tmp/local"},
                {"type":"folder","name":"Empty","children":[]}
            ]}
        ]}}}"""
        val collection = BookmarkFile.parseChromium(text)
        assertEquals(listOf(Page("https://example.org/", "Example", 5000, folder = listOf("Bookmarks bar", "Work"))), collection.pages)
        assertEquals(listOf("Empty"), collection.children(listOf("Bookmarks bar", "Work")))
    }

    @Test fun folderActionsMoveTheWholeSubtreeAndPreserveUnrelatedFolders() {
        val page = Page("https://example.org/", "Example", 42, folder = listOf("Work", "References"))
        val source = BookmarkCollection.withFolders(listOf(page)).createFolder(emptyList(), "Personal")!!
        assertNull(source.createFolder(emptyList(), " Personal "))
        assertNull(source.createFolder(listOf("Missing"), "Orphan"))
        assertNull(source.moveFolder(listOf("Work"), listOf("Work", "References"), "Loop"))
        val moved = source.moveFolder(listOf("Work"), listOf("Personal"), "Projects")!!
        assertEquals(listOf("Personal", "Projects", "References"), moved.pages.single().folder)
        assertEquals(listOf("Projects"), moved.children(listOf("Personal")))
        val deleted = moved.deleteFolder(listOf("Personal", "Projects"))!!
        assertEquals(emptyList<Page>(), deleted.pages)
        assertEquals(listOf(listOf("Personal")), deleted.folders)
    }

    @Test fun folderNamesStayCanonicalAtTheLengthLimitAndAcrossUnicodeForms() {
        val name = "x".repeat(119)
        val first = BookmarkCollection.withFolders().createFolder(emptyList(), "$name z")!!
        assertEquals(listOf(name), first.children(emptyList()))
        assertNull(first.createFolder(emptyList(), name))
        val unicode = first.createFolder(emptyList(), "Cafe\u0301")!!
        assertNull(unicode.createFolder(emptyList(), "Café"))
    }
}
