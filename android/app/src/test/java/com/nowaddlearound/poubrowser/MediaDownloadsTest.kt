package com.nowaddlearound.poubrowser

import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.IOException
import java.io.InterruptedIOException
import org.junit.Test

class MediaDownloadsTest {
    @Test fun soundTrackTakesTheVideoName() {
        assertEquals("clip.m4a", MediaDownloads.audioName("clip.mp4"))
        assertEquals("my.holiday.m4a", MediaDownloads.audioName("my.holiday.webm"))
        assertEquals("clip.m4a", MediaDownloads.audioName("clip"))
        assertEquals("audio.m4a", MediaDownloads.audioName(".mp4"))
    }

    @Test fun serverNamesStayInsideDownloads() {
        assertEquals("invoice.pdf", MediaDownloads.safeFileName("..\\..\\invoice.pdf"))
        assertEquals("photo.png", MediaDownloads.safeFileName("a/b/..photo.png"))
        assertEquals("Download", MediaDownloads.safeFileName(".."))
        assertEquals("text.txt", MediaDownloads.safeFileName("text\u0000.txt"))
    }

    @Test fun executableDownloadsAreIdentifiedByTheirFinalExtension() {
        assertTrue(MediaDownloads.isExecutable("file.pdf.APK"))
        assertFalse(MediaDownloads.isExecutable("file.apk.txt"))
    }

    @Test fun longUnicodeNamesFitTheFilesystemAndRetainTheExtension() {
        val name = MediaDownloads.safeFileName("書".repeat(160) + ".apk")
        assertTrue(name.toByteArray().size <= 220)
        assertTrue(MediaDownloads.isExecutable(name))
        assertEquals("invoice.apk", MediaDownloads.safeFileName("invoice\u202e.apk"))
    }

    @Test fun redirectCookiesAreResolvedPerSameOriginPathOnly() {
        val seen = mutableListOf<String>()
        val source = MediaDownloads.Source("https://example.test/first/file".toHttpUrl(), "PouBrowser",
            "https://example.test/page") { address ->
            seen += address.encodedPath
            if (address.encodedPath.startsWith("/first/")) "first=one" else "second=two"
        }
        assertEquals("first=one", source.request(source.url).header("Cookie"))
        assertEquals("second=two", source.request("https://example.test/second/file".toHttpUrl()).header("Cookie"))
        for (target in listOf("https://example.test:444/file", "https://other.example.test/file", "http://example.test/file")) {
            val request = source.request(target.toHttpUrl())
            assertNull(request.header("Cookie"))
            assertNull(request.header("Referer"))
        }
        assertEquals(listOf("/first/file", "/second/file"), seen)
    }

    @Test fun cancelledTransferCancelsItsRequestAndCannotPublish() {
        val transfer = DownloadTransfer()
        var networkCancelled = false
        transfer.trackRequest { networkCancelled = true }
        assertTrue(transfer.cancel())
        assertTrue(networkCancelled)
        assertThrows(InterruptedIOException::class.java) { transfer.beginPublish() }
        assertEquals(DownloadState.CANCELLED, transfer.finish(success = false))
    }

    @Test fun completedFileWinsOverCancellationAfterPublishingBegins() {
        val transfer = DownloadTransfer()
        transfer.beginPublish()
        assertFalse(transfer.cancel())
        assertEquals(DownloadState.COMPLETE, transfer.finish(success = true))
    }

    @Test fun rangeResumeRequiresTheOriginalResourceAndStrongVersion() {
        val url = "https://example.test/download?a=1".toHttpUrl()
        val representation = DownloadRepresentation.read(url, "\"version-a\"", 100, null)!!
        assertNull(DownloadRepresentation.read(url, "W/\"version-a\"", 100, null))
        assertNull(DownloadRepresentation.read(url, "\"version-a\"", 100, "gzip"))
        val request = okhttp3.Request.Builder().url(url).build()
        val resumed = representation.request(request, 40)
        assertEquals("bytes=40-", resumed.header("Range"))
        assertEquals("\"version-a\"", resumed.header("If-Range"))
        assertNull(representation.request(request.newBuilder().url("https://example.test/download?a=2").build(), 40).header("Range"))
        assertEquals(100L, representation.endExclusive(40, "bytes 40-99/100", "\"version-a\"", 60, null))
        assertEquals(70L, representation.endExclusive(40, "bytes 40-69/100", "\"version-a\"", 30, null))
        assertNull(representation.endExclusive(40, "bytes 40-99/100", "\"version-b\"", 60, null))
        assertNull(representation.endExclusive(40, "bytes 39-99/100", "\"version-a\"", 61, null))
        assertNull(representation.endExclusive(40, "bytes 40-99/100", "\"version-a\"", 59, null))
        assertNull(representation.endExclusive(40, "bytes 40-99/101", "\"version-a\"", 60, null))
    }

    @Test fun pausingStopsTheRequestAndRetainsOnlyARecoverableTransfer() {
        val job = DownloadTransfer()
        var stopped = false
        job.trackRequest { stopped = true }
        assertFalse(job.pause())
        job.pausable(true)
        job.progress = DownloadProgress(40, 100)
        assertTrue(job.pause())
        assertTrue(stopped)
        assertThrows(InterruptedIOException::class.java) { job.beginPublish() }
        assertEquals(DownloadState.PAUSED, job.finish(success = false, resumable = true))
    }

