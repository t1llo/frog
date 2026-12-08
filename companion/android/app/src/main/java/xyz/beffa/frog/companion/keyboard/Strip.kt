package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.text.TextPaint
import android.text.TextUtils
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import androidx.core.content.res.ResourcesCompat
import androidx.core.graphics.ColorUtils
import xyz.beffa.frog.companion.R
import kotlin.math.round

/**
 * 1:1 Gboard-style top bar. What it shows comes from [StripModeRules] ([mode]):
 * - Toolbar: Gboard's ⊞ button (a 34 dp accent disc centred 22.8 dp from the edge), the pinned [tools] on
 *   Gboard's 7-slot pitch, and a 34 dp round tonal button where Gboard has its mic. In Frog it is the
 *   Mac button, green while a Mac is connected; it stays in place while typing.
 * - Suggestions: Gboard's 3 slots (48.3dp..width-52.5dp, the centre one 36% wide; the typed word left,
 *   the best word centre, bold when Space commits it, or Gboard's one emoji) with 1dp dividers between
 *   filled slots; long-press a word to offer "Remove suggestion".
 * - Chip: a centred recent clip (lined clipboard, link or green Mac glyph), or Undo after a paste or a
 *   bulk delete; a tap anywhere on it pastes or undoes.
 * - Number row: password fields show the digits 1-0 over the top-row keys, without the side buttons.
 * - Autofill: the password manager's chips cover the middle (drawn by [AutofillRow]).
 * - Panel header: back circle, title and the panel's own header actions.
 * - During a space-bar cursor drag the strip keeps what it showed, and after it until the strip for the
 *   new cursor position is ready ([holdForCursorDrag]); it is never empty.
 * Everything sits on Gboard's content row, [KeyboardTheme.stripRowCenter] below the strip top, and
 * switches between kinds in one frame, as Gboard does (its recordings show no crossfade).
 */
