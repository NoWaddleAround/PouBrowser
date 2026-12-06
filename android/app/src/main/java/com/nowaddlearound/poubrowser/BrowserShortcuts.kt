package com.nowaddlearound.poubrowser

import android.view.KeyEvent

internal enum class BrowserAction(val german: String, val english: String) {
    ADDRESS("Adressleiste", "Address bar"),
    NEW_TAB("Neuer Tab", "New tab"),
    PRIVATE_TAB("Neuer privater Tab", "New private tab"),
    REOPEN_TAB("Geschlossenen Tab öffnen", "Reopen closed tab"),
    CLOSE_TAB("Tab schließen", "Close tab"),
    NEXT_TAB("Nächster Tab", "Next tab"),
    PREVIOUS_TAB("Vorheriger Tab", "Previous tab"),
    NUMBERED_TAB("Tab auswählen", "Select tab"),
    TAB_OVERVIEW("Tabs suchen", "Search tabs"),
    BACK("Zurück", "Back"),
    FORWARD("Vorwärts", "Forward"),
    RELOAD("Neu laden", "Reload"),
    FIND("Auf der Seite suchen", "Find on page"),
    FIND_NEXT("Nächster Treffer", "Next match"),
    FIND_PREVIOUS("Vorheriger Treffer", "Previous match"),
    BOOKMARK("Lesezeichen hinzufügen", "Add bookmark"),
    BOOKMARKS("Lesezeichen", "Bookmarks"),
    HISTORY("Verlauf", "History"),
    DOWNLOADS("Downloads", "Downloads"),
    PRINT("Drucken", "Print"),
    ZOOM_IN("Vergrößern", "Zoom in"),
    ZOOM_OUT("Verkleinern", "Zoom out"),
    ZOOM_RESET("Originalgröße", "Actual size"),
    DEVELOPER_TOOLS("Entwicklertools", "Developer tools"),
    CONSOLE("JavaScript-Konsole", "JavaScript console"),
    INSPECT("Element untersuchen", "Inspect element"),
    SOURCE("Quelltext anzeigen", "View page source"),
    DISMISS("Abbrechen", "Cancel");

    val worksInTabOverview: Boolean
        get() = when (this) {
            ADDRESS, NEW_TAB, PRIVATE_TAB, REOPEN_TAB, CLOSE_TAB, NEXT_TAB, PREVIOUS_TAB, NUMBERED_TAB, TAB_OVERVIEW -> true
            else -> false
        }
}

internal data class BrowserShortcut(val key: Int, val modifiers: Int, val action: BrowserAction) {
    fun tabIndex(current: Int, count: Int): Int? {
        if (count < 1 || current !in 0 until count) return null
        return when (action) {
            BrowserAction.NEXT_TAB -> (current + 1) % count
            BrowserAction.PREVIOUS_TAB -> Math.floorMod(current - 1, count)
            BrowserAction.NUMBERED_TAB ->
                if (key == KeyEvent.KEYCODE_9) count - 1 else (key - KeyEvent.KEYCODE_1).takeIf { it in 0 until count }
            else -> null
        }
    }

    val title: String get() = when {
        action != BrowserAction.NUMBERED_TAB -> L(action.german, action.english)
        key == KeyEvent.KEYCODE_9 -> L("Letzter Tab", "Last tab")
        else -> L("Tab", "Tab") + " " + (key - KeyEvent.KEYCODE_1 + 1)
    }
}

internal object BrowserShortcuts {
    private const val CTRL = KeyEvent.META_CTRL_ON
    private const val SHIFT = KeyEvent.META_SHIFT_ON
    private const val ALT = KeyEvent.META_ALT_ON
    val zoomCharacters = mapOf('+' to BrowserAction.ZOOM_IN, '=' to BrowserAction.ZOOM_IN, '-' to BrowserAction.ZOOM_OUT)

