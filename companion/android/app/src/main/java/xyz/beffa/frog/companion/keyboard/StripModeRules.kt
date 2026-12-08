package xyz.beffa.frog.companion.keyboard

import android.text.InputType
import kotlin.math.floor
import kotlin.math.min
import kotlin.math.round

/**
 * What the strip shows; exactly one at a time, decided by [StripModeRules]. [StripModeRules] never resolves
 * to [EMPTY] (Gboard's strip goes from one kind of content to the next in one frame); it stays for
 * callers that handle every mode.
 */
enum class StripMode { PANEL_HEADER, AUTOFILL, SUGGESTIONS, CHIP, UNDO, NUMBER_ROW, TOOLBAR, EMPTY }

/**
 * The strip around a space-bar cursor drag, as in Gboard's rec_accent_cursor: [FROZEN] while the space
 * bar is a trackpad (the strip keeps what it showed when the drag began: no rebuild, taps ignored), then
 * [SETTLING] from the lift until the strip for the new cursor position is ready (it still shows what it
 * held, at most [StripModeRules.SETTLE_MS]), then [LIVE] again: one frame from the old to the new content.
 */
enum class StripHold { LIVE, FROZEN, SETTLING }

/**
 * The single place that decides what the strip shows, as Gboard does:
 * an open panel's header first, then a password manager's chips, then suggestions while there are
 * words to show (the word being typed, else next-word predictions), then the centred chip (a recent
 * clip, or Undo), then the number row of a password field, and otherwise the toolbar. A space-bar
 * cursor drag holds the strip ([StripHold]). Pure, so every captured scene is a JVM test.
 */
object StripModeRules {
    /**
     * Longest the strip keeps a cursor drag's content after the lift while the new position's words
     * are computed; then it shows the new state without them. Gboard switches in one frame.
     */
    const val SETTLE_MS = 150L

    /**
     * Longest a rebuild waits for the words of the word being typed when the strip shows something
     * else (a chip, Undo or the toolbar), so the first letter never shows a frame of that state. The
     * rebuild runs on the frame after the key's edit, so the wait never delays the edit itself.
     */
    const val WORDS_WAIT_MS = 12L

    /** The field as far as the strip cares: its [inputType] (EditorInfo.inputType). */
    data class FieldInfo(val inputType: Int) {
        val password: Boolean get() = isPassword(inputType)
        val pad: Boolean get() = isPad(inputType)
    }

    /**
     * What else is going on: a panel is open, autofill chips came in, the suggestion slots hold at least
     * one word or emoji, and which chip (if any) is on offer.
     */
    data class State(
        val panelOpen: Boolean = false,
        val autofill: Boolean = false,
        val words: Boolean = false,
        val chip: Strip.ChipKind? = null,
        /** A cursor drag's hold, and what the strip showed when the drag began ([held]). */
        val hold: StripHold = StripHold.LIVE,
        val held: StripMode = StripMode.TOOLBAR,
    )

    fun resolve(field: FieldInfo, state: State): StripMode =
        resolve(field.password, state.panelOpen, state.autofill, state.words, state.chip, state.hold, state.held)

    /**
     * Allocation-free form for drawing. While a cursor drag [hold]s the strip (frozen or settling) it
     * keeps [held]; an open panel and a password manager's chips are never held back.
     */
    fun resolve(
        password: Boolean,
        panelOpen: Boolean,
        autofill: Boolean,
        words: Boolean,
        chip: Strip.ChipKind?,
        hold: StripHold = StripHold.LIVE,
        held: StripMode = StripMode.TOOLBAR,
    ): StripMode {
        val live = when {
            panelOpen -> StripMode.PANEL_HEADER
            autofill -> StripMode.AUTOFILL
            words -> StripMode.SUGGESTIONS
            chip == Strip.ChipKind.UNDO -> StripMode.UNDO
            chip != null -> StripMode.CHIP
            password -> StripMode.NUMBER_ROW
            else -> StripMode.TOOLBAR
        }
        if (hold == StripHold.LIVE || !holdable(live)) return live
        // Only content the strip still has is held: never an empty strip, nor logins or a panel gone meanwhile.
        return if (holdable(held)) held else live
    }

