package com.nowaddlearound.poubrowser

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID

internal data class BrowserProfile(val id: UUID?, val name: String) {
    val webViewName get() = id?.let { "profile-$it" }
    val title get() = if (id == null) L("Standardprofil", "Default Profile") else name

    fun storageName(key: String) = webViewName?.let { "$key.$it" } ?: key
    fun dataPath(path: String) = id?.let { "profiles/$it/$path" } ?: path
    fun preferences(context: Context, key: String) = context.getSharedPreferences(storageName(key), Context.MODE_PRIVATE)
    fun files(context: Context, path: String) = File(context.filesDir, dataPath(path))

    companion object {
        val Default = BrowserProfile(null, "")
    }
}

internal class BrowserProfiles(context: Context) {
    private val store = context.getSharedPreferences("browserProfiles", Context.MODE_PRIVATE)
    private val named get() = decode(store.getString("named", null))
    val all get() = listOf(BrowserProfile.Default) + named
    val selected get() = selection(store.getString("selected", null), named)
    val hasNamedProfiles get() = store.contains("named") || store.contains("selected")

    fun add(profile: BrowserProfile): Boolean {
        val saved = store.getString("named", null)
        val profiles = decode(saved)
        if (profile.id == null || profiles.any { it.id == profile.id } || availableName(profile.name, profiles) != profile.name) return false
        if (store.edit().putString("named", encode(profiles + profile)).commit()) return true
        store.edit().putString("named", saved).apply()
        return false
    }

    fun select(profile: BrowserProfile): Boolean {
        if (profile !in all) return false
        val previous = store.getString("selected", null)
        if (store.edit().putString("selected", profile.id?.toString()).commit()) return true
        store.edit().putString("selected", previous).apply()
        return false
    }

    companion object {
        fun selection(id: String?, profiles: List<BrowserProfile>): BrowserProfile? =
            if (id == null) BrowserProfile.Default else profiles.firstOrNull { it.id?.toString() == id }

        fun availableName(name: String, profiles: List<BrowserProfile>): String? {
            val title = name.trim()
            if (title.isEmpty() || title.length > 60 || title.any { it.isISOControl() || it in '\u202a'..'\u202e' || it in '\u2066'..'\u2069' }) return null
            val reserved = listOf("Default Profile", "Standardprofil")
            return title.takeUnless { value -> reserved.any { it.equals(value, ignoreCase = true) } ||
                profiles.any { it.name.equals(value, ignoreCase = true) } }
        }

        fun encode(profiles: List<BrowserProfile>): String = JSONArray().apply {
            for (profile in profiles) if (profile.id != null) {
                put(JSONObject().put("id", profile.id.toString()).put("name", profile.name))
            }
        }.toString()

        fun decode(raw: String?): List<BrowserProfile> {
            val rows = raw?.let { runCatching { JSONArray(it) }.getOrNull() } ?: return emptyList()
            return (0 until rows.length()).mapNotNull { index ->
                val row = rows.optJSONObject(index) ?: return@mapNotNull null
                val rawId = row.optString("id")
                val id = runCatching { UUID.fromString(rawId) }.getOrNull()?.takeIf { it.toString() == rawId }
                    ?: return@mapNotNull null
                val title = availableName(row.optString("name"), emptyList()) ?: return@mapNotNull null
                BrowserProfile(id, title)
            }.distinctBy { it.id }
        }
    }
}
