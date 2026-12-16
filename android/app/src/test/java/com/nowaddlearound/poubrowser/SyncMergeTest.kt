package com.nowaddlearound.poubrowser

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class SyncMergeTest {
    @Test fun sharedTabFilesValidateNamesUrlsPrivacyAndBounds() {
        val name = "PouBrowser-Tabs-a19c4f23-d128-4c9f-b917-b26e26f191fe.json"
        assertEquals("a19c4f23-d128-4c9f-b917-b26e26f191fe", SharedTabFile.deviceId(name).toString())
        assertNull(SharedTabFile.deviceId("../$name"))
        val wire = """{"format":1,"tabs":["https://example.com/guide?token=secret#details","https://example.com/guide","http://example.org/"]}"""
        val urls = SharedTabFile.decode(wire)
        assertEquals(listOf("https://example.com/guide", "http://example.org/"), urls.map { it.toString() })
        assertEquals(urls, SharedTabFile.decode(SharedTabFile.encode(urls)))
        for (value in listOf("javascript:alert(1)", "file:///tmp/file", "https://@example.com/", "https://user@example.com/",
            "https://example.com/\u202eabc", "https://example.com/" + "a".repeat(2048))) {
            assertNull(value, SharedTabFile.address(value))
        }
        for (value in listOf("""{"format":2,"tabs":[]}""", """{"format":true,"tabs":[]}""",
            """{"format":1,"tabs":[4]}""", """{"format":1,"tabs":["file:///tmp/file"]}""")) {
            assertThrows(IllegalArgumentException::class.java) { SharedTabFile.decode(value) }
        }
        val many = (1..105).map { SharedTabFile.address("https://example.org/$it")!! }
        assertEquals(100, SharedTabFile.decode(SharedTabFile.encode(many)).size)
    }

    @Test fun sharedTabSnapshotReturnsNullWithoutValidWebUrlsAndSanitizesOtherwise() {
        assertNull(SharedTabFile.snapshot(emptyList()))
        assertNull(SharedTabFile.snapshot(listOf("javascript:alert(1)", "file:///etc/passwd", "https://user@example.com/")))
        val bytes = SharedTabFile.snapshot(listOf(
            "https://example.com/a?secret=1#top",
            "https://example.com/a",
            "javascript:void(0)",
            "http://example.org/b",
        ))
        assertTrue(bytes != null)
        assertEquals(
            listOf("https://example.com/a", "http://example.org/b"),
            SharedTabFile.decode(String(bytes!!, Charsets.UTF_8)).map { it.toString() },
        )
    }

    private val passwords = """{"updated":1700000000000,"data":"c2VjcmV0","salt":"c2FsdA=="}"""
    private val originPasswords = """{"updated":1700000000100,"data":"b3JpZ2lu","salt":"c2FsdA=="}"""
    private val file = """{"format":1,"parts":{
        "bookmarks":{"updated":1764000000000,"data":[{"url":"https://a.com/","title":"A","date":1}]},
        "blockedSites":{"updated":1764000000000,"data":["bad.com"]},
        "passwords":$passwords,
        "originPasswords":$originPasswords}}"""

    private fun local(stamp: Double = 0.0, vararg sites: String) = SyncMerge.Local(stamp, JSONArray(sites.toList()))
    private fun none() = SyncMerge.parts.associateWith { local() }

    @Test fun firstSyncJoinsBothSidesAndKeepsUnknownParts() {
        val mine = none() + mapOf(
            "bookmarks" to SyncMerge.Local(0.0, SyncMerge.bookmarksJson(listOf(Page("https://a.com/#chapter", "old A", 5), Page("https://b.com/", "B", 6)))),
            "blockedSites" to local(0.0, "evil.com"),
        )
        val result = SyncMerge.merge(file, mine, 2e12)
        assertEquals(listOf("bookmarks", "blockedSites"), result.took)
        assertEquals(listOf("https://a.com/", "https://b.com/"), SyncMerge.bookmarks(result.apply.getValue("bookmarks")).map { it.url })
        assertEquals("A", SyncMerge.bookmarks(result.apply.getValue("bookmarks"))[0].title)
        assertEquals(listOf("bad.com", "evil.com"), SyncMerge.sites(result.apply.getValue("blockedSites")))
        assertEquals(2e12, result.stamps.getValue("bookmarks"), 0.0)
        val parts = JSONObject(result.file!!).getJSONObject("parts")
        assertEquals(2000000000000L, parts.getJSONObject("blockedSites").get("updated"))
        assertEquals(2, parts.getJSONObject("bookmarks").getJSONArray("data").length())
        assertEquals(JSONObject(passwords).toString(), parts.getJSONObject("passwords").toString())
        assertEquals(JSONObject(originPasswords).toString(), parts.getJSONObject("originPasswords").toString())
        assertTrue(!parts.has("unfilteredSites"))   // empty and never changed: not written
    }

    @Test fun newerRemoteReplacesWithoutWriting() {
        val result = SyncMerge.merge(file, none() + mapOf("bookmarks" to SyncMerge.Local(1.0, JSONArray()), "blockedSites" to local(5.0, "x.com")), 2e12)
        assertEquals(listOf("bad.com"), SyncMerge.sites(result.apply.getValue("blockedSites")))
        assertEquals(1764000000000.0, result.stamps.getValue("blockedSites"), 0.0)
        assertNull(result.file)
    }

    @Test fun firstSyncPublishesTheUnionEvenWhenTheRemoteClockIsAhead() {
        val mine = mapOf("blockedSites" to local(0.0, "local.example"))
        val result = SyncMerge.merge(file, mine, 1_000.0)
        val remote = 1764000000000.0
        val published = JSONObject(result.file!!).getJSONObject("parts").getJSONObject("blockedSites").getDouble("updated")
        assertTrue(published > remote)
        val next = SyncMerge.merge(result.file, mapOf("blockedSites" to local(remote, "bad.com")), 1_001.0)
        assertEquals(listOf("bad.com", "local.example"), SyncMerge.sites(next.apply.getValue("blockedSites")))
    }

    @Test fun bookmarksSyncWithFoldersBesideLegacyBookmarks() {
        val root = Page("https://root.example/", "Root", 100)
        val nested = Page("https://nested.example/#chapter", "Nested", 101,
            folder = listOf("a".repeat(119) + "📚", "News"))
        val result = SyncMerge.merge(file, mapOf("bookmarks" to SyncMerge.Local(2e12, SyncMerge.bookmarksJson(listOf(root, nested)))), 2e12)
        val received = SyncMerge.merge(result.file, mapOf("bookmarks" to SyncMerge.Local(1.0, JSONArray())), 2e12)
        assertEquals(listOf(root, nested), SyncMerge.bookmarks(received.apply.getValue("bookmarks")))
    }

    @Test fun emptyFoldersSyncWithoutBookmarksAndCanBeDeleted() {
        val paths = listOf(listOf("Reading"), listOf("Reading", "Queue"))
        val published = SyncMerge.merge(null, mapOf("bookmarks" to SyncMerge.Local(0.0, JSONArray(), paths)), 100.0)
        val incoming = SyncMerge.merge(published.file, mapOf("bookmarks" to SyncMerge.Local(1.0, JSONArray())), 101.0)
        assertEquals(paths, incoming.bookmarkFolders)
        val deleted = SyncMerge.merge(published.file, mapOf("bookmarks" to SyncMerge.Local(102.0, JSONArray())), 102.0)
        val receivedDeletion = SyncMerge.merge(deleted.file, mapOf("bookmarks" to SyncMerge.Local(100.0, JSONArray(), paths)), 103.0)
        assertEquals(emptyList<List<String>>(), receivedDeletion.bookmarkFolders)
        assertNull(SyncMerge.merge(file, mapOf("bookmarks" to SyncMerge.Local(1.0, JSONArray(), paths)), 104.0).bookmarkFolders)
    }

    @Test fun firstSyncJoinsTheFolderPaths() {
        val text = """{"format":1,"parts":{"bookmarks":{"updated":10,"data":[],"folders":[["Shared"],["Shared","Remote"]]}}}"""
        val paths = listOf(listOf("Shared"), listOf("Shared", "Local"))
        val result = SyncMerge.merge(text, mapOf("bookmarks" to SyncMerge.Local(0.0, JSONArray(), paths)), 100.0)
        assertEquals(listOf(listOf("Shared"), listOf("Shared", "Remote"), listOf("Shared", "Local")), result.bookmarkFolders)
    }

    @Test fun firstAttachmentJoinsEditedBookmarksBeforePublishingRegardlessOfTheClock() {
        val text = """{"format":1,"parts":{"bookmarks":{"updated":10,"data":[{"url":"https://remote.example/","folder":["Remote"]}],"folders":[["Remote"]]}}}"""
        val local = Page("https://local.example/", "Local", 1, folder = listOf("Local"))
        for (stamp in listOf(5.0, 15.0)) {
            val paths = listOf(listOf("Local"))
            val mine = SyncMerge.Local(stamp, SyncMerge.bookmarksJson(listOf(local)), paths, joinBookmarks = true)
            val staged = SyncMerge.merge(text, mapOf("bookmarks" to mine), 1.0)
            assertNull(staged.file)
            val bookmarks = staged.apply.getValue("bookmarks")
            assertEquals(listOf("https://remote.example/", "https://local.example/"), SyncMerge.bookmarks(bookmarks).map { it.url })
            assertEquals(listOf(listOf("Remote"), listOf("Local")), staged.bookmarkFolders)
            val ready = SyncMerge.Local(staged.stamps.getValue("bookmarks"), bookmarks, staged.bookmarkFolders!!,
                joinBookmarks = true, joinedBookmarkSource = staged.stagedBookmarkSource)
            assertTrue(SyncMerge.merge(text, mapOf("bookmarks" to ready), 1.0).file != null)
            for (incomingStamp in listOf(11, 99)) {
                val concurrent = JSONObject(text).getJSONObject("parts").getJSONObject("bookmarks")
                concurrent.put("updated", incomingStamp).getJSONArray("folders").put(JSONArray(listOf("Concurrent")))
                val remote = JSONObject().put("format", 1).put("parts", JSONObject().put("bookmarks", concurrent)).toString()
                val restaged = SyncMerge.merge(remote, mapOf("bookmarks" to ready), 1.0)
                assertNull(restaged.file)
                assertEquals(setOf(listOf("Remote"), listOf("Local"), listOf("Concurrent")), restaged.bookmarkFolders!!.toSet())
            }
        }
    }

    @Test fun newerLocalAndMissingPartsAreWritten() {
        val mine = none() + mapOf("blockedSites" to local(1764000000001.5, "new.com"), "scriptlessSites" to local(0.0, "nojs.com"),
            "bookmarks" to SyncMerge.Local(1764000000000.0, JSONArray()))
        val result = SyncMerge.merge(file, mine, 2e12)
        assertTrue(result.apply.isEmpty())
        val parts = JSONObject(result.file!!).getJSONObject("parts")
        assertEquals(1764000000001.5, parts.getJSONObject("blockedSites").getDouble("updated"), 0.0)
        assertEquals("new.com", parts.getJSONObject("blockedSites").getJSONArray("data").getString(0))
        assertEquals(2e12, result.stamps.getValue("scriptlessSites"), 0.0)
        assertEquals(1764000000000L, parts.getJSONObject("bookmarks").get("updated"))   // equal stamps: untouched
        assertEquals(JSONObject(passwords).toString(), parts.getJSONObject("passwords").toString())
    }

    @Test fun noFileAndNothingLocalWritesNothing() {
        assertNull(SyncMerge.merge(null, none(), 2e12).file)
        assertEquals(1, JSONObject(SyncMerge.merge(null, none() + mapOf("unfilteredSites" to local(0.0, "a.com")), 2e12).file!!).getInt("format"))
    }

    @Test(expected = Exception::class) fun brokenFileIsNotOverwritten() {
        SyncMerge.merge("{not json", none(), 2e12)
    }

    @Test fun unrecognizedOrDamagedDocumentsRejectPendingLocalWrites() {
        val mine = none() + mapOf("blockedSites" to local(2e12, "pending.example"))
        val invalid = listOf(
            "",
            """{"format":2,"parts":{"unknown":{"data":[1]}}}""",
            """{"format":"1","parts":{}}""",
            """{"format":1,"parts":[]}""",
            """{"format":1,"parts":{"blockedSites":{"updated":1,"data":null}}}""",
            """{"format":1,"parts":{"bookmarks":{"updated":1,"data":[{"url":"file:///tmp/local"}]}}}""",
            """{"format":1,"parts":{"bookmarks":{"updated":1,"data":[],"folders":[[true]]}}}""",
            """{"format":1,"parts":{"bookmarks":{"updated":1,"data":[{"url":"https://example.com/","folder":["Work",true]}]}}}""",
        )
        for (text in invalid) {
            assertThrows("Accepted $text", Exception::class.java) { SyncMerge.merge(text, mine, 2e12) }
        }
    }

    @Test fun updatingKnownPartsPreservesOtherDocumentFields() {
        val theirs = """{"format":1,"source":"older device","parts":{"future":[3],"blockedSites":{
            "updated":1,"data":["old.example"],"note":"keep"}}}"""
        val result = SyncMerge.merge(theirs, mapOf("blockedSites" to local(2.0, "new.example")), 3.0)
        val document = JSONObject(result.file!!)
        assertEquals("older device", document.getString("source"))
        assertEquals(3, document.getJSONObject("parts").getJSONArray("future").getInt(0))
        assertEquals("keep", document.getJSONObject("parts").getJSONObject("blockedSites").getString("note"))
    }
}