    /** Panel headers and logins are never held back, and there is nothing to hold in an empty strip. */
    private fun holdable(mode: StripMode): Boolean =
        mode != StripMode.PANEL_HEADER && mode != StripMode.AUTOFILL && mode != StripMode.EMPTY

    /**
     * Whether a rebuild waits up to [WORDS_WAIT_MS] for words not computed yet: only for a word being
     * [typed] while the strip [showing] is something its words replace. Suggestions already showing stay
     * until the new ones come, and words never cover a panel header or a password manager's logins.
     */
    fun waitsForWords(typed: Boolean, showing: StripMode): Boolean = typed && when (showing) {
        StripMode.CHIP, StripMode.UNDO, StripMode.NUMBER_ROW, StripMode.TOOLBAR, StripMode.EMPTY -> true
        StripMode.SUGGESTIONS, StripMode.AUTOFILL, StripMode.PANEL_HEADER -> false
    }

    /** What a rebuild does with the strip's words ([planWords]). */
    sealed class Words<out A> {
        /** The new state has no words to compute (a glide, or nothing to suggest): apply it now. */
        object None : Words<Nothing>()

        /** The words are in: apply them with the rest of the new state, in this frame. */
        data class Ready<A>(val answer: A) : Words<A>()

        /** Not in yet: ask for them and apply the rest of the new state now; they follow when they arrive. */
        object Pending : Words<Nothing>()

        /**
         * Not in yet while a cursor drag settles: ask for them and keep the drag's held content, so the
         * strip goes from it to the new state in one frame when they arrive (or [SETTLE_MS] gives up).
         */
        object Hold : Words<Nothing>()
    }

    /**
     * The words part of a rebuild, decided in one place: for [query] (null when the state has none), an
     * answer that is [ready] (arrived, or computed before) is used at once; otherwise a word being
     * [typed] over a state its words replace ([waitsForWords]) [await]s them briefly. Still missing,
     * they are [Words.Pending], or [Words.Hold] while a cursor drag is [settling].
     */
    inline fun <Q : Any, A : Any> planWords(
        query: Q?,
        typed: Boolean,
        showing: StripMode,
        settling: Boolean,
        ready: (Q) -> A?,
        await: (Q) -> A?,
    ): Words<A> {
        if (query == null) return Words.None
        val answer = ready(query) ?: if (waitsForWords(typed, showing)) await(query) else null
        return when {
            answer != null -> Words.Ready(answer)
            settling -> Words.Hold
            else -> Words.Pending
        }
    }

    /** Text password fields (plain, visible and web): Gboard puts a 1-0 number row in the strip. */
    fun isPassword(inputType: Int): Boolean {
        if (inputType and InputType.TYPE_MASK_CLASS != InputType.TYPE_CLASS_TEXT) return false
        val variation = inputType and InputType.TYPE_MASK_VARIATION
        return variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
            variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
            variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD
    }

    /** Number, phone and date fields get a stand-alone pad. */
    fun isPad(inputType: Int): Boolean = when (inputType and InputType.TYPE_MASK_CLASS) {
        InputType.TYPE_CLASS_NUMBER, InputType.TYPE_CLASS_PHONE, InputType.TYPE_CLASS_DATETIME -> true
        else -> false
    }

    /**
     * Whether a run of deletes may offer Undo here: not in passwords (no copy of them is kept) and not
     * on the stand-alone pads, which have no strip to offer it in.
     */
    fun deleteUndoAllowed(inputType: Int): Boolean = !isPassword(inputType) && !isPad(inputType)

    /** Grid and Mac buttons: hidden in password fields (Gboard shows only the digits or the chip there). */
    fun showsSideButtons(mode: StripMode, password: Boolean): Boolean = mode == StripMode.PANEL_HEADER || !password

    /**
     * Stand-alone pads show only the keys unless a login is waiting: Gboard's number and phone pads
     * offer no clip, number row or toolbar (rest_number, rest_phone with a clip on offer).
     */
    fun collapses(mode: StripMode, pad: Boolean): Boolean =
        pad && mode != StripMode.AUTOFILL && mode != StripMode.PANEL_HEADER

