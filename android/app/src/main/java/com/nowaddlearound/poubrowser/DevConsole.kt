package com.nowaddlearound.poubrowser

/** A console line from the page or a command and its result. */
internal class DevEntry(val level: String, val text: String)

internal class DevConsole {
    enum class Filter(val german: String, val english: String) {
        ALL("Alle Stufen", "All levels"), ERRORS("Fehler", "Errors"), WARNINGS("Warnungen", "Warnings"),
        INFORMATION("Info", "Info"), VERBOSE("Debug", "Debug");

        fun includes(level: String): Boolean = when (this) {
            ALL -> true
            ERRORS -> level == "error"
            WARNINGS -> level == "warn"
            INFORMATION -> level == "info" || level == "log"
            VERBOSE -> level == "debug"
        }
    }

    var preservesLog = false
    var evaluationGeneration = 0
        private set
    private val log = ArrayDeque<DevEntry>()

    fun entries(filter: Filter): List<DevEntry> = log.filter { filter.includes(it.level) }

    fun append(entry: DevEntry) {
        log.addLast(DevEntry(entry.level, entry.text.take(6000)))
        if (log.size > 1000) log.removeFirst()
    }

    fun invalidateEvaluation() { evaluationGeneration++ }

    fun navigate() {
        if (preservesLog) invalidateEvaluation() else clear()
    }

    fun clear() {
        invalidateEvaluation()
        log.clear()
    }
}
