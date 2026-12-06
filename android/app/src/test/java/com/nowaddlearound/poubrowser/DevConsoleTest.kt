package com.nowaddlearound.poubrowser

import org.junit.Assert.*
import org.junit.Test

class DevConsoleTest {
    @Test fun severityFiltersAndNavigationUseOnlyThisTabsConsole() {
        val console = DevConsole()
        console.append(DevEntry("warn", "Warning"))
        console.append(DevEntry("debug", "Verbose"))
        console.append(DevEntry("input", "console.info('Info')"))
        assertEquals(listOf("Warning"), console.entries(DevConsole.Filter.WARNINGS).map { it.text })
        assertEquals(listOf("Verbose"), console.entries(DevConsole.Filter.VERBOSE).map { it.text })
        assertTrue(console.entries(DevConsole.Filter.INFORMATION).isEmpty())
        val beforeNavigation = console.evaluationGeneration
        console.navigate()
        assertTrue(console.entries(DevConsole.Filter.ALL).isEmpty())
        assertNotEquals(beforeNavigation, console.evaluationGeneration)
        console.preservesLog = true
        console.append(DevEntry("error", "First page"))
        console.navigate()
        console.append(DevEntry("error", "Second page"))
        assertEquals(listOf("First page", "Second page"), console.entries(DevConsole.Filter.ERRORS).map { it.text })
        assertTrue(DevConsole().entries(DevConsole.Filter.ALL).isEmpty())
        val beforeClear = console.evaluationGeneration
        console.clear()
        assertNotEquals(beforeClear, console.evaluationGeneration)
        assertTrue(console.entries(DevConsole.Filter.ALL).isEmpty())
        for (index in 0..1000) console.append(DevEntry("info", index.toString()))
        assertEquals(1000, console.entries(DevConsole.Filter.ALL).size)
        assertEquals("1", console.entries(DevConsole.Filter.ALL).first().text)
    }
}
