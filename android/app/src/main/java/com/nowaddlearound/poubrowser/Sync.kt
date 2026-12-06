package com.nowaddlearound.poubrowser

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.text.format.DateFormat
import okhttp3.HttpUrl
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.Date
import java.util.UUID
import java.util.concurrent.Executors

/**
 * The merge of iOS `Sync.run()`, without any I/O: each part of `PouBrowser-Sync.json` carries the time it last
 * changed, the newer side wins part by part, a device's first sync (stamp 0) joins both sides. Parts this app does
 * not handle (`passwords` and `originPasswords`) are preserved.
 */
internal object SyncMerge {
    const val FILE = "PouBrowser-Sync.json"
    const val MAX_FILE_BYTES = 16 * 1024 * 1024
    /** The local password vault can import originPasswords explicitly. Background sync does not access it. */
    val parts = listOf("bookmarks", "blockedSites", "unfilteredSites", "scriptlessSites")

    class Local(val stamp: Double, val data: JSONArray, val bookmarkFolders: List<List<String>> = emptyList(),
                val joinBookmarks: Boolean = false, val joinedBookmarkSource: List<Byte>? = null)

    /** `file`: the JSON to write back, null when nothing changed. `apply`: parts to take over, with their data. */
    class Outcome(val file: String?, val stamps: Map<String, Double>, val apply: Map<String, JSONArray>, val took: List<String>,
                  val bookmarkFolders: List<List<String>>?, val stagedBookmarkSource: List<Byte>?)

    /** A null input is a missing file. An existing file must contain a supported document. */
    fun merge(text: String?, local: Map<String, Local>, now: Double): Outcome {
        val document = if (text == null) JSONObject().put("format", 1).put("parts", JSONObject()) else {
            require('\u0000' !in text) { "Invalid sync document" }
            val parser = JSONTokener(text)
            val root = parser.nextValue() as? JSONObject ?: throw IOException("Invalid sync document")
            require(parser.nextClean() == '\u0000' && (root.opt("format") as? Number)?.toDouble() == 1.0) {
                "Unsupported sync format"
            }
            root
        }
        val remote = document.getJSONObject("parts")
        for (part in parts) {
            if (!remote.has(part)) continue
            val entry = remote.getJSONObject(part)
            val updated = (entry.opt("updated") as? Number)?.toDouble()
            require(updated != null && updated.isFinite() && updated > 0 && valid(part, entry.opt("data")) &&
                (part != "bookmarks" || !entry.has("folders") || validFolders(entry.opt("folders")))) {
                "Invalid sync part: $part"
            }
        }
        val stamps = HashMap<String, Double>()
        val apply = HashMap<String, JSONArray>()
        val took = ArrayList<String>()
        var bookmarkFolders: List<List<String>>? = null
        var stagedBookmarkSource: List<Byte>? = null
        var wrote = false
        for (part in parts) {
            val mine = local[part] ?: continue
            val entry = remote.optJSONObject(part)
            val theirs = entry?.getDouble("updated") ?: 0.0
            if (part == "bookmarks" && mine.joinBookmarks && entry != null) {
                val source = MessageDigest.getInstance("SHA-256").digest(entry.toString().toByteArray(Charsets.UTF_8)).toList()
                if (source != mine.joinedBookmarkSource) stagedBookmarkSource = source
            }
            val firstBookmarkSync = part == "bookmarks" && stagedBookmarkSource != null
            if (entry != null && (firstBookmarkSync || theirs > mine.stamp)) {
                val incoming = entry.getJSONArray("data")
                took += part
                if (mine.stamp == 0.0 || firstBookmarkSync) {
                    val joined = join(part, incoming, mine.data)
                    apply[part] = joined
                    val latest = maxOf(theirs, mine.stamp)
                    val next = Math.nextUp(latest).takeIf(Double::isFinite) ?: latest
                    val stamp = maxOf(now, next)
                    if (part == "bookmarks") {
                        val folders = bookmarkPaths(entry.optJSONArray("folders")) + mine.bookmarkFolders
                        bookmarkFolders = BookmarkCollection.withFolders(folders = folders).folders
                    }
                    // Publish after the activity commits this join against the same local edit stamp.
                    if (!firstBookmarkSync) {
                        entry.put("updated", number(stamp)).put("data", joined)
                        if (part == "bookmarks") entry.put("folders", JSONArray(bookmarkFolders))
                        wrote = true
                    }
                    stamps[part] = stamp
                } else {
                    apply[part] = incoming
                    if (part == "bookmarks") bookmarkFolders = entry.optJSONArray("folders")?.let(::bookmarkPaths)
                    stamps[part] = theirs
                }
            } else if ((mine.stamp > theirs || theirs == 0.0) && (mine.stamp > 0 || mine.data.length() > 0 || mine.bookmarkFolders.isNotEmpty())) {
                val stamp = if (mine.stamp > 0) mine.stamp else now
                stamps[part] = stamp
                val published = (entry ?: JSONObject()).put("updated", number(stamp)).put("data", mine.data)
                if (part == "bookmarks") published.put("folders", JSONArray(mine.bookmarkFolders))
                remote.put(part, published)
                wrote = true
            }
        }
        val file = if (wrote) document.toString(2) else null
        return Outcome(file, stamps, apply, took, bookmarkFolders, stagedBookmarkSource)
    }

