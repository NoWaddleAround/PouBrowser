package com.nowaddlearound.poubrowser

import android.content.Context
import okhttp3.HttpUrl
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.text.Normalizer
import kotlin.math.exp
import kotlin.math.pow

/** A bookmark or a history entry. For a bookmark `time` is when it was added; for history the last visit. */
internal data class Page(val url: String, val title: String, val time: Long, val visits: Int = 0, val folder: List<String> = emptyList())

internal data class SuggestionItem(val page: Page, val isOpenTab: Boolean, val isBookmarked: Boolean)

internal data class QuickLink(val page: Page, val fromHistory: Boolean)

internal fun Page.matchesLibrarySearch(needle: String): Boolean {
    val query = needle.lowercase()
    if (BrowserPolicy.webUrl(url) != null && url.lowercase().contains(query)) return true
    return title.lowercase().contains(query) || bare(url).contains(query) ||
        folder.any { it.lowercase().contains(query) }
}

private val folderLineBreak = Regex("[\r\n\u000B\u000C\u0085\u2028\u2029]")
internal fun bookmarkFolder(names: List<String>) = names.take(32).mapNotNull { name ->
    val text = Normalizer.normalize(name.replace(folderLineBreak, " ").trim(), Normalizer.Form.NFC)
    val count = minOf(120, text.codePointCount(0, text.length))
    text.substring(0, text.offsetByCodePoints(0, count)).trimEnd().takeIf(String::isNotEmpty)
}

internal fun bookmarkFolder(data: JSONArray?): List<String> = if (data == null) emptyList() else
    bookmarkFolder((0 until minOf(data.length(), 32)).mapNotNull { data.opt(it) as? String })

internal fun bookmarkPaths(data: JSONArray?): List<List<String>> = if (data == null) emptyList() else
    (0 until data.length()).mapNotNull { bookmarkFolder(data.optJSONArray(it)).takeIf(List<String>::isNotEmpty) }

private fun List<String>.startsWith(path: List<String>) = size >= path.size && path.indices.all { this[it] == path[it] }

internal data class BookmarkCollection(val pages: List<Page>, val folders: List<List<String>>) {
    fun containsFolder(path: List<String>) = path.isEmpty() || path in folders

    fun children(parent: List<String>) = folders.filter { it.size == parent.size + 1 && it.startsWith(parent) }
        .map { it.last() }.sorted()

    fun availableParents(source: List<String>?) = listOf(emptyList<String>()) + folders.filter {
        source == null || !it.startsWith(source)
    }

    fun createFolder(parent: List<String>, name: String): BookmarkCollection? {
        val item = bookmarkFolder(listOf(name)).firstOrNull() ?: return null
        val path = parent + item
        if (path.size > 32 || !containsFolder(parent) || containsFolder(path)) return null
        return copy(folders = folders + listOf(path))
    }

    fun moveFolder(source: List<String>, parent: List<String>, name: String): BookmarkCollection? {
        val item = bookmarkFolder(listOf(name)).firstOrNull() ?: return null
        if (source.isEmpty() || !containsFolder(source) || !containsFolder(parent) || parent.startsWith(source)) return null
        val destination = parent + item
        if (destination == source) return this
        if (containsFolder(destination)) return null
        fun moved(path: List<String>) = if (path.startsWith(source)) destination + path.drop(source.size) else path
        val next = folders.map(::moved)
        if (next.any { it.size > 32 }) return null
        return BookmarkCollection(pages.map { if (it.folder.startsWith(source)) it.copy(folder = moved(it.folder)) else it }, next)
    }

    fun deleteFolder(path: List<String>): BookmarkCollection? {
        if (path.isEmpty() || !containsFolder(path)) return null
        return BookmarkCollection(pages.filterNot { it.folder.startsWith(path) }, folders.filterNot { it.startsWith(path) })
    }

    companion object {
        fun withFolders(pages: List<Page> = emptyList(), folders: List<List<String>> = emptyList()): BookmarkCollection {
            val known = linkedSetOf<List<String>>()
            for (raw in pages.map { it.folder } + folders) {
                val path = bookmarkFolder(raw)
                for (depth in 1..path.size) known.add(path.take(depth))
            }
            return BookmarkCollection(pages, known.toList())
        }
    }
}

internal fun bookmarkKey(raw: String): String? = BrowserPolicy.webUrl(raw)?.let(::pageKey)

internal fun pageKey(url: HttpUrl) = url.newBuilder().fragment(null).build().toString()
internal const val HISTORY_LIMIT = 1000

