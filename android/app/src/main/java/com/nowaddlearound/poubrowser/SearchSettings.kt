package com.nowaddlearound.poubrowser

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

internal data class SearchEngineDraft(val id: UUID = UUID.randomUUID(), val name: String, val keyword: String, val template: String)

internal class SearchSettings(raw: String?, legacySelection: String?, private val store: (String) -> Unit = {}) {
    private val custom = mutableListOf<BrowserPolicy.SearchEngine>()
    private var selection = BrowserPolicy.searchEngines.first().id
    val entries get() = BrowserPolicy.searchEngines + custom
    val selected get() = entries.firstOrNull { it.id == selection } ?: BrowserPolicy.searchEngines.first()

    init {
        val saved = raw?.takeIf { it.length <= 256 * 1024 }?.let { runCatching { JSONObject(it) }.getOrNull() }
        val list = saved?.optJSONArray("custom")
        for (index in 0 until minOf(list?.length() ?: 0, 32)) {
            val row = list?.optJSONObject(index) ?: continue
            val id = runCatching { UUID.fromString(row.optString("id")) }.getOrNull() ?: continue
            if (custom.any { it.id == id.toString() }) continue
            val name = row.opt("name") as? String ?: continue
            val keyword = row.opt("keyword") as? String ?: continue
            val template = row.opt("template") as? String ?: continue
            candidate(SearchEngineDraft(id, name, keyword, template))?.let(custom::add)
        }
        val id = (saved?.opt("selection") as? String) ?: legacySelection
        if (entries.any { it.id == id }) selection = id!!
    }

    fun select(id: String) {
        if (selection == id || entries.none { it.id == id }) return
        selection = id
        persist()
    }

    fun candidate(draft: SearchEngineDraft): BrowserPolicy.SearchEngine? {
        val engine = BrowserPolicy.SearchEngine.custom(draft) ?: return null
        val keyword = engine.custom?.keyword.orEmpty()
        if (custom.size >= 32 && custom.none { it.id == engine.id }) return null
        return engine.takeUnless {
            entries.any { other -> other.id != engine.id && (other.name.equals(engine.name, ignoreCase = true) ||
                (keyword.isNotEmpty() && other.custom?.keyword == keyword)) }
        }
    }

    fun save(draft: SearchEngineDraft): Boolean {
        val engine = candidate(draft) ?: return false
        val index = custom.indexOfFirst { it.id == engine.id }
        if (index >= 0) custom[index] = engine else custom.add(engine)
        persist()
        return true
    }

    fun remove(id: UUID): Boolean {
        if (!custom.removeAll { it.custom?.id == id }) return false
        if (selection == id.toString()) selection = BrowserPolicy.searchEngines.first().id
        persist()
        return true
    }

    fun shortcut(input: String): Pair<BrowserPolicy.SearchEngine, String>? {
        if (!input.startsWith('@')) return null
        val split = input.indexOfFirst(Char::isWhitespace)
        if (split <= 1) return null
        val keyword = input.substring(1, split).lowercase()
        val query = input.substring(split).trim().takeIf(String::isNotEmpty) ?: return null
        val engine = custom.firstOrNull { it.custom?.keyword == keyword } ?: return null
        return engine to query
    }

    private fun persist() {
        val rows = JSONArray()
        for (engine in custom) engine.custom?.let {
            rows.put(JSONObject().put("id", it.id.toString()).put("name", it.name).put("keyword", it.keyword).put("template", it.template))
        }
        store(JSONObject().put("selection", selection).put("custom", rows).toString())
    }
}
