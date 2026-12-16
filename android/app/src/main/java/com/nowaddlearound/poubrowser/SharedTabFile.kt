package com.nowaddlearound.poubrowser

import okhttp3.HttpUrl
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.util.UUID

internal object SharedTabFile {
    const val MAX_BYTES = 512 * 1024
    const val MAX_DEVICES = 24
    const val MAX_DEVICE_FILES = 64
    private const val MAX_TABS = 100
    private const val MAX_URL_BYTES = 2048
    private const val PREFIX = "PouBrowser-Tabs-"
    private const val SUFFIX = ".json"

    fun name(id: UUID): String = "$PREFIX$id$SUFFIX"

    fun deviceId(name: String): UUID? {
        if (!name.startsWith(PREFIX) || !name.endsWith(SUFFIX)) return null
        val id = runCatching { UUID.fromString(name.removePrefix(PREFIX).removeSuffix(SUFFIX)) }.getOrNull()
        return id?.takeIf { name(it) == name }
    }

    fun address(raw: String): HttpUrl? {
        if (raw.toByteArray().size > MAX_URL_BYTES ||
            raw.any { it.isWhitespace() || it.isISOControl() || it.category == CharCategory.FORMAT } ||
            '@' in raw.substringAfter("://", "").takeWhile { it !in "/?#" }) return null
        val url = BrowserPolicy.webUrl(raw)?.newBuilder()?.query(null)?.fragment(null)?.build()
        return url?.takeIf { it.toString().toByteArray().size <= MAX_URL_BYTES }
    }

    fun encode(urls: List<HttpUrl>): String {
        val addresses = urls.asSequence().mapNotNull { address(it.toString()) }
            .distinct().take(MAX_TABS).map(HttpUrl::toString).toList()
        return JSONObject().put("format", 1).put("tabs", JSONArray(addresses)).toString()
    }

    fun snapshot(urls: List<String>): ByteArray? {
        val sanitized = urls.mapNotNull(::address).distinct().take(MAX_TABS)
        if (sanitized.isEmpty()) return null
        return encode(sanitized).toByteArray(Charsets.UTF_8)
    }

    fun decode(raw: String): List<HttpUrl> {
        require(raw.toByteArray().size <= MAX_BYTES)
        val reader = JSONTokener(raw)
        val document = reader.nextValue() as? JSONObject
        require(document != null && reader.nextClean() == '\u0000')
        require((document.opt("format") as? Number)?.toDouble() == 1.0)
        val tabs = document.optJSONArray("tabs")
        require(tabs != null && tabs.length() <= MAX_TABS)
        return (0 until tabs.length()).map { index ->
            requireNotNull((tabs.opt(index) as? String)?.let(::address))
        }.distinct()
    }
}