internal fun mergeHistory(existing: List<Page>, found: List<Page>): List<Page> {
    val known = existing.mapTo(mutableSetOf()) { BrowserPolicy.webUrl(it.url)?.let(::pageKey) ?: it.url }
    val fresh = found.sortedByDescending(Page::time).mapNotNull { page ->
        val key = BrowserPolicy.webUrl(page.url)?.let(::pageKey)?.takeIf(known::add) ?: return@mapNotNull null
        page.copy(url = key, folder = emptyList())
    }
    if (fresh.isEmpty()) return existing
    return (existing + fresh).sortedByDescending(Page::time).take(HISTORY_LIMIT)
}

private fun bare(text: String) = text.trim().lowercase().removePrefix("https://").removePrefix("http://").removePrefix("www.")

internal fun byVisits(history: List<Page>) = history.sortedWith(compareByDescending<Page> { it.visits }.thenByDescending { it.time })

internal fun startPageTiles(
    bookmarks: List<Page>,
    history: List<Page>,
    showShortcuts: Boolean,
    isPrivate: Boolean,
): List<Page> {
    if (!showShortcuts || isPrivate) return emptyList()
    return bookmarks.take(8).ifEmpty { byVisits(history).take(8) }
}

internal fun effectiveStartPageShortcuts(
    quickLinks: List<QuickLink>?,
    bookmarks: List<Page>,
    history: List<Page>,
): List<QuickLink> {
    if (quickLinks != null) return quickLinks
    if (bookmarks.isNotEmpty()) return bookmarks.take(8).map { QuickLink(it, fromHistory = false) }
    return byVisits(history).take(8).map { QuickLink(it, fromHistory = true) }
}

internal fun normalizeQuickLinkUrl(raw: String): HttpUrl? {
    val trimmed = raw.trim()
    if (trimmed.isEmpty() || trimmed.any(Char::isWhitespace)) return null
    BrowserPolicy.webUrl(trimmed)?.let { return it }
    if ("://" in trimmed) return null
    val authority = trimmed.takeWhile { it !in "/?#" }
    val looksLikeHost = '.' in authority || authority.startsWith('[') ||
        authority.substringBefore(':').equals("localhost", ignoreCase = true)
    if (!looksLikeHost) return null
    val scheme = if (BrowserPolicy.webUrl("http://$trimmed")?.let { BrowserPolicy.isLocal(it.host) } == true) "http" else "https"
    return BrowserPolicy.webUrl("$scheme://$trimmed")
}

private const val FRECENCY_LAMBDA = 0.023104906018664844 // ln(2) / 30 days
private const val DAY_MS = 86_400_000L
private val schemePrefixPattern = Regex("^[^:]+://")

private fun canonicalKey(url: String) = bookmarkKey(url) ?: url

private fun addressText(raw: String, matching: String): String {
    if (matching.startsWith("http:") || matching.startsWith("https:")) return raw
    val address = when {
        raw.startsWith("https://") -> raw.drop(8)
        raw.startsWith("http://") -> raw.drop(7)
        else -> raw
    }
    return if (!matching.startsWith("www.") && address.startsWith("www.")) address.drop(4) else address
}

private fun isSignInPath(path: String): Boolean {
    val lower = path.lowercase()
    return "oauth" in lower || "callback" in lower || "login" in lower ||
        "signin" in lower || "authorize" in lower || "sso" in lower
}