    /** Bookmarks as the file holds them: `date` in ms. */
    fun bookmarksJson(pages: List<Page>) = JSONArray().apply {
        for (page in pages) put(JSONObject().apply {
            put("url", page.url).put("title", page.title).put("date", page.time)
            if (page.folder.isNotEmpty()) put("folder", JSONArray(page.folder))
        })
    }

    fun bookmarks(rows: JSONArray): List<Page> = (0 until rows.length()).mapNotNull { index ->
        val row = rows.optJSONObject(index) ?: return@mapNotNull null
        val url = row.optString("url")
        Page(url, row.optString("title").ifEmpty { url }, row.optDouble("date", 0.0).toLong(),
            folder = bookmarkFolder(row.optJSONArray("folder")))
    }

    fun sites(rows: JSONArray) = (0 until rows.length()).mapNotNull { rows.opt(it) as? String }

    private fun validFolders(data: Any?): Boolean {
        val rows = data as? JSONArray ?: return false
        return (0 until rows.length()).all { validPath(rows.opt(it), allowRoot = false) }
    }

    private fun validPath(data: Any?, allowRoot: Boolean): Boolean {
        val path = data as? JSONArray ?: return false
        return path.length() <= 32 && (allowRoot || path.length() > 0) && (0 until path.length()).all { path.opt(it) is String }
    }

    private fun valid(part: String, data: Any?): Boolean {
        val rows = data as? JSONArray ?: return false
        return (0 until rows.length()).all { index ->
            if (part == "bookmarks") {
                val row = rows.optJSONObject(index) ?: return@all false
                val url = row.opt("url") as? String
                url?.let(BrowserPolicy::webUrl) != null && (!row.has("folder") || validPath(row.opt("folder"), allowRoot = true))
            } else {
                rows.opt(index) is String
            }
        }
    }

    /** Remote first; local bookmarks whose address the remote side lacks; sites as a sorted union. */
    private fun join(part: String, remote: JSONArray, local: JSONArray): JSONArray {
        if (part != "bookmarks") return JSONArray((sites(remote) + sites(local)).toSortedSet().toList())
        val known = (0 until remote.length()).mapNotNull { bookmarkKey(remote.getJSONObject(it).optString("url")) }.toMutableSet()
        val joined = JSONArray()
        for (index in 0 until remote.length()) joined.put(remote.get(index))
        for (index in 0 until local.length()) {
            val bookmark = local.getJSONObject(index)
            val key = bookmarkKey(bookmark.optString("url")) ?: continue
            if (known.add(key)) joined.put(bookmark)
        }
        return joined
    }

