package com.nowaddlearound.poubrowser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TabGroupsTest {
    @Test fun groupNamesAndIdsSurviveRestartAndRename() {
        val groups = TabGroups(null)
        val work = groups.create(" Arbeit ")!!
        val weekend = groups.create("Wochenende")!!
        assertNotEquals(work.id, weekend.id)
        assertEquals("Arbeit", work.name)

        assertEquals(true, groups.rename(work.id, "Projekt"))
        val restored = TabGroups(groups.encode())
        assertEquals(listOf(TabGroup(work.id, "Projekt"), weekend), restored.all)
    }

    @Test fun onlyCurrentGroupsAreSaved() {
        val groups = TabGroups(null)
        val keep = groups.create("Arbeit")!!
        groups.create("Veraltet")
        groups.retain(setOf(keep.id))

        assertEquals(listOf(keep), TabGroups(groups.encode()).all)
        assertEquals(emptyList<TabGroup>(), TabGroups("ungültig").all)
        assertNull(groups.create("ARBEIT"))
        assertNull(groups.create(" \n\t "))
        assertNull(groups.create("x".repeat(61)))
    }

    @Test fun reopeningLastTabRestoresItsFormerGroupEvenWhenTheNameIsTaken() {
        val groups = TabGroups(null)
        val closed = groups.create("Arbeit")!!
        groups.retain(emptySet())

        assertEquals(closed.id, groups.restore(closed))
        groups.rename(closed.id, "Projekt")
        assertEquals(closed.id, groups.restore(closed))
        assertEquals("Projekt", groups[closed.id]?.name)
        groups.retain(emptySet())
        val current = groups.create("ARBEIT")!!
        assertEquals(closed.id, groups.restore(closed))
        assertEquals("Arbeit (2)", groups[closed.id]?.name)
        assertEquals("ARBEIT", groups[current.id]?.name)
    }
}