internal fun suggestEntries(
    query: String,
    bookmarks: List<Page>,
    history: List<Page>,
    openTabs: List<Page>,
    limit: Int = 6,
    nowMs: Long = System.currentTimeMillis(),
    adaptiveScore: (prefix: String, url: String, today: Int) -> Double = { _, _, _ -> 0.0 },
): List<SuggestionItem> {
    val leading = query.trimStart()
    if (leading.isEmpty() || limit <= 0) return emptyList()
    val (pool, rawQuery, filtered) = when {
        leading == "%" || leading.startsWith("% ") -> Triple(openTabs, leading.drop(1).trim(), true)
        leading == "*" || leading.startsWith("* ") -> Triple(bookmarks, leading.drop(1).trim(), true)
        leading == "^" || leading.startsWith("^ ") -> Triple(history, leading.drop(1).trim(), true)
        else -> Triple(history + openTabs + bookmarks, leading.trim(), false)
    }
    val openTabKeys = openTabs.mapTo(HashSet()) { canonicalKey(it.url) }
    val bookmarkKeys = bookmarks.mapTo(HashSet()) { canonicalKey(it.url) }
    val needle = rawQuery.lowercase()
    if (needle.isEmpty()) {
        if (!filtered) return emptyList()
        val seen = HashSet<String>()
        return pool.mapNotNull { page ->
            val key = canonicalKey(page.url)
            if (!seen.add(key)) null
            else SuggestionItem(page, isOpenTab = key in openTabKeys, isBookmarked = key in bookmarkKeys)
        }.take(limit)
    }

    val today = (nowMs / DAY_MS).toInt()
    class Ranked(val page: Page, val key: String, val relevance: Int, val adaptive: Double, val frecency: Double)
    val matches = ArrayList<Ranked>()
    for (page in pool) {
        val address = addressText(page.url.lowercase(), matching = needle)
        val title = page.title.lowercase()
        val relevance = when {
            address == needle || address.removeSuffix("/") == needle -> 4
            address.startsWith(needle) -> 3
            title.startsWith(needle) -> 2
            needle in address || needle in title -> 1
            else -> continue
        }
        val ageDays = maxOf(0.0, (nowMs - page.time).toDouble() / DAY_MS)
        val frecency = maxOf(1, page.visits).toDouble() * exp(-FRECENCY_LAMBDA * ageDays)
        val adaptive = adaptiveScore(needle, page.url, today)
        matches += Ranked(page, canonicalKey(page.url), relevance, adaptive, frecency)
    }
    matches.sortWith(
        compareByDescending<Ranked> { it.relevance }
            .thenByDescending { it.adaptive }
            .thenByDescending { it.frecency }
            .thenByDescending { it.page.time },
    )
    val seen = HashSet<String>()
    val result = ArrayList<SuggestionItem>(minOf(limit, matches.size))
    for (item in matches) {
        if (!seen.add(item.key)) continue
        result += SuggestionItem(
            page = item.page,
            isOpenTab = item.key in openTabKeys,
            isBookmarked = item.key in bookmarkKeys,
        )
        if (result.size >= limit) break
    }
    return result
}

internal fun addressCompletion(query: String, entries: List<Page>): Pair<String, String>? {
    if (query.isEmpty()) return null
    val lowerQuery = query.lowercase()
    val hasPath = '/' in schemePrefixPattern.replaceFirst(query, "")
    for (entry in entries) {
        val url = BrowserPolicy.webUrl(entry.url) ?: continue
        if (url.encodedQuery != null || url.encodedFragment != null || isSignInPath(url.encodedPath)) continue
        val display = addressText(url.toString(), matching = lowerQuery)
        if (display.length <= query.length) continue
        val prefix = display.substring(0, query.length)
        val matched = if (hasPath) prefix == query else prefix.equals(query, ignoreCase = true)
        if (matched) return (query + display.substring(query.length)) to entry.url
    }
    return null
}

/** Adaptive input history: remembers which URL the user picked for a typed prefix, with 0.975/day decay. */
internal class InputHistoryStore(private val file: File? = null) {
    private data class InputChoice(var useCount: Double, var lastDay: Int)

    private val choices = LinkedHashMap<String, LinkedHashMap<String, InputChoice>>()

    init {
        load()
    }

    fun record(prefix: String, url: String, nowMs: Long = System.currentTimeMillis()) {
        val clean = prefix.trim().lowercase()
        if (clean.length < 2) return
        val parsed = BrowserPolicy.webUrl(url) ?: return
        val key = pageKey(parsed)
        val today = (nowMs / DAY_MS).toInt()
        val bucket = choices.getOrPut(clean) { LinkedHashMap() }
        val iterator = bucket.entries.iterator()
        while (iterator.hasNext()) {
            val (_, choice) = iterator.next()
            val elapsed = maxOf(0, today - choice.lastDay)
            val decayed = choice.useCount * 0.975.pow(elapsed)
            if (decayed < 0.1) {
                iterator.remove()
            } else {
                choice.useCount = decayed
                choice.lastDay = today
            }
        }
        val previous = bucket[key]?.useCount ?: 0.0
        bucket[key] = InputChoice(minOf(10.0, previous * 0.9 + 1.0), today)
        if (bucket.size > MAX_URLS_PER_PREFIX) {
            val kept = bucket.entries.sortedByDescending { it.value.useCount }.take(MAX_URLS_PER_PREFIX)
            bucket.clear()
            for ((k, v) in kept) bucket[k] = v
        }
        if (choices.size > MAX_PREFIXES) {
            val oldest = choices.entries.minByOrNull { (_, b) -> b.values.maxOfOrNull { it.lastDay } ?: 0 }?.key
            if (oldest != null) choices.remove(oldest)
        }
        save()
    }