    /** Whole milliseconds as integers, as iOS writes them; fractions (iOS change stamps) kept. */
    private fun number(value: Double): Any =
        if (value < Long.MAX_VALUE.toDouble() && value == Math.floor(value)) value.toLong() else value
}

/**
 * Account-free sync with the iOS/Mac app through `PouBrowser-Sync.json` in a folder the user picks once
 * (any Storage Access Framework provider: Google Drive, Dropbox, local storage).
 */
internal class Sync(private val context: Context, private val session: BrowserSession, private val applied: () -> Unit) {
    private val bookmarkJoinKey = "sync.joinBookmarks"
    private var joinedBookmarkSource: List<Byte>? = null
    private val prefs = session.profile.preferences(context, "sync")
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val pending = Runnable { run() }
    private val access = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
    @Volatile private var generation = 0L
    private var running = false
    private var runAgain = false
    private val callbacks = mutableListOf<() -> Unit>()
    /** Taking parts over changes the lists, which must not count as local changes. */
    private var applying = false
    var status = ""
        private set
    val folder: Uri? get() = prefs.getString("sync.folder", null)?.let(Uri::parse)

    init {
        session.syncChanged = ::changed
        session.library.changed = { changed("bookmarks") }
    }

    fun choose(tree: Uri, done: () -> Unit) {
        val profiles = (context.applicationContext as PouBrowserApp).profiles
        val used = profiles.all.filterNot { it == session.profile }.mapNotNull { profile ->
            profile.preferences(context, "sync").getString("sync.folder", null)?.let(Uri::parse)
        }
        val document = runCatching { DocumentsContract.getTreeDocumentId(tree) }.getOrNull()
        if (document == null || tree.authority == null) {
            status = L("Ungültiger Sync-Ordner", "Invalid sync folder")
            return done()
        }
        if (used.any { it.authority == tree.authority && runCatching { DocumentsContract.getTreeDocumentId(it) }.getOrNull() == document }) {
            status = L("Dieser Ordner gehört schon zu einem anderen Browserprofil.", "This folder is already used by another browser profile.")
            return done()
        }
        runCatching { context.contentResolver.takePersistableUriPermission(tree, access) }.onFailure {
            status = L("Ordner ließ sich nicht merken", "Could not keep the folder")
            return done()
        }
        invalidateRun()
        val previous = folder
        val editor = prefs.edit().putString("sync.folder", tree.toString())
        if (previous != tree) {
            previous?.let(::release)
            joinedBookmarkSource = null
            editor.putBoolean(bookmarkJoinKey, true)
        }
        editor.apply()
        run(done)
    }

    fun stop() {
        invalidateRun()
        joinedBookmarkSource = null
        folder?.let(::release)
        prefs.edit().remove("sync.folder").apply()
        status = ""
    }

    private fun release(tree: Uri) = runCatching { context.contentResolver.releasePersistableUriPermission(tree, access) }

    fun close() {
        invalidateRun()
        worker.shutdown()
    }

    private fun invalidateRun() {
        generation += 1
        main.removeCallbacks(pending)
        runAgain = false
        callbacks.clear()
    }

    /** A part changed on this device: stamp it and write in about 2 s. */
    fun changed(part: String) {
        if (applying) return
        val now = System.currentTimeMillis().toDouble()
        prefs.edit().putString("sync.stamp.$part", maxOf(now, after(stamp(part))).toString()).apply()
        if (folder == null) return
        main.removeCallbacks(pending)
        main.postDelayed(pending, 2000)
    }

