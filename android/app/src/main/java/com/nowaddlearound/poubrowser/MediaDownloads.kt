package com.nowaddlearound.poubrowser

import android.app.DownloadManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import android.webkit.URLUtil
import okhttp3.OkHttpClient
import okhttp3.HttpUrl
import okhttp3.Request
import okhttp3.Response
import org.json.JSONArray
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.nio.ByteBuffer
import java.util.concurrent.Semaphore

/** Owns app downloads and their display records. Only completed regular downloads persist. */
internal class MediaDownloads(private val context: Context, profile: BrowserProfile) {
    /** What a request for `url` from the tab must carry so the site serves it as it did to the page. */
    class Source(val url: HttpUrl, private val userAgent: String, private val referer: String?, val page: HttpUrl? = null,
                 private val cookiesFor: (HttpUrl) -> String?) {
        fun request(target: HttpUrl): Request = Request.Builder().url(target).header("User-Agent", userAgent).apply {
            if (target.host == url.host && target.scheme == url.scheme && target.port == url.port) {
                referer?.let { header("Referer", it) }
                cookiesFor(target)?.let { header("Cookie", it) }
            }
        }.build()
    }

    class Item(
        var name: String,
        val isPrivate: Boolean,
        var transfer: DownloadTransfer? = null,
        var file: DownloadFile? = null,
    ) {
        val state get() = transfer?.state ?: DownloadState.COMPLETE
        var audioUnavailable = false
        var canRetry = false
            internal set
        var hasPartial = false
            internal set
    }

