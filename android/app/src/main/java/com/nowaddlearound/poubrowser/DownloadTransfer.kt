package com.nowaddlearound.poubrowser

import okhttp3.HttpUrl
import okhttp3.Request
import org.json.JSONObject
import java.io.EOFException
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException
import java.io.OutputStream
import java.nio.channels.FileChannel
import java.nio.file.StandardOpenOption

internal enum class DownloadState { RUNNING, PROCESSING, PUBLISHING, PAUSING, PAUSED, CANCELLING, CANCELLED, FAILED, COMPLETE }

internal data class DownloadProgress(val bytes: Long = 0, val total: Long = -1)

internal class ExtraDownloadBytes : IOException("Body exceeds the declared range")
internal class DownloadWriteFailure(cause: IOException) : IOException(cause)

/** Network cancellation and destination publication compete for the same transfer. */
internal class DownloadTransfer {
    @Volatile var state = DownloadState.RUNNING
        private set
    @Volatile var progress = DownloadProgress()
    @Volatile private var acceptsPause = false
    private var cancelRequest: (() -> Unit)? = null
    val canPause: Boolean get() = state == DownloadState.RUNNING && acceptsPause && progress.bytes > 0

    @Synchronized fun pausable(value: Boolean) { acceptsPause = value }

    @Synchronized fun trackRequest(cancel: (() -> Unit)?) {
        if (cancel != null && (state == DownloadState.CANCELLING || state == DownloadState.PAUSING)) {
            cancel()
            checkCancelled()
        }
        cancelRequest = cancel
    }

    @Synchronized fun cancel(): Boolean {
        if (state !in setOf(DownloadState.RUNNING, DownloadState.PROCESSING, DownloadState.PAUSING)) return false
        state = DownloadState.CANCELLING
        cancelRequest?.invoke()
        cancelRequest = null
        return true
    }

    @Synchronized fun pause(): Boolean {
        if (!canPause) return false
        state = DownloadState.PAUSING
        cancelRequest?.invoke()
        cancelRequest = null
        return true
    }

    fun checkCancelled() {
        if (state == DownloadState.CANCELLING || state == DownloadState.PAUSING) throw InterruptedIOException("Download interrupted")
    }

    @Synchronized fun processing() {
        checkCancelled()
        state = DownloadState.PROCESSING
    }

    @Synchronized fun beginPublish() {
        checkCancelled()
        state = DownloadState.PUBLISHING
    }

    fun copy(input: InputStream, output: OutputStream, total: Long, offset: Long = 0, end: Long = total,
             reportProgress: Boolean = true) {
        var bytes = offset
        if (reportProgress) progress = DownloadProgress(bytes, total)
        val buffer = ByteArray(32 * 1024)
        while (true) {
            checkCancelled()
            val count = input.read(buffer)
            if (count < 0) break
            if (count == 0) throw IOException("Empty download read")
            if (end >= 0 && count > end - bytes) throw ExtraDownloadBytes()
            try { output.write(buffer, 0, count) } catch (error: IOException) { throw DownloadWriteFailure(error) }
            bytes += count
            if (reportProgress) progress = DownloadProgress(bytes, total)
        }
        if (end >= 0 && bytes != end) throw EOFException("Incomplete download")
    }

    @Synchronized fun finish(success: Boolean, resumable: Boolean = false): DownloadState {
        cancelRequest = null
        state = when (state) {
            DownloadState.CANCELLING, DownloadState.CANCELLED -> DownloadState.CANCELLED
            DownloadState.PAUSING -> if (resumable) DownloadState.PAUSED else DownloadState.FAILED
            DownloadState.PAUSED, DownloadState.FAILED, DownloadState.COMPLETE -> state
            else -> if (success) DownloadState.COMPLETE else DownloadState.FAILED
        }
        return state
    }
}

/** Identity-encoded bytes may be joined only at the same final URL with a matching strong validator. */
internal class DownloadRepresentation private constructor(private val url: HttpUrl, private val etag: String, val size: Long) {
    fun allowedBy(allows: (HttpUrl) -> Boolean) = allows(url)

    fun request(base: Request, offset: Long): Request {
        if (base.url != url || offset <= 0 || offset >= size) return base
        return base.newBuilder().header("Range", "bytes=$offset-").header("If-Range", etag)
            .header("Accept-Encoding", "identity").build()
    }

