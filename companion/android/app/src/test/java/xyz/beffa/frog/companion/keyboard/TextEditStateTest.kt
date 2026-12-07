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