    /** True when the slots hold something to draw: a toolbar shows instead of three empty slots. */
    fun hasWords(words: List<String>, emoji: List<String>): Boolean {
        if (emoji.isNotEmpty()) return true
        for (i in words.indices) if (words[i].isNotEmpty()) return true
        return false
    }
}

/**
 * The hold a space-bar cursor drag puts on the strip ([StripHold]): [dragStart] freezes what the strip
 * shows, [dragEnd] starts settling (the strip is rebuilt for the new cursor at once and keeps the held
 * content only while words it needs are computed), [settle] makes it live again in the frame the new
 * content is applied. While not [live] the strip ignores taps.
 */
class StripFreeze {
    var hold: StripHold = StripHold.LIVE
        private set

    /** What the strip showed when the drag began, kept while the hold lasts. */
    var held: StripMode = StripMode.TOOLBAR
        private set

    val live: Boolean get() = hold == StripHold.LIVE

    /**
     * The space bar became a trackpad while the strip showed [showing]. A drag that starts while the
     * last one is still settling keeps what that one held: the strip was not rebuilt in between, so a
     * quick second drag still shows the words.
     */
    fun dragStart(showing: StripMode) {
        if (hold == StripHold.LIVE) held = showing
        hold = StripHold.FROZEN
    }

    /**
     * The drag ended: true when the strip must now be rebuilt for the new cursor position (it keeps
     * the held content until that rebuild [settle]s it, at most [StripModeRules.SETTLE_MS]).
     */
    fun dragEnd(): Boolean {
        if (hold != StripHold.FROZEN) return false
        hold = StripHold.SETTLING
        return true
    }

    /** The new content is applied: true when the strip turned live again. */
    fun settle(): Boolean {
        if (hold != StripHold.SETTLING) return false
        hold = StripHold.LIVE
        return true
    }

    /** A new field: live again at once. True when a hold was dropped. */
    fun reset(): Boolean {
        if (hold == StripHold.LIVE) return false
        hold = StripHold.LIVE
        return true
    }
}

/** What a touch on the strip's content row lands on, before the strip refines it (which tool, slot or digit). */
enum class StripHit { NONE, MENU, MAC, CHIP, DIGIT, TOOLS, SUGGESTIONS }

/**
 * The strip's measured layout in px, plain Kotlin so it is unit-tested. Numbers are Gboard's on a
 * 1080 px, 360 dp screen (3 px per dp): side anchors 22.8 / 23.2 dp in, the chip 32 dp tall and at
 * most 129.7 dp wide with its glyph centred 13.8 dp in and its text starting 28 dp in, the three
 * suggestion slots and their dividers, digits of the password number row over the top-row key centres.
 */