    fun endExclusive(offset: Long, contentRange: String?, validator: String?, length: Long, encoding: String?): Long? {
        if (offset <= 0 || validator != etag || !identity(encoding)) return null
        val range = contentRange?.let { rangeHeader.matchEntire(it) } ?: return null
        val (first, last, total) = range.destructured
        val end = last.toLongOrNull() ?: return null
        if (first.toLongOrNull() != offset || total.toLongOrNull() != size || end !in offset until size) return null
        val result = end + 1
        return result.takeIf { length == -1L || length == result - offset }
    }

    companion object {
        private val strongTag = Regex("\"[\\x21\\x23-\\x7e]{0,512}\"")
        private val rangeHeader = Regex("bytes ([0-9]{1,19})-([0-9]{1,19})/([0-9]{1,19})", RegexOption.IGNORE_CASE)

        fun identity(encoding: String?) = encoding == null || encoding.equals("identity", ignoreCase = true)

        fun read(url: HttpUrl, etag: String?, length: Long, encoding: String?): DownloadRepresentation? {
            if (etag == null || !strongTag.matches(etag) || length <= 0 || !identity(encoding)) return null
            return DownloadRepresentation(url, etag, length)
        }
    }
}

/** An app-cache file remains a prefix until the final response and its output both finish successfully. */
internal class PartialDownloadFile(val file: File, val representation: DownloadRepresentation, val mime: String) {
    private var valid = true
    var complete = false
        private set
    val offset get() = file.length()
    val hasData get() = valid && (if (complete) offset == representation.size else offset in 1 until representation.size)

    fun receive(input: InputStream, job: DownloadTransfer, start: Long, end: Long) {
        require(valid && !complete && start in 0 until end && end <= representation.size)
        val output = try { FileOutputStream(file, start != 0L) } catch (error: IOException) {
            discard()
            throw error
        }
        job.pausable(true)
        var received = false
        try {
            output.use {
                if (it.channel.size() != start) throw DownloadWriteFailure(IOException("Temporary file changed"))
                job.copy(input, it, representation.size, start, end)
                received = true
            }
            if (offset != end) throw IOException("Unexpected temporary file size")
            complete = end == representation.size
        } catch (error: IOException) {
            if (received || error is DownloadWriteFailure || error is ExtraDownloadBytes || error.suppressed.isNotEmpty() ||
                (offset >= end && !rollBack(start))) discard()
            throw error
        } finally {
            job.pausable(false)
        }
    }

    private fun rollBack(to: Long): Boolean = to > 0 && runCatching {
        FileChannel.open(file.toPath(), StandardOpenOption.WRITE).use { it.size() >= to && it.truncate(to).size() == to }
    }.getOrDefault(false)

    fun discard() {
        valid = false
        file.delete()
    }
}

/** A published MediaStore URI, a SAF tree document URI, or a legacy DownloadManager ID. No request URLs or headers are saved. */
internal data class DownloadFile(val reference: String, val mime: String) {
    fun encode(): JSONObject = JSONObject().put("file", reference).put("mime", mime)

    companion object {
        private val mediaStore = Regex("content://media/[a-zA-Z0-9_-]+/downloads/([1-9][0-9]{0,18})")
        private val safTreeDocument = Regex("content://[a-zA-Z0-9._-]+/tree/[^?#]+/document/[^?#]+")
        private val mimeType = Regex("[a-zA-Z0-9!#&^_.+\\-]{1,64}/[a-zA-Z0-9!#&^_.+\\-]{1,100}")

        fun decode(row: JSONObject): DownloadFile? {
            val reference = row.opt("file") as? String ?: return null
            val validReference = when {
                reference.startsWith("legacy:") -> {
                    val id = reference.removePrefix("legacy:")
                    id.isNotEmpty() && id.all { it in '0'..'9' } && (id.toLongOrNull() ?: 0) > 0
                }
                mediaStore.matches(reference) -> true
                safTreeDocument.matches(reference) -> true
                else -> false
            }
            if (!validReference) return null
            val mime = (row.opt("mime") as? String)?.takeIf(mimeType::matches) ?: "application/octet-stream"
            return DownloadFile(reference, mime)
        }
    }
}
