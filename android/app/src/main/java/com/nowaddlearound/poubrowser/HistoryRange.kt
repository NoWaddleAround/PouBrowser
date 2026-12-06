package com.nowaddlearound.poubrowser

internal enum class HistoryRange(private val german: String, private val english: String, private val hours: Long?) {
    HOUR("Letzte Stunde", "Last hour", 1),
    DAY("Letzte 24 Stunden", "Last 24 hours", 24),
    WEEK("Letzte 7 Tage", "Last 7 days", 168),
    ALL("Gesamter Zeitraum", "All time", null);

    val title get() = L(german, english)

    fun cutoff(now: Long): Long? = hours?.let { now - it * 3_600_000 }
}