@SuppressLint("ViewConstructor")
class Strip(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {

    interface Listener {
        fun onPick(index: Int, word: String)
        /** The emoji suggested for the word just typed or glided (the centre slot) was tapped. */
        fun onPickEmojiSuggestion(emoji: String)
        /** The person long-pressed [word] and confirmed "Remove suggestion". */
        fun onRemoveSuggestion(word: String)
        fun onMenuButton()
        fun onClipboardButton()
        fun onEmojiButton()
        fun onLanguageButton()
        fun onAppearanceButton()
        fun onChip()
        fun onSettings()
        fun onBackFromPanel()
        /** A pinned tool in the idle bar was tapped. */
        fun onTool(tool: ToolbarTool)
        /** The round Mac button at the right end was tapped. */
        fun onMacButton()
        /** One of the clipboard panel's header actions was tapped. */
        fun onClipboardHeader(action: ClipHeaderAction)
        /** A digit of a password field's number row was tapped: type [text] like a key would. */
        fun onStripText(text: String)
        /** The Mac page header's "Send copies automatically" switch was tapped. */
        fun onToggleSendCopies() {}
    }

    enum class ActivePanel { NONE, CLIPBOARD, LANGUAGE, EMOJI, MENU, TEXT_EDIT, RESIZE, MAC }
    enum class ClipHeaderAction { TOGGLE, EDIT, PIN, DELETE }

    /** What the centred chip offers: a clip (plain, link or from the Mac) or Undo after a paste or delete. */
    enum class ChipKind { CLIP, LINK, MAC, UNDO }

    /**
     * Like Gboard's, the chip is a kind glyph and the text, no caption: a Mac clip is marked by the
     * green Mac glyph, an Undo chip reads "Undo". A [masked] chip's text is already dots.
     */
    data class Chip(val text: String, val kind: ChipKind = ChipKind.CLIP, val masked: Boolean = false)
    enum class Tone { GOOD, WAITING, OFF }

    /** The three suggestion slots (left, centre, right); "" leaves a slot empty. */
    var suggestions: List<String> = emptyList()
        set(value) {
            if (field != value) {
                field = value
                removing = null
                hasWords = StripModeRules.hasWords(value, emojiSuggestions)
                invalidate()
            }
        }

    /** Which suggestion replaces the typed word on space; drawn bold like Gboard. -1 for none. */
    var autoIndex = -1
        set(value) { if (field != value) { field = value; invalidate() } }

    /**
     * Gboard's one emoji for the word ("pizza" -> 🍕), drawn in the centre slot, whose word is then "";
     * empty for none. The service only passes an emoji the phone can draw, and never more than one.
     */
    var emojiSuggestions: List<String> = emptyList()
        set(value) {
            if (field != value) {
                field = value
                hasWords = StripModeRules.hasWords(suggestions, value)
                invalidate()
            }
        }

    var chip: Chip? = null
        set(value) {
            if (field != value) {
                field = value
                chipLabel = when {
                    value == null -> ""
                    value.kind == ChipKind.UNDO -> UNDO_LABEL
                    else -> WHITESPACE.replace(value.text, " ").trim()
                }
                chipLabelWidth = -1f
                invalidate()
            }
        }

    var linkTone: Tone = Tone.OFF
        set(value) { if (field != value) { field = value; invalidate() } }

    /** True while password-manager chips cover the center of the strip. */
    var autofillShowing = false
        set(value) { if (field != value) { field = value; removing = null; invalidate() } }

    /** A text password field: the strip shows the number row and no side buttons. */
    var passwordField = false
        set(value) { if (field != value) { field = value; removing = null; invalidate() } }

    /** Kept for callers that reset it; the bar no longer has a separate "reveal toolbar" mode. */
    var toolbarForced = false
        set(value) { if (field != value) { field = value; removing = null; invalidate() } }

    var activePanel: ActivePanel = ActivePanel.NONE
        set(value) { if (field != value) { field = value; removing = null; invalidate() } }

    /** The pinned tools the idle bar shows, already filtered for the field. */
    var tools: List<ToolbarTool> = ToolbarConfig.DEFAULT.pinned
        set(value) { if (field != value) { field = value; invalidate() } }

    /** Clipboard header state: Gboard's on/off switch, edit (multi-select) mode and its count. */
    var clipboardEnabled = true
        set(value) { if (field != value) { field = value; invalidate() } }
    var clipEditing = false
        set(value) { if (field != value) { field = value; invalidate() } }
    var clipSelectedCount = 0
        set(value) { if (field != value) { field = value; invalidate() } }

    /** Mac page header: a paired Mac gets the "Send copies automatically" switch, in this state. */
    var macPaired = false
        set(value) { if (field != value) { field = value; invalidate() } }
    var macSendCopies = false
        set(value) { if (field != value) { field = value; invalidate() } }
    /** Mac page header title: the paired Mac's name, or "Mac" ([MacPageModel.title]). */
    var macTitle = "Mac"
        set(value) { if (field != value) { field = value; invalidate() } }
    /** The keyboard floats: a pinned Floating tool shows its crossed-out glyph, as the menu's tile does. */
    var floatingOn = false
        set(value) { if (field != value) { field = value; invalidate() } }

    val panelOpen: Boolean get() = activePanel != ActivePanel.NONE

    /** What the strip shows now (see [StripModeRules]). */
    val mode: StripMode
        get() = StripModeRules.resolve(passwordField, panelOpen, autofillShowing, hasWords, chip?.kind, freeze.hold, freeze.held)

    /**
     * A space-bar cursor drag's hold: frozen, the strip is not rebuilt; settling, it is rebuilt but keeps
     * drawing what it held until the new content is in. While not live it ignores taps.
     */
    private val freeze = StripFreeze()
    val live: Boolean get() = freeze.live
    val hold: StripHold get() = freeze.hold

    /** The space bar became a cursor trackpad: the strip keeps what it shows now (Gboard keeps its words). */
    fun holdForCursorDrag() {
        freeze.dragStart(mode)
        clearPress()
    }

    /**
     * The drag ended: true when the strip must be rebuilt for the new cursor position now. It still draws
     * what it held until [settleCursorDrag], at most [StripModeRules.SETTLE_MS] later.
     */
    fun releaseCursorDrag(): Boolean = freeze.dragEnd()

    /** The new content is in: the strip switches to it in this frame. True when it was settling. */
    fun settleCursorDrag(): Boolean = freeze.settle().also { if (it) invalidate() }

    /** A new field: no hold. */
    fun resetHold() {
        if (freeze.reset()) invalidate()
    }

    private var hasWords = false

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val textPaint = TextPaint(Paint.ANTI_ALIAS_FLAG)
    /**
     * Gboard's strip text is not the key face's weight: its chip label is heavier and its suggestion
     * words lighter. Like the key face, the device's Google Sans Text when it has one, otherwise Frog
     * Strip Sans, static Google Sans Flex instances fitted to each (tools/strip_font).
     */
    private val chipFace: Typeface = stripFace(R.font.strip_chip)
    private val wordFace: Typeface = stripFace(R.font.strip_word)
    /** Chip labels: Gboard's 14.9 sp (scaled like the chip) with a little air between letters. */
    private val chipPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = chipFace
        textSize = theme.sp(StripGeometry.CHIP_TEXT_SP)
        letterSpacing = StripGeometry.CHIP_LETTER_SPACING
    }
    /** Panel titles: Gboard's medium "Clipboard", 269 x 60 px at 3x. */
    private val titlePaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = theme.keyMediumFace
        textSize = theme.sp(TITLE_TEXT_SP)
        letterSpacing = TITLE_LETTER_SPACING
        wordSpacing = textSize * TITLE_WORD_SPACING_EM
    }
    private val rect = RectF()
    private var pressedArea: Area? = null
    /** The tool or digit slot under the finger, for [Area.TOOL] and [Area.DIGIT]. */
    private var pressedIndex = -1
    private var hitIndex = -1

    private enum class Area { BACK, MENU, MAC, TOOL, S0, S1, S2, CHIP, GEAR, CLIP_TOGGLE, CLIP_EDIT, CLIP_PIN, CLIP_DELETE, E0, REMOVE, DIGIT, MAC_TOGGLE }

    // Suggestion drawing state, reused so onDraw allocates nothing.
    private val boldFace: Typeface = Typeface.create(wordFace, 700, false)
    private val slotRect = RectF()
    private val sugFitSource = arrayOfNulls<String>(3)
    private val sugFitWidth = FloatArray(3)
    private val sugFitBold = BooleanArray(3)
    private val sugFitShown = arrayOfNulls<String>(3)
    private val sugFitScale = FloatArray(3)

    // Chip label, set with the chip; its width is measured once per chip.
    private var chipLabel = ""
    private var chipLabelWidth = -1f

    // Text sizes from Gboard's measured cap heights, through this font's own cap ratio (measured once).
    private val capRatio: Float = run {
        val p = Paint()
        p.typeface = theme.keyFace
        p.textSize = 1000f
        val b = Rect()
        p.getTextBounds("H", 0, 1, b)
        (b.height() / 1000f).takeIf { it in 0.3f..0.95f } ?: 0.711f
    }
    /** Number-row digits: the key labels' 50 px caps at 3x. */
    private val digitCap = theme.metrics.glyph(50f / 3f)
    private val digitSize = digitCap / capRatio
    private val digitWidths = FloatArray(10)

    /** A suggestion the person long-pressed: the strip offers "Remove suggestion" for it. */
    private var removing: String? = null
        set(value) { if (field != value) { field = value; invalidate() } }
    private var longPressSlot = -1
    private var longPressFired = false
    private val longPress = Runnable {
        val word = suggestions.getOrNull(longPressSlot)?.takeIf { it.isNotEmpty() } ?: return@Runnable
        longPressFired = true
        pressedArea = null
        removing = word
        if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
    }

    private val s get() = theme.widthScale
    private var geometry = geometryFor(0)
    private val leftAnchorX get() = geometry.leftAnchorX
    private val rightAnchorX get() = geometry.rightAnchorX
    private val sideHit get() = geometry.sideHit
    // Gboard's suggestion span ([StripGeometry.slotEdge], width-scaled so 360dp and 411dp screens match it 1:1).
    private val sugLeft get() = geometry.suggestionLeft
    private val sugRight get() = geometry.suggestionRight
    private val iconBox get() = theme.dp(22.4f) * theme.stripControlScale
    // The round buttons' radii, smaller one-handed ([KeyboardTheme.stripControlScale]).
    private val buttonR get() = theme.dp(17f) * theme.stripControlScale
    /** The content row's centre below the strip top, a little lower one-handed ([OneHandedGeometry.barRowCenter]). */
    private val rowCenter get() = OneHandedGeometry.barRowCenter(theme.stripRowCenter, theme.widthDpOverride != null)
    private val toolR get() = theme.dp(18f) * theme.stripControlScale

    // The pointer joining the clipboard's "turn on" card to the switch, rebuilt only when the size changes.
    private val pointer = Path()
    private var pointerFor = -1f

    init {
        textPaint.typeface = theme.keyFace
        textPaint.textSize = digitSize
        for (i in 0 until 10) digitWidths[i] = textPaint.measureText(DIGIT_LABELS[i])
    }

    private fun geometryFor(w: Int) = StripGeometry(
        width = w.toFloat(),
        height = theme.stripHeight,
        density = theme.density,
        widthScale = theme.widthScale,
        rowCenter = rowCenter,
        keySidePad = theme.metrics.sidePad,
        controlScale = theme.stripControlScale,
    )

    /** Left edge of suggestion slot [i] (0..2); [i] = 3 gives the right edge of the last slot. */
    private fun slotEdge(i: Int): Float = geometry.slotEdge(i)

    /** A Google Sans Text face of the device, else the bundled [res], else the key face. */
    private fun stripFace(res: Int): Typeface =
        Typeface.create("google-sans-text", Typeface.NORMAL).takeIf { it != Typeface.DEFAULT }
            ?: runCatching { ResourcesCompat.getFont(context, res) }.getOrNull()
            ?: theme.keyFace

    /** Where the "Remove suggestion" pill sits: centred over the suggestion span. */
    private fun removeBounds(out: RectF) {
        val h = theme.dp(34f * s)
        val w = minOf(theme.dp(220f * s), sugRight - sugLeft)
        val cx = (sugLeft + sugRight) / 2f
        val cy = rowCenter
        out.set(cx - w / 2f, cy - h / 2f, cx + w / 2f, cy + h / 2f)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) =
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), theme.stripHeight.toInt())

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        geometry = geometryFor(w)
    }

    /** Centre of idle tool [i]: Gboard spaces grid, tools and right button evenly edge to edge. */
    private fun toolX(i: Int): Float {
        val slots = tools.size + 1
        return leftAnchorX + (rightAnchorX - leftAnchorX) * (i + 1) / slots
    }

    /** The chip's bounds into [out]; false when there is no chip or no room for one. */
    private fun chipBounds(out: RectF): Boolean {
        val w = geometry.chipWidth(chipLabelWidth() ?: return false) ?: return false
        val left = geometry.chipLeft(w)
        out.set(left, geometry.chipTop, left + round(w), geometry.chipBottom)
        return true
    }

    /**
     * Width of the chip's label at the chip's text size: a masked label's dots, or the text, measured
     * once per chip and size. Null without a chip.
     */
    private fun chipLabelWidth(): Float? {
        val c = chip ?: return null
        if (c.masked) return geometry.maskLabelWidth(chipLabel.length)
        val size = geometry.chipTextSize(theme.sp(StripGeometry.CHIP_TEXT_SP))
        if (chipPaint.textSize != size) {
            chipPaint.textSize = size
            chipLabelWidth = -1f
        }
        if (chipLabelWidth < 0f) chipLabelWidth = chipPaint.measureText(chipLabel)
        return chipLabelWidth
    }

    private fun areaAt(x: Float, y: Float): Area? {
        hitIndex = -1
        if (y < -theme.dp(8f) || y > height + theme.dp(8f)) return null
        if (panelOpen) return headerAreaAt(x)
        val mode = mode
        val sides = StripModeRules.showsSideButtons(mode, passwordField)
        val hasChip = (mode == StripMode.CHIP || mode == StripMode.UNDO) && chipBounds(rect)
        return when (geometry.hit(x, y, mode, sides, if (hasChip) rect.left else 0f, if (hasChip) rect.right else 0f)) {
            StripHit.NONE -> null
            StripHit.MENU -> Area.MENU
            StripHit.MAC -> Area.MAC
            StripHit.CHIP -> Area.CHIP
            StripHit.DIGIT -> {
                hitIndex = geometry.digitSlotAt(x)
                Area.DIGIT
            }
            StripHit.SUGGESTIONS -> suggestionAreaAt(x)
            StripHit.TOOLS -> {
                if (tools.isEmpty()) return null
                var best = 0
                var bestDist = Float.MAX_VALUE
                for (i in tools.indices) {
                    val d = kotlin.math.abs(x - toolX(i))
                    if (d < bestDist) {
                        best = i
                        bestDist = d
                    }
                }
                hitIndex = best
                Area.TOOL
            }
        }
    }

    private fun suggestionAreaAt(x: Float): Area? {
        if (removing != null) {
            removeBounds(slotRect)
            return if (x >= slotRect.left && x <= slotRect.right) Area.REMOVE else null
        }
        if (sugRight <= sugLeft) return null
        val idx = when {
            x < slotEdge(1) -> 0
            x < slotEdge(2) -> 1
            else -> 2
        }
        // The emoji takes the whole centre slot.
        if (idx == 1 && emojiSuggestions.isNotEmpty()) return Area.E0
        if (suggestions.getOrNull(idx).isNullOrEmpty()) return null
        return when (idx) {
            0 -> Area.S0
            1 -> Area.S1
            else -> Area.S2
        }
    }

    private fun headerAreaAt(x: Float): Area? {
        if (x < sideHit) return Area.BACK
        val half = theme.dp(22f)
        return when (activePanel) {
            ActivePanel.CLIPBOARD -> when {
                clipEditing && kotlin.math.abs(x - rightAnchorX) < half -> Area.CLIP_DELETE
                clipEditing && kotlin.math.abs(x - secondActionX()) < half -> Area.CLIP_PIN
                !clipEditing && clipboardEnabled && kotlin.math.abs(x - rightAnchorX) < half -> Area.CLIP_EDIT
                !clipEditing && kotlin.math.abs(x - geometry.clipToggleX) < theme.dp(25f) -> Area.CLIP_TOGGLE
                else -> null
            }
            ActivePanel.MAC -> when {
                x > width - sideHit -> Area.GEAR
                macPaired && kotlin.math.abs(x - geometry.clipToggleX) < theme.dp(25f) -> Area.MAC_TOGGLE
                else -> null
            }
            ActivePanel.LANGUAGE ->
                if (x > width - sideHit) Area.GEAR else null
            else -> null
        }
    }

    private fun secondActionX() = rightAnchorX - theme.dp(46f)

    private fun clearPress() {
        removeCallbacks(longPress)
        longPressFired = false
        pressedArea = null
        pressedIndex = -1
        invalidate()
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!freeze.live) {
            // A cursor drag holds the strip: what it shows is not live, so it takes no taps.
            if (pressedArea != null || longPressFired) clearPress()
            return true
        }
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                pressedArea = areaAt(event.x, event.y)
                pressedIndex = hitIndex
                longPressFired = false
                longPressSlot = when (pressedArea) {
                    Area.S0 -> 0
                    Area.S1 -> 1
                    Area.S2 -> 2
                    else -> -1
                }
                if (longPressSlot >= 0) postDelayed(longPress, ViewConfiguration.getLongPressTimeout().toLong())
                if (pressedArea != null && theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                invalidate()
            }
            MotionEvent.ACTION_MOVE -> {
                val now = areaAt(event.x, event.y)
                if (pressedArea != null && (now != pressedArea || hitIndex != pressedIndex)) {
                    removeCallbacks(longPress)
                    pressedArea = null
                    pressedIndex = -1
                    invalidate()
                }
            }
            MotionEvent.ACTION_UP -> {
                removeCallbacks(longPress)
                if (longPressFired) {
                    // The finger that long-pressed lifts; the strip now waits for a tap on "Remove suggestion".
                    longPressFired = false
                    pressedArea = null
                    pressedIndex = -1
                    invalidate()
                    return true
                }
                val area = areaAt(event.x, event.y)
                val index = hitIndex
                val offered = removing
                if (offered != null && area != Area.REMOVE) removing = null
                if (area != null && area == pressedArea && index == pressedIndex) {
                    when (area) {
                        Area.BACK -> listener.onBackFromPanel()
                        Area.MENU -> listener.onMenuButton()
                        Area.MAC -> listener.onMacButton()
                        Area.TOOL -> tools.getOrNull(index)?.let(listener::onTool)
                        Area.DIGIT -> if (index in 0..9) listener.onStripText(DIGIT_LABELS[index])
                        Area.GEAR -> listener.onSettings()
                        Area.CHIP -> listener.onChip()
                        Area.CLIP_TOGGLE -> listener.onClipboardHeader(ClipHeaderAction.TOGGLE)
                        Area.MAC_TOGGLE -> listener.onToggleSendCopies()
                        Area.CLIP_EDIT -> listener.onClipboardHeader(ClipHeaderAction.EDIT)
                        Area.CLIP_PIN -> if (clipSelectedCount > 0) listener.onClipboardHeader(ClipHeaderAction.PIN)
                        Area.CLIP_DELETE -> if (clipSelectedCount > 0) listener.onClipboardHeader(ClipHeaderAction.DELETE)
                        Area.S0, Area.S1, Area.S2 -> {
                            val i = area.ordinal - Area.S0.ordinal
                            suggestions.getOrNull(i)?.takeIf { it.isNotEmpty() }?.let { listener.onPick(i, it) }
                        }
                        Area.E0 -> emojiSuggestions.firstOrNull()?.let(listener::onPickEmojiSuggestion)
                        Area.REMOVE -> offered?.let {
                            removing = null
                            listener.onRemoveSuggestion(it)
                        }
                    }
                }
                pressedArea = null
                pressedIndex = -1
                invalidate()
            }
            MotionEvent.ACTION_CANCEL -> {
                removeCallbacks(longPress)
                longPressFired = false
                pressedArea = null
                pressedIndex = -1
                invalidate()
            }
        }
        return true
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.stripBackground)
        // Gboard's top-edge shadow is drawn above the keyboard by KeyboardFrame, not inside the strip.
        // Gboard's strip content sits above the strip's middle (65.5 of 156 px), leaving more air
        // between the icons and the first key row.
        val cy = rowCenter
        val mode = mode
        if (mode == StripMode.PANEL_HEADER) {
            drawPanelHeader(canvas, cy)
            return
        }
        if (StripModeRules.showsSideButtons(mode, passwordField)) {
            drawLeftMenuButton(canvas, cy)
            drawMacButton(canvas, cy)
        }
        when (mode) {
            StripMode.SUGGESTIONS -> drawSuggestions(canvas, cy)
            StripMode.CHIP, StripMode.UNDO -> drawChip(canvas, cy)
            StripMode.NUMBER_ROW -> drawNumberRow(canvas, cy)
            StripMode.TOOLBAR -> drawToolbarIcons(canvas, cy)
            StripMode.AUTOFILL, StripMode.PANEL_HEADER, StripMode.EMPTY -> Unit
        }
    }

    private fun drawPanelHeader(canvas: Canvas, cy: Float) {
        val bx = leftAnchorX
        // Gboard's header circles are key-coloured (white in the light theme).
        paint.color = if (pressedArea == Area.BACK) theme.pressedKey else theme.key
        canvas.drawCircle(bx, cy, buttonR, paint)
        ToolbarIcons.draw(canvas, ToolbarIcons.Kind.BACK, bx, cy, iconBox, theme.ink, iconPaint)

        val clipEdit = activePanel == ActivePanel.CLIPBOARD && clipEditing
        val title = when (activePanel) {
            ActivePanel.CLIPBOARD -> when {
                !clipEditing -> "Clipboard"
                clipSelectedCount == 0 -> "Select items"
                else -> "$clipSelectedCount selected"
            }
            ActivePanel.LANGUAGE -> "Languages"
            ActivePanel.EMOJI -> "Emoji"
            ActivePanel.MENU -> ""
            ActivePanel.TEXT_EDIT -> "Text editing"
            ActivePanel.RESIZE -> "Resize"
            ActivePanel.MAC -> macTitle
            ActivePanel.NONE -> ""
        }
        titlePaint.color = theme.ink
        val titleX = bx + theme.dp(29f)
        val actionsLeft = when (activePanel) {
            ActivePanel.CLIPBOARD -> if (clipEdit) secondActionX() - theme.dp(22f) else geometry.clipToggleX - buttonR
            ActivePanel.MAC -> if (macPaired) geometry.clipToggleX - buttonR else width - sideHit
            ActivePanel.LANGUAGE -> width - sideHit
            else -> width - theme.dp(12f)
        }
        // Gboard's "Clipboard": baseline 20 px under the circles' centre at 3x.
        drawTextAtBaseline(canvas, titlePaint, title, titleX, cy + theme.dp(TITLE_BASELINE_DP), actionsLeft - titleX - theme.dp(8f))

        when (activePanel) {
            ActivePanel.CLIPBOARD -> if (clipEdit) {
                val tint = if (clipSelectedCount > 0) theme.ink else ColorUtils.setAlphaComponent(theme.ink, 0x61)
                drawIcon(canvas, Area.CLIP_PIN, ToolbarIcons.Kind.PIN, secondActionX(), cy, tint)
                drawIcon(canvas, Area.CLIP_DELETE, ToolbarIcons.Kind.TRASH, rightAnchorX, cy, tint)
            } else {
                // Gboard: the switch sits in a key-coloured circle and stays put; the pencil is greyed
                // (no circle) while the clipboard is off.
                val tx = geometry.clipToggleX
                if (!clipboardEnabled) drawPointer(canvas, tx)
                paint.color = if (pressedArea == Area.CLIP_TOGGLE) theme.pressedKey else theme.key
                canvas.drawCircle(tx, cy, buttonR, paint)
                val toggle = if (clipboardEnabled) ChipGlyphs.Kind.TOGGLE_ON else ChipGlyphs.Kind.TOGGLE_OFF
                ChipGlyphs.draw(canvas, toggle, tx, cy, theme.dp(24f), theme.ink, iconPaint)
                if (clipboardEnabled) {
                    paint.color = if (pressedArea == Area.CLIP_EDIT) theme.pressedKey else theme.key
                    canvas.drawCircle(rightAnchorX, cy, buttonR, paint)
                    ToolbarIcons.draw(canvas, ToolbarIcons.Kind.PENCIL_FILLED, rightAnchorX, cy, iconBox, theme.ink, iconPaint)
                } else {
                    ToolbarIcons.draw(canvas, ToolbarIcons.Kind.PENCIL_FILLED, rightAnchorX, cy, iconBox, disabledInk(), iconPaint)
                }
            }
            ActivePanel.MAC -> {
                // The Mac page's header follows the clipboard's: its switch (send copies automatically)
                // where the clipboard has its on/off switch, settings where the pencil is.
                if (macPaired) {
                    val tx = geometry.clipToggleX
                    paint.color = if (pressedArea == Area.MAC_TOGGLE) theme.pressedKey else theme.key
                    canvas.drawCircle(tx, cy, buttonR, paint)
                    val toggle = if (macSendCopies) ChipGlyphs.Kind.TOGGLE_ON else ChipGlyphs.Kind.TOGGLE_OFF
                    ChipGlyphs.draw(canvas, toggle, tx, cy, theme.dp(24f), theme.ink, iconPaint)
                }
                // Settings on a key-coloured circle, like the clipboard header's pencil.
                paint.color = if (pressedArea == Area.GEAR) theme.pressedKey else theme.key
                canvas.drawCircle(rightAnchorX, cy, buttonR, paint)
                ToolbarIcons.draw(canvas, ToolbarIcons.Kind.GEAR, rightAnchorX, cy, iconBox, theme.ink, iconPaint)
            }
            ActivePanel.LANGUAGE ->
                drawIcon(canvas, Area.GEAR, ToolbarIcons.Kind.GEAR, rightAnchorX, cy, theme.ink)
            else -> Unit
        }
    }

    private fun disabledInk(): Int = ColorUtils.blendARGB(theme.stripBackground, theme.ink, 0.2f)

    /**
     * The top of the pointer that joins the clipboard's "turn on" card to the switch: a 45° wedge from
     * just under the switch circle to the strip's bottom edge, where the panel's card continues it.
     */
    private fun drawPointer(canvas: Canvas, tipX: Float) {
        val tipY = geometry.clipPointerTipY
        val bottom = height.toFloat()
        if (bottom <= tipY) return
        if (pointerFor != tipX) {
            val round = theme.dp(1f)
            pointer.rewind()
            pointer.moveTo(tipX - (bottom - tipY), bottom)
            pointer.lineTo(tipX - round, tipY + round)
            pointer.quadTo(tipX, tipY, tipX + round, tipY + round)
            pointer.lineTo(tipX + (bottom - tipY), bottom)
            pointer.close()
            pointerFor = tipX
        }
        paint.color = theme.key
        canvas.drawPath(pointer, paint)
    }

    /**
     * Gboard's ⊞ features button: in every bar state an accent disc (the Enter key's colour) with the
     * outlined grid in the on-accent colour; pressed, the disc darkens toward the ink.
     */
    private fun drawLeftMenuButton(canvas: Canvas, cy: Float) {
        val cx = geometry.menuDiscCenterX
        paint.color = if (pressedArea == Area.MENU) {
            ColorUtils.blendARGB(theme.enterKey, theme.ink, StripGeometry.MENU_DISC_PRESSED_TINT)
        } else {
            theme.enterKey
        }
        canvas.drawCircle(cx, cy, geometry.menuDiscRadius, paint)
        ToolbarIcons.draw(canvas, ToolbarIcons.Kind.GRID, cx, cy, iconBox, theme.onEnterKey, iconPaint)
    }

    private fun drawMacButton(canvas: Canvas, cy: Float) {
        // Where Gboard has its mic: Frog's Mac button, green while the paired Mac is connected.
        val cx = rightAnchorX
        val connected = linkTone == Tone.GOOD
        paint.color = when {
            pressedArea == Area.MAC -> theme.pressedKey
            connected -> ColorUtils.blendARGB(theme.key, theme.good, if (theme.dark) 0.26f else 0.16f)
            else -> theme.key
        }
        canvas.drawCircle(cx, cy, buttonR, paint)
        ToolbarIcons.draw(canvas, ToolbarIcons.Kind.MAC, cx, cy, theme.dp(21f), if (connected) theme.good else theme.ink, iconPaint)
        if (linkTone == Tone.WAITING) {
            val dx = cx + theme.dp(11.5f)
            val dy = cy - theme.dp(11.5f)
            paint.color = theme.stripBackground
            canvas.drawCircle(dx, dy, theme.dp(4.4f), paint)
            paint.color = theme.warning
            canvas.drawCircle(dx, dy, theme.dp(3f), paint)
        }
    }

    private fun drawToolbarIcons(canvas: Canvas, cy: Float) {
        for (i in tools.indices) {
            val x = toolX(i)
            if (pressedArea == Area.TOOL && pressedIndex == i) {
                paint.color = theme.pressedKey
                canvas.drawCircle(x, cy, toolR, paint)
            }
            ToolbarIcons.draw(canvas, ToolbarIcons.forTool(tools[i], floatingOn), x, cy, iconBox, theme.ink, iconPaint)
        }
    }

    /** Gboard's password strip: the digits 1-0 at key-label size over the top-row keys, nothing else. */
    private fun drawNumberRow(canvas: Canvas, cy: Float) {
        textPaint.typeface = theme.keyFace
        textPaint.textSize = digitSize
        textPaint.color = theme.ink
        val baseline = cy + digitCap / 2f
        for (i in 0 until 10) {
            val x = geometry.digitCenterX(i)
            if (pressedArea == Area.DIGIT && pressedIndex == i) {
                paint.color = theme.pressedKey
                canvas.drawCircle(x, cy, buttonR, paint)
            }
            canvas.drawText(DIGIT_LABELS[i], x - digitWidths[i] / 2f, baseline, textPaint)
        }
    }

    private fun drawIcon(canvas: Canvas, area: Area, kind: ToolbarIcons.Kind, cx: Float, cy: Float, tint: Int) {
        if (pressedArea == area) {
            paint.color = theme.pressedKey
            canvas.drawCircle(cx, cy, toolR, paint)
        }
        ToolbarIcons.draw(canvas, kind, cx, cy, iconBox, tint, iconPaint)
    }

    private fun drawChip(canvas: Canvas, cy: Float) {
        val c = chip ?: return
        if (!chipBounds(rect)) return
        val rad = geometry.chipRadius
        paint.color = if (pressedArea == Area.CHIP) theme.pressedKey else theme.key
        canvas.drawRoundRect(rect, rad, rad, paint)

        val iconTint = if (c.kind == ChipKind.MAC) theme.good else theme.ink
        ChipGlyphs.draw(canvas, ChipGlyphs.forChip(c.kind), geometry.chipIconCenterX(rect.left), rect.centerY(), geometry.chipIconBox, iconTint, iconPaint)

        val textX = geometry.chipTextX(rect.left)
        val limit = geometry.chipTextLimit(rect.right, geometry.chipFits(chipLabelWidth() ?: return))
        if (c.masked) {
            // Gboard's masked label: round dots on a fixed pitch, as many as fit, never the text.
            paint.color = theme.ink
            val y = geometry.maskDotCenterY(rect.centerY())
            val r = geometry.maskDotRadius
            for (i in 0 until geometry.maskDotsThatFit(chipLabel.length, limit - textX)) {
                canvas.drawCircle(geometry.maskDotCenterX(textX, i), y, r, paint)
            }
            return
        }
        chipPaint.color = theme.ink
        drawText(canvas, chipPaint, chipLabel, textX, rect.centerY(), limit - textX)
    }

    private fun drawSuggestions(canvas: Canvas, cy: Float) {
        if (removing != null) {
            drawRemoveOffer(canvas, cy)
            return
        }
        val sepHalfH = theme.dp(13.7f * s)
        val showEmoji = emojiSuggestions.isNotEmpty()
        textPaint.textSize = StripGeometry.suggestionTextSize(theme.density, s)
        textPaint.color = theme.ink
        var previousFilled = false
        for (i in 0 until 3) {
            val left = slotEdge(i)
            val right = slotEdge(i + 1)
            val word = suggestions.getOrNull(i).orEmpty()
            val emojiHere = i == 1 && showEmoji
            val filled = word.isNotEmpty() || emojiHere
            // Gboard draws a 1dp divider between every two slots that both hold something, from the
            // slot's left edge.
            if (i > 0 && filled && previousFilled) {
                paint.color = theme.separator
                canvas.drawRect(geometry.dividerLeft(i), round(cy - sepHalfH), geometry.dividerRight(i), round(cy + sepHalfH), paint)
            }
            previousFilled = filled
            if (emojiHere) {
                drawEmojiSuggestion(canvas, left, right, cy)
                continue
            }
            if (word.isEmpty()) continue
            if (pressedArea == Area.entries[Area.S0.ordinal + i]) drawPressed(canvas, left, right)
            val bold = i == autoIndex
            textPaint.typeface = if (bold) boldFace else wordFace
            val shown = fitSuggestion(i, word, right - left - theme.dp(12f * s), bold)
            textPaint.textScaleX = sugFitScale[i]
            val tw = textPaint.measureText(shown)
            textPaint.getFontMetrics(fontMetrics)
            canvas.drawText(shown, (left + right - tw) / 2f, cy - (fontMetrics.ascent + fontMetrics.descent) / 2f, textPaint)
            textPaint.textScaleX = 1f
        }
        textPaint.typeface = theme.keyFace
    }

    /** Gboard's one emoji, centred in the centre slot ([left]..[right]). */
    private fun drawEmojiSuggestion(canvas: Canvas, left: Float, right: Float, cy: Float) {
        val emoji = emojiSuggestions[0]
        if (pressedArea == Area.E0) drawPressed(canvas, left, right)
        textPaint.typeface = theme.keyFace
        // Gboard's emoji suggestions are 48 px glyphs at 3x, sized on their own, not with the words.
        val wordSize = textPaint.textSize
        textPaint.textSize = StripGeometry.emojiTextSize(theme.density, s)
        textPaint.getFontMetrics(fontMetrics)
        val baseline = cy - (fontMetrics.ascent + fontMetrics.descent) / 2f
        canvas.drawText(emoji, (left + right - textPaint.measureText(emoji)) / 2f, baseline, textPaint)
        textPaint.textSize = wordSize
    }

    private fun drawPressed(canvas: Canvas, left: Float, right: Float) {
        paint.color = theme.pressedKey
        slotRect.set(round(left + theme.dp(3f)), round(theme.dp(5f)), round(right - theme.dp(3f)), round(rowCenter * 2f - theme.dp(5f)))
        canvas.drawRoundRect(slotRect, theme.dp(14f), theme.dp(14f), paint)
    }

    /** The pill a long-press offers: tap it to stop suggesting the word, anywhere else to keep it. */
    private fun drawRemoveOffer(canvas: Canvas, cy: Float) {
        removeBounds(slotRect)
        val r = slotRect.height() / 2f
        paint.color = if (pressedArea == Area.REMOVE) theme.pressedKey else theme.key
        canvas.drawRoundRect(slotRect, r, r, paint)
        textPaint.typeface = theme.keyFace
        textPaint.textSize = theme.dp(15f * s)
        textPaint.color = theme.ink
        val iconSize = theme.dp(18f * s)
        val gap = theme.dp(8f * s)
        val tw = textPaint.measureText(REMOVE_LABEL)
        val startX = slotRect.centerX() - (iconSize + gap + tw) / 2f
        ToolbarIcons.draw(canvas, ToolbarIcons.Kind.TRASH, startX + iconSize / 2f, cy, iconSize, theme.ink, iconPaint)
        textPaint.getFontMetrics(fontMetrics)
        canvas.drawText(REMOVE_LABEL, startX + iconSize + gap, cy - (fontMetrics.ascent + fontMetrics.descent) / 2f, textPaint)
    }

    /**
     * Fits [word] into [avail] px of slot [i]: Gboard condenses a long word down to 70% width first and
     * only then cuts its middle. The result is cached per slot so drawing does not allocate.
     */
    private fun fitSuggestion(i: Int, word: String, avail: Float, bold: Boolean): String {
        if (sugFitSource[i] == word && sugFitWidth[i] == avail && sugFitBold[i] == bold) return sugFitShown[i] ?: word
        val full = textPaint.measureText(word)
        var shown = word
        var scale = 1f
        if (full > avail && avail > 0f) {
            scale = maxOf(MIN_SCALE_X, avail / full)
            if (full * scale > avail) {
                textPaint.textScaleX = scale
                shown = TextUtils.ellipsize(word, textPaint, avail, TextUtils.TruncateAt.MIDDLE).toString()
                textPaint.textScaleX = 1f
            }
        }
        sugFitSource[i] = word
        sugFitWidth[i] = avail
        sugFitBold[i] = bold
        sugFitShown[i] = shown
        sugFitScale[i] = scale
        return shown
    }

    // One-entry cache so a steady header title or chip is not re-ellipsized (and re-allocated) per frame.
    private var fitSource: String? = null
    private var fitWidth = 0f
    private var fitPaint: Paint? = null
    private var fitSize = 0f
    private var fitText = ""

    private fun fitText(paint: TextPaint, text: String, maxWidth: Float): String {
        if (text != fitSource || maxWidth != fitWidth || paint !== fitPaint || paint.textSize != fitSize) {
            val oneLine = WHITESPACE.replace(text, " ").trim()
            fitText = TextUtils.ellipsize(oneLine, paint, maxWidth, TextUtils.TruncateAt.END).toString()
            fitSource = text
            fitWidth = maxWidth
            fitPaint = paint
            fitSize = paint.textSize
        }
        return fitText
    }

    /** One line of [text] from [x], vertically centred on [cy], cut with an ellipsis at [maxWidth]. */
    private fun drawText(canvas: Canvas, paint: TextPaint, text: String, x: Float, cy: Float, maxWidth: Float) {
        if (maxWidth <= 0) return
        val shown = fitText(paint, text, maxWidth)
        paint.getFontMetrics(fontMetrics)
        canvas.drawText(shown, x, cy - (fontMetrics.ascent + fontMetrics.descent) / 2f, paint)
    }

    private fun drawTextAtBaseline(canvas: Canvas, paint: TextPaint, text: String, x: Float, baseline: Float, maxWidth: Float) {
        if (maxWidth <= 0) return
        canvas.drawText(fitText(paint, text, maxWidth), x, baseline, paint)
    }

    private val fontMetrics = Paint.FontMetrics()

    private companion object {
        /**
         * Panel titles in the medium face: Gboard's "Clipboard" is 269 x 60 px at 3x, which the bundled
         * medium face draws at 20.33 sp with 0.03 em less between letters.
         */
        const val TITLE_TEXT_SP = 61f / 3f
        const val TITLE_LETTER_SPACING = -0.03f
        /**
         * Extra room after a title's spaces: Gboard's "Text editing" spans x 157-480 at 3x, the bundled
         * face's 156-471. "Clipboard" and "editing" (189 px) measure alike; the space was 4 px short and
         * "Text" 4 px tighter, so 8 px more space puts "editing" on Gboard's x 292-480 within 1 px.
         */
        const val TITLE_WORD_SPACING_EM = 8f / 61f
        const val TITLE_BASELINE_DP = 20f / 3f
        /** How far a long word is condensed before its middle is cut. */
        const val MIN_SCALE_X = 0.7f
        const val REMOVE_LABEL = "Remove suggestion"
        const val UNDO_LABEL = "Undo"
        val DIGIT_LABELS = arrayOf("1", "2", "3", "4", "5", "6", "7", "8", "9", "0")
        val WHITESPACE = Regex("\\s+")
    }
}