    fun folderName(): String? = folder?.let { tree ->
        runCatching {
            val uri = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
            context.contentResolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null }
        }.getOrNull()
    }

    data class TabShare(val id: UUID, val urls: List<HttpUrl>)

    private fun tabDeviceId(): UUID {
        val key = "sync.tabDeviceID"
        prefs.getString(key, null)?.let { stored ->
            runCatching { UUID.fromString(stored) }.getOrNull()?.let { return it }
        }
        return UUID.randomUUID().also { prefs.edit().putString(key, it.toString()).apply() }
    }

    fun readSharedTabs(done: (Result<List<TabShare>>) -> Unit) {
        val tree = folder ?: return
        if (!session.canShareTabs) return
        val own = tabDeviceId()
        val revision = generation
        worker.execute {
            val result = runCatching {
                val documents = sortedMapOf<UUID, Uri>()
                val duplicates = mutableSetOf<UUID>()
                scan(tree) { name, uri ->
                    val id = SharedTabFile.deviceId(name)
                    if (id != null && id != own && documents.put(id, uri) != null) duplicates.add(id)
                }
                documents.entries.asSequence().filterNot { it.key in duplicates }.take(SharedTabFile.MAX_DEVICE_FILES)
                    .mapNotNull { (id, uri) ->
                        if (generation != revision) return@mapNotNull null
                        runCatching { SharedTabFile.decode(read(uri, SharedTabFile.MAX_BYTES)) }
                            .getOrNull()?.takeIf(List<HttpUrl>::isNotEmpty)?.let { TabShare(id, it) }
                    }.take(SharedTabFile.MAX_DEVICES).toList()
            }
            main.post { if (generation == revision && session.canShareTabs) done(result) }
        }
    }

    fun writeSharedTabs(remove: Boolean, done: (Boolean) -> Unit) {
        val tree = folder ?: return
        if (!session.canShareTabs) return
        val revision = generation
        val name = SharedTabFile.name(tabDeviceId())
        val bytes = SharedTabFile.encode(if (remove) emptyList() else session.tabsForSharing()).toByteArray()
        worker.execute {
            val result = runCatching {
                if (generation != revision) return@runCatching
                val file = find(tree, name)
                if (remove && file == null) return@runCatching
                if (generation != revision) return@runCatching
                val target = file ?: DocumentsContract.createDocument(context.contentResolver,
                    DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree)),
                    "application/json", name) ?: throw IOException("Cannot create shared tab file")
                if (find(tree, name)?.let(DocumentsContract::getDocumentId) != DocumentsContract.getDocumentId(target) ||
                    generation != revision) throw IOException("Shared tab file changed")
                val output = context.contentResolver.openOutputStream(target, "wt") ?: throw IOException("Cannot write shared tab file")
                output.use { it.write(bytes) }
            }
            main.post { if (generation == revision && session.canShareTabs) done(result.isSuccess) }
        }
    }

    /** Reads the file, takes every newer part, writes back what is newer here. */
    fun run(done: (() -> Unit)? = null) {
        val tree = folder ?: return done?.invoke() ?: Unit
        if (done != null) callbacks += done
        main.removeCallbacks(pending)
        if (running) {
            runAgain = true
            return
        }
        running = true
        val waiters = callbacks.toList()
        callbacks.clear()
        val revision = generation
        val library = session.library
        val joiningBookmarks = prefs.getBoolean(bookmarkJoinKey, false)
        val local = SyncMerge.parts.associateWith { part ->
            if (part == "bookmarks") {
                SyncMerge.Local(stamp(part), SyncMerge.bookmarksJson(library.bookmarks), library.bookmarkCollection.folders,
                    joiningBookmarks, joinedBookmarkSource)
            } else SyncMerge.Local(stamp(part), JSONArray(session.sites(part)))
        }
        val now = System.currentTimeMillis().toDouble()
        worker.execute {
            val outcome = runCatching {
                val file = find(tree)
                val original = file?.let(::read)
                SyncMerge.merge(original, local, now).also { result ->
                    val json = result.file ?: return@also
                    if (generation != revision) return@also
                    val latest = find(tree)
                    if (latest != file || latest?.let(::read) != original) throw IOException("Sync file changed during sync")
                    if (generation != revision) return@also
                    val bytes = json.toByteArray(Charsets.UTF_8)
                    if (bytes.size > SyncMerge.MAX_FILE_BYTES) throw IOException("Sync file is too large")
                    val target = file ?: DocumentsContract.createDocument(context.contentResolver,
                        DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree)), "application/json", SyncMerge.FILE)
                        ?: throw IOException("Sync file could not be created")
                    if (file == null && find(tree)?.let(DocumentsContract::getDocumentId) != DocumentsContract.getDocumentId(target)) {
                        throw IOException("Sync file could not be created")
                    }
                    val output = context.contentResolver.openOutputStream(target, "wt") ?: throw IOException("Cannot write sync file")
                    output.use { it.write(bytes) }
                }
            }
            main.post {
                if (generation == revision) outcome.onSuccess { result ->
                    applying = true
                    val took = mutableListOf<String>()
                    var bookmarkWarning = false
                    val stamps = prefs.edit()
                    try {
                        for ((part, next) in result.stamps) {
                            val current = stamp(part)
                            if (current != local.getValue(part).stamp) {
                                if (current <= next) stamps.putString("sync.stamp.$part", after(next).toString())
                                runAgain = true
                                continue
                            }
                            val data = result.apply[part]
                            if (data != null) {
                                if (part == "bookmarks") {
                                    if (!library.replaceBookmarks(SyncMerge.bookmarks(data), result.bookmarkFolders)) {
                                        bookmarkWarning = true
                                        continue
                                    }
                                } else session.replaceSites(part, SyncMerge.sites(data))
                                took += part
                            }
                            stamps.putString("sync.stamp.$part", next.toString())
                            if (part == "bookmarks" && joiningBookmarks) {
                                joinedBookmarkSource = result.stagedBookmarkSource
                                if (result.stagedBookmarkSource != null) runAgain = true
                                else stamps.remove(bookmarkJoinKey)
                            }
                        }
                        stamps.apply()
                    } finally {
                        applying = false
                    }
                    status = L("Abgeglichen ", "Synced ") + DateFormat.getTimeFormat(context).format(Date()) +
                        (if (took.isEmpty()) "" else L(" · übernommen: ", " · taken: ") + took.joinToString(", ")) +
                        (if (bookmarkWarning) L(" · Lesezeichen konnten lokal nicht gespeichert werden.",
                            " · Bookmarks could not be saved locally.") else "")
                    if (took.isNotEmpty()) applied()
                }.onFailure {
                    status = L("Abgleich fehlgeschlagen. Prüfe den Ordner und die Sync-Datei.", "Sync failed. Check the folder and sync file.")
                }
                running = false
                if (runAgain) {
                    runAgain = false
                    if (generation == revision) callbacks.addAll(0, waiters)
                    run()
                } else if (generation == revision) {
                    waiters.forEach { it() }
                }
            }
        }
    }

    private fun stamp(part: String) = prefs.getString("sync.stamp.$part", null)?.toDoubleOrNull()
        ?.takeIf { it.isFinite() && it >= 0.0 } ?: 0.0

    private fun after(stamp: Double): Double = Math.nextUp(stamp).takeIf(Double::isFinite) ?: stamp

    private fun read(document: Uri, maximumBytes: Int = SyncMerge.MAX_FILE_BYTES): String {
        val source = context.contentResolver.openInputStream(document) ?: throw IOException("Cannot read sync file")
        val bytes = source.use { input ->
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(32 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                if (count == 0) throw IOException("Cannot read sync file")
                if (output.size() + count > maximumBytes) throw IOException("Sync file is too large")
                output.write(buffer, 0, count)
            }
            output.toByteArray()
        }
        return Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString()
    }

    private fun find(tree: Uri, name: String = SyncMerge.FILE): Uri? {
        var file: Uri? = null
        scan(tree) { entry, uri ->
            if (entry == name) {
                if (file != null) throw IOException("More than one sync file")
                file = uri
            }
        }
        return file
    }

    private fun scan(tree: Uri, visit: (String, Uri) -> Unit) {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        val columns = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME)
        val rows = context.contentResolver.query(children, columns, null, null, null)
            ?: throw IOException("Cannot list sync folder")
        rows.use {
            while (rows.moveToNext()) {
                val id = rows.getString(0) ?: continue
                val name = rows.getString(1) ?: continue
                visit(name, DocumentsContract.buildDocumentUriUsingTree(tree, id))
            }
        }
    }
}
