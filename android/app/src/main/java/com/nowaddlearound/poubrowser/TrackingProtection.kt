package com.nowaddlearound.poubrowser

internal enum class TrackingProtection(val stored: String) {
    SYSTEM("system"),
    BASIC("basic"),
    BALANCED("balanced"),
    STRICT("strict");

    data class Rules(val lists: Boolean, val cookies: Boolean, val scripts: Boolean)

    fun rules(
        isPrivate: Boolean = false,
        isPopup: Boolean = false,
        siteUnfiltered: Boolean = false,
        permitsThirdPartyCookies: Boolean = false,
    ): Rules {
        val lists = (isPrivate || this != SYSTEM) && !siteUnfiltered
        val cookies = isPrivate || ((this == BALANCED || this == STRICT) && !permitsThirdPartyCookies)
        val scripts = this == STRICT && lists && !isPopup
        return Rules(lists, cookies, scripts)
    }

    fun label(): String = when (this) {
        SYSTEM -> L("System", "System")
        BASIC -> L("Basis", "Basic")
        BALANCED -> L("Ausgewogen", "Balanced")
        STRICT -> L("Streng", "Strict")
    }

    fun summary(): String = when (this) {
        SYSTEM -> L("Nur Basisschutz des Systems", "System protection only")
        BASIC -> L("Blockiert Tracker über Filterlisten", "Blocks trackers using filter lists")
        BALANCED -> L("Filterlisten und Drittanbieter-Cookies blockieren", "Filter lists and block third-party cookies")
        STRICT -> L("Filterlisten, Drittanbieter-Cookies und Drittanbieter-Skripte blockieren", "Filter lists, block third-party cookies and third-party scripts")
    }

    companion object {
        fun fromStored(value: String?): TrackingProtection =
            entries.firstOrNull { it.stored == value } ?: BALANCED
    }
}
