package xyz.beffa.frog.companion.keyboard

import android.view.KeyEvent

/** One control of Gboard's Text editing panel. Ordinals index [TextEditLayout.cells] and enabled masks. */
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

    /** The field changed under the panel: emptied, Select has nothing left to select and goes off. */
    fun fieldChanged(hasText: Boolean) {
        if (!hasText) selecting = false
    }

    private fun key(code: Int) = Step.Key(code, extend = selecting)

    companion object {
        /** Meta state of a held left Shift. */
        const val SHIFT_META = KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON

        /**
         * Which controls Gboard leaves live, one bit per [TextEditAction.ordinal] (see [isEnabled]).
         * An empty field greys out everything but Paste, and Paste only works with text on the
         * clipboard; Copy needs a selection; the rest need text in the field.
         */
        fun enabledMask(hasText: Boolean, hasSelection: Boolean, canPaste: Boolean): Int {
            var mask = 0
            for (a in TextEditAction.entries) {
                val on = when (a) {
                    TextEditAction.PASTE -> canPaste
                    TextEditAction.COPY -> hasSelection
                    else -> hasText || hasSelection
                }
                if (on) mask = mask or (1 shl a.ordinal)
            }
            return mask
        }

        fun isEnabled(mask: Int, action: TextEditAction): Boolean = mask and (1 shl action.ordinal) != 0
    }
}

/**
 * Gboard's Text editing grid, measured at 360 dp (1080 px, 3 px per dp): four 81 dp columns between
 * 6 dp sides with 8 dp gaps, four rows with 8 dp gaps filling the key area's height. The tall Left
 * and Right cells span rows 1-3 of columns 1 and 3, Up / Select / Down sit between them, Select all /
 * Copy / Paste down column 4, and Home, End and Delete share the bottom row. The grid starts
 * [LIFT_DP] above the key area (in the bar's empty bottom band) and stops as far above its bottom.
 * Pure, so the layout is tested on the JVM.
 */
object TextEditLayout {
    const val SIDE_DP = 6f
    const val GAP_DP = 8f
    const val LIFT_DP = 4f
    const val RADIUS_DP = 8f

    /** How far the grid reaches above the key area, px. */
    fun liftPx(m: KeyboardMetrics): Float = LIFT_DP * m.density * m.rowScale

    fun radiusPx(m: KeyboardMetrics): Float = RADIUS_DP * m.density * minOf(m.scale, m.rowScale)

    /**
     * Cell faces, indexed by [TextEditAction.ordinal], for a grid [widthPx] wide and [gridHeightPx]
     * tall whose top is at y = 0. Edges are snapped down to whole pixels, as Gboard draws them.
     */
    fun cells(widthPx: Float, gridHeightPx: Float, m: KeyboardMetrics): List<PxRect> {
        val side = SIDE_DP * m.density * m.scale
        val gx = GAP_DP * m.density * m.scale
        val gy = GAP_DP * m.density * m.rowScale
        val colW = (widthPx - 2f * side - 3f * gx) / 4f
        val rowH = (gridHeightPx - 3f * gy) / 4f
        fun colL(c: Int) = side + c * (colW + gx)
        fun rowT(r: Int) = r * (rowH + gy)
        fun rect(l: Float, t: Float, r: Float, b: Float) = PxRect(snap(l), snap(t), snap(r), snap(b))
        fun cell(c: Int, r: Int, rows: Int = 1) = rect(colL(c), rowT(r), colL(c) + colW, rowT(r + rows - 1) + rowH)
        val bottom = rowT(3)
        val split = (colL(0) + colL(2) + colW) / 2f
        return TextEditAction.entries.map { a ->
            when (a) {
                TextEditAction.LEFT -> cell(0, 0, rows = 3)
                TextEditAction.UP -> cell(1, 0)
                TextEditAction.SELECT -> cell(1, 1)
                TextEditAction.DOWN -> cell(1, 2)
                TextEditAction.RIGHT -> cell(2, 0, rows = 3)
                TextEditAction.SELECT_ALL -> cell(3, 0)
                TextEditAction.COPY -> cell(3, 1)
                TextEditAction.PASTE -> cell(3, 2)
                TextEditAction.HOME -> rect(colL(0), bottom, split - gx / 2f, bottom + rowH)
                TextEditAction.END -> rect(split + gx / 2f, bottom, colL(2) + colW, bottom + rowH)
                TextEditAction.BACKSPACE -> cell(3, 3)
            }
        }
    }

    /** Column 4 and Delete use the tonal colour; the arrow pad, Select, Home and End the key colour. */
    fun isTonal(action: TextEditAction): Boolean = action == TextEditAction.SELECT_ALL ||
        action == TextEditAction.COPY || action == TextEditAction.PASTE || action == TextEditAction.BACKSPACE

    private fun snap(v: Float): Float = kotlin.math.floor(v + 1e-3f)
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
