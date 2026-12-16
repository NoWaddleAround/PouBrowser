package com.nowaddlearound.poubrowser

import com.nowaddlearound.poubrowser.BrowserSession.Tab

internal object TabOrder {
    fun canPin(tab: Tab) = !tab.isPrivate && tab.opener == null
    fun canDuplicate(tab: Tab) = tab.opener == null && tab.address != null

    fun otherTabsToClose(tabs: List<Tab>, keep: Tab): List<Tab> {
        if (keep !in tabs || keep.opener != null) return emptyList()
        val openers = tabs.mapNotNull(Tab::opener).toSet()
        return tabs.filter { tab ->
            tab !== keep && tab.profile == keep.profile && !tab.isPinned && tab.opener == null && tab !in openers
        }
    }

    fun setPinned(tabs: MutableList<Tab>, tab: Tab, pinned: Boolean): Boolean {
        if (!canPin(tab) || tab.isPinned == pinned || !tabs.remove(tab)) return false
        tab.isPinned = pinned
        if (pinned) tab.groupId = null
        tabs.add(pinnedCount(tabs), tab)
        return true
    }

    private fun pinnedCount(tabs: List<Tab>): Int = tabs.count { it.isPinned }

    /** A link or popup from a pinned tab opens immediately after the pinned section. */
    fun insertionAfter(tabs: List<Tab>, opener: Tab): Int =
        maxOf(tabs.indexOf(opener) + 1, pinnedCount(tabs))

    fun duplicate(tabs: MutableList<Tab>, source: Tab): Tab? {
        val address = source.address ?: return null
        if (source !in tabs || source.opener != null) return null
        return Tab(address = address, title = source.title, profile = source.profile).also { copy ->
            copy.groupId = source.groupId
            tabs.add(insertionAfter(tabs, source), copy)
        }
    }

    fun insertionFor(tabs: List<Tab>, tab: Tab, pinnedIndex: Int? = null): Int {
        if (pinnedIndex != null) return pinnedIndex.coerceIn(0, pinnedCount(tabs))
        val group = tab.groupId ?: return tabs.size
        val lastMember = tabs.indexOfLast { it.groupId == group }
        return if (lastMember < 0) tabs.size else lastMember + 1
    }

    fun canMove(tab: Tab, target: Tab): Boolean =
        tab !== target && tab.opener == null && target.opener == null &&
            tab.profile == target.profile && tab.isPinned == target.isPinned && tab.groupId == target.groupId

    /** Reorder tabs within their own section, leaving other groups or private tabs in their slots. */
    fun move(tabs: MutableList<Tab>, tab: Tab, target: Tab): Boolean {
        if (!canMove(tab, target)) return false
        val slots = tabs.indices.filter { tabs[it] === tab || canMove(tab, tabs[it]) }
        val peers = slots.map(tabs::get).toMutableList()
        val from = peers.indexOf(tab)
        val to = peers.indexOf(target)
        if (from < 0 || to < 0) return false
        peers.removeAt(from)
        peers.add(to, tab)
        for ((index, slot) in slots.withIndex()) tabs[slot] = peers[index]
        return true
    }

    fun <T> duplicateTabs(
        tabs: List<T>,
        current: T?,
        isPrivate: (T) -> Boolean,
        isTemporaryPopup: (T) -> Boolean,
        isPinned: (T) -> Boolean,
        urlOf: (T) -> String?,
    ): List<T> {
        if (current == null) return emptyList()
        val mode = isPrivate(current)
        val seen = HashSet<String>()
        if (!isTemporaryPopup(current)) urlOf(current)?.takeIf { it.isNotEmpty() }?.let(seen::add)
        for (tab in tabs) {
            if (isPrivate(tab) == mode && !isTemporaryPopup(tab) && isPinned(tab)) {
                urlOf(tab)?.takeIf { it.isNotEmpty() }?.let(seen::add)
            }
        }
        val duplicates = ArrayList<T>()
        for (tab in tabs) {
            if (tab === current || isPrivate(tab) != mode || isTemporaryPopup(tab) || isPinned(tab)) continue
            val url = urlOf(tab)?.takeIf { it.isNotEmpty() } ?: continue
            if (!seen.add(url)) duplicates.add(tab)
        }
        return duplicates
    }
}