    private data class Published(val name: String, val file: DownloadFile)
    private class NoAudioTrack : IOException()
    private class InvalidRange : IOException()
    private class Pending(val source: Source) {
        var partial: PartialDownloadFile? = null
        fun discard() {
            partial?.discard()
            partial = null
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private val client by lazy { OkHttpClient.Builder().followRedirects(false).build() }
    private val slots = Semaphore(3)
    private val history = profile.preferences(context, "downloadHistory")
    private val records = loadHistory()
    private val pending = mutableMapOf<Item, Pending>()
    @Volatile var preferredFolderUri: Uri? = loadPreferredFolder()
        private set
    var onFinished: ((Item) -> Unit)? = null

    fun chooseFolder(uri: Uri) {
        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        runCatching { context.contentResolver.takePersistableUriPermission(uri, flags) }
        preferredFolderUri = uri
        history.edit().putString(FOLDER_KEY, uri.toString()).apply()
    }

    fun resetFolder() {
        preferredFolderUri = null
        history.edit().remove(FOLDER_KEY).apply()
    }

    fun clearCompletedHistory() {
        if (pruneCompletedHistory(records)) writeHistory()
    }

    fun activeProgress(): Float? = activeProgressOf(records)

    fun download(source: Source, fileName: String? = null, isPrivate: Boolean, allows: (HttpUrl) -> Boolean): Item? {
        val name = safeFileName(fileName ?: fileName(source.url.toString()))
        val record = Pending(source)
        return start(name, isPrivate, record) { item, job ->
            downloadFile(item, job, record, allows)
        }
    }

    fun resume(item: Item, policy: (HttpUrl?) -> (HttpUrl) -> Boolean): Boolean {
        if (item.state !in setOf(DownloadState.PAUSED, DownloadState.FAILED)) return false
        val record = pending[item] ?: return false
        if (!slots.tryAcquire()) return false
        val allows = policy(record.source.page)
        val job = DownloadTransfer()
        item.canRetry = false
        item.transfer = job
        run(item, job, record) { downloadFile(item, job, record, allows) }
        return true
    }

    /** Loads the video into the cache and keeps only its AAC track, without re-encoding. */
    fun downloadAudio(source: Source, isPrivate: Boolean, allows: (HttpUrl) -> Boolean): Item? {
        val name = safeFileName(audioName(fileName(source.url.toString())))
        return start(name, isPrivate) { _, job ->
            val video = File.createTempFile("video", ".tmp", context.cacheDir)
            try {
                transfer(source, job, allows) { _, response ->
                    val body = completeBody(response)
                    video.outputStream().use { job.copy(body.byteStream(), it, body.contentLength()) }
                }
                job.processing()
                val audio = File.createTempFile("audio", ".m4a", context.cacheDir)
                try {
                    if (!extractAac(video, audio, job)) throw NoAudioTrack()
                    save(name, "audio/mp4", isPrivate, job) { output ->
                        audio.inputStream().use { job.copy(it, output, audio.length()) }
                    }
                } finally {
                    audio.delete()
                }
            } finally {
                video.delete()
            }
        }
    }

    fun items(isPrivate: Boolean): List<Item> = records.filter { it.isPrivate == isPrivate }

    fun removeFromList(item: Item) {
        if (item.state in setOf(DownloadState.COMPLETE, DownloadState.CANCELLED, DownloadState.FAILED, DownloadState.PAUSED) && records.remove(item)) {
            pending.remove(item)?.discard()
            if (!item.isPrivate) writeHistory()
        }
    }

    fun forgetPrivate() {
        for (item in records) if (item.isPrivate) {
            val record = pending.remove(item)
            if (item.state in setOf(DownloadState.PAUSED, DownloadState.FAILED)) record?.discard()
            else item.transfer?.cancel()
        }
        records.removeAll { it.isPrivate }
    }

    fun contentUri(file: DownloadFile): Uri? {
        val valid = DownloadFile.decode(file.encode()) ?: return null
        val legacy = valid.reference.takeIf { it.startsWith("legacy:") }?.substringAfter(':')?.toLongOrNull()
        return if (legacy == null) Uri.parse(valid.reference)
        else runCatching {
            context.getSystemService(DownloadManager::class.java).getUriForDownloadedFile(legacy)
        }.getOrNull()?.takeIf { it.scheme == "content" && it.authority == "downloads" }
    }

    private fun start(name: String, isPrivate: Boolean, record: Pending? = null, work: (Item, DownloadTransfer) -> Published): Item? {
        if (!slots.tryAcquire()) return null
        val job = DownloadTransfer()
        val item = Item(name, isPrivate, job)
        records.add(0, item)
        if (record != null) pending[item] = record
        run(item, job, record) { work(item, job) }
        return item
    }

    private fun run(item: Item, job: DownloadTransfer, record: Pending?, work: () -> Published) {
        Thread {
            val result = runCatching { work() }
            val published = result.getOrNull()
            main.post {
                if (published != null) {
                    item.file = published.file
                    item.name = published.name
                }
                item.audioUnavailable = result.exceptionOrNull() is NoAudioTrack
                item.hasPartial = record?.partial?.hasData == true
                val state = job.finish(published != null, item.hasPartial)
                item.canRetry = record != null && state in setOf(DownloadState.PAUSED, DownloadState.FAILED) && item in records
                if (!item.canRetry) {
                    pending.remove(item)
                    record?.discard()
                    item.hasPartial = false
                }
                slots.release()
                if (item in records) {
                    trimRecords(item.isPrivate)
                    if (published != null && !item.isPrivate) writeHistory()
                    onFinished?.invoke(item)
                }
            }
        }.start()
    }

    private fun loadPreferredFolder(): Uri? =
        history.getString(FOLDER_KEY, null)?.takeIf { it.isNotBlank() }?.let(Uri::parse)

    private fun loadHistory(): MutableList<Item> = runCatching {
        val rows = JSONArray(history.getString("completed", "[]"))
        (0 until minOf(rows.length(), 250)).mapNotNull { index ->
            val row = rows.optJSONObject(index) ?: return@mapNotNull null
            val file = DownloadFile.decode(row) ?: return@mapNotNull null
            Item(safeFileName(row.optString("name")), isPrivate = false, file = file)
        }.toMutableList()
    }.getOrElse { mutableListOf() }

    private fun trimRecords(isPrivate: Boolean) {
        var completed = 0
        var otherFinished = 0
        records.removeAll { item ->
            val evicted = item.isPrivate == isPrivate && when (item.state) {
                DownloadState.COMPLETE -> ++completed > 250
                DownloadState.CANCELLED, DownloadState.FAILED, DownloadState.PAUSED -> ++otherFinished > 50
                else -> false
            }
            if (evicted) pending.remove(item)?.discard()
            evicted
        }
    }

    private fun writeHistory() {
        val saved = JSONArray()
        for (item in records) if (!item.isPrivate && item.state == DownloadState.COMPLETE) {
            item.file?.let { saved.put(it.encode().put("name", item.name)) }
        }
        history.edit().putString("completed", saved.toString()).apply()
    }

    private fun downloadFile(item: Item, job: DownloadTransfer, record: Pending, allows: (HttpUrl) -> Boolean): Published {
        publishPartial(item, job, record, allows)?.let { return it }
        repeat(12) {
            job.checkCancelled()
            val partial = record.partial?.takeIf { it.hasData }
            val offset = partial?.offset ?: 0
            try {
                val published = transfer(record.source, job, allows, decorate = { request ->
                    partial?.representation?.request(request, offset) ?: request
                }) { target, response ->
                    val encoding = response.headers.values("Content-Encoding").takeIf { it.isNotEmpty() }?.joinToString(",")
                    val tag = response.headers.values("ETag").singleOrNull()
                    val isRange = response.request.header("Range") != null
                    if (response.code == 206 && isRange && partial != null) {
                        val body = response.body ?: throw InvalidRange()
                        val end = partial.representation.endExclusive(offset, response.headers.values("Content-Range").singleOrNull(),
                            tag, body.contentLength(), encoding)
                        if (end == null || partial.offset != offset || body.contentType()?.type == "multipart") throw InvalidRange()
                        partial.receive(body.byteStream(), job, offset, end)
                        null
                    } else {
                        if (isRange && (response.code == 416 || response.code == 206 ||
                                (response.code == 200 && !DownloadRepresentation.identity(encoding)))) throw InvalidRange()
                        val body = completeBody(response)
                        val mime = body.contentType()?.let { "${it.type}/${it.subtype}" } ?: "application/octet-stream"
                        val size = body.contentLength()
                        val representation = if (response.code == 200) DownloadRepresentation.read(target, tag, size, encoding) else null
                        record.discard()
                        if (representation == null) {
                            save(item.name, mime, item.isPrivate, job) { output -> job.copy(body.byteStream(), output, size) }
                        } else {
                            val folder = context.cacheDir.resolve(PARTS)
                            if (!folder.isDirectory && !folder.mkdirs() && !folder.isDirectory) throw IOException("Cannot create download cache")
                            val file = File.createTempFile("download-", ".part", folder)
                            val fresh = PartialDownloadFile(file, representation, mime)
                            record.partial = fresh
                            fresh.receive(body.byteStream(), job, start = 0, end = size)
                            null
                        }
                    }
                }
                if (published != null) return published
                publishPartial(item, job, record, allows)?.let { return it }
            } catch (error: InvalidRange) {
                record.discard()
                if (partial == null) throw error
            }
        }
        throw IOException("Too many partial responses")
    }

    private fun publishPartial(item: Item, job: DownloadTransfer, record: Pending, allows: (HttpUrl) -> Boolean): Published? {
        val part = record.partial?.takeIf { it.complete && it.hasData } ?: return null
        if (!allows(record.source.url) || !part.representation.allowedBy(allows)) {
            record.discard()
            throw IOException("Download destination blocked")
        }
        return save(item.name, part.mime, item.isPrivate, job) { output ->
            part.file.inputStream().use { job.copy(it, output, part.representation.size, reportProgress = false) }
        }
    }

    private fun completeBody(response: Response): okhttp3.ResponseBody {
        if (!response.isSuccessful || response.code in setOf(204, 205, 206)) {
            throw IOException("No complete download body: HTTP ${response.code}")
        }
        return response.body ?: throw IOException("Empty response")
    }

    private fun <T> transfer(
        source: Source, job: DownloadTransfer, allows: (HttpUrl) -> Boolean,
        decorate: (Request) -> Request = { it }, consume: (HttpUrl, Response) -> T,
    ): T {
        var target = source.url
        repeat(10) {
            job.checkCancelled()
            if (!allows(target)) throw IOException("Download destination blocked")
            val request = decorate(source.request(target))
            val call = client.newCall(request)
            job.trackRequest(call::cancel)
            try {
                call.execute().use { response ->
                    if (response.code in setOf(301, 302, 303, 307, 308)) {
                        val location = response.header("Location")?.let(target::resolve)
                            ?.takeIf { it.username.isEmpty() && it.password.isEmpty() && (!target.isHttps || it.isHttps) }
                            ?: throw IOException("Unsafe download redirect")
                        target = location
                    } else {
                        return consume(target, response)
                    }
                }
            } finally {
                job.trackRequest(null)
            }
        }
        throw IOException("Too many download redirects")
    }

    /** False when the file has no AAC track: only AAC fits into m4a as it is. */
    private fun extractAac(video: File, audio: File, job: DownloadTransfer): Boolean {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(video.path)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME) == MediaFormat.MIMETYPE_AUDIO_AAC
            } ?: return false
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val muxer = MediaMuxer(audio.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            try {
                val output = muxer.addTrack(format)
                muxer.start()
                val size = if (format.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) format.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE) else 1 shl 20
                val buffer = ByteBuffer.allocate(size.coerceAtLeast(64 * 1024))
                val info = MediaCodec.BufferInfo()
                while (true) {
                    job.checkCancelled()
                    info.size = extractor.readSampleData(buffer, 0)
                    if (info.size < 0) break
                    info.offset = 0
                    info.presentationTimeUs = extractor.sampleTime
                    info.flags = if (extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                    muxer.writeSampleData(output, buffer, info)
                    extractor.advance()
                }
                muxer.stop()
            } finally {
                muxer.release()
            }
            return true
        } finally {
            extractor.release()
        }
    }

