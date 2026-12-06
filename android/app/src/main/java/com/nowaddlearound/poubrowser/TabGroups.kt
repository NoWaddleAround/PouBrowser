package com.nowaddlearound.poubrowser

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

internal data class TabGroup(val id: String, val name: String)

internal class TabGroups(raw: String?) {
    private val groups = linkedMapOf<String, TabGroup>()

    init {
        val saved = raw?.let { runCatching { JSONArray(it) }.getOrNull() }
        if (saved != null) {
            for (index in 0 until saved.length()) {
                val row = saved.optJSONObject(index) ?: continue
                val id = row.optString("id")
                val name = availableName(row.optString("name")) ?: continue
                if (!groups.containsKey(id) && runCatching { UUID.fromString(id).toString() == id }.getOrDefault(false)) {
                    groups[id] = TabGroup(id, name)
                }
            }
        }
    }

    val all get() = groups.values.toList()

    operator fun get(id: String?) = groups[id]

    fun create(rawName: String): TabGroup? {
        val name = availableName(rawName) ?: return null
        val group = TabGroup(UUID.randomUUID().toString(), name)
        groups[group.id] = group
        return group
    }

    fun rename(id: String, rawName: String): Boolean {
        val group = groups[id] ?: return false
        val name = availableName(rawName, id) ?: return false
        groups[id] = group.copy(name = name)
        return true
    }

    fun restore(group: TabGroup): String? {
        if (group.id in groups) return group.id
        val original = validName(group.name) ?: return null
        val name = availableName(original) ?: (2..groups.size + 2).firstNotNullOf { number ->
            val suffix = " ($number)"
            availableName(original.take(60 - suffix.length).trimEnd() + suffix)
        }
        groups[group.id] = group.copy(name = name)
        return group.id
    }

    fun retain(memberships: Set<String>) {
        groups.keys.retainAll(memberships)
    }

    fun encode(): String = JSONArray().apply {
        for (group in groups.values) {
            put(JSONObject().put("id", group.id).put("name", group.name))
        }
    }.toString()

    private fun validName(raw: String): String? = raw.trim().takeIf { it.isNotEmpty() && it.length <= 60 && it.none(Char::isISOControl) }

    private fun availableName(raw: String, exceptId: String? = null): String? = validName(raw)?.takeIf { name ->
        groups.values.none { it.id != exceptId && it.name.equals(name, ignoreCase = true) }
    }
}
