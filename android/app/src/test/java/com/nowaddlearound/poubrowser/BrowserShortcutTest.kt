package com.nowaddlearound.poubrowser

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class BrowserShortcutTest {
    @Test fun browserKeysRespectExactModifiersAndLeaveTextEditingAlone() {
        assertEquals(BrowserAction.NEW_TAB, BrowserShortcuts.find(KeyEvent.KEYCODE_T, KeyEvent.META_CTRL_LEFT_ON)?.action)
        assertEquals(BrowserAction.REOPEN_TAB, BrowserShortcuts.find(KeyEvent.KEYCODE_T,
            KeyEvent.META_CTRL_RIGHT_ON or KeyEvent.META_SHIFT_LEFT_ON or KeyEvent.META_CAPS_LOCK_ON)?.action)
        assertEquals(BrowserAction.BACK, BrowserShortcuts.find(KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.META_ALT_LEFT_ON)?.action)
        assertNull(BrowserShortcuts.find(KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.META_CTRL_ON))
        assertNull(BrowserShortcuts.find(KeyEvent.KEYCODE_C, KeyEvent.META_CTRL_ON))
        assertNull(BrowserShortcuts.find(KeyEvent.KEYCODE_T, KeyEvent.META_CTRL_ON or KeyEvent.META_ALT_RIGHT_ON))
        assertNull(BrowserShortcuts.find(KeyEvent.KEYCODE_W, 0))
        assertNull(BrowserShortcuts.find(KeyEvent.KEYCODE_F12, KeyEvent.META_META_RIGHT_ON))
    }

    @Test fun tabKeysWrapAndPickTheLastTabWithNine() {
        val ctrl = KeyEvent.META_CTRL_ON
        assertEquals(0, BrowserShortcuts.find(KeyEvent.KEYCODE_TAB, ctrl)?.tabIndex(current = 3, count = 4))
        assertEquals(3, BrowserShortcuts.find(KeyEvent.KEYCODE_TAB, ctrl or KeyEvent.META_SHIFT_ON)?.tabIndex(current = 0, count = 4))
        assertEquals(15, BrowserShortcuts.find(KeyEvent.KEYCODE_9, ctrl)?.tabIndex(current = 0, count = 16))
        assertEquals(2, BrowserShortcuts.find(KeyEvent.KEYCODE_3, ctrl)?.tabIndex(current = 0, count = 4))
        assertNull(BrowserShortcuts.find(KeyEvent.KEYCODE_8, ctrl)?.tabIndex(current = 0, count = 4))
    }

    @Test fun zoomFollowsThePrintedKeyOnGermanAndUsLayouts() {
        val ctrl = KeyEvent.META_CTRL_ON
        assertEquals(BrowserAction.ZOOM_IN, BrowserShortcuts.find(KeyEvent.KEYCODE_RIGHT_BRACKET, ctrl, '+'.code)?.action)
        assertEquals(BrowserAction.ZOOM_IN, BrowserShortcuts.find(KeyEvent.KEYCODE_EQUALS, ctrl, '='.code)?.action)
        assertEquals(BrowserAction.ZOOM_IN, BrowserShortcuts.find(KeyEvent.KEYCODE_EQUALS, ctrl or KeyEvent.META_SHIFT_ON, '+'.code)?.action)
        assertEquals(BrowserAction.ZOOM_OUT, BrowserShortcuts.find(KeyEvent.KEYCODE_SLASH, ctrl, '-'.code)?.action)
        assertNull(BrowserShortcuts.find(KeyEvent.KEYCODE_PLUS, ctrl, '<'.code))
        assertNull(BrowserShortcuts.find(KeyEvent.KEYCODE_RIGHT_BRACKET, ctrl or KeyEvent.META_ALT_ON, '+'.code))
    }
}
