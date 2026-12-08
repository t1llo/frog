package xyz.beffa.frog.companion.keyboard

import android.view.KeyEvent
import android.view.inputmethod.EditorInfo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TextEditStateTest {
    @Test fun arrowsMoveTheCursorUntilSelectIsOn() {
        val s = TextEditState()
        assertEquals(TextEditState.Step.Key(KeyEvent.KEYCODE_DPAD_LEFT, extend = false), s.apply(TextEditAction.LEFT, false))
        assertEquals(TextEditState.Step.None, s.apply(TextEditAction.SELECT, false))
        assertTrue(s.selecting)
        assertEquals(TextEditState.Step.Key(KeyEvent.KEYCODE_DPAD_UP, extend = true), s.apply(TextEditAction.UP, false))
        assertEquals(TextEditState.Step.Key(KeyEvent.KEYCODE_MOVE_END, extend = true), s.apply(TextEditAction.END, true))
        s.apply(TextEditAction.SELECT, true)
        assertFalse(s.selecting)
        assertEquals(TextEditState.Step.Key(KeyEvent.KEYCODE_MOVE_HOME, extend = false), s.apply(TextEditAction.HOME, false))
    }

    @Test fun upAndDownGoToStartAndEndInSingleLineFields() {
        val s = TextEditState()
        assertEquals(TextEditState.Step.Key(KeyEvent.KEYCODE_MOVE_HOME, extend = false), s.apply(TextEditAction.UP, false, multiLine = false))
        assertEquals(TextEditState.Step.Key(KeyEvent.KEYCODE_MOVE_END, extend = false), s.apply(TextEditAction.DOWN, false, multiLine = false))
        s.apply(TextEditAction.SELECT, false)
        assertEquals(TextEditState.Step.Key(KeyEvent.KEYCODE_MOVE_HOME, extend = true), s.apply(TextEditAction.UP, false, multiLine = false))
        assertEquals(TextEditState.Step.Key(KeyEvent.KEYCODE_DPAD_DOWN, extend = true), s.apply(TextEditAction.DOWN, false, multiLine = true))
        assertEquals(TextEditState.Step.Key(KeyEvent.KEYCODE_DPAD_LEFT, extend = true), s.apply(TextEditAction.LEFT, false, multiLine = false))
    }

    @Test fun selectAllTurnsSelectOnPasteAndDeleteTurnItOff() {
        val s = TextEditState()
        assertEquals(TextEditState.Step.Menu(TextEditState.MenuAction.SELECT_ALL), s.apply(TextEditAction.SELECT_ALL, false))
        assertTrue(s.selecting)
        assertEquals(TextEditState.Step.Menu(TextEditState.MenuAction.COPY), s.apply(TextEditAction.COPY, true))
        assertTrue(s.selecting)
        assertEquals(TextEditState.Step.Delete, s.apply(TextEditAction.BACKSPACE, true))
        assertFalse(s.selecting)
        s.apply(TextEditAction.SELECT, false)
        assertEquals(TextEditState.Step.Menu(TextEditState.MenuAction.PASTE), s.apply(TextEditAction.PASTE, false))
        assertFalse(s.selecting)
    }

    @Test fun backspaceWithoutSelectionKeepsSelectMode() {
        val s = TextEditState()
        s.apply(TextEditAction.SELECT, false)
        s.apply(TextEditAction.BACKSPACE, false)
        assertTrue(s.selecting)
        s.reset()
        assertFalse(s.selecting)
    }

    private fun enabled(hasText: Boolean, hasSelection: Boolean, canPaste: Boolean): Set<TextEditAction> {
        val mask = TextEditState.enabledMask(hasText, hasSelection, canPaste)
        return TextEditAction.entries.filter { TextEditState.isEnabled(mask, it) }.toSet()
    }

    @Test fun anEmptyFieldLeavesOnlyPasteAndOnlyWithClipboardText() {
        assertEquals(setOf(TextEditAction.PASTE), enabled(hasText = false, hasSelection = false, canPaste = true))
        assertEquals(emptySet<TextEditAction>(), enabled(hasText = false, hasSelection = false, canPaste = false))
    }

    @Test fun textEnablesTheArrowsSelectHomeEndAndDeleteButNotCopy() {
        val withText = enabled(hasText = true, hasSelection = false, canPaste = false)
        assertEquals(TextEditAction.entries.toSet() - TextEditAction.COPY - TextEditAction.PASTE, withText)
        assertEquals(withText + TextEditAction.PASTE, enabled(hasText = true, hasSelection = false, canPaste = true))
    }

    @Test fun copyNeedsASelection() {
        assertEquals(TextEditAction.entries.toSet(), enabled(hasText = true, hasSelection = true, canPaste = true))
        assertTrue(TextEditAction.COPY in enabled(hasText = false, hasSelection = true, canPaste = false))
    }

    @Test fun emptyingTheFieldTurnsSelectOff() {
        val s = TextEditState()
        s.apply(TextEditAction.SELECT, false)
        s.fieldChanged(hasText = true)
        assertTrue(s.selecting)
        s.fieldChanged(hasText = false)
        assertFalse(s.selecting)
    }

    /** Gboard's grid at 360 dp (1080 px, 3 px per dp) over a 597 px key area, measured on device. */
    @Test fun gridMatchesGboardAt360dp() {
        val m = KeyboardMetrics(density = 3f, widthDp = 360f, heightDp = 804f)
        assertEquals(12f, TextEditLayout.liftPx(m), 0.01f)
        assertEquals(24f, TextEditLayout.radiusPx(m), 0.01f)
        val cells = TextEditLayout.cells(1080f, 597f, m)
        fun cell(a: TextEditAction) = cells[a.ordinal]
        // Edges are exclusive: Gboard's "18-260" (inclusive) is 18..261 here.
        assertEquals(PxRect(18f, 0f, 261f, 441f), cell(TextEditAction.LEFT))
        assertEquals(PxRect(285f, 0f, 528f, 131f), cell(TextEditAction.UP))
        assertEquals(PxRect(285f, 155f, 528f, 286f), cell(TextEditAction.SELECT))
        assertEquals(PxRect(285f, 310f, 528f, 441f), cell(TextEditAction.DOWN))
        assertEquals(PxRect(552f, 0f, 795f, 441f), cell(TextEditAction.RIGHT))
        assertEquals(PxRect(819f, 0f, 1062f, 131f), cell(TextEditAction.SELECT_ALL))
        assertEquals(PxRect(819f, 155f, 1062f, 286f), cell(TextEditAction.COPY))
        assertEquals(PxRect(819f, 310f, 1062f, 441f), cell(TextEditAction.PASTE))
        assertEquals(PxRect(18f, 465f, 394f, 597f), cell(TextEditAction.HOME))
        assertEquals(PxRect(418f, 465f, 795f, 597f), cell(TextEditAction.END))
        assertEquals(PxRect(819f, 465f, 1062f, 597f), cell(TextEditAction.BACKSPACE))
        // Lifted 12 px above the key area that starts at y 1671: rows at 1659, 1814, 1969 and 2124.
        assertTrue(TextEditLayout.isTonal(TextEditAction.BACKSPACE) && !TextEditLayout.isTonal(TextEditAction.SELECT))
    }

    @Test fun onlyNoneAndUnspecifiedTypeANewline() {
        assertTrue(EditorActions.entersNewline(EditorInfo.IME_ACTION_NONE))
        assertTrue(EditorActions.entersNewline(EditorInfo.IME_ACTION_UNSPECIFIED))
        for (a in listOf(
            EditorInfo.IME_ACTION_GO, EditorInfo.IME_ACTION_SEARCH, EditorInfo.IME_ACTION_SEND,
            EditorInfo.IME_ACTION_NEXT, EditorInfo.IME_ACTION_DONE, EditorInfo.IME_ACTION_PREVIOUS,
        )) {
            assertFalse("action $a", EditorActions.entersNewline(a))
        }
    }
}
