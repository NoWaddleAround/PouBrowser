package com.nowaddlearound.poubrowser

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Base64
import java.util.concurrent.Executors
import java.util.concurrent.Future

/**
 * Origin-normalized disk + in-memory LRU favicon cache (max 256 entries, <= 20 KB PNG).
 * Disk writes run on a background single-thread executor so the UI thread never blocks.
 */
class SiteIconCache(private val folder: File) {
    private data class StoredIcon(val png: ByteArray, val time: Long)

    private val iconsFile = File(folder, "site-icons.json")
    private val lock = Any()
    private val stored = LinkedHashMap<String, StoredIcon>(64, 0.75f, true)
    private val decoded = HashMap<String, Bitmap>()
    private val darkOrigins = HashSet<String>()
    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "site-icon-cache").apply { isDaemon = true }
    }
    @Volatile private var lastWrite: Future<*>? = null

    init {
        loadFromDisk()
    }

    fun origin(url: String?): String? {
        val parsed = url?.let(BrowserPolicy::webUrl) ?: return null
        return "${parsed.scheme.lowercase()}://${parsed.host.lowercase()}:${parsed.port}"
    }

    fun get(url: String?): Bitmap? {
        val key = origin(url) ?: return null
        val bytes: ByteArray
        synchronized(lock) {
            decoded[key]?.let {
                stored[key] // touch LRU
                return it
            }
            bytes = stored[key]?.png ?: return null
        }
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return null
        val dark = isDarkBitmap(bitmap)
        synchronized(lock) {
            if (key in stored) {
                decoded[key] = bitmap
                if (dark) darkOrigins.add(key) else darkOrigins.remove(key)
            }
        }
        return bitmap
    }

    fun isDark(url: String?): Boolean {
        val key = origin(url) ?: return false
        val needsDecode = synchronized(lock) { key !in decoded && key in stored }
        if (needsDecode) get(url)
        return synchronized(lock) { key in darkOrigins }
    }

    /** Pure JVM luminance check: average luminance < 0.22 across pixels with alpha > 128. */
    fun isDarkPixels(argb: IntArray): Boolean {
        var totalLum = 0.0
        var count = 0
        for (pixel in argb) {
            val alpha = (pixel ushr 24) and 0xFF
            if (alpha <= 128) continue
            val r = ((pixel ushr 16) and 0xFF) / 255.0
            val g = ((pixel ushr 8) and 0xFF) / 255.0
            val b = (pixel and 0xFF) / 255.0
            totalLum += 0.2126 * r + 0.7152 * g + 0.0722 * b
            count++
        }
        return count > 0 && (totalLum / count) < 0.22
    }

    fun put(url: String?, bitmap: Bitmap) {
        val key = origin(url) ?: return
        if (bitmap.width <= 0 || bitmap.height <= 0) return
        val bounded = if (bitmap.width > MAX_ICON_PX || bitmap.height > MAX_ICON_PX) {
            Bitmap.createScaledBitmap(bitmap, minOf(bitmap.width, MAX_ICON_PX), minOf(bitmap.height, MAX_ICON_PX), true)
        } else {
            bitmap
        }
        val out = ByteArrayOutputStream()
        if (!bounded.compress(Bitmap.CompressFormat.PNG, 100, out)) return
        val png = out.toByteArray()
        if (png.isEmpty() || png.size > MAX_PNG_BYTES) return
        val dark = isDarkBitmap(bounded)
        val snapshot: Map<String, StoredIcon>
        synchronized(lock) {
            evictIfNeeded(key)
            stored[key] = StoredIcon(png, System.currentTimeMillis())
            decoded[key] = bounded
            if (dark) darkOrigins.add(key) else darkOrigins.remove(key)
            snapshot = LinkedHashMap(stored)
        }
        scheduleWrite(snapshot)
    }

    fun removeOrigin(url: String?) {
        val key = origin(url) ?: return
        val snapshot: Map<String, StoredIcon>
        synchronized(lock) {
            if (stored.remove(key) == null) return
            decoded.remove(key)
            darkOrigins.remove(key)
            snapshot = LinkedHashMap(stored)
        }
        scheduleWrite(snapshot)
    }

    fun removeSite(site: String) {
        val target = site.trim().lowercase().trimEnd('.')
        if (target.isEmpty()) return
        val snapshot: Map<String, StoredIcon>
        synchronized(lock) {
            val doomed = stored.keys.filter { key ->
                val parsed = BrowserPolicy.webUrl(key)
                if (parsed == null) true
                else {
                    val host = parsed.host.lowercase().trimEnd('.')
                    host == target || host.endsWith(".$target") || BrowserPolicy.site(parsed) == target
                }
            }
            if (doomed.isEmpty()) return
            for (key in doomed) {
                stored.remove(key)
                decoded.remove(key)
                darkOrigins.remove(key)
            }
            snapshot = LinkedHashMap(stored)
        }
        scheduleWrite(snapshot)
    }

    fun clearSince(cutoffMs: Long) {
        val snapshot: Map<String, StoredIcon>
        synchronized(lock) {
            val doomed = stored.entries.filter { it.value.time >= cutoffMs }.map { it.key }
            if (doomed.isEmpty()) return
            for (key in doomed) {
                stored.remove(key)
                decoded.remove(key)
                darkOrigins.remove(key)
            }
            snapshot = LinkedHashMap(stored)
        }
        scheduleWrite(snapshot)
    }

    fun clearAll() {
        synchronized(lock) {
            stored.clear()
            decoded.clear()
            darkOrigins.clear()
        }
        lastWrite = executor.submit {
            runCatching { iconsFile.delete() }
        }
    }

    internal fun putPng(url: String?, png: ByteArray, timeMs: Long = System.currentTimeMillis()): Boolean {
        val key = origin(url) ?: return false
        if (png.isEmpty() || png.size > MAX_PNG_BYTES) return false
        val snapshot: Map<String, StoredIcon>
        synchronized(lock) {
            evictIfNeeded(key)
            stored[key] = StoredIcon(png.copyOf(), timeMs)
            decoded.remove(key)
            darkOrigins.remove(key)
            snapshot = LinkedHashMap(stored)
        }
        scheduleWrite(snapshot)
        return true
    }

    internal fun containsOrigin(url: String?): Boolean {
        val key = origin(url) ?: return false
        return synchronized(lock) { key in stored }
    }

    internal fun size(): Int = synchronized(lock) { stored.size }

    internal fun awaitPendingWrites() {
        lastWrite?.get()
    }

    private fun evictIfNeeded(incomingKey: String) {
        while (incomingKey !in stored && stored.size >= MAX_ENTRIES) {
            val eldest = stored.keys.firstOrNull() ?: break
            stored.remove(eldest)
            decoded.remove(eldest)
            darkOrigins.remove(eldest)
        }
    }

    private fun isDarkBitmap(bitmap: Bitmap): Boolean {
        if (bitmap.width <= 0 || bitmap.height <= 0) return false
        val scaled = if (bitmap.width == SAMPLE_SIZE && bitmap.height == SAMPLE_SIZE) {
            bitmap
        } else {
            Bitmap.createScaledBitmap(bitmap, SAMPLE_SIZE, SAMPLE_SIZE, true)
        }
        val pixels = IntArray(SAMPLE_SIZE * SAMPLE_SIZE)
        scaled.getPixels(pixels, 0, SAMPLE_SIZE, 0, 0, SAMPLE_SIZE, SAMPLE_SIZE)
        if (scaled !== bitmap) scaled.recycle()
        return isDarkPixels(pixels)
    }

    private fun loadFromDisk() {
        if (!iconsFile.isFile || iconsFile.length() > MAX_FILE_BYTES) return
        runCatching {
            val root = JSONObject(iconsFile.readText(Charsets.UTF_8))
            val decoder = Base64.getDecoder()
            synchronized(lock) {
                val keys = root.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    if (stored.size >= MAX_ENTRIES) break
                    val entry = root.optJSONObject(key) ?: continue
                    val png = runCatching { decoder.decode(entry.optString("png")) }.getOrNull() ?: continue
                    if (png.isEmpty() || png.size > MAX_PNG_BYTES) continue
                    stored[key] = StoredIcon(png, entry.optLong("time"))
                }
            }
        }
    }

    private fun scheduleWrite(snapshot: Map<String, StoredIcon>) {
        lastWrite = executor.submit {
            runCatching {
                folder.mkdirs()
                val encoder = Base64.getEncoder()
                val root = JSONObject()
                for ((key, icon) in snapshot) {
                    root.put(key, JSONObject().put("png", encoder.encodeToString(icon.png)).put("time", icon.time))
                }
                val tmp = File(folder, "site-icons.json.tmp")
                tmp.writeText(root.toString(), Charsets.UTF_8)
                if (!tmp.renameTo(iconsFile)) {
                    iconsFile.writeText(root.toString(), Charsets.UTF_8)
                    tmp.delete()
                }
            }
        }
    }

    companion object {
        private const val MAX_ENTRIES = 256
        private const val MAX_PNG_BYTES = 20_000
        private const val MAX_FILE_BYTES = 8_000_000L
        private const val MAX_ICON_PX = 64
        private const val SAMPLE_SIZE = 16
    }
}