class StripGeometry(
    val width: Float,
    val height: Float,
    private val density: Float,
    /** Width scale against a 411 dp phone ([KeyboardTheme.widthScale]). */
    private val widthScale: Float,
    /** Centre of the content row below the strip top ([KeyboardTheme.stripRowCenter]). */
    val rowCenter: Float,
    /** Key area side padding ([KeyboardMetrics.sidePad]): the number row follows the key columns. */
    private val keySidePad: Float,
    /**
     * Scale of the round side buttons and their anchors' inset, and of the chip
     * ([KeyboardTheme.stripControlScale]): one-handed, Gboard's 96 px circles instead of 102.
     */
    private val controlScale: Float = 1f,
) {
    private fun dp(v: Float) = v * density

    val leftAnchorX: Float get() = dp(22.83f) * controlScale
    val rightAnchorX: Float get() = width - dp(23.17f) * controlScale
    val sideHit: Float get() = dp(46f * widthScale)

    // Features (⊞) button ----------------------------------------------------------------------------

    /** Gboard's accent disc behind the ⊞ glyph: 102 px (x 18-119) at 3x, 96 px one-handed. */
    val menuDiscRadius: Float get() = dp(MENU_DISC_DP) * controlScale
    val menuDiscCenterX: Float get() = leftAnchorX

    // Chip ------------------------------------------------------------------------------------------
    // Gboard scales the whole chip (height, radius, glyph, text and its paddings) like its round side
    // buttons ([controlScale]): one-handed a 89 x 342 px chip, floating a 75 x 261 px one, its text
    // 30 and 25 px tall instead of 32.

    val chipHeight: Float get() = dp(CHIP_HEIGHT_DP) * controlScale
    val chipTop: Float get() = round(rowCenter - chipHeight / 2f)
    val chipBottom: Float get() = chipTop + round(chipHeight)
    val chipRadius: Float get() = dp(8f) * controlScale
    /** Square the chip glyph is drawn in ([ChipGlyphs]: its board is 43 x 45 px of a 54 px box at 3x). */
    val chipIconBox: Float get() = dp(CHIP_ICON_BOX_DP) * controlScale

    /** The label's text size for [textSize], the unscaled [CHIP_TEXT_SP] in px. */
    fun chipTextSize(textSize: Float): Float = textSize * controlScale

    private val chipTextStart: Float get() = dp(CHIP_TEXT_DP) * controlScale
    private val chipTextEnd: Float get() = dp(CHIP_END_DP) * controlScale

    /**
     * Widest chip this strip allows. Gboard's spans the same 3.64 key columns in every mode: 389 px
     * over 106.8 px columns docked, 342 over 93.6 one-handed and 261 over 71.4 floating. At most its
     * 129.7 dp (a wider phone keeps that), and clear of the side buttons.
     */
    private val chipMaxWidth: Float
        get() = min(dp(CHIP_MAX_DP) * min(1f, keyColumn / dp(CHIP_REF_COLUMN_DP)), width - 2f * (sideHit + dp(4f)))

    /** True when text [textWidth] px wide fits the chip without an ellipsis. */
    fun chipFits(textWidth: Float): Boolean = chipTextStart + textWidth + chipTextEnd <= chipMaxWidth

    /** Chip width for a label [textWidth] px wide (null when the strip is too narrow for any chip). */
    fun chipWidth(textWidth: Float): Float? {
        val max = chipMaxWidth
        val least = dp(CHIP_MIN_DP) * controlScale
        if (max < least) return null
        return (chipTextStart + textWidth + chipTextEnd).coerceIn(least, max)
    }

    /** Gboard centres the chip on its left pixel column: 345..733 for its 389 px chip. */
    fun chipLeft(chipWidth: Float): Float = floor((width - chipWidth) / 2f)
    fun chipIconCenterX(chipLeft: Float): Float = chipLeft + dp(CHIP_ICON_DP) * controlScale
    fun chipTextX(chipLeft: Float): Float = chipLeft + chipTextStart

    /**
     * Right edge the label may reach. A long clip's label (with its ellipsis) may run to 32 px before
     * the edge: 273 px of the widest chip, between "Call Anna b…" (about 265 px at 14.9 sp with its
     * letter spacing) and "Call Anna ba…" (about 289 px), so a sub-pixel difference on a device cannot
     * move the cut. "Call Anna back" is cut to Gboard's "Call Anna b…", whose ink ends 50 px before the
     * edge; one-handed to "Call Anna …" and floating to "Call Ann…", as Gboard's.
     */
    fun chipTextLimit(chipRight: Float, fits: Boolean): Float =
        chipRight - dp(if (fits) CHIP_END_DP else CHIP_ELLIPSIS_END_DP) * controlScale

    // Masked chip: Gboard draws a password field's or a sensitive clip's label as one round dot per
    // character, 10.3 px across on an 18 px pitch, each centred in its 18 px (rest_password: 14 dots for
    // "Call Anna back", a 372 px chip).

    /** Width of a masked label of [count] dots. */
    fun maskLabelWidth(count: Int): Float = count * maskDotPitch

    val maskDotPitch: Float get() = dp(MASK_DOT_PITCH_DP) * controlScale
    val maskDotRadius: Float get() = dp(MASK_DOT_DIAMETER_DP) * controlScale / 2f

    /**
     * How many of [count] dots fit in [avail] px of label. The chip is drawn [round]ed to whole pixels,
     * which can take up to half a pixel off the room its unrounded width was sized for, so half a pixel
     * of slack keeps a scaled chip's last dot (one-handed, 8 dots: 135.06 px of room for 135.53).
     */
    fun maskDotsThatFit(count: Int, avail: Float): Int =
        min(count, floor((avail + 0.5f) / maskDotPitch).toInt()).coerceAtLeast(0)

    /** Centre of dot [i] of a label starting at [textX]. */
    fun maskDotCenterX(textX: Float, i: Int): Float = textX + maskDotPitch * (i + 0.5f)

    /** The dots' centre line, a little below the chip's middle like a bullet's. */
    fun maskDotCenterY(chipCenterY: Float): Float = chipCenterY + dp(MASK_DOT_DY_DP) * controlScale

    // Suggestions ------------------------------------------------------------------------------------

    /** Left edge of the suggestion slots (Gboard: 129.5 px of 1080). */
    val suggestionLeft: Float get() = dp(SUGGESTION_LEFT_DP * widthScale)

    /** Right edge of the suggestion slots (Gboard: 943.4 px of 1080). */
    val suggestionRight: Float get() = width - dp(SUGGESTION_RIGHT_DP * widthScale)

    /**
     * Left edge of suggestion slot [i] (0..2); [i] = 3 gives the right edge of the last slot. The side
     * slots are equally wide and the centre one takes [CENTRE_SHARE] (Gboard: 260 | 293 | 260 px).
     */
    fun slotEdge(i: Int): Float {
        val side = (suggestionRight - suggestionLeft) * (1f - CENTRE_SHARE) / 2f
        return when (i) {
            0 -> suggestionLeft
            1 -> suggestionLeft + side
            2 -> suggestionRight - side
            else -> suggestionRight
        }
    }

    /**
     * The divider before slot [i] (1 or 2), as Gboard draws it: 1 dp wide, starting at the slot's left
     * edge (x 390..392 and 683..685 at 1080 px), not centred on it.
     */
    fun dividerLeft(i: Int): Float = round(slotEdge(i))
    fun dividerRight(i: Int): Float = round(slotEdge(i) + dp(DIVIDER_DP * widthScale))

    // Password number row ------------------------------------------------------------------------------

    private val keyColumn: Float get() = (width - 2f * keySidePad) / 10f

    /** Centre of digit slot [i] (0 = "1" … 9 = "0"), over the top-row key centres. */
    fun digitCenterX(i: Int): Float = keySidePad + (i + 0.5f) * keyColumn

    /** Slot under [x] (0..9). */
    fun digitSlotAt(x: Float): Int = floor((x - keySidePad) / keyColumn).toInt().coerceIn(0, 9)

    /** The digit typed for a tap at [x]: "1".."9", then "0". */
    fun digitAt(x: Float): Char = DIGITS[digitSlotAt(x)]

    // Clipboard header -----------------------------------------------------------------------------------

    /** Centre of the clipboard's on/off switch circle (Gboard: 861 px of 1080, 50 dp left of the pencil). */
    val clipToggleX: Float get() = rightAnchorX - dp(50f)

    /** Tip of the pointer joining the "turn on" card to the switch, below the strip top. */
    val clipPointerTipY: Float get() = rowCenter + dp(22.2f)

    // Hit test ---------------------------------------------------------------------------------------------

    /**
     * What a touch at ([x], [y]) hits in [mode]; [sides] says whether the grid and Mac buttons are shown,
     * [chipLeft]..[chipRight] is the chip when one is drawn. Panel headers are hit-tested by the strip.
     */
    fun hit(x: Float, y: Float, mode: StripMode, sides: Boolean, chipLeft: Float = 0f, chipRight: Float = 0f): StripHit {
        if (y < -dp(8f) || y > height + dp(8f)) return StripHit.NONE
        if (sides && x < sideHit) return StripHit.MENU
        if (sides && x > width - sideHit) return StripHit.MAC
        return when (mode) {
            StripMode.PANEL_HEADER, StripMode.AUTOFILL, StripMode.EMPTY -> StripHit.NONE
            StripMode.NUMBER_ROW -> StripHit.DIGIT
            StripMode.SUGGESTIONS -> StripHit.SUGGESTIONS
            StripMode.CHIP, StripMode.UNDO ->
                if (chipRight > chipLeft && x >= chipLeft - dp(6f) && x <= chipRight + dp(6f)) StripHit.CHIP else StripHit.NONE
            StripMode.TOOLBAR -> StripHit.TOOLS
        }
    }

    companion object {
        const val MENU_DISC_DP = 17f
        /** How far a pressed ⊞ disc is blended toward the ink. */
        const val MENU_DISC_PRESSED_TINT = 0.12f

        const val CHIP_HEIGHT_DP = 32f
        /** Gboard's widest chip: 389 px (x 345..733) at 3 px per dp. */
        const val CHIP_MAX_DP = 389f / 3f
        const val CHIP_ICON_DP = 41.5f / 3f
        const val CHIP_ICON_BOX_DP = 18f
        /** Text origin: Gboard's first glyph ink sits 86 px in, 2 px of it side bearing. */
        const val CHIP_TEXT_DP = 28f
        /** Room after a label that fits ("Undo": 225 px chip). */
        const val CHIP_END_DP = 12f
        const val CHIP_ELLIPSIS_END_DP = 32f / 3f
        /** Narrowest chip ("Undo" and short clips are wider). */
        const val CHIP_MIN_DP = 64f
        /** The key column the widest chip is measured against: a 360 dp phone's, (360 - 2 x 2) / 10 dp. */
        const val CHIP_REF_COLUMN_DP = 35.6f

        /** Masked label dots (rest_password): 18 px apart, 10.3 px across, centred 1.4 px below the chip's middle. */
        const val MASK_DOT_PITCH_DP = 6f
        const val MASK_DOT_DIAMETER_DP = 10.33f / 3f
        const val MASK_DOT_DY_DP = 1.38f / 3f

        /**
         * Gboard's chip text: "Call" 69 x 34 px and "Call Anna b…" 253 px and 2014 of ink at 3x, which
         * Frog Strip Sans (res/font/strip_chip.ttf) draws at 14.9 sp with 0.0125 em between letters.
         */
        const val CHIP_TEXT_SP = 14.9f
        const val CHIP_LETTER_SPACING = 0.0125f

        /**
         * The suggestion slots at 411 dp ([KeyboardTheme.widthScale]): Gboard's divider left pixels are
         * x 390 and 683 and its outer words centre on 259.8 and 813.2 at 1080 px, so the slots run from
         * 129.5 to 943.4 px with the centre one 36% of that.
         */
        const val SUGGESTION_LEFT_DP = 49.3f
        const val SUGGESTION_RIGHT_DP = 52f
        const val CENTRE_SHARE = 0.36f
        /** Gboard's 3 px divider at 1080 px. */
        const val DIVIDER_DP = 1.1f

        /**
         * Suggestion words, scaled by [KeyboardTheme.widthScale]: "helo" 98 x 43 px and "th" 44 x 42 px in
         * Gboard's typo_helo and typing_partial at 360 dp.
         */
        const val SUGGESTION_TEXT_DP = 21.6f

        /**
         * Emoji suggestions keep Gboard's 48 px glyphs: 48/43 of the 18.6 dp word size they were fitted to,
         * now independent of the larger words.
         */
        const val EMOJI_TEXT_DP = 18.6f * 48f / 43f

        fun suggestionTextSize(density: Float, widthScale: Float): Float = SUGGESTION_TEXT_DP * widthScale * density

        fun emojiTextSize(density: Float, widthScale: Float): Float = EMOJI_TEXT_DP * widthScale * density

        private val DIGITS = charArrayOf('1', '2', '3', '4', '5', '6', '7', '8', '9', '0')
    }
}

/**
 * Runs [action] once on the next frame however often it is asked for before then, so the strip is
 * rebuilt after a key's edit reached the app instead of inside the key handler. [schedule] posts the
 * frame callback that calls [frame]; [unschedule] removes it.
 */
class FrameCoalescer(
    private val schedule: () -> Unit,
    private val unschedule: () -> Unit,
    private val action: () -> Unit,
) {
    var pending = false
        private set

    /** Asks for one run on the next frame. */
    fun request() {
        if (pending) return
        pending = true
        schedule()
    }

    /** The frame came: runs the action if it is still wanted. */
    fun frame() {
        if (!pending) return
        pending = false
        action()
    }

    /** Drops a queued run (the service is going away). */
    fun cancel() {
        if (!pending) return
        pending = false
        unschedule()
    }

    /** Runs the action now, for paths that must show the result before returning; a queued run is dropped. */
    fun runNow() {
        if (pending) {
            pending = false
            unschedule()
        }
        action()
    }
}