    fun score(prefix: String, url: String, today: Int): Double {
        val clean = prefix.trim().lowercase()
        if (clean.isEmpty()) return 0.0
        val key = canonicalKey(url)
        var best = 0.0
        choices[clean]?.get(key)?.let { exact ->
            val decayed = exact.useCount * 0.975.pow(maxOf(0, today - exact.lastDay))
            if (decayed >= 0.1) best = maxOf(best, decayed * 2.0)
        }
        for ((storedPrefix, bucket) in choices) {
            if (storedPrefix == clean || !storedPrefix.startsWith(clean)) continue
            bucket[key]?.let { choice ->
                val decayed = choice.useCount * 0.975.pow(maxOf(0, today - choice.lastDay))
                if (decayed >= 0.1) best = maxOf(best, decayed)
            }
        }
        return best
    }

    fun prune(matchesUrl: (String) -> Boolean) {
        var changed = false
        val prefixIter = choices.entries.iterator()
        while (prefixIter.hasNext()) {
            val (_, bucket) = prefixIter.next()
            val urlIter = bucket.keys.iterator()
            while (urlIter.hasNext()) {
                if (matchesUrl(urlIter.next())) {
                    urlIter.remove()
                    changed = true
                }
            }
            if (bucket.isEmpty()) prefixIter.remove()
        }
        if (changed) save()
    }

    fun clear() {
        choices.clear()
        runCatching { file?.delete() }
    }

    internal fun prefixCount(): Int = choices.size
    internal fun urlCountFor(prefix: String): Int = choices[prefix.trim().lowercase()]?.size ?: 0

    private fun load() {
        val target = file ?: return
        if (!target.isFile || target.length() > MAX_FILE_BYTES) return
        runCatching {
            val root = JSONObject(target.readText(Charsets.UTF_8))
            val keys = root.keys()
            while (keys.hasNext()) {
                val prefix = keys.next()
                val obj = root.optJSONObject(prefix) ?: continue
                val bucket = LinkedHashMap<String, InputChoice>()
                val urlKeys = obj.keys()
                while (urlKeys.hasNext()) {
                    val urlKey = urlKeys.next()
                    val row = obj.optJSONObject(urlKey) ?: continue
                    val count = row.optDouble("useCount", Double.NaN)
                    val day = row.optInt("lastDay", 0)
                    if (count.isFinite() && count >= 0.1) bucket[urlKey] = InputChoice(count, day)
                }
                if (bucket.isNotEmpty()) choices[prefix] = bucket
            }
        }
    }

    private fun save() {
        val target = file ?: return
        runCatching {
            target.parentFile?.mkdirs()
            val root = JSONObject()
            for ((prefix, bucket) in choices) {
                val obj = JSONObject()
                for ((urlKey, choice) in bucket) {
                    obj.put(urlKey, JSONObject().put("useCount", choice.useCount).put("lastDay", choice.lastDay))
                }
                root.put(prefix, obj)
            }
            val tmp = File(target.parentFile, "${target.name}.tmp")
            tmp.writeText(root.toString(), Charsets.UTF_8)
            if (!tmp.renameTo(target)) {
                target.writeText(root.toString(), Charsets.UTF_8)
                tmp.delete()
            }
        }
    }

    companion object {
        private const val MAX_URLS_PER_PREFIX = 5
        private const val MAX_PREFIXES = 200
        private const val MAX_FILE_BYTES = 1_000_000L
    }
}

/** Address suggestions: bookmarks first, then history by visits, then by the last visit. Never leaves the device. */
internal fun suggest(
    query: String,
    bookmarks: List<Page>,
    history: List<Page>,
    isPrivate: Boolean,
    limit: Int = 6,
): List<Page> {
    if (isPrivate) return emptyList()
    val text = query.trim().lowercase()
    if (text.isEmpty()) return emptyList()
    val address = bare(text)
    fun hit(page: Page) = page.title.lowercase().contains(text) || bare(page.url).contains(address)
    return (bookmarks.filter(::hit) + byVisits(history.filter(::hit))).distinctBy { it.url }.take(limit)
}

