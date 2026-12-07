package xyz.beffa.frog.companion.keyboard

import android.view.KeyEvent

/** One control of Gboard's Text editing panel. */
enum class TextEditAction(val repeats: Boolean = false) {
    UP(repeats = true),
    DOWN(repeats = true),
    LEFT(repeats = true),
    RIGHT(repeats = true),
    SELECT,
    SELECT_ALL,
    COPY,
    PASTE,
    HOME,
    END,
    BACKSPACE(repeats = true),
}

/**
 * The Text editing panel's state: Gboard's Select toggle turns the arrow pad and Home/End into
 * selection extenders (Shift held around the arrow, which every editor understands, including web
 * views). Pure, so the rules are tested on the JVM; the service turns each [Step] into
 * InputConnection calls.
 */
class TextEditState {
    var selecting = false
        private set

    sealed interface Step {
        /**
         * Send [keyCode] down and up. With [extend], Shift is held around it: a plain EditText
         * only extends its selection while a real Shift key is down (ArrowKeyMovementMethod reads
         * the Shift state the editable recorded, not the arrow event's meta), web views read the
         * meta. See [SHIFT_META].
         */
        data class Key(val keyCode: Int, val extend: Boolean) : Step
        /** Run a context-menu action (android.R.id.selectAll / copy / paste) on the editor. */
        data class Menu(val action: MenuAction) : Step
        /** Delete the selection, or the character before the cursor when nothing is selected. */
        data object Delete : Step
        /** Only the panel's look changes (Select toggled). */
        data object None : Step
    }

    enum class MenuAction { SELECT_ALL, COPY, PASTE }

    /**
     * Applies [action] and says what the editor has to do. [hasSelection] is the editor's state.
     * In a single-line field Up and Down go to the start and end, as on Gboard: a DPAD_UP/DOWN the
     * editor can't use would move focus to another field instead.
     */
    fun apply(action: TextEditAction, hasSelection: Boolean, multiLine: Boolean = true): Step = when (action) {
        TextEditAction.SELECT -> {
            selecting = !selecting
            Step.None
        }
        TextEditAction.UP -> key(if (multiLine) KeyEvent.KEYCODE_DPAD_UP else KeyEvent.KEYCODE_MOVE_HOME)
        TextEditAction.DOWN -> key(if (multiLine) KeyEvent.KEYCODE_DPAD_DOWN else KeyEvent.KEYCODE_MOVE_END)
        TextEditAction.LEFT -> key(KeyEvent.KEYCODE_DPAD_LEFT)
        TextEditAction.RIGHT -> key(KeyEvent.KEYCODE_DPAD_RIGHT)
        TextEditAction.HOME -> key(KeyEvent.KEYCODE_MOVE_HOME)
        TextEditAction.END -> key(KeyEvent.KEYCODE_MOVE_END)
        TextEditAction.SELECT_ALL -> {
            // Gboard leaves Select on after Select all, so the arrows go on adjusting it.
            selecting = true
            Step.Menu(MenuAction.SELECT_ALL)
        }
        TextEditAction.COPY -> Step.Menu(MenuAction.COPY)
        TextEditAction.PASTE -> {
            selecting = false
            Step.Menu(MenuAction.PASTE)
        }
        TextEditAction.BACKSPACE -> {
            if (hasSelection) selecting = false
            Step.Delete
        }
    }

    fun reset() {
        selecting = false
    }

    private fun key(code: Int) = Step.Key(code, extend = selecting)

    companion object {
        /** Meta state of a held left Shift. */
        const val SHIFT_META = KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON
    }
}

/** How the Enter key acts for an editor action: only "none"/"unspecified" types a newline. */
object EditorActions {
    /**
     * True when Enter should insert a line break. Any real action (Go, Search, Send, Next, Done,
     * Previous) is performed instead, also in multi-line fields, as Gboard does.
     */
    fun entersNewline(action: Int): Boolean =
        action == android.view.inputmethod.EditorInfo.IME_ACTION_NONE ||
            action == android.view.inputmethod.EditorInfo.IME_ACTION_UNSPECIFIED
}
