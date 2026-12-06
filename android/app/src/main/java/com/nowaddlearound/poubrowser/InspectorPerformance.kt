package com.nowaddlearound.poubrowser

import org.json.JSONObject

/** Snapshot of what the top document's Performance Timeline API exposed. */
internal data class InspectorPerformance(
    val firstByte: Long?,
    val firstContentfulPaint: Long?,
    val contentReady: Long?,
    val load: Long?,
    val resources: List<Resource>,
    val limited: Boolean,
) {
    data class Resource(
        val url: String,
        val start: Long,
        val duration: Long,
        val status: Int?,
        val bytes: Long?,
        val protocol: String,
        val initiator: String,
    )

    companion object {
        private const val RESOURCE_LIMIT = 100
        private const val MAX_TIME = 604_800_000L
        private const val MAX_SAFE_INTEGER = 9_007_199_254_740_991L
        private val token = Regex("[a-zA-Z0-9._/-]{1,24}")

        fun read(data: JSONObject, origin: WebsiteOrigin): InspectorPerformance? {
            if (data.opt("origin") != origin.address) return null
            val page = data.optJSONObject("navigation") ?: return null
            val rows = data.optJSONArray("resources") ?: return null
            val resources = (0 until minOf(rows.length(), RESOURCE_LIMIT)).mapNotNull { index ->
                rows.optJSONObject(index)?.let(::resource)
            }.sortedWith(compareByDescending<Resource> { it.duration }.thenBy { it.start })
            return InspectorPerformance(
                page.boundedInteger("firstByte", MAX_TIME), page.boundedInteger("firstContentfulPaint", MAX_TIME),
                page.boundedInteger("contentReady", MAX_TIME), page.boundedInteger("load", MAX_TIME), resources,
                data.optBoolean("limited") || rows.length() > RESOURCE_LIMIT,
            )
        }

        private fun resource(row: JSONObject): Resource? {
            val url = (row.opt("url") as? String)?.takeIf { it.length <= 1024 }?.let(BrowserPolicy::webUrl) ?: return null
            if (url.encodedQuery != null || url.encodedFragment != null) return null
            val start = row.boundedInteger("start", MAX_TIME) ?: return null
            val duration = row.boundedInteger("duration", MAX_TIME) ?: return null
            return Resource(
                url.toString(), start, duration, row.boundedInteger("status", 599)?.takeIf { it >= 100 }?.toInt(),
                row.boundedInteger("bytes", MAX_SAFE_INTEGER),
                row.label("protocol"), row.label("initiator"),
            )
        }

        private fun JSONObject.label(name: String): String =
            (opt(name) as? String)?.takeIf(token::matches).orEmpty()

        private fun JSONObject.boundedInteger(name: String, max: Long): Long? {
            val value = (opt(name) as? Number)?.toDouble() ?: return null
            return value.takeIf { it in 0.0..max.toDouble() && it % 1 == 0.0 }?.toLong()
        }
    }
}