/** The Netscape bookmark file that Chrome, Firefox, Safari and Brave import and export. */
internal object BookmarkFile {
    private val token = Regex(
        """<!--.*?(?:-->|$)|<h3\b[^>]*>(.*?)</h3\s*>|<a\s([^>]*)>(.*?)</a\s*>|<dl\b[^>]*>|</dl\s*>""",
        setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL),
    )
    private val href = Regex("""(?:^|\s)href\s*=\s*"([^"]*)"""", RegexOption.IGNORE_CASE)
    private val added = Regex("""(?:^|\s)add_date\s*=\s*"(\d+)"""", RegexOption.IGNORE_CASE)
    private val tag = Regex("<[^>]*>")
    private val entity = Regex("&(amp|lt|gt|quot|apos|nbsp|#[0-9]{1,8}|#[xX][0-9a-fA-F]{1,8});")

    fun readHtml(html: String): BookmarkCollection {
        val levels = mutableListOf<Boolean>()
        val path = mutableListOf<String>()
        var heading: String? = null
        val pages = ArrayList<Page>()
        val folders = ArrayList<List<String>>()
        val seen = HashSet<String>()
        for (match in token.findAll(html)) {
            if (pages.size + folders.size >= 50_000) break
            when {
                match.groups[1] != null -> heading = text(match.groupValues[1])
                match.groups[2] != null -> {
                    val attributes = match.groupValues[2]
                    val url = href.find(attributes)?.groupValues?.get(1)?.let { unescape(it).trim() } ?: continue
                    if (BrowserPolicy.webUrl(url) == null || !seen.add(url)) continue
                    val seconds = added.find(attributes)?.groupValues?.get(1)?.toLongOrNull() ?: 0L
                    val time = if (seconds in 1..Long.MAX_VALUE / 1000) seconds * 1000 else 0
                    pages += Page(url, text(match.groupValues[3]).ifEmpty { url }, time,
                        folder = path.toList())
                }
                match.value.startsWith("<dl", ignoreCase = true) -> {
                    val name = heading?.let { bookmarkFolder(listOf(it)).firstOrNull() }
                    if (name != null && path.size < 32) {
                        path += name
                        folders.add(path.toList())
                        levels += true
                    } else levels += false
                    heading = null
                }
                match.value.startsWith("</dl", ignoreCase = true) -> {
                    if (levels.removeLastOrNull() == true) path.removeAt(path.lastIndex)
                    heading = null
                }
            }
        }
        return BookmarkCollection.withFolders(pages, folders)
    }

    private fun text(html: String) = unescape(html.replace(tag, "")).trim()

    fun parseChromium(json: String): BookmarkCollection {
        val roots = JSONObject(json).getJSONObject("roots")
        val pages = ArrayList<Page>()
        val folders = ArrayList<List<String>>()
        val seen = HashSet<String>()
        fun walk(node: JSONObject, path: List<String>, depth: Int) {
            if (depth >= 64 || pages.size + folders.size >= 50_000) return
            val name = node.optString("name")
            if (node.optString("type") == "url") {
                val url = node.optString("url")
                if (BrowserPolicy.webUrl(url) == null || !seen.add(url)) return
                val micros = node.optString("date_added").toLongOrNull() ?: 0L
                val date = (micros / 1000 - 11_644_473_600_000).coerceAtLeast(0)
                pages += Page(url, name.ifEmpty { url }, date, folder = path)
            } else {
                val children = node.optJSONArray("children") ?: return
                val folder = bookmarkFolder(path + name)
                if (folder != path) folders.add(folder)
                for (index in 0 until children.length()) {
                    children.optJSONObject(index)?.let { walk(it, folder, depth + 1) }
                }
            }
        }
        for (key in roots.keys().asSequence().sorted()) roots.optJSONObject(key)?.let { walk(it, emptyList(), 0) }
        return BookmarkCollection.withFolders(pages, folders)
    }

    fun write(pages: List<Page>, folders: List<List<String>> = emptyList()): String = buildString {
        append("<!DOCTYPE NETSCAPE-Bookmark-file-1>\n")
        append("<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">\n")
        append("<TITLE>Bookmarks</TITLE>\n<H1>Bookmarks</H1>\n<DL><p>\n")
        val groups = pages.groupBy { it.folder }
        val children = BookmarkCollection.withFolders(pages, folders).folders.groupBy({ it.dropLast(1) }, { it.last() })
        fun writeFolder(path: List<String>) {
            val indent = "    ".repeat(path.size + 1)
            for (page in groups[path].orEmpty()) {
                append(indent).append("<DT><A HREF=\"").append(escape(page.url)).append("\" ADD_DATE=\"").append(page.time / 1000)
                    .append("\">").append(escape(page.title.ifBlank { page.url })).append("</A>\n")
            }
            for (name in children[path].orEmpty()) {
                append(indent).append("<DT><H3>").append(escape(name)).append("</H3>\n")
                append(indent).append("<DL><p>\n")
                writeFolder(path + name)
                append(indent).append("</DL><p>\n")
            }
        }
        writeFolder(emptyList())
        append("</DL><p>\n")
    }

    private fun escape(text: String) = text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;")

    private fun unescape(text: String) = entity.replace(text) { match ->
        val value = match.groupValues[1]
        when (value) {
            "amp" -> "&"
            "lt" -> "<"
            "gt" -> ">"
            "quot" -> "\""
            "apos" -> "'"
            "nbsp" -> "\u00a0"
            else -> {
                val hex = value.startsWith("#x", ignoreCase = true)
                val point = value.drop(if (hex) 2 else 1).toIntOrNull(if (hex) 16 else 10)
                if (point == null || !Character.isValidCodePoint(point) || point in 0xD800..0xDFFF) match.value
                else String(Character.toChars(point))
            }
        }
    }
}

/** Bookmarks and history, newest first, kept as JSON in the app's private preferences. */
internal class Library(context: Context, profile: BrowserProfile) {
    private val store = profile.preferences(context, "library")
    private val inputHistory = InputHistoryStore(profile.files(context, "input-history.json"))
    var bookmarkCollection = BookmarkCollection.withFolders(read("bookmarks"), readFolders())
        private set
    val bookmarks get() = bookmarkCollection.pages
    var history = read("history")
        private set
    var quickLinks: List<QuickLink>? = readQuickLinks()
        set(value) {
            field = value
            saveQuickLinks(value)
        }
    var historyDeletionGeneration = 0L
        private set
    /** The user added or removed a bookmark (for sync). */
    var changed: () -> Unit = {}

    fun isBookmarked(url: HttpUrl) = bookmarks.any { bookmarkKey(it.url) == pageKey(url) }

    fun createBookmarkFolder(inFolder: List<String>, name: String): Boolean =
        bookmarkCollection.createFolder(inFolder, name)?.let(::saveBookmarks) ?: false

    fun moveBookmarkFolder(path: List<String>, parent: List<String>, name: String): Boolean =
        bookmarkCollection.moveFolder(path, parent, name)?.let(::saveBookmarks) ?: false

    fun deleteBookmarkFolder(path: List<String>): Boolean =
        bookmarkCollection.deleteFolder(path)?.let(::saveBookmarks) ?: false

    /** Adds the page, or removes it when it is already bookmarked. Returns whether it is bookmarked now. */
    fun toggleBookmark(url: HttpUrl, title: String): Boolean {
        val added = !isBookmarked(url)
        val pages = if (added) {
            listOf(Page(url.toString(), title, System.currentTimeMillis())) + bookmarks
        } else {
            bookmarks.filterNot { bookmarkKey(it.url) == pageKey(url) }
        }
        return if (saveBookmarks(bookmarkCollection.copy(pages = pages))) added else !added
    }

    fun removeBookmark(url: String) {
        saveBookmarks(bookmarkCollection.copy(pages = bookmarks.filter { it.url != url }))
    }

    fun editBookmark(original: Page, address: String, title: String, folder: List<String>): Boolean {
        val url = BrowserPolicy.webUrl(address.trim()) ?: return false
        val index = bookmarks.indexOf(original)
        if (index < 0 || bookmarks.any { bookmarkKey(it.url) == pageKey(url) && it != original }) return false
        val edited = original.copy(url = url.toString(), title = title.trim().take(250).ifEmpty { url.toString() }, folder = bookmarkFolder(folder))
        if (edited == original) return true
        val saved = bookmarks.toMutableList().apply { set(index, edited) }
        return saveBookmarks(BookmarkCollection.withFolders(saved, bookmarkCollection.folders))
    }

    /** Imported bookmarks that are not bookmarked yet go behind the existing ones. Returns how many were added. */
    fun addBookmarks(pages: List<Page>, folders: List<List<String>> = emptyList()): Int? {
        val known = bookmarks.mapNotNull { bookmarkKey(it.url) }.toMutableSet()
        val now = System.currentTimeMillis()
        val fresh = pages.mapNotNull { page ->
            val address = BrowserPolicy.webUrl(page.url)?.takeIf { known.add(pageKey(it)) } ?: return@mapNotNull null
            page.copy(url = address.toString(), time = page.time.takeIf { it > 0 } ?: now)
        }
        if (fresh.isEmpty() && folders.isEmpty()) return 0
        val merged = BookmarkCollection.withFolders(bookmarks + fresh, bookmarkCollection.folders + folders)
        return if (saveBookmarks(merged)) fresh.size else null
    }

    /** Bookmarks taken over from the sync file. */
    fun replaceBookmarks(pages: List<Page>, folders: List<List<String>>? = null): Boolean {
        val entries = pages.filter { BrowserPolicy.webUrl(it.url) != null }.distinctBy { bookmarkKey(it.url) }
        return saveBookmarks(BookmarkCollection.withFolders(entries, folders ?: bookmarkCollection.folders), notify = false)
    }

    private fun saveBookmarks(snapshot: BookmarkCollection, notify: Boolean = true): Boolean {
        if (snapshot == bookmarkCollection) return true
        val saved = store.edit()
            .putString("bookmarks", pageRows(snapshot.pages).toString())
            .putString("bookmarkFolders", JSONArray(snapshot.folders).toString())
            .commit()
        if (!saved) return false
        bookmarkCollection = snapshot
        if (notify) changed()
        return true
    }

    fun importHistory(found: List<Page>): Int? {
        val merged = mergeHistory(history, found)
        if (merged == history) return 0
        val existing = history.mapTo(mutableSetOf(), Page::url)
        val previous = store.getString("history", null)
        if (!store.edit().putString("history", pageRows(merged, titleLimit = 4096).toString()).commit()) {
            store.edit().putString("history", previous).apply()
            return null
        }
        history = merged
        return merged.count { it.url !in existing }
    }

    fun visited(url: HttpUrl, title: String) {
        val address = pageKey(url)
        val old = history.find { canonicalKey(it.url) == address }
        val visits = (old?.visits ?: 0).coerceIn(0, Int.MAX_VALUE - 1) + 1
        val entry = Page(address, title.ifBlank { old?.title.orEmpty() }, System.currentTimeMillis(), visits)
        history = (listOf(entry) + history.filterNot { canonicalKey(it.url) == address }).take(HISTORY_LIMIT)
        saveHistory()
    }

    /** A title that arrives after the page finished loading. */
    fun retitle(url: HttpUrl, title: String) {
        if (title.isBlank()) return
        val address = pageKey(url)
        val index = history.indexOfFirst { canonicalKey(it.url) == address }
        if (index < 0 || history[index].title == title) return
        history = history.toMutableList().apply { set(index, this[index].copy(title = title)) }
        saveHistory()
    }

    fun removeVisit(url: String) {
        historyDeletionGeneration++
        val key = canonicalKey(url)
        history = history.filter { it.url != url && canonicalKey(it.url) != key }
        saveHistory()
        inputHistory.prune { canonicalKey(it) == key }
        quickLinks?.let { links ->
            val kept = links.filterNot { it.fromHistory && canonicalKey(it.page.url) == key }
            if (kept.size != links.size) quickLinks = kept
        }
    }

    fun removeSite(site: String) {
        historyDeletionGeneration++
        val target = site.trim().lowercase().trimEnd('.')
        fun matchesSite(rawUrl: String): Boolean {
            val parsed = BrowserPolicy.webUrl(rawUrl) ?: return false
            val host = parsed.host.lowercase().trimEnd('.')
            return host == target || host.endsWith(".$target") || BrowserPolicy.site(parsed) == target
        }
        history = history.filterNot { matchesSite(it.url) }
        saveHistory()
        inputHistory.prune(::matchesSite)
        quickLinks?.let { links ->
            val kept = links.filterNot { it.fromHistory && matchesSite(it.page.url) }
            if (kept.size != links.size) quickLinks = kept
        }
    }

    fun clearHistory(since: Long? = null): Boolean {
        historyDeletionGeneration++
        val removedKeys = if (since == null) null else history.filter { it.time >= since }.mapTo(HashSet()) { canonicalKey(it.url) }
        val kept = if (since == null) emptyList() else history.filter { it.time < since }
        if (since != null && kept == history) return true
        val previous = store.getString("history", null)
        val saved = kept.takeUnless { it.isEmpty() }?.let { pageRows(it, titleLimit = 4096).toString() }
        if (!store.edit().putString("history", saved).commit()) {
            store.edit().putString("history", previous).apply()
            return false
        }
        history = kept
        if (since == null) {
            inputHistory.clear()
            quickLinks?.let { links ->
                val keptLinks = links.filterNot { it.fromHistory }
                if (keptLinks.size != links.size) quickLinks = keptLinks
            }
        } else {
            val removed = removedKeys.orEmpty()
            if (removed.isNotEmpty()) inputHistory.prune { canonicalKey(it) in removed }
            val retained = kept.mapTo(HashSet()) { canonicalKey(it.url) }
            quickLinks?.let { links ->
                val keptLinks = links.filterNot { link ->
                    if (!link.fromHistory) return@filterNot false
                    val key = canonicalKey(link.page.url)
                    key in removed || (key !in retained && link.page.time >= since)
                }
                if (keptLinks.size != links.size) quickLinks = keptLinks
            }
        }
        return true
    }

    fun suggestEntries(
        query: String,
        openTabs: List<Page>,
        limit: Int = 6,
        nowMs: Long = System.currentTimeMillis(),
    ): List<SuggestionItem> = suggestEntries(query, bookmarks, history, openTabs, limit, nowMs, ::adaptiveScore)

    fun recordInputChoice(prefix: String, url: String, nowMs: Long = System.currentTimeMillis()) =
        inputHistory.record(prefix, url, nowMs)

    internal fun adaptiveScore(prefix: String, url: String, today: Int): Double =
        inputHistory.score(prefix, url, today)

    fun addressCompletion(query: String, entries: List<Page>): Pair<String, String>? =
        com.nowaddlearound.poubrowser.addressCompletion(query, entries)

    fun effectiveStartPageShortcuts(): List<QuickLink> =
        effectiveStartPageShortcuts(quickLinks, bookmarks, history)

    fun addQuickLink(url: String, title: String?) {
        val parsed = normalizeQuickLinkUrl(url) ?: return
        val key = pageKey(parsed)
        val base = effectiveStartPageShortcuts()
        if (base.any { canonicalKey(it.page.url) == key }) return
        val label = title?.trim()?.takeIf { it.isNotEmpty() } ?: parsed.host.removePrefix("www.")
        quickLinks = base + QuickLink(Page(parsed.toString(), label, System.currentTimeMillis()), fromHistory = false)
    }

    fun removeQuickLinkAt(index: Int) {
        val base = effectiveStartPageShortcuts()
        if (index !in base.indices) return
        quickLinks = base.filterIndexed { i, _ -> i != index }
    }

    fun moveQuickLink(from: Int, to: Int) {
        val base = effectiveStartPageShortcuts().toMutableList()
        if (from !in base.indices || to !in base.indices || from == to) return
        val item = base.removeAt(from)
        base.add(to, item)
        quickLinks = base
    }

    fun resetQuickLinks() {
        quickLinks = null
    }

    private fun readQuickLinks(): List<QuickLink>? {
        val raw = store.getString("quickLinks", null) ?: return null
        return runCatching {
            val rows = JSONArray(raw)
            (0 until rows.length()).mapNotNull { index ->
                val row = rows.optJSONObject(index) ?: return@mapNotNull null
                val url = row.optString("url")
                if (BrowserPolicy.webUrl(url) == null) return@mapNotNull null
                QuickLink(
                    page = Page(url, row.optString("title"), row.optLong("time"), row.optInt("visits")),
                    fromHistory = row.optBoolean("fromHistory", false),
                )
            }
        }.getOrNull()
    }

    private fun saveQuickLinks(links: List<QuickLink>?) {
        if (links == null) {
            store.edit().remove("quickLinks").apply()
            return
        }
        val rows = JSONArray().apply {
            for (link in links) put(JSONObject().apply {
                put("url", link.page.url)
                put("title", link.page.title.take(250))
                put("time", link.page.time)
                put("visits", link.page.visits)
                put("fromHistory", link.fromHistory)
            })
        }
        store.edit().putString("quickLinks", rows.toString()).apply()
    }

    private fun read(name: String): List<Page> = runCatching {
        val rows = JSONArray(store.getString(name, "[]"))
        (0 until rows.length()).mapNotNull { index ->
            val row = rows.optJSONObject(index) ?: return@mapNotNull null
            Page(row.optString("url"), row.optString("title"), row.optLong("time"), row.optInt("visits"),
                bookmarkFolder(row.optJSONArray("folder")))
        }.filter { BrowserPolicy.webUrl(it.url) != null }
    }.getOrDefault(emptyList())

    private fun readFolders() = runCatching { bookmarkPaths(JSONArray(store.getString("bookmarkFolders", "[]"))) }
        .getOrDefault(emptyList())

    private fun pageRows(pages: List<Page>, titleLimit: Int = 250) = JSONArray().apply {
        for (page in pages) put(JSONObject().apply {
            put("url", page.url)
            val titleLength = minOf(titleLimit, page.title.codePointCount(0, page.title.length))
            put("title", page.title.substring(0, page.title.offsetByCodePoints(0, titleLength)))
            put("time", page.time)
            put("visits", page.visits)
            if (page.folder.isNotEmpty()) put("folder", JSONArray(page.folder))
        })
    }

    private fun saveHistory() = store.edit().putString("history", pageRows(history, titleLimit = 4096).toString()).apply()
}
