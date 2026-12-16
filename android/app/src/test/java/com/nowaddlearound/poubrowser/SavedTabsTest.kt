package com.nowaddlearound.poubrowser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SavedTabsTest {
    @Test fun recentHistoryDeletionPreservesOlderAndUndatedClosedTabs() {
        val now = 1_800_000_000_000L
        val cutoff = HistoryRange.HOUR.cutoff(now)!!
        val closed = ClosedTabs(null)
        fun record(label: String, whenClosed: Long?) {
            closed.record(BrowserSession.Tab(BrowserPolicy.webUrl("https://example.test/$label"), label), null, 0, whenClosed)
        }
        record("Older", cutoff - 1)
        record("Boundary", cutoff)
        record("Recent", now - 1)
        record("Legacy", null)
        val reloaded = ClosedTabs(closed.encode())
        assertTrue(reloaded.clearSince(cutoff) { true })
        assertEquals(listOf("Legacy", "Older"), ClosedTabs(reloaded.encode()).latest.map { it.title })
        assertFalse(reloaded.clearSince(null) { false })
        assertEquals(listOf("Legacy", "Older"), reloaded.latest.map { it.title })
    }

    @Test fun recentlyClosedRestoresOnlyRegularTabsAndTakesTheRequestedEntry() {
        val closed = ClosedTabs(null)
        val group = TabGroup(java.util.UUID.randomUUID().toString(), "Work")
        val normal = BrowserSession.Tab(BrowserPolicy.webUrl("https://example.test/work"), "Work page", 42)
        val pinned = BrowserSession.Tab(BrowserPolicy.webUrl("https://example.test/pinned"), "Pinned").apply { isPinned = true }
        val privateTab = BrowserSession.Tab(BrowserPolicy.webUrl("https://private.test/"), profile = "private-test")
        val signIn = BrowserSession.Tab(BrowserPolicy.webUrl("https://auth.test/")).apply { opener = normal }
        closed.record(normal, group, 2)
        closed.record(privateTab, null, 0)
        closed.record(signIn, null, 1)
        closed.record(pinned, null, 0)

        val reopened = ClosedTabs(closed.encode())
        assertEquals(listOf("Pinned", "Work page"), reopened.latest.map { it.title })
        val work = reopened.take(reopened.latest.last().id)!!
        assertEquals(group, work.group)
        assertEquals(42, work.scroll)
        assertNull(reopened.take(work.id))
        assertEquals(0, reopened.take()?.pinnedIndex)
        assertTrue(reopened.latest.isEmpty())
    }

    @Test fun recentlyClosedKeepsTenAndCanForgetASite() {
        val closed = ClosedTabs(null)
        repeat(12) { index ->
            val host = if (index % 2 == 0) "left.example" else "right.example"
            closed.record(BrowserSession.Tab(BrowserPolicy.webUrl("https://$host/$index"), "Page $index"), null, 0)
        }
        val restored = ClosedTabs(closed.encode())
        assertEquals(10, restored.latest.size)
        assertEquals("Page 11", restored.latest.first().title)
        assertEquals("Page 2", restored.latest.last().title)
        assertTrue(restored.removeWhere { it.url?.host == "left.example" })
        assertEquals(List(5) { "right.example" }, ClosedTabs(restored.encode()).latest.map { it.url?.host })
        restored.clear()
        assertTrue(ClosedTabs(restored.encode()).latest.isEmpty())
    }

    @Test fun sessionRestoresTabMembershipAndExcludesPrivateTabsAndPopups() {
        fun tab(host: String, privateProfile: String? = null) =
            BrowserSession.Tab(BrowserPolicy.webUrl("https://$host/"), host, 25, privateProfile)

        val groups = TabGroups(null)
        val work = groups.create("Arbeit")!!
        val orphan = groups.create("Leer")!!
        val start = tab("start.example")
        val workTab = tab("work.example").apply { groupId = work.id }
        val privateTab = tab("private.example", "private-test").apply { groupId = orphan.id }
        val popup = tab("auth.example").apply { opener = workTab }
        val nestedPopup = tab("account.example").apply { opener = popup }

        assertTrue(workTab.recordsBrowsingActivity)
        assertFalse(privateTab.recordsBrowsingActivity)
        assertFalse(popup.recordsBrowsingActivity)
        assertFalse(nestedPopup.recordsBrowsingActivity)

        val saved = SavedTabs.capture(listOf(start, privateTab, workTab, popup, nestedPopup), popup, groups)
        assertEquals(1, saved.current)
        assertFalse(saved.tabs.contains("private.example"))
        assertFalse(saved.tabs.contains("auth.example"))
        assertFalse(saved.tabs.contains("account.example"))

        val restoredGroups = TabGroups(saved.groups)
        val restoredTabs = SavedTabs.restore(saved.tabs, restoredGroups)
        assertEquals(listOf("start.example", "work.example"), restoredTabs.map { it.host })
        assertNull(restoredTabs[0].groupId)
        assertEquals(work.id, restoredTabs[1].groupId)
        assertEquals(25, restoredTabs[1].scroll)
        assertEquals(listOf(work), restoredGroups.all)
    }

    @Test fun previousSessionFormatStillRestoresItsTabs() {
        val tabs = SavedTabs.restore(
            """[{"url":"https://legacy.example/","title":"Legacy","scroll":15}]""",
            TabGroups(null),
        )
        val legacy = tabs.single()
        assertEquals("Legacy", legacy.title)
        assertEquals(15, legacy.scroll)
        assertNull(legacy.groupId)
        assertFalse(legacy.isPinned)
    }

    @Test fun pinnedTabsMoveToTheFrontAndSurviveRestart() {
        val groups = TabGroups(null)
        val group = groups.create("Work")!!
        val one = BrowserSession.Tab(title = "one")
        val two = BrowserSession.Tab(title = "two").apply { groupId = group.id }
        val three = BrowserSession.Tab(title = "three")
        val tabs = mutableListOf(one, two, three)
        assertTrue(TabOrder.setPinned(tabs, two, true))
        assertTrue(TabOrder.setPinned(tabs, three, true))
        assertNull(two.groupId)
        assertEquals(listOf(two, three, one), tabs)
        assertEquals(2, TabOrder.insertionAfter(tabs, two))
        val saved = SavedTabs.capture(tabs, three, groups)
        val restored = SavedTabs.restore(saved.tabs, TabGroups(saved.groups))
        assertEquals(listOf("two", "three", "one"), restored.map { it.title })
        assertEquals(listOf(true, true, false), restored.map { it.isPinned })
        assertEquals("three", restored[saved.current].title)
        tabs.remove(two)
        tabs.add(TabOrder.insertionFor(tabs, two, pinnedIndex = 0), two)
        assertEquals(listOf(two, three, one), tabs)
        assertTrue(TabOrder.setPinned(tabs, two, false))
        assertEquals(listOf(three, two, one), tabs)
    }

    @Test fun duplicatingATabPreservesItsGroupAndPrivacyAcrossSessionSave() {
        val groups = TabGroups(null)
        val group = groups.create("Work")!!
        val address = BrowserPolicy.webUrl("https://example.test/work?view=full#details")!!
        val source = BrowserSession.Tab(address, "Work page").apply { groupId = group.id }
        val privateAddress = BrowserPolicy.webUrl("https://private.example.test/")!!
        val privateTab = BrowserSession.Tab(privateAddress, profile = "private-test")
        val popup = BrowserSession.Tab(address).apply { opener = source }
        val tabs = mutableListOf(source, privateTab, popup)

        assertTrue(TabOrder.canDuplicate(privateTab))
        assertFalse(TabOrder.canDuplicate(popup))
        assertNull(TabOrder.duplicate(tabs, popup))
        assertNull(TabOrder.duplicate(tabs, BrowserSession.Tab(address)))
        val copy = TabOrder.duplicate(tabs, source)!!
        val privateCopy = TabOrder.duplicate(tabs, privateTab)!!
        assertEquals(listOf(source, copy, privateTab, privateCopy, popup), tabs)
        assertEquals(address, copy.address)
        assertEquals(group.id, copy.groupId)
        assertEquals(privateAddress, privateCopy.address)
        assertEquals(privateTab.profile, privateCopy.profile)

        val saved = SavedTabs.capture(tabs, copy, groups)
        val restored = SavedTabs.restore(saved.tabs, TabGroups(saved.groups))
        assertEquals(listOf(address, address), restored.map { it.address })
        assertEquals(listOf(group.id, group.id), restored.map { it.groupId })
    }

    @Test fun closingOtherTabsKeepsPinsPrivateTabsAndLivePopups() {
        val keep = BrowserSession.Tab(title = "keep")
        val regular = BrowserSession.Tab(title = "other", profile = null)
        val pinned = BrowserSession.Tab(title = "pin").apply { isPinned = true }
        val opener = BrowserSession.Tab(title = "opener")
        val popup = BrowserSession.Tab(title = "popup").apply { this.opener = opener }
        val privateTab = BrowserSession.Tab(title = "private", profile = "private-test")
        val privatePeer = BrowserSession.Tab(title = "private peer", profile = "private-test")
        val tabs = listOf(pinned, keep, regular, opener, popup, privateTab, privatePeer)

        assertEquals(listOf(regular), TabOrder.otherTabsToClose(tabs, keep))
        assertEquals(listOf(privatePeer), TabOrder.otherTabsToClose(tabs, privateTab))
        assertTrue(TabOrder.otherTabsToClose(tabs, popup).isEmpty())
        assertTrue(TabOrder.otherTabsToClose(tabs - keep, keep).isEmpty())
    }

    @Test fun tabMovesKeepGroupPinAndPrivateBoundaries() {
        val first = BrowserSession.Tab(title = "first").apply { groupId = "work" }
        val unrelated = BrowserSession.Tab(title = "unrelated")
        val last = BrowserSession.Tab(title = "last").apply { groupId = "work" }
        val privateTab = BrowserSession.Tab(title = "private", profile = "private-test")
        val popup = BrowserSession.Tab(title = "popup").apply { opener = first }
        val pinned = BrowserSession.Tab(title = "pinned").apply { isPinned = true }
        val tabs = mutableListOf(pinned, first, unrelated, last, privateTab, popup)
        assertFalse(TabOrder.setPinned(tabs, privateTab, true))
        assertFalse(TabOrder.setPinned(tabs, popup, true))
        assertFalse(TabOrder.move(tabs, first, unrelated))
        assertFalse(TabOrder.move(tabs, privateTab, unrelated))
        assertFalse(TabOrder.move(tabs, popup, unrelated))
        assertFalse(TabOrder.move(tabs, pinned, unrelated))
        assertTrue(TabOrder.move(tabs, last, first))
        assertEquals(listOf(pinned, last, unrelated, first, privateTab, popup), tabs)
    }

    @Test fun startupModeRoundTripsAndDefaultsToPrevious() {
        for (mode in StartupMode.entries) {
            assertEquals(mode, StartupMode.fromStored(mode.stored))
        }
        assertEquals(StartupMode.PREVIOUS, StartupMode.fromStored(null))
        assertEquals(StartupMode.PREVIOUS, StartupMode.fromStored("invalid"))
    }

    @Test fun duplicateTabsKeepsCurrentPinnedPopupsAndEarlierTabsWithinSameMode() {
        fun tab(url: String?, pinned: Boolean = false, privateProfile: String? = null, opener: BrowserSession.Tab? = null) =
            BrowserSession.Tab(url?.let(BrowserPolicy::webUrl), profile = privateProfile).apply {
                isPinned = pinned
                this.opener = opener
            }

        val pinnedA = tab("https://a.example/", pinned = true)
        val aDupOfPinned = tab("https://a.example/")
        val bFirst = tab("https://b.example/")
        val bSecond = tab("https://b.example/")
        val cEarlier = tab("https://c.example/")
        val cCurrent = tab("https://c.example/")
        val cLater = tab("https://c.example/")
        val popup = tab("https://b.example/", opener = bFirst)
        val blank = tab(null)
        val privateSame = tab("https://b.example/", privateProfile = "private-1")
        val privateDup = tab("https://b.example/", privateProfile = "private-1")

        val all = listOf(pinnedA, aDupOfPinned, bFirst, bSecond, cEarlier, cCurrent, cLater, popup, blank, privateSame, privateDup)
        val regularDuplicates = TabOrder.duplicateTabs(
            tabs = all,
            current = cCurrent,
            isPrivate = { it.isPrivate },
            isTemporaryPopup = { it.opener != null },
            isPinned = { it.isPinned },
            urlOf = { it.address?.toString() },
        )
        assertEquals(listOf(aDupOfPinned, bSecond, cEarlier, cLater), regularDuplicates)

        val privateDuplicates = TabOrder.duplicateTabs(
            tabs = all,
            current = privateSame,
            isPrivate = { it.isPrivate },
            isTemporaryPopup = { it.opener != null },
            isPinned = { it.isPinned },
            urlOf = { it.address?.toString() },
        )
        assertEquals(listOf(privateDup), privateDuplicates)
        assertTrue(TabOrder.duplicateTabs(all, null, { it.isPrivate }, { it.opener != null }, { it.isPinned }, { it.address?.toString() }).isEmpty())
    }

    @Test fun rememberOpenerRespectsPrivateBoundary() {
        val regular = BrowserSession.Tab(title = "regular")
        val regularChild = BrowserSession.Tab(title = "child")
        val privateTab = BrowserSession.Tab(title = "private", profile = "private-1")
        val privateChild = BrowserSession.Tab(title = "private-child", profile = "private-1")

        regularChild.rememberOpener(regular)
        assertEquals(regular.id, regularChild.returnTabId)

        val cross = BrowserSession.Tab(title = "cross")
        cross.rememberOpener(privateTab)
        assertNull(cross.returnTabId)

        privateChild.rememberOpener(privateTab)
        assertEquals(privateTab.id, privateChild.returnTabId)
    }

    @Test fun closedTabNavigationStateIsNeverSerialized() {
        val closed = ClosedTabs(null)
        val tab = BrowserSession.Tab(BrowserPolicy.webUrl("https://example.test/nav"), "Nav")
        closed.record(tab, null, 0, navigationState = null)
        val encoded = closed.encode()
        assertFalse(encoded.contains("navigationState"))
        val restored = ClosedTabs(encoded)
        assertNull(restored.latest.single().navigationState)
    }
}