    private fun saveToPreferredFolder(
        folderUri: Uri,
        name: String,
        mime: String,
        job: DownloadTransfer,
        write: (OutputStream) -> Unit,
    ): Published? {
        val resolver = context.contentResolver
        val docUri = runCatching {
            val parentId = DocumentsContract.getTreeDocumentId(folderUri)
            val parentUri = DocumentsContract.buildDocumentUriUsingTree(folderUri, parentId)
            DocumentsContract.createDocument(resolver, parentUri, mime, name)
        }.getOrNull() ?: return null
        val output = runCatching { resolver.openOutputStream(docUri) }.getOrNull()
        if (output == null) {
            runCatching { DocumentsContract.deleteDocument(resolver, docUri) }
            return null
        }
        try {
            output.use(write)
            job.beginPublish()
        } catch (error: Exception) {
            runCatching { DocumentsContract.deleteDocument(resolver, docUri) }
            throw error
        }
        val actualName = runCatching {
            resolver.query(docUri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null }
        }.getOrNull() ?: name
        return Published(safeFileName(actualName), DownloadFile(docUri.toString(), mime))
    }

    private fun save(name: String, mime: String, isPrivate: Boolean, job: DownloadTransfer, write: (OutputStream) -> Unit): Published {
        if (!isPrivate) {
            preferredFolderUri?.let { saveToPreferredFolder(it, name, mime, job, write) }?.let { return it }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = context.contentResolver
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, name)
                put(MediaStore.Downloads.MIME_TYPE, mime)
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: throw IOException("no Downloads entry")
            try {
                val output = resolver.openOutputStream(uri) ?: throw IOException("Cannot open Downloads entry")
                output.use(write)
                job.beginPublish()
                if (resolver.update(uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null) != 1) {
                    throw IOException("Cannot publish Downloads entry")
                }
            } catch (error: Exception) {
                runCatching { resolver.delete(uri, null, null) }
                throw error
            }
            val actualName = runCatching {
                resolver.query(uri, arrayOf(MediaStore.Downloads.DISPLAY_NAME), null, null, null)
                    ?.use { if (it.moveToFirst()) it.getString(0) else null }
            }.getOrNull() ?: name
            return Published(safeFileName(actualName), DownloadFile(uri.toString(), mime))
        } else {
            // Same place as download() before Android 10; the Downloads app lists it and shows a notification.
            val folder = context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: throw IOException("No Downloads folder")
            if (!folder.isDirectory && !folder.mkdirs()) throw IOException("Cannot create Downloads folder")
            val partial = File.createTempFile(".pou-download-", ".part", folder)
            var target: File? = null
            try {
                partial.outputStream().use(write)
                var candidate = File(folder, name)
                var number = 2
                while (!candidate.createNewFile()) candidate = File(folder, "${number++} $name")
                target = candidate
                job.beginPublish()
                if (!partial.renameTo(candidate)) throw IOException("Cannot publish Downloads file")
                @Suppress("DEPRECATION")
                val id = context.getSystemService(DownloadManager::class.java)
                    .addCompletedDownload(candidate.name, candidate.name, !isPrivate, mime, candidate.path, candidate.length(), !isPrivate)
                if (id <= 0) throw IOException("Cannot register Downloads file")
                return Published(candidate.name, DownloadFile("legacy:$id", mime))
            } catch (error: Exception) {
                target?.delete()
                throw error
            } finally {
                partial.delete()
            }
        }
    }

    companion object {
        private const val PARTS = "download-parts"
        private const val FOLDER_KEY = "downloadFolderUri"

        internal fun activeProgressOf(items: List<Item>): Float? {
            var sum = 0f
            var count = 0
            for (item in items) {
                val fraction = when (item.state) {
                    DownloadState.RUNNING -> {
                        val p = item.transfer?.progress
                        if (p != null && p.total > 0) (p.bytes.toFloat() / p.total.toFloat()).coerceIn(0f, 1f) else 0f
                    }
                    DownloadState.PROCESSING -> 0f
                    DownloadState.PUBLISHING -> 1f
                    else -> continue
                }
                sum += fraction
                count++
            }
            return if (count == 0) null else (sum / count).coerceIn(0f, 1f)
        }

        internal fun pruneCompletedHistory(items: MutableList<Item>): Boolean =
            items.removeAll { !it.isPrivate && it.state == DownloadState.COMPLETE }

        fun removeStalePartials(context: Context) {
            context.cacheDir.resolve(PARTS).listFiles { _, name -> name.startsWith("download-") && name.endsWith(".part") }
                ?.forEach { runCatching { it.delete() } }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) return
            context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)?.listFiles { _, name ->
                name.startsWith(".pou-download-") && name.endsWith(".part")
            }?.forEach { runCatching { it.delete() } }
        }

        private val executableExtensions = setOf("apk", "apks", "xapk", "dex", "jar", "exe", "msi", "bat", "cmd", "sh", "command", "ps1", "pkg", "dmg")

        fun fileName(url: String): String =
            URLUtil.guessFileName(url, null, MimeTypeMap.getSingleton().getMimeTypeFromExtension(MimeTypeMap.getFileExtensionFromUrl(url)))

        fun safeFileName(name: String): String {
            val leaf = name.substringAfterLast('/').substringAfterLast('\\').filterNot {
                it.isISOControl() || it in '\u202a'..'\u202e' || it in '\u2066'..'\u2069'
            }.trim().trimStart('.')
            if (leaf.isBlank()) return "Download"
            val dot = leaf.lastIndexOf('.')
            val suffix = if (dot > 0 && leaf.length - dot <= 16) leaf.substring(dot) else ""
            val stem = leaf.dropLast(suffix.length)
            // Leave room for the platform's filename collision suffix.
            val budget = 220 - suffix.toByteArray(Charsets.UTF_8).size
            var bytes = 0
            var end = 0
            while (end < stem.length) {
                val codePoint = stem.codePointAt(end)
                val length = when {
                    codePoint <= 0x7f -> 1
                    codePoint <= 0x7ff -> 2
                    codePoint <= 0xffff -> 3
                    else -> 4
                }
                if (bytes + length > budget) break
                bytes += length
                end += Character.charCount(codePoint)
            }
            return stem.substring(0, end) + suffix
        }

        fun isExecutable(name: String): Boolean =
            safeFileName(name).substringAfterLast('.', "").lowercase(java.util.Locale.ROOT) in executableExtensions

        /** "clip.mp4" → "clip.m4a"; a name without an ending just gets one. */
        fun audioName(videoName: String) = videoName.substringBeforeLast('.').ifBlank { "audio" } + ".m4a"
    }
}