    val bindings = buildList {
        fun bind(key: Int, action: BrowserAction, modifiers: Int = CTRL) {
            add(BrowserShortcut(key, modifiers, action))
        }
        bind(KeyEvent.KEYCODE_L, BrowserAction.ADDRESS)
        bind(KeyEvent.KEYCODE_T, BrowserAction.NEW_TAB)
        bind(KeyEvent.KEYCODE_N, BrowserAction.PRIVATE_TAB, CTRL or SHIFT)
        bind(KeyEvent.KEYCODE_T, BrowserAction.REOPEN_TAB, CTRL or SHIFT)
        bind(KeyEvent.KEYCODE_W, BrowserAction.CLOSE_TAB)
        bind(KeyEvent.KEYCODE_TAB, BrowserAction.NEXT_TAB)
        bind(KeyEvent.KEYCODE_TAB, BrowserAction.PREVIOUS_TAB, CTRL or SHIFT)
        bind(KeyEvent.KEYCODE_PAGE_DOWN, BrowserAction.NEXT_TAB)
        bind(KeyEvent.KEYCODE_PAGE_UP, BrowserAction.PREVIOUS_TAB)
        for (key in KeyEvent.KEYCODE_1..KeyEvent.KEYCODE_9) bind(key, BrowserAction.NUMBERED_TAB)
        bind(KeyEvent.KEYCODE_A, BrowserAction.TAB_OVERVIEW, CTRL or SHIFT)
        bind(KeyEvent.KEYCODE_DPAD_LEFT, BrowserAction.BACK, ALT)
        bind(KeyEvent.KEYCODE_DPAD_RIGHT, BrowserAction.FORWARD, ALT)
        bind(KeyEvent.KEYCODE_R, BrowserAction.RELOAD)
        bind(KeyEvent.KEYCODE_F5, BrowserAction.RELOAD, 0)
        bind(KeyEvent.KEYCODE_F, BrowserAction.FIND)
        bind(KeyEvent.KEYCODE_G, BrowserAction.FIND_NEXT)
        bind(KeyEvent.KEYCODE_G, BrowserAction.FIND_PREVIOUS, CTRL or SHIFT)
        bind(KeyEvent.KEYCODE_D, BrowserAction.BOOKMARK)
        bind(KeyEvent.KEYCODE_O, BrowserAction.BOOKMARKS, CTRL or SHIFT)
        bind(KeyEvent.KEYCODE_H, BrowserAction.HISTORY)
        bind(KeyEvent.KEYCODE_J, BrowserAction.DOWNLOADS)
        bind(KeyEvent.KEYCODE_P, BrowserAction.PRINT)
        bind(KeyEvent.KEYCODE_NUMPAD_ADD, BrowserAction.ZOOM_IN)
        bind(KeyEvent.KEYCODE_NUMPAD_SUBTRACT, BrowserAction.ZOOM_OUT)
        bind(KeyEvent.KEYCODE_0, BrowserAction.ZOOM_RESET)
        bind(KeyEvent.KEYCODE_I, BrowserAction.DEVELOPER_TOOLS, CTRL or SHIFT)
        bind(KeyEvent.KEYCODE_F12, BrowserAction.DEVELOPER_TOOLS, 0)
        bind(KeyEvent.KEYCODE_J, BrowserAction.CONSOLE, CTRL or SHIFT)
        bind(KeyEvent.KEYCODE_C, BrowserAction.INSPECT, CTRL or SHIFT)
        bind(KeyEvent.KEYCODE_U, BrowserAction.SOURCE)
        bind(KeyEvent.KEYCODE_ESCAPE, BrowserAction.DISMISS, 0)
    }

    fun find(key: Int, metaState: Int, character: Int = 0): BrowserShortcut? {
        if (metaState and (KeyEvent.META_META_MASK or KeyEvent.META_SYM_ON or KeyEvent.META_FUNCTION_ON) != 0) return null
        var modifiers = 0
        if (metaState and KeyEvent.META_CTRL_MASK != 0) modifiers = modifiers or CTRL
        if (metaState and KeyEvent.META_SHIFT_MASK != 0) modifiers = modifiers or SHIFT
        if (metaState and KeyEvent.META_ALT_MASK != 0) modifiers = modifiers or ALT
        if (modifiers == CTRL || modifiers == (CTRL or SHIFT)) {
            val zoom = zoomCharacters.entries.firstOrNull { it.key.code == character }
            if (zoom != null) return BrowserShortcut(key, modifiers, zoom.value)
        }
        return bindings.firstOrNull { it.key == key && it.modifiers == modifiers }
    }
}