    @Test fun validatedRangesJoinWithoutAppendingBytesPastTheDeclaredEnd() {
        val stored = ByteArrayOutputStream()
        val initial = DownloadTransfer()
        assertThrows(EOFException::class.java) { initial.copy("abc".byteInputStream(), stored, 7) }
        assertEquals(DownloadProgress(3, 7), initial.progress)
        val resumed = DownloadTransfer()
        resumed.copy("de".byteInputStream(), stored, total = 7, offset = 3, end = 5)
        assertThrows(ExtraDownloadBytes::class.java) { resumed.copy("fgh".byteInputStream(), stored, total = 7, offset = 5) }
        assertEquals("abcde", stored.toString(Charsets.UTF_8.name()))
        resumed.copy("fg".byteInputStream(), stored, total = 7, offset = 5)
        assertEquals("abcdefg", stored.toString(Charsets.UTF_8.name()))
    }

    @Test fun failureAfterTheExpectedBytesRollsBackToTheLastVerifiedOffset() {
        val file = java.nio.file.Files.createTempFile("pou-resume-test", ".part").toFile()
        try {
            val url = "https://example.test/download".toHttpUrl()
            val metadata = DownloadRepresentation.read(url, "\"version-a\"", 7, null)!!
            val part = PartialDownloadFile(file, metadata, "application/octet-stream")
            part.receive("abc".byteInputStream(), DownloadTransfer(), start = 0, end = 3)
            val missingEnd = object : ByteArrayInputStream("defg".toByteArray()) {
                override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                    if (available() == 0) throw IOException("Connection lost before EOF")
                    return super.read(buffer, offset, length)
                }
            }
            assertThrows(IOException::class.java) { part.receive(missingEnd, DownloadTransfer(), start = 3, end = 7) }
            assertFalse(part.complete)
            assertEquals("abc", file.readText())
            part.receive("defg".byteInputStream(), DownloadTransfer(), start = 3, end = 7)
            assertTrue(part.complete)
            assertEquals("abcdefg", file.readText())
        } finally {
            file.delete()
        }
    }

    @Test fun onlyBrowserDownloadFileReferencesAreRestored() {
        val good = DownloadFile("content://media/external_primary/downloads/42", "application/pdf")
        val saf = DownloadFile(
            "content://com.android.externalstorage.documents/tree/primary%3ADocuments/document/primary%3ADocuments%2FNotes.pdf",
            "application/pdf",
        )
        val records = JSONArray().put(good.encode().put("name", "Notes.pdf"))
            .put(JSONObject().put("name", "File").put("file", "content://contacts/people/1").put("mime", "text/plain"))
            .put(saf.encode().put("name", "Notes.pdf"))
        val restored = DownloadFile.decode(records.getJSONObject(0))
        assertEquals(good, restored)
        assertNull(DownloadFile.decode(records.getJSONObject(1)))
        assertEquals(saf, DownloadFile.decode(records.getJSONObject(2)))
        assertNull(DownloadFile.decode(JSONObject().put("file", "content://media/external/downloads/42?caller_is_syncadapter=true").put("mime", "text/plain")))
    }

    @Test fun clearCompletedHistoryRemovesOnlyFinishedNonPrivateItems() {
        val running = MediaDownloads.Item("active.bin", isPrivate = false, transfer = DownloadTransfer())
        val pausedTransfer = DownloadTransfer().apply {
            pausable(true)
            progress = DownloadProgress(10, 100)
            pause()
            finish(success = false, resumable = true)
        }
        val paused = MediaDownloads.Item("paused.bin", isPrivate = false, transfer = pausedTransfer)
        val failedTransfer = DownloadTransfer().apply { finish(success = false) }
        val failed = MediaDownloads.Item("failed.bin", isPrivate = false, transfer = failedTransfer)
        val done = MediaDownloads.Item("done.pdf", isPrivate = false, file = DownloadFile("content://media/external_primary/downloads/1", "application/pdf"))
        val privateDone = MediaDownloads.Item("secret.pdf", isPrivate = true, file = DownloadFile("content://media/external_primary/downloads/2", "application/pdf"))
        val items = mutableListOf(running, paused, failed, done, privateDone)

        assertTrue(MediaDownloads.pruneCompletedHistory(items))
        assertEquals(listOf(running, paused, failed, privateDone), items)
        assertFalse(MediaDownloads.pruneCompletedHistory(items))
    }

    @Test fun activeProgressAveragesOnlyActiveTransfers() {
        val done = MediaDownloads.Item("done.pdf", isPrivate = false)
        val failed = MediaDownloads.Item("failed.bin", isPrivate = false, transfer = DownloadTransfer().apply { finish(success = false) })
        assertNull(MediaDownloads.activeProgressOf(emptyList()))
        assertNull(MediaDownloads.activeProgressOf(listOf(done, failed)))

        val half = DownloadTransfer().apply { progress = DownloadProgress(50, 100) }
        val quarter = DownloadTransfer().apply { progress = DownloadProgress(25, 100) }
        val publishing = DownloadTransfer().apply { beginPublish() }
        val items = listOf(
            MediaDownloads.Item("a.bin", isPrivate = false, transfer = half),
            MediaDownloads.Item("b.bin", isPrivate = false, transfer = quarter),
            MediaDownloads.Item("c.bin", isPrivate = false, transfer = publishing),
            done,
            failed,
        )
        assertEquals((0.5f + 0.25f + 1.0f) / 3f, MediaDownloads.activeProgressOf(items)!!, 0.0001f)
    }
}
