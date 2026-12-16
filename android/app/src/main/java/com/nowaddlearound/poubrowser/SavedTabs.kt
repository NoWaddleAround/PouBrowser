package com.nowaddlearound.poubrowser

import android.os.Bundle
import okhttp3.HttpUrl
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

internal enum class StartupMode(val stored: String) {
    PREVIOUS("previous"),
    START_PAGE("startPage"),
    ADDRESS("address");

    companion object {
        fun fromStored(value: String?): StartupMode =
            entries.firstOrNull { it.stored == value } ?: PREVIOUS
    }
}

internal data class SavedTabs(val tabs: String, val groups: String, val current: Int) {
    companion object {
        fun capture(tabs: List<BrowserSession.Tab>, current: BrowserSession.Tab, groups: TabGroups): SavedTabs {
            val kept = tabs.filter { it.recordsBrowsingActivity }
            groups.retain(kept.mapNotNull { it.groupId }.toSet())
            val rows = JSONArray()
            for (tab in kept) {
                rows.put(JSONObject().apply {
                    put("url", tab.address?.toString().orEmpty())
                    put("title", tab.title.take(250))
                    put("scroll", tab.scroll)
                    if (tab.isPinned) put("pinned", true)
                    else groups[tab.groupId]?.let { put("group", it.id) }
                })
            }
            return SavedTabs(rows.toString(), groups.encode(), kept.indexOf(current.opener ?: current))
        }

        fun restore(raw: String?, groups: TabGroups): MutableList<BrowserSession.Tab> {
            val rows = raw?.let { runCatching { JSONArray(it) }.getOrNull() } ?: JSONArray()
            val tabs = (0 until rows.length()).mapNotNull { index ->
                val row = rows.optJSONObject(index) ?: return@mapNotNull null
                BrowserSession.Tab(
                    BrowserPolicy.webUrl(row.optString("url")),
                    row.optString("title").take(250),
                    row.optInt("scroll").coerceAtLeast(0),
                ).apply {
                    isPinned = row.opt("pinned") == true
                    if (!isPinned) groupId = groups[row.optString("group")]?.id
                }
            }.toMutableList()
            groups.retain(tabs.mapNotNull { it.groupId }.toSet())
            if (tabs.isEmpty()) tabs.add(BrowserSession.Tab())
            return tabs
        }
    }
}

internal data class ClosedTab(
    val id: String,
    val url: HttpUrl?,
    val title: String,
    val scroll: Int,
    var group: TabGroup?,
    val pinnedIndex: Int?,
    val closedAt: Long? = null,
) {
    /** In-memory navigation state for instant reopen; never serialized. */
    var navigationState: Bundle? = null
}

internal class ClosedTabs(raw: String?) {
    private val entries = ArrayDeque<ClosedTab>()

    init {
        val saved = raw?.let { runCatching { JSONArray(it) }.getOrNull() } ?: JSONArray()
        val seen = hashSetOf<String>()
        for (index in (saved.length() - LIMIT).coerceAtLeast(0) until saved.length()) {
            val row = saved.optJSONObject(index) ?: continue
            val id = uuid(row.optString("id")) ?: continue
            val address = row.optString("url")
            val url = BrowserPolicy.webUrl(address)
            if (address.isNotEmpty() && url == null) continue
            val pinned = row.optInt("pinnedIndex", -1).takeIf { it >= 0 }
            val group = if (pinned == null) row.optJSONObject("group")?.let { item ->
                val groupId = uuid(item.optString("id")) ?: return@let null
                val name = item.optString("name").trim()
                TabGroup(groupId, name).takeIf { name.isNotEmpty() && name.length <= 60 && name.none(Char::isISOControl) }
            } else null
            if ((url != null || pinned != null || group != null) && seen.add(id)) {
                val closedAt = row.optLong("closedAt").takeIf { it > 0 }
                entries.addLast(ClosedTab(id, url, row.optString("title").take(250), row.optInt("scroll").coerceAtLeast(0), group, pinned, closedAt))
            }
        }
    }

    val latest: List<ClosedTab> get() = entries.reversed()

    fun record(
        tab: BrowserSession.Tab,
        group: TabGroup?,
        index: Int,
        closedAt: Long? = System.currentTimeMillis(),
        navigationState: Bundle? = null,
    ) {
        if (!tab.recordsBrowsingActivity || (tab.address == null && group == null && !tab.isPinned)) return
        if (entries.size >= LIMIT) entries.removeFirst().navigationState = null
        entries.addLast(ClosedTab(UUID.randomUUID().toString(), tab.address, tab.title.take(250), tab.scroll.coerceAtLeast(0),
            group.takeUnless { tab.isPinned }, index.takeIf { tab.isPinned }, closedAt).also {
            it.navigationState = navigationState
        })
    }

    fun take(id: String? = null): ClosedTab? {
        if (id == null) return entries.removeLastOrNull()
        val index = entries.indexOfFirst { it.id == id }
        return if (index >= 0) entries.removeAt(index) else null
    }

    fun updateGroup(id: String, replacement: TabGroup?) {
        for (entry in entries) if (entry.group?.id == id) entry.group = replacement
        entries.removeAll { it.group == null && it.url == null && it.pinnedIndex == null }
    }

    fun removeWhere(excludes: (ClosedTab) -> Boolean) = entries.removeAll { entry ->
        if (excludes(entry)) {
            entry.navigationState = null
            true
        } else false
    }

    fun clear() {
        for (entry in entries) entry.navigationState = null
        entries.clear()
    }

    fun clearSince(cutoff: Long?, persist: (String?) -> Boolean): Boolean {
        val kept = if (cutoff == null) emptyList() else entries.filter { it.closedAt == null || it.closedAt < cutoff }
        if (!persist(kept.takeIf { it.isNotEmpty() }?.let(::encode))) return false
        val keptIds = kept.mapTo(HashSet()) { it.id }
        for (entry in entries) if (entry.id !in keptIds) entry.navigationState = null
        entries.clear()
        entries.addAll(kept)
        return true
    }

    fun encode(): String = encode(entries)

    private fun encode(rows: List<ClosedTab>): String = JSONArray().apply {
        for (entry in rows) put(JSONObject().apply {
            put("id", entry.id).put("url", entry.url?.toString().orEmpty()).put("title", entry.title).put("scroll", entry.scroll)
            entry.pinnedIndex?.let { put("pinnedIndex", it) }
            entry.closedAt?.let { put("closedAt", it) }
            entry.group?.let { put("group", JSONObject().put("id", it.id).put("name", it.name)) }
        })
    }.toString()

    private fun uuid(raw: String) = runCatching { UUID.fromString(raw).toString() }.getOrNull()?.takeIf { it == raw }

    private companion object { const val LIMIT = 10 }
}
