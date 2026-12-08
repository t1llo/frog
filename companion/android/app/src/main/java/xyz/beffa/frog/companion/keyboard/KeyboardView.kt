package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import androidx.core.graphics.ColorUtils
import xyz.beffa.frog.companion.keyboard.glide.GlideKeyboard
import java.util.Locale
import kotlin.math.max
import kotlin.math.min

enum class ShiftState { OFF, ON, LOCKED }

/** What the Enter key shows; the service picks it from the editor's action. */
enum class EnterLook { NEWLINE, SEARCH, SEND, NEXT, PREVIOUS, DONE, GO }

/** An Enter key filled as an action key (emoji search's search key): its [fill] and its glyph's [ink]. */
data class ActionKeyColors(val fill: Int, val ink: Int)

/** Sound & haptic category per key, matching Gboard's differentiated feedback. */
enum class KeyFeedback { STANDARD, DELETE, SPACE, ENTER }

/**
 * The key area: draws a pixel-snapped [KeyboardLayout] matching Gboard's Material 3 visual design,
 * and feeds touches to [KeyTouchMachine], which owns typing behaviour (rollover, Shift and ?123
 * chords, long-press panels, delete repeat and swipe, the space-bar trackpad).
 */
@SuppressLint("ViewConstructor")
class KeyboardView(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {

    interface Listener {
        fun onKeyFeedback(kind: KeyFeedback = KeyFeedback.STANDARD)
        fun onKeyReleaseFeedback() {}
        fun onText(text: String)
        fun onDelete(repeat: Int)
        fun onDeleteSwipeUpdate(wordCount: Int)
        fun onDeleteSwipeCommit(commit: Boolean)
        fun onSpace()
        fun onEnter()
        /** Shift changed to [state]; [held] while a finger is still on Shift (letters typed meanwhile keep it on). */
        fun onShift(state: ShiftState, held: Boolean)
        fun onSwitch(type: KeyType)
        fun onSymbolChordEnd()
        fun onCursor(delta: Int)
        fun onSpaceLongPress()
        /** The space long-press turned into a cursor drag: close what [onSpaceLongPress] opened. */
        fun onSpaceLongPressCancelled() {}
        fun onDeleteRelease()
        /** Whether a held Delete still has something to remove (no repeat buzz at the start of the field). */
        fun canDeleteBeforeCursor(): Boolean = true
        /** The space bar became a cursor trackpad, and stopped being one. */
        fun onCursorDragStart() {}
        fun onCursorDragEnd() {}
        /** An action cell of a long-press panel was chosen (the comma key's emoji, one-handed and settings). */
        fun onShortcut(kind: ShortcutKind) {}
    }

    /** Draws lingering key previews and 2-row accent popups above the keys and strip. */
    var overlay: KeyOverlay? = null

    var layout: KeyboardLayout = Layouts.letters(FieldKind.TEXT, false)
        set(value) {
            if (field == value) return
            if (!preserveTouchesOnLayoutSwap) cancelTouchesForNewLayout()
            field = value
            requestLayout()
            computeRects()
            invalidate()
        }

    var shift: ShiftState = ShiftState.OFF
        set(value) {
            if (field != value) { field = value; invalidate() }
        }

    var enterLook: EnterLook = EnterLook.NEWLINE
        set(value) {
            if (field != value) { field = value; invalidate() }
        }

    /** Enter's colours while it is an action key (emoji search); null for the theme's. */
    var actionEnter: ActionKeyColors? = null
        set(value) {
            if (field != value) { field = value; invalidate() }
        }

    var spaceLabel: String = ""
        set(value) {
            if (field != value) { field = value; invalidate() }
        }

    var locale: Locale = Locale.getDefault()
        set(value) {
            if (field != value) { field = value; computeSlotLabels(); invalidate() }
        }

    var vibrateEnabled: Boolean = false

    private fun tickHaptic(constant: Int) {
        if (vibrateEnabled) performHapticFeedback(constant)
    }

    /**
     * A laid-out key. [label]/[upper] are the face texts precomputed for Shift off/on, [hintDx] moves
     * the corner hint so its glyph (not its advance) sits flush right. Press state lives on the slot
     * too, so touches and frames never box, hash or look up keys.
     */
    private class Slot(val key: Key, val hit: RectF, val face: RectF, val row: Int, val col: Int, val lastCol: Boolean) {
        var label: String = ""
        var upper: String = ""
        var lowercaseLetter = false
        var upperLetter = false
        var hintDx = 0f
        var pressed = false
        /** When the key was let go, for its fade back; 0 = not fading. */
        var releasedAt = 0L
    }

    private var slots: List<List<Slot>> = emptyList()
    private var preserveTouchesOnLayoutSwap = false

    /**
     * The current field's letters page. Symbol and number pages fill its height, so the keyboard never
     * jumps when switching pages, even when a page is shown before letters were ever laid out (a view
     * rebuilt on a theme change reopens on symbols). The service sets it with every config change.
     */
    var lettersLayout: KeyboardLayout? = null
        set(value) {
            if (field == value) return
            field = value
            if (layout.name != "letters") {
                requestLayout()
                computeRects()
                invalidate()
            }
        }

    private val keyPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val labelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val hintPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.RIGHT }
    private val textBounds = Rect()

    /** Label metrics for the current layout, in view pixels; see [computeTextMetrics]. */
    private val text = KeyText()

    private val handler = Handler(Looper.getMainLooper())

    /** Glide typing over the letters; the service sets its listener and switches it on. */
    val glide = GlideInput(GlideHost())
    private var glideKeys: GlideKeyboard? = null

    init {
        isHapticFeedbackEnabled = true
    }

    /** Swaps layout without cancelling active pointers (used for ?123 hold/slide chording). */
    fun setLayoutPreservingTouches(newLayout: KeyboardLayout) {
        preserveTouchesOnLayoutSwap = true
        try {
            layout = newLayout
        } finally {
            preserveTouchesOnLayoutSwap = false
        }
    }

    // region layout and drawing

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val grid = KeyboardGeometry.layout(layout, width.coerceAtLeast(1), theme.metrics, referenceWeightsFor(layout))
        setMeasuredDimension(width, grid.height)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) = computeRects()

    private fun referenceWeightsFor(layout: KeyboardLayout): FloatArray? =
        KeyboardGeometry.referenceWeights(layout, if (layout.name == "letters") layout else lettersLayout)

    private fun computeRects() {
        glideKeys = null
        // Letters set directly (not via the service's config) still become the reference for later pages.
        if (layout.name == "letters") lettersLayout = layout
        if (width == 0) return
        val grid = KeyboardGeometry.layout(layout, width, theme.metrics, referenceWeightsFor(layout), oneHanded = theme.widthDpOverride != null)
        slots = grid.rows.mapIndexed { r, row ->
            row.mapIndexed { i, box ->
                val f = box.face
                val h = box.hit
                Slot(layout.rows[r][i], RectF(h.left, h.top, h.right, h.bottom), RectF(f.left, f.top, f.right, f.bottom), r, i, i == row.lastIndex)
            }
        }
        computeTextMetrics()
        computeSlotLabels()
    }

    /** Text sizes from Gboard's measured glyph heights, converted through this font's own proportions. */
    private fun computeTextMetrics() {
        val m = theme.metrics
        val unit = m.glyph(1f / 3f) // one Gboard reference pixel
        text.glyphUnit = unit
        // A regular row's face (the number row on top is shorter).
        val faceH = slots.getOrNull(slots.size / 2)?.firstOrNull()?.face?.height() ?: (121f * unit)
        val regular = theme.keyLabelFace
        val medium = theme.keyLabelMediumFace
        val capR = capRatio(regular)
        val capM = capRatio(medium)
        val pad = layout.padStyle
        // Letters and symbols: 50 px caps on a 121 px face. Pad digits: 65 px caps on 131 px.
        text.letterCap = min(if (pad) 65f * unit else 50f * unit, faceH * if (pad) 0.5f else 0.42f)
        text.letterSize = text.letterCap / capR
        text.letterX = xRatio(regular) * text.letterSize
        // Corner hints are medium digits.
        text.hintCap = KeyLabels.HINT_CAP * unit
        text.hintSize = text.hintCap / capM
        text.modCap = 33f * unit
        text.modSize = text.modCap / capM
        text.subCap = 29f * unit
        text.subSize = text.subCap / capR
        text.captionCap = KeyLabels.PAD_CAPTION_CAP * unit
        text.captionSize = text.captionCap / capR
        text.spaceSize = m.glyph(13f)
        // Page-switch labels, the 12/34 key and the phone pad's "* #" are fitted to Gboard's ink boxes.
        computeLabelFits(medium, regular, unit)
        // The phone pad's "+": sized and placed by its own ink, whatever the face draws it like.
        ratioPaint.typeface = regular
        ratioPaint.textSize = 1000f
        ratioPaint.getTextBounds("+", 0, 1, textBounds)
        val plusH = textBounds.height().coerceAtLeast(1)
        text.plusSize = KeyLabels.PAD_PLUS_HEIGHT * unit * 1000f / plusH
        text.plusBaselineDy = KeyLabels.PAD_PLUS_DY * unit - (textBounds.top + textBounds.bottom) / 2f * text.plusSize / 1000f
        // © as small and high as the font's ®; a face whose © is already small keeps it.
        ratioPaint.getTextBounds("®", 0, 1, textBounds)
        val regTop = textBounds.top
        val regH = textBounds.height()
        ratioPaint.getTextBounds("©", 0, 1, textBounds)
        val copyH = textBounds.height().coerceAtLeast(1)
        val scale = (regH.toFloat() / copyH * KeyLabels.COPYRIGHT_GROW).coerceIn(KeyLabels.COPYRIGHT_MIN_SCALE, 1f)
        text.copyrightScale = scale
        // Baseline shift (as a fraction of the text size) that puts ©'s top where ®'s is.
        text.copyrightRise = (regTop - textBounds.top * scale) / 1000f
    }

    private val ratioPaint = Paint()

    /** Per slot ([Slot.row], [Slot.col]): a page-switch label fitted to Gboard's ink box, or null. */
    private var labelFits: Array<Array<LabelFit?>> = emptyArray()

    /** [labelFits] for [slot], without boxing (this runs per key in onDraw). */
    private fun labelFitOf(slot: Slot): LabelFit? {
        val row = labelFits.getOrNull(slot.row) ?: return null
        return if (slot.col < row.size) row[slot.col] else null
    }

    /**
     * Fits the labels Gboard draws at their own sizes ([KeyLabels.modifierBox], the 12/34 key and the
     * phone pad's "* #") from their ink bounds in [medium] / [regular] at 1000 px. Runs per layout.
     */
    private fun computeLabelFits(medium: android.graphics.Typeface, regular: android.graphics.Typeface, unit: Float) {
        val pad = layout.padStyle
        val darkModeKey = KeyLabels.darkModeKey(theme.dark, theme.modeKey, theme.specialKey)
        labelFits = Array(slots.size) { r ->
            Array(slots[r].size) { c ->
                val slot = slots[r][c]
                val label = slot.key.label ?: slot.key.text
                when {
                    pad && slot.key.type == KeyType.TO_MORE_SYMBOLS -> fitLabel(label, regular, KeyLabels.PAD_SYMBOLS_KEY, unit)
                    pad -> null
                    else -> KeyLabels.modifierBox(slot.key.type, label, bottomRow = r == slots.lastIndex, darkModeKey = darkModeKey)?.let { fitLabel(label, medium, it, unit) }
                }
            }
        }
        text.numKeyTop = fitLabel(NUM_KEY_TOP, medium, KeyLabels.NUM_KEY_TOP, unit)
        text.numKeyBottom = fitLabel(NUM_KEY_BOTTOM, medium, KeyLabels.NUM_KEY_BOTTOM, unit)
    }

    private fun fitLabel(label: String, face: android.graphics.Typeface, box: LabelBox, unit: Float): LabelFit {
        ratioPaint.typeface = face
        ratioPaint.textSize = 1000f
        ratioPaint.letterSpacing = 0f
        ratioPaint.getTextBounds(label, 0, label.length, textBounds)
        val advance = ratioPaint.measureText(label)
        val glyphs = label.codePointCount(0, label.length)
        val fit = LabelFitter.fit(
            textBounds.left.toFloat(), textBounds.top.toFloat(), textBounds.right.toFloat(), textBounds.bottom.toFloat(),
            advance, 1000f, glyphs, box, unit,
        )
        // Glyphs drawn at key size come out narrower than the 1000 px outlines scaled down (hinting
        // and whole-pixel advances: "=\<" lost 2 px), so the spacing is corrected at the drawn size.
        fitPaint.typeface = face
        fitPaint.textSize = fit.textSize
        fitPaint.letterSpacing = fit.letterSpacing
        fitPaint.getTextBounds(label, 0, label.length, textBounds)
        return LabelFitter.respace(fit, textBounds.width().toFloat(), box, unit, glyphs)
    }

    /** Measures fitted labels at their drawn size, with the label paint's flags. */
    private val fitPaint = Paint(Paint.ANTI_ALIAS_FLAG)

    /** Draws [label] as [fit] places it on a key centred at ([cx], [cy]); [labelPaint] carries the colour. */
    private fun drawFitted(canvas: Canvas, label: String, fit: LabelFit, cx: Float, cy: Float) {
        labelPaint.textSize = fit.textSize
        labelPaint.letterSpacing = fit.letterSpacing
        if (fit.stroke > 0f) {
            labelPaint.style = Paint.Style.FILL_AND_STROKE
            labelPaint.strokeWidth = fit.stroke
            labelPaint.strokeJoin = Paint.Join.ROUND
        }
        canvas.drawText(label, cx + fit.dx, cy + fit.baselineDy, labelPaint)
        labelPaint.style = Paint.Style.FILL
        labelPaint.letterSpacing = 0f
    }

    /**
     * Per slot ([Slot.row], [Slot.col]): how far a single-glyph label is drawn right of its anchor so its
     * ink, not its advance, is centred there, as Gboard centres every key glyph (an "R" or a "k" has
     * more room right of its stem); [upperInkDx] for the Shift form. At the letter size.
     */
    private var labelInkDx: Array<FloatArray> = emptyArray()
    private var upperInkDx: Array<FloatArray> = emptyArray()

    /** [labelInkDx] or [upperInkDx] for [slot], without boxing (this runs per key in onDraw). */
    private fun inkDxOf(slot: Slot, upper: Boolean): Float {
        val row = (if (upper) upperInkDx else labelInkDx).getOrNull(slot.row) ?: return 0f
        return if (slot.col < row.size) row[slot.col] else 0f
    }

    /** How far [s] (one glyph) is drawn right of an anchor for its ink to be centred there, at 1000 px. */
    private fun inkCentreDx(s: String): Float {
        if (s.isEmpty() || s.codePointCount(0, s.length) != 1) return 0f
        ratioPaint.getTextBounds(s, 0, s.length, textBounds)
        if (textBounds.isEmpty) return 0f
        return KeyLabels.inkCentreDx(textBounds.left.toFloat(), textBounds.right.toFloat(), ratioPaint.measureText(s))
    }

    private fun capRatio(face: android.graphics.Typeface): Float = glyphRatio(face, "H", 0.711f)
    private fun xRatio(face: android.graphics.Typeface): Float = glyphRatio(face, "x", 0.528f)

    private fun glyphRatio(face: android.graphics.Typeface, s: String, fallback: Float): Float {
        ratioPaint.typeface = face
        ratioPaint.textSize = 1000f
        ratioPaint.getTextBounds(s, 0, 1, textBounds)
        val r = textBounds.height() / 1000f
        return if (r in 0.3f..0.95f) r else fallback
    }

    private fun computeSlotLabels() {
        hintPaint.typeface = theme.keyLabelMediumFace
        hintPaint.textSize = text.hintSize
        labelPaint.typeface = theme.keyLabelFace
        labelPaint.textSize = text.letterSize
        labelInkDx = Array(slots.size) { r -> FloatArray(slots[r].size) }
        upperInkDx = Array(slots.size) { r -> FloatArray(slots[r].size) }
        ratioPaint.typeface = theme.keyLabelFace
        ratioPaint.textSize = 1000f
        ratioPaint.letterSpacing = 0f
        val inkScale = text.letterSize / 1000f
        val hintScale = text.hintSize / 1000f
        for (row in slots) for (slot in row) {
            val key = slot.key
            val base = key.label ?: key.text
            slot.label = base
            slot.upper = if (key.type == KeyType.CHAR && layout.name == "letters" && base != "ß") base.uppercase(locale) else base
            slot.lowercaseLetter = base.length == 1 && base[0].isLowerCase()
            slot.upperLetter = base.length == 1 && slot.upper.length == 1 && slot.upper[0].isUpperCase()
            if (key.type == KeyType.CHAR) {
                val fitted = theme.keyLabelsFitted
                labelInkDx[slot.row][slot.col] = inkCentreDx(slot.label) * inkScale +
                    KeyLabels.glyphShiftDx(slot.label, layout.name, layout.padStyle, fitted) * text.glyphUnit
                upperInkDx[slot.row][slot.col] = inkCentreDx(slot.upper) * inkScale +
                    KeyLabels.glyphShiftDx(slot.upper, layout.name, layout.padStyle, fitted) * text.glyphUnit
            }
            slot.hintDx = key.hint?.let { hint ->
                // Right-align the glyph's ink, not its advance, 6.5 reference px inside the face (less
                // Gboard's own offsets), measured at 1000 px: whole-pixel bounds at hint size were a pixel off.
                ratioPaint.typeface = theme.keyLabelMediumFace
                ratioPaint.getTextBounds(hint, 0, hint.length, textBounds)
                val flush = (ratioPaint.measureText(hint) - textBounds.right) * hintScale
                ratioPaint.typeface = theme.keyLabelFace
                flush + KeyLabels.hintDx(hint) * text.glyphUnit
            } ?: 0f
        }
    }

    private fun isBottomPunctuation(slot: Slot): Boolean =
        !layout.padStyle && slot.row == slots.lastIndex && slot.key.type == KeyType.CHAR

    private fun isPill(slot: Slot): Boolean = when {
        layout.padStyle -> true
        slot.key.type == KeyType.ENTER -> true
        slot.key.type == KeyType.TO_SYMBOLS || slot.key.type == KeyType.TO_LETTERS -> slot.row == slots.lastIndex
        else -> false
    }

    /** Which of the theme's fills [slot]'s face takes. */
    private fun roleOf(slot: Slot): KeyRole =
        KeyRole.of(slot.key.type, layout.padStyle, bottomRow = slot.row == slots.lastIndex, lastColumn = slot.lastCol)

    /** Gboard hides a pressed key's face under its preview bubble and fades its label. */
    private fun hidesUnderPreview(slot: Slot): Boolean =
        overlay != null && slot.key.type == KeyType.CHAR && !layout.padStyle

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.background)
        val now = SystemClock.uptimeMillis()
        var animating = false
        for (row in slots) {
            for (slot in row) {
                if (drawKey(canvas, slot, now)) animating = true
            }
        }
        if (animating) postInvalidateOnAnimation()
    }

    /** 1 while pressed; after release see [PreviewTiming.pressAmount]; -1 when idle. */
    private fun pressAmount(slot: Slot, now: Long): Float {
        val amount = PreviewTiming.pressAmount(slot.pressed, slot.releasedAt, now, hidesUnderPreview(slot))
        if (amount < 0f) slot.releasedAt = 0L
        return amount
    }

    private fun drawKey(canvas: Canvas, slot: Slot, now: Long): Boolean {
        val key = slot.key
        val face = slot.face
        val role = roleOf(slot)
        // Every key but a letter-coloured one is a function key; Enter, ?123 / ABC and pad Delete pick their own colours below.
        val special = role != KeyRole.KEY
        val mode = role == KeyRole.MODE
        val padDelete = role == KeyRole.PAD_DELETE
        val radius = if (isPill(slot)) face.height() / 2f else theme.radius
        val press = pressAmount(slot, now)
        val action = if (key.type == KeyType.ENTER) actionEnter else null
        val restColor = when {
            action != null -> action.fill
            key.type == KeyType.ENTER -> theme.enterKey
            mode -> theme.modeKey
            padDelete -> theme.padDeleteKey
            special -> theme.specialKey
            else -> theme.key
        }
        // Every glyph is drawn at full strength, also while the space bar is a cursor trackpad (Gboard).
        val underPreview = press > 0f && hidesUnderPreview(slot)
        val labelAlpha = PreviewTiming.labelAlpha(press, underPreview)
        if (underPreview) {
            // The preview bubble shows the letter; the key underneath is just a faint label.
            keyPaint.color = restColor
            keyPaint.alpha = ((1f - press) * 255f).toInt()
            if (keyPaint.alpha > 0) canvas.drawRoundRect(face, radius, radius, keyPaint)
            keyPaint.alpha = 255
        } else {
            val pressColor = when {
                action != null -> ColorUtils.blendARGB(action.fill, action.ink, 0.16f)
                key.type == KeyType.ENTER -> theme.pressedEnterKey
                mode -> theme.pressedModeKey
                padDelete -> theme.pressedPadDeleteKey
                special -> theme.pressedSpecialKey
                else -> theme.pressedKey
            }
            keyPaint.color = if (press > 0f) ColorUtils.blendARGB(restColor, pressColor, press) else restColor
            canvas.drawRoundRect(face, radius, radius, keyPaint)
        }

        val cx = face.centerX()
        val cy = face.centerY()
        val unit = text.glyphUnit
        val onSpecial = theme.onSpecialKey

        when (key.type) {
            KeyType.CHAR -> drawCharKey(canvas, slot, special, cx, cy, labelAlpha)
            KeyType.SHIFT -> {
                val glyph = when (shift) {
                    ShiftState.OFF -> KeyGlyphs.Glyph.SHIFT
                    ShiftState.ON -> KeyGlyphs.Glyph.SHIFT_ON
                    ShiftState.LOCKED -> KeyGlyphs.Glyph.SHIFT_LOCKED
                }
                KeyGlyphs.draw(canvas, glyph, cx, cy, unit, onSpecial, iconPaint)
            }
            // The path is already Gboard's: its point reaches further left than its body to the right.
            KeyType.DELETE -> KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.DELETE, cx, cy, unit, if (padDelete) theme.onPadDeleteKey else onSpecial, iconPaint)
            KeyType.EMOJI -> KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.EMOJI, cx, cy - 0.5f * unit, unit, theme.ink, iconPaint)
            KeyType.LANGUAGE -> KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.GLOBE, cx, cy, unit, theme.ink, iconPaint)
            KeyType.TO_NUMBERS -> {
                // Gboard's medium digits, spaced apart, fitted line by line ([KeyLabels.NUM_KEY_TOP]).
                labelPaint.color = theme.ink
                labelPaint.typeface = theme.keyLabelMediumFace
                drawFitted(canvas, NUM_KEY_TOP, text.numKeyTop, cx, cy)
                drawFitted(canvas, NUM_KEY_BOTTOM, text.numKeyBottom, cx, cy)
            }
            KeyType.ENTER -> {
                val glyph = when (enterLook) {
                    EnterLook.NEWLINE -> KeyGlyphs.Glyph.ENTER
                    EnterLook.SEARCH -> KeyGlyphs.Glyph.SEARCH
                    EnterLook.SEND -> KeyGlyphs.Glyph.SEND
                    EnterLook.NEXT, EnterLook.GO, EnterLook.PREVIOUS -> KeyGlyphs.Glyph.NEXT
                    EnterLook.DONE -> KeyGlyphs.Glyph.DONE
                }
                // Previous is the Next arrow pointing back.
                val mirror = enterLook == EnterLook.PREVIOUS
                if (mirror) {
                    canvas.save()
                    canvas.scale(-1f, 1f, cx, cy)
                }
                KeyGlyphs.draw(canvas, glyph, cx, cy, unit, action?.ink ?: theme.onEnterKey, iconPaint)
                if (mirror) canvas.restore()
            }
            KeyType.SPACE -> when {
                layout.padStyle -> KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.SPACE, cx, cy, unit, onSpecial, iconPaint)
                spaceLabel.isNotEmpty() && face.width() > theme.dp(90f) -> {
                    labelPaint.color = theme.muted
                    labelPaint.typeface = theme.keyFace
                    labelPaint.textSize = text.spaceSize
                    drawCentered(canvas, spaceLabel, cx, cy, labelPaint)
                }
            }
            else -> {
                // ?123, ABC, =\<, *# and the pad's 123: medium-weight caps centred on the key, at the size
                // and spacing of Gboard's ink where it was measured ([labelFits]).
                labelPaint.color = when {
                    mode -> theme.onModeKey
                    layout.padStyle && !special -> theme.ink
                    else -> onSpecial
                }
                // The phone pad's "* #" key uses regular symbols at near-digit size.
                labelPaint.typeface = if (layout.padStyle && key.type == KeyType.TO_MORE_SYMBOLS) theme.keyLabelFace else theme.keyLabelMediumFace
                val fit = labelFitOf(slot)
                if (fit != null) {
                    drawFitted(canvas, slot.label, fit, cx, cy)
                } else {
                    labelPaint.textSize = text.modSize
                    canvas.drawText(slot.label, cx, cy + text.modCap / 2f - unit, labelPaint)
                }
            }
        }
        labelPaint.alpha = 255
        return press >= 0f && !slot.pressed
    }

    /**
     * Character keys sit on a shared baseline like Gboard's: lowercase letters centre their x-height on
     * the key, everything else (capitals, digits, symbols, punctuation) centres the cap height, so
     * commas, periods and underscores land where the font puts them rather than in the middle.
     */
    /** A [VectorDigits] digit centred at ([x], [cy]), scaled with the label's cap height like the text it replaces. */
    private fun drawVectorDigit(canvas: Canvas, digit: KeyGlyphs.Glyph, x: Float, cy: Float) {
        val unit = text.letterCap / if (layout.padStyle) VectorDigits.PAD_CAP else VectorDigits.SYMBOLS_CAP
        KeyGlyphs.draw(canvas, digit, x, cy, unit, labelPaint.color, iconPaint, KeyLabels.textGlyphWeight(digit, theme.dark))
    }

    private fun drawCharKey(canvas: Canvas, slot: Slot, special: Boolean, cx: Float, cy: Float, alpha: Int) {
        val key = slot.key
        val shifted = shift != ShiftState.OFF
        val label = if (shifted) slot.upper else slot.label
        labelPaint.color = if (special) theme.onSpecialKey else theme.ink
        labelPaint.alpha = alpha
        labelPaint.typeface = theme.keyLabelFace
        val unit = text.glyphUnit
        if (label.length > 1) {
            // Multi-character faces ("Pause", "Wait") use the small caption size.
            labelPaint.textSize = text.subSize
            canvas.drawText(label, cx, cy + text.subCap / 2f, labelPaint)
            return
        }
        if (isBottomPunctuation(slot)) {
            drawBottomSymbol(canvas, label, cx, cy, unit)
            return
        }
        if (label == "_" && !layout.padStyle) {
            // The key font's underscore is heavier and 4 px higher than Gboard's.
            KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.UNDERSCORE, cx, cy, unit, labelPaint.color, iconPaint, KeyLabels.textGlyphWeight(KeyGlyphs.Glyph.UNDERSCORE, theme.dark))
            return
        }
        if (layout.padStyle && label == "–") {
            // The font's dash is a pixel wider and sits higher than Gboard's.
            KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.PAD_DASH, cx, cy, unit, labelPaint.color, iconPaint, KeyLabels.textGlyphWeight(KeyGlyphs.Glyph.PAD_DASH, theme.dark))
            return
        }
        if (layout.padStyle && label == ",") {
            // Gboard's pad comma is a slanted wedge, not the font's curled comma.
            KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.PAD_COMMA, cx, cy, unit, labelPaint.color, iconPaint, KeyLabels.textGlyphWeight(KeyGlyphs.Glyph.PAD_COMMA, theme.dark))
            return
        }
        if (label == "✓") {
            // The fallback font's check is a heavy brush mark; Gboard's is a thin stroke.
            KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.CHECK, cx, cy, unit, labelPaint.color, iconPaint, KeyLabels.textGlyphWeight(KeyGlyphs.Glyph.CHECK, theme.dark))
            return
        }
        if (label == ";" && KeyLabels.vectorSemicolon(layout.padStyle, theme.keyLabelsFitted)) {
            // The key font's semicolon curls its tail; Gboard's is a straight wedge under a round dot.
            KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.SEMICOLON, cx, cy, unit, labelPaint.color, iconPaint, KeyLabels.textGlyphWeight(KeyGlyphs.Glyph.SEMICOLON, theme.dark))
            return
        }
        if (label == "π") {
            // Not in the key font; a vector keeps it Gboard's width whatever the system fallback is.
            KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.PI, cx, cy, unit, labelPaint.color, iconPaint, KeyLabels.textGlyphWeight(KeyGlyphs.Glyph.PI, theme.dark))
            return
        }
        if (label == "∆") {
            // Not in the key font either; the fallback face's is 8 px wider than Gboard's.
            KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.DELTA, cx, cy, unit, labelPaint.color, iconPaint, KeyLabels.textGlyphWeight(KeyGlyphs.Glyph.DELTA, theme.dark))
            return
        }
        // Digits in the (shorter) number row are drawn smaller, in proportion to the row.
        val scale = if (layout.hasNumberRow && slot.row == 0) KeyboardGeometry.NUMBER_ROW_WEIGHT else 1f
        labelPaint.textSize = text.letterSize * scale
        val lower = if (shifted) !slot.upperLetter && slot.lowercaseLetter else slot.lowercaseLetter
        val baseline = when {
            lower -> cy + (text.letterX / 2f + unit) * scale
            layout.padStyle -> cy + text.letterCap / 2f * scale
            else -> cy + (text.letterCap / 2f + KeyLabels.CAP_DY * unit) * scale
        }
        val sub = key.sub
        val inkDx = inkDxOf(slot, shifted) * scale
        if (label == "©") {
            // Small and raised like ® and ™ (the font's © is full size).
            labelPaint.textSize = text.letterSize * text.copyrightScale
            canvas.drawText(label, cx, cy + KeyLabels.copyrightBaseline(text.letterCap, text.letterSize, text.copyrightRise), labelPaint)
        } else if (sub == null) {
            val digit = VectorDigits.glyphFor(label, layout.name, layout.padStyle, theme.keyLabelsFitted)
            if (digit != null) {
                drawVectorDigit(canvas, digit, cx, cy)
            } else {
                val dy = if (lower || layout.padStyle) 0f else KeyLabels.glyphShiftDy(label, layout.name, theme.keyLabelsFitted) * unit * scale
                canvas.drawText(label, cx + inkDx, baseline + dy, labelPaint)
            }
        } else {
            // Phone pad: digit left of centre ("1" too), its letters right of it in the hint colour (the
            // larger + in the digit's colour).
            val digit = VectorDigits.glyphFor(label, layout.name, layout.padStyle, theme.keyLabelsFitted)
            if (digit != null) {
                drawVectorDigit(canvas, digit, KeyLabels.padDigitX(cx, label, unit), cy)
            } else {
                canvas.drawText(label, KeyLabels.padDigitX(cx, label, unit) + inkDx, baseline, labelPaint)
            }
            if (sub == "+") {
                labelPaint.textSize = text.plusSize
                canvas.drawText(sub, KeyLabels.padCaptionX(cx, unit), cy + text.plusBaselineDy, labelPaint)
            } else if (sub.isNotEmpty()) {
                labelPaint.color = theme.hintInk
                labelPaint.alpha = alpha
                labelPaint.textSize = text.captionSize
                labelPaint.letterSpacing = KeyLabels.PAD_CAPTION_SPACING
                canvas.drawText(sub, KeyLabels.padCaptionX(cx, unit), cy + text.captionCap / 2f + KeyLabels.PAD_CAPTION_DY * unit, labelPaint)
                labelPaint.letterSpacing = 0f
            }
        }
        key.hint?.let { hint ->
            hintPaint.color = theme.hintInk
            hintPaint.alpha = alpha
            hintPaint.typeface = theme.keyLabelMediumFace
            hintPaint.textSize = text.hintSize
            canvas.drawText(hint, slot.face.right - 6.5f * unit + slot.hintDx, slot.face.top + 11f * unit + text.hintCap, hintPaint)
        }
    }

    /**
     * Gboard draws the bottom row's punctuation smaller and lower than a letter: "," and "." as their
     * own small shapes, "@ / < >" at [KeyLabels.BOTTOM_SYMBOL_SCALE]. [labelPaint] carries the colour.
     */
    private fun drawBottomSymbol(canvas: Canvas, label: String, cx: Float, cy: Float, unit: Float) {
        when (label) {
            "," -> KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.COMMA, cx, cy, unit, labelPaint.color, iconPaint, KeyLabels.textGlyphWeight(KeyGlyphs.Glyph.COMMA, theme.dark))
            "." -> KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.PERIOD, cx, cy, unit, labelPaint.color, iconPaint)
            else -> {
                val s = KeyLabels.bottomSymbolScale(label)
                labelPaint.textSize = text.letterSize * s
                val dy = if (label == "<" || label == ">") KeyLabels.ANGLE_BRACKET_DY * unit else 0f
                canvas.drawText(label, cx + KeyLabels.BOTTOM_SYMBOL_DX * unit, cy + text.letterCap / 2f * s + dy, labelPaint)
            }
        }
    }

    private fun drawCentered(canvas: Canvas, text: String, cx: Float, cy: Float, paint: Paint) {
        val fm = paint.fontMetrics
        canvas.drawText(text, cx, cy - (fm.ascent + fm.descent) / 2f, paint)
    }

    /**
     * Shows the key's preview bubble. Gboard draws the glyph 1.167x the key label on the same
     * baseline rule, 7 reference px lower in the bubble than that rule puts it ("e" of x-height 44
     * from 14.5 px above the bubble centre), with three dots under it when the key has long-press
     * choices. A lower-case letter without choices (no dots) and with a descender is centred by its
     * ink instead ([OverlayStyle.previewBaseline]), so "g" sits as high as "h" does. Numpads show none.
     */
    private fun showPreviewFor(pointerId: Int, slot: Slot) {
        val o = overlay ?: return
        if (layout.padStyle) return
        val shifted = shift != ShiftState.OFF
        val lower = if (shifted) !slot.upperLetter && slot.lowercaseLetter else slot.lowercaseLetter
        val label = display(slot.key.text)
        val copyright = label == "©"
        val size = when {
            label.length > 1 -> text.subSize
            copyright -> text.letterSize * text.copyrightScale
            else -> text.letterSize
        } * PREVIEW_SCALE
        val baseline = when {
            label.length > 1 -> text.subCap / 2f
            // The key's small raised ©, scaled up like every preview glyph.
            copyright -> KeyLabels.copyrightBaseline(text.letterCap, text.letterSize, text.copyrightRise)
            lower -> text.letterX / 2f
            else -> text.letterCap / 2f
        } * PREVIEW_SCALE + PREVIEW_GLYPH_DY * text.glyphUnit
        val dots = slot.key.popup.isNotEmpty()
        // Measured on lower-case letters only (preview_g, rec_typing); capitals keep the shared rule,
        // and the overlay ink-centres only a glyph with a descender.
        val centreInk = !dots && lower && label.length == 1 && label[0].isLetter()
        // Sideways, every one-glyph preview is centred by its ink, like its key label (same face, the
        // label's offset scaled to the preview size); a label the key does not draw itself gets none.
        val labelInkDx = when {
            label.length != 1 -> 0f
            shifted && label == slot.upper -> inkDxOf(slot, upper = true)
            !shifted && label == slot.label -> inkDxOf(slot, upper = false)
            else -> 0f
        }
        val dx = OverlayStyle.previewGlyphDx(labelInkDx, PREVIEW_SCALE)
        val keyId = slot.row * PREVIEW_KEY_ROW_STRIDE + slot.col
        o.showPreview(pointerId, faceInOverlay(slot), label, KeyOverlay.PreviewStyle(size, baseline, dots, centreInk, dx), keyId)
    }

    /** A character as typed now: upper case while Shift is on, preserving ß in popups cleanly. */
    fun display(text: String): String = when {
        shift == ShiftState.OFF || layout.name != "letters" -> text
        text == "ß" -> "ß"
        else -> text.uppercase(locale)
    }

    // endregion

    // region touch

    /** Long-press delay for accents and the globe; Gboard's default is 300 ms (a future setting). */
    var longPressDelayMs: Long
        get() = touchConfig.longPressMs
        set(value) {
            touchConfig.longPressMs = value.coerceIn(100L, 1_000L)
        }

    /**
     * Whether holding space may open the language card (the service answers: 2+ languages, as on Gboard).
     * Asked on every touch-down, so it always reflects the current languages and panels.
     */
    var spaceLongPressAvailable: () -> Boolean = { false }

    private val touchConfig = TouchConfig(theme.density)

    /** Hit-testing and geometry for the touch machine, over the drawn [slots]. */
    private val board = object : KeyBoard<Slot> {
        override fun slotAt(x: Float, y: Float): Slot? = this@KeyboardView.slotAt(x, y)
        override fun keyOf(slot: Slot): Key = slot.key
        override fun faceDistanceSq(slot: Slot, x: Float, y: Float): Float {
            val f = slot.face
            val dx = max(0f, max(f.left - x, x - f.right))
            val dy = max(0f, max(f.top - y, y - f.bottom))
            return dx * dx + dy * dy
        }
        override fun faceCenterX(slot: Slot): Float = slot.face.centerX()
        override fun faceTop(slot: Slot): Float = slot.face.top
        override val boardWidth: Float get() = width.toFloat()
        // The overlay also covers the strip, so long-press panels may rise above the keys up to its top.
        override val popupMinTop: Float get() = -overlayDy()
        override val shiftState: ShiftState get() = shift
    }

    /** Turns the touch machine's decisions into listener calls, previews and haptics. */
    private val output = object : TouchOutput<Slot> {
        override fun press(slot: Slot, down: Boolean) = this@KeyboardView.press(slot, down)
        override fun showPreview(pointer: Int, slot: Slot) = showPreviewFor(pointer, slot)
        override fun hidePreview(pointer: Int, linger: Boolean) {
            overlay?.hidePreview(pointer, linger)
        }
        override fun keyDownFeedback(kind: KeyFeedback) = listener.onKeyFeedback(kind)
        override fun haptic(kind: TouchHaptic) = tickHaptic(
            if (kind == TouchHaptic.LONG_PRESS) HapticFeedbackConstants.LONG_PRESS else HapticFeedbackConstants.CLOCK_TICK,
        )
        override fun commitKey(slot: Slot) {
            listener.onText(display(slot.key.text))
            listener.onKeyReleaseFeedback()
        }
        override fun commitChoice(text: String) = Choice.route(text, onShortcut = { listener.onShortcut(it) }) {
            listener.onText(display(it))
            listener.onKeyReleaseFeedback()
        }
        override fun delete(repeat: Int) = listener.onDelete(repeat)
        override fun deleteRepeatFeedback() {
            // Like LatinIME: no buzz when a held Delete has nothing left to remove.
            if (listener.canDeleteBeforeCursor()) listener.onKeyFeedback(KeyFeedback.DELETE)
        }
        override fun deleteSwipe(words: Int) = listener.onDeleteSwipeUpdate(words)
        override fun deleteSwipeEnd(commit: Boolean) = listener.onDeleteSwipeCommit(commit)
        override fun deleteRelease() = listener.onDeleteRelease()
        override fun space() = listener.onSpace()
        override fun enter() = listener.onEnter()
        override fun shift(state: ShiftState, held: Boolean) = listener.onShift(state, held)
        override fun switchKey(type: KeyType) = listener.onSwitch(type)
        override fun symbolChordEnd() = listener.onSymbolChordEnd()
        override fun spaceLongPress() = listener.onSpaceLongPress()
        override fun spaceLongPressCancelled() = listener.onSpaceLongPressCancelled()
        override fun trackpad(active: Boolean) {
            // Gboard keeps every key label at full strength during the cursor drag (only space shows
            // pressed), so nothing is dimmed here.
            if (active) {
                listener.onCursorDragStart()
            } else {
                flushCursor()
                listener.onCursorDragEnd()
            }
        }
        override fun cursor(steps: Int) {
            // Batched per touch event: one selection update however many samples the event carried.
            pendingCursor += steps
        }
        override fun showMoreKeys(pointer: Int, slot: Slot, items: List<String>, panel: MoreKeysPanel) {
            overlay?.showChoices(panel, overlayDx(), overlayDy(), items.map(::display))
        }
        override fun selectMoreKey(index: Int) {
            overlay?.selectChoice(index)
        }
        override fun hideMoreKeys() {
            overlay?.hideChoices()
        }
        override fun closeMoreKeysAfterChoice() {
            overlay?.hideChoices(linger = true)
        }
    }

    private val machine = KeyTouchMachine(board, output, touchConfig)

    /** A finger holds ?123 (a chord): typing on the symbols page must not switch back meanwhile. */
    val isSymbolKeyHeld: Boolean get() = machine.isSymbolKeyHeld

    /** True while the machine runs; a layout swap requested meanwhile cancels touches only after it returns. */
    private var dispatching = false
    private var pendingReset = RESET_NONE
    private var pendingCursor = 0
    private var scheduledAt = KeyTouchMachine.NO_DEADLINE
    private val timerTick = Runnable {
        scheduledAt = KeyTouchMachine.NO_DEADLINE
        dispatching = true
        try {
            machine.onTimer(SystemClock.uptimeMillis())
        } finally {
            dispatching = false
        }
        afterDispatch()
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        dispatching = true
        try {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    // Every sample of this gesture (all its fingers) as it comes, not batched to the next
                    // vsync: a slide, trackpad drag or glide never runs a frame behind the finger. The
                    // framework honours this on ACTION_DOWN only, for the whole gesture.
                    requestUnbufferedDispatch(event)
                    // A new gesture: any pointer still tracked lost its UP.
                    glide.cancel()
                    if (machine.pointerCount > 0) machine.cancelAll()
                    pointerDown(event, 0)
                }
                MotionEvent.ACTION_POINTER_DOWN -> {
                    // Glide: another finger never interrupts a glide in progress (the machine never sees it).
                    if (!glide.isGliding) pointerDown(event, event.actionIndex)
                }
                MotionEvent.ACTION_MOVE -> {
                    // Replay historical samples too (should the system still batch some), so fast flicks
                    // on the trackpad and slides lose no travel.
                    val history = event.historySize
                    for (i in 0 until event.pointerCount) {
                        val id = event.getPointerId(i)
                        // Glide: once a touch glides, its moves (history included) are the glide's.
                        if (glide.move(event, i, blocked = machine.blocksGlide(id))) continue
                        for (h in 0 until history) {
                            machine.move(id, event.getHistoricalX(i, h), event.getHistoricalY(i, h), event.getHistoricalEventTime(h))
                        }
                        machine.move(id, event.getX(i), event.getY(i), event.eventTime)
                    }
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP -> {
                    val i = event.actionIndex
                    val id = event.getPointerId(i)
                    // Android 13+ marks palm and accidental touches as cancelled: they type nothing.
                    if (Build.VERSION.SDK_INT >= 33 && event.flags and MotionEvent.FLAG_CANCELED != 0) {
                        glide.cancelPointer(id)
                        machine.cancel(id)
                    } else {
                        pointerUp(id, event.getX(i), event.getY(i), event.eventTime)
                    }
                }
                MotionEvent.ACTION_CANCEL -> {
                    glide.cancel()
                    machine.cancelAll()
                }
            }
        } finally {
            dispatching = false
        }
        afterDispatch()
        return true
    }

    private fun pointerDown(event: MotionEvent, i: Int) {
        val id = event.getPointerId(i)
        val x = event.getX(i)
        val y = event.getY(i)
        touchConfig.spaceLongPressEnabled = spaceLongPressAvailable()
        machine.down(id, x, y, event.eventTime)
        // Glide: a letter touch may become a glide (never while a long-press panel owns the keyboard).
        val letter = !machine.blocksGlide(id) && slotAt(x, y)?.let { isGlideLetter(it.key) } == true
        glide.down(id, x, y, event.eventTime, letter)
    }

    private fun pointerUp(id: Int, x: Float, y: Float, time: Long) {
        // Glide: older fingers type before the glided word; a glide that typed its word lifts without
        // typing its key, one that typed nothing was handed back (onGlideReverted) and lifts as a key.
        if (glide.isGlidingPointer(id)) machine.flushOlderThanGlide(id, time)
        if (glide.up(id, x, y, time)) machine.glideTyped(id) else machine.up(id, x, y, time)
    }

    private fun afterDispatch() {
        flushCursor()
        val reset = pendingReset
        if (reset != RESET_NONE) {
            pendingReset = RESET_NONE
            resetTouches(keepLingeringPreviews = reset == RESET_TOUCHES)
        }
        reschedule()
    }

    private fun flushCursor() {
        val steps = pendingCursor
        if (steps == 0) return
        pendingCursor = 0
        tickHaptic(HapticFeedbackConstants.CLOCK_TICK)
        listener.onCursor(steps)
    }

    /** Keeps exactly one timer posted, at the machine's earliest long-press or repeat deadline. */
    private fun reschedule() {
        val at = machine.nextDeadline()
        if (at == scheduledAt) return
        handler.removeCallbacks(timerTick)
        scheduledAt = at
        if (at != KeyTouchMachine.NO_DEADLINE) handler.postAtTime(timerTick, at)
    }

    private fun slotAt(x: Float, y: Float): Slot? {
        if (slots.isEmpty()) return null
        val row = slots.firstOrNull { r -> y < r.first().hit.bottom } ?: slots.last()
        return row.firstOrNull { x < it.hit.right } ?: row.last()
    }

    /** Ends every touch without typing and removes previews and popups at once (keyboard hidden or detached). */
    fun cancelAll() {
        if (dispatching) {
            pendingReset = RESET_ALL
            return
        }
        resetTouches(keepLingeringPreviews = false)
    }

    /** A new layout replaced the keys under the fingers: end the touches, but let released previews fade out. */
    private fun cancelTouchesForNewLayout() {
        if (dispatching) {
            if (pendingReset == RESET_NONE) pendingReset = RESET_TOUCHES
            return
        }
        resetTouches(keepLingeringPreviews = true)
    }

    private fun resetTouches(keepLingeringPreviews: Boolean) {
        glide.cancel()
        dispatching = true
        try {
            machine.cancelAll()
        } finally {
            dispatching = false
        }
        // The machine is empty now, so a layout swap it triggered while cancelling has nothing left to cancel.
        pendingReset = RESET_NONE
        pendingCursor = 0
        for (row in slots) for (slot in row) {
            slot.pressed = false
            slot.releasedAt = 0L
        }
        if (keepLingeringPreviews) overlay?.hideChoices() else overlay?.clearAll()
        handler.removeCallbacks(timerTick)
        scheduledAt = KeyTouchMachine.NO_DEADLINE
        invalidate()
    }

    override fun onDetachedFromWindow() {
        cancelAll()
        super.onDetachedFromWindow()
    }

    private fun press(slot: Slot, down: Boolean) {
        if (down) {
            slot.releasedAt = 0L
            slot.pressed = true
        } else if (slot.pressed) {
            slot.pressed = false
            slot.releasedAt = SystemClock.uptimeMillis()
        }
        postInvalidateOnAnimation()
    }

    // region glide

    /** Glides start only on letters of the letters layout (never on Shift, ?123, space, delete, or , .). */
    private fun isGlideLetter(key: Key): Boolean =
        key.type == KeyType.CHAR && layout.name == "letters" && key.text.length == 1 && key.text[0].isLetter()

    private fun buildGlideKeyboard(): GlideKeyboard? {
        if (layout.name != "letters") return null
        val builder = GlideKeyboard.Builder()
        var pitch = 0f
        // Row pitch: from one letter row's key centres to the next's (the decoder counts rows in it).
        var rowPitch = 0f
        var firstRowY = Float.NaN
        var rowHeight = 0f
        for (row in slots) {
            var prev: Slot? = null
            for (slot in row) {
                if (!isGlideLetter(slot.key)) {
                    prev = null
                    continue
                }
                builder.add(slot.key.text[0], slot.face.centerX(), slot.face.centerY())
                if (prev != null && pitch == 0f) pitch = slot.face.centerX() - prev.face.centerX()
                if (rowHeight == 0f) rowHeight = slot.hit.height()
                val y = slot.face.centerY()
                if (firstRowY.isNaN()) firstRowY = y else if (rowPitch == 0f && y > firstRowY) rowPitch = y - firstRowY
                prev = slot
            }
        }
        return builder.build(pitch, if (rowPitch > 0f) rowPitch else rowHeight)
    }

    private inner class GlideHost : GlideInput.Host {
        override fun glideKeyboard(): GlideKeyboard? = glideKeys ?: buildGlideKeyboard()?.also { glideKeys = it }

        override fun onGlideStarted(pointerId: Int) {
            // The key lets go silently: Gboard gives no haptic, sound or preview while gliding, and the
            // machine's rollover and chord releases no longer type the key under the glide.
            machine.glideStarted(pointerId)
        }

        override fun onGlideReverted(pointerId: Int, x: Float, y: Float, retarget: Boolean) {
            machine.glideReverted(pointerId, if (retarget) slotAt(x, y)?.takeIf { isGlideLetter(it.key) } else null)
        }

        override fun glideTrail(offset: FloatArray): GlideTrail? {
            val o = overlay ?: return null
            offset[0] = overlayDx()
            offset[1] = overlayDy()
            return o.glideTrail
        }

        override fun invalidateTrail() {
            overlay?.postInvalidateOnAnimation()
        }

        override val shift: ShiftState get() = this@KeyboardView.shift
    }

    // endregion

    private val loc = IntArray(2)
    private val overlayLoc = IntArray(2)
    private val overlayRect = RectF()

    private fun overlayDx(): Float {
        val o = overlay ?: return 0f
        getLocationInWindow(loc)
        o.getLocationInWindow(overlayLoc)
        return (loc[0] - overlayLoc[0]).toFloat()
    }

    private fun overlayDy(): Float {
        val o = overlay ?: return 0f
        getLocationInWindow(loc)
        o.getLocationInWindow(overlayLoc)
        return (loc[1] - overlayLoc[1]).toFloat()
    }

    /** [slot]'s face in overlay coordinates, in a reused rect (the overlay copies what it keeps). */
    private fun faceInOverlay(slot: Slot): RectF {
        overlayRect.set(slot.face)
        val o = overlay ?: return overlayRect
        getLocationInWindow(loc)
        o.getLocationInWindow(overlayLoc)
        overlayRect.offset((loc[0] - overlayLoc[0]).toFloat(), (loc[1] - overlayLoc[1]).toFloat())
        return overlayRect
    }

    // endregion

    private companion object {
        const val PREVIEW_SCALE = 1.167f
        /** How much lower than the key's baseline rule Gboard sets a preview glyph, in reference px. */
        const val PREVIEW_GLYPH_DY = 7f
        /** Bubble identity per key: row * stride + column. */
        const val PREVIEW_KEY_ROW_STRIDE = 1_000
        const val NUM_KEY_TOP = "12"
        const val NUM_KEY_BOTTOM = "34"
        const val RESET_NONE = 0
        const val RESET_TOUCHES = 1
        const val RESET_ALL = 2
    }
}

/** Key-area text sizes in view pixels; caps are the measured cap heights the sizes produce. */
private class KeyText {
    var glyphUnit = 1f
    var letterSize = 0f
    var letterCap = 0f
    var letterX = 0f
    var hintSize = 0f
    var hintCap = 0f
    var modSize = 0f
    var modCap = 0f
    var subSize = 0f
    var subCap = 0f
    var captionSize = 0f
    var captionCap = 0f
    var plusSize = 0f
    var plusBaselineDy = 0f
    var copyrightScale = 1f
    /** Baseline shift of © as a fraction of the letter size (negative = up). */
    var copyrightRise = 0f
    var spaceSize = 0f
    /** The 12/34 key's lines ([KeyLabels.NUM_KEY_TOP], [KeyLabels.NUM_KEY_BOTTOM]). */
    var numKeyTop = LabelFit(0f, 0f, 0f, 0f)
    var numKeyBottom = LabelFit(0f, 0f, 0f, 0f)
}

/**
 * Key previews and long-press panels drawn above the keyboard and strip. Previews pop in, stay fully
 * opaque for [PreviewTiming.LINGER_MS] after their own key-up and then go in a single frame, each on
 * its own ([PreviewTiming.Pool]), so fast typing shows two or three solid bubbles at once, the newest
 * on top, as Gboard does. While a long-press panel is open nothing behind it is dimmed
 * ([OverlayStyle.DIM_BEHIND]); the panel itself is Gboard's: the key colour, a soft two-layer shadow,
 * rounded ends and a round selection in the Enter key's colours, popping in from its bottom centre
 * ([MoreKeysStyle]) and, once a choice is typed, staying a moment while the strip updates
 * ([OverlayStyle.CLOSE_LINGER_MS]); a panel left without typing closes at once.
 */
@SuppressLint("ViewConstructor")
class KeyOverlay(context: Context, private val theme: KeyboardTheme) : View(context) {
    /**
     * How a key preview draws its glyph: text size, baseline below the bubble centre and more-keys
     * dots; with [centreInk] a glyph with a descender gets a baseline that centres its own ink instead
     * ([OverlayStyle.previewBaseline]). [dx] moves it right of the bubble centre so its ink is centred
     * there ([OverlayStyle.previewGlyphDx]).
     */
    class PreviewStyle(val textSize: Float, val baseline: Float, val dots: Boolean, val centreInk: Boolean = false, val dx: Float = 0f)

    /** What a bubble shows; its timing lives in [pool] at the same index. */
    private class PreviewEntry {
        val rect = RectF()
        var label = ""
        var style: PreviewStyle? = null
        /** The glyph's baseline below the bubble centre, resolved once when the bubble is shown. */
        var baseline = 0f
    }

    /**
     * Top of the keyboard in this view (the overlay also covers [KeyboardFrame]'s headroom band over
     * the app) and the floating card's corner radius. [KeyboardFrame] still reports both; nothing uses
     * them since the overlay no longer dims anything behind a long-press panel ([OverlayStyle.DIM_BEHIND]).
     */
    var scrimTop = 0f
    var scrimRadius = 0f

    /** A small pool of bubbles, held and lingering; nothing is allocated per key. */
    private val pool = PreviewTiming.Pool(MAX_PREVIEWS)
    private val previews = Array(MAX_PREVIEWS) { PreviewEntry() }
    /** Visible bubbles, oldest first, filled per frame by [PreviewTiming.Pool.drawOrder]. */
    private val previewOrder = IntArray(MAX_PREVIEWS)
    private var choicesPanel: MoreKeysPanel? = null
    /**
     * The selection inks for this theme: Gboard's exact roles on its own colour scheme, a legible
     * fallback where another palette's Enter ink would vanish on its panel ([OverlayStyle.choiceInks]).
     */
    private val choiceInks = OverlayStyle.choiceInks(
        panel = theme.key,
        ink = theme.ink,
        circle = theme.enterKey,
        circleInk = theme.onEnterKey,
        gboardScheme = theme.style == KeyboardThemeStyle.DYNAMIC || theme.style == KeyboardThemeStyle.CLEAN,
    )
    /**
     * When the panel's first frame was drawn, for its pop-in ([MoreKeysStyle.popInScale]);
     * [MoreKeysStyle.POP_IN_NOT_DRAWN] until then, so that frame is the pop-in's 0 ms.
     */
    private var choicesShownAt = MoreKeysStyle.POP_IN_NOT_DRAWN
    /** When a typed choice closed the panel, which is drawn until [OverlayStyle.isLingering] ends. */
    private var choicesClosedAt = OverlayStyle.NOT_CLOSING
    private var choicesDx = 0f
    private var choicesDy = 0f
    private var choices: List<String> = emptyList()
    /** Per choice: the comma panel's shortcut it stands for, or null for text (resolved once per panel). */
    private var choiceKinds: Array<ShortcutKind?> = emptyArray()
    private var selected = 0

    /** Panel glyph size and cap height, measured once per panel from the key face. */
    private var choiceTextSize = 0f
    private var choiceCap = 0f

    private val bg = Paint(Paint.ANTI_ALIAS_FLAG)
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val fm = Paint.FontMetrics()
    private val bounds = Rect()
    private val panelRect = RectF()
    private val cellRect = RectF()
    private val layerRect = RectF()
    /** The glide trail, drawn under previews and popups. */
    val glideTrail = GlideTrail(theme)

    init {
        isClickable = false
        isFocusable = false
    }

    override fun onTouchEvent(event: MotionEvent?) = false

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val h = if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.EXACTLY) MeasureSpec.getSize(heightMeasureSpec) else 0
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), h)
    }

    /**
     * Shows Gboard's key preview: a 54 dp circle in the key colour, centred 53.1 dp above the key and
     * free to rise above the keyboard's top edge, shifted sideways only to stay on screen
     * ([OverlayStyle.PREVIEW_RISE_DP]). Bubbles of keys already let go keep lingering; [keyId] (any
     * stable number per key) lets a key pressed again while its bubble lingers take that bubble back
     * instead of stacking a second one.
     */
    fun showPreview(pointerId: Int, key: RectF, label: String, style: PreviewStyle? = null, keyId: Int = PreviewTiming.Pool.NO_KEY) {
        val now = SystemClock.uptimeMillis()
        val m = theme.metrics
        val d = m.glyph(OverlayStyle.PREVIEW_DIAMETER_DP)
        val cx = OverlayStyle.previewCentreX(key.centerX(), d, width.toFloat())
        val cy = key.centerY() - m.glyph(OverlayStyle.PREVIEW_RISE_DP)
        val e = previews[pool.show(pointerId, now, keyId)]
        e.rect.set(cx - d / 2f, cy - d / 2f, cx + d / 2f, cy + d / 2f)
        e.label = label
        e.style = style
        e.baseline = style?.baseline ?: 0f
        if (style != null && style.centreInk) {
            text.typeface = theme.keyLabelFace
            text.textSize = style.textSize
            text.getTextBounds(label, 0, label.length, bounds)
            e.baseline = OverlayStyle.previewBaseline(
                style.baseline, bounds.top.toFloat(), bounds.bottom.toFloat(), style.textSize, m.glyph(OverlayStyle.PREVIEW_INK_DY_DP),
            )
        }
        // Typing on drops a panel still lingering after its choice was typed.
        if (choicesClosedAt != OverlayStyle.NOT_CLOSING) dropChoices()
        invalidate()
    }

    fun hidePreview(pointerId: Int, linger: Boolean = true) {
        if (pool.release(pointerId, SystemClock.uptimeMillis(), linger) >= 0) invalidate()
    }

    /** Shows [panel] (laid out in keyboard coordinates, offset by [dx], [dy] into this view) with the default selected. */
    fun showChoices(panel: MoreKeysPanel, dx: Float, dy: Float, items: List<String>) {
        choicesPanel = panel
        choicesDx = dx
        choicesDy = dy
        choices = items
        choiceKinds = Array(items.size) { Choice.shortcutOf(items[it]) }
        selected = panel.selected
        choicesShownAt = MoreKeysStyle.POP_IN_NOT_DRAWN
        choicesClosedAt = OverlayStyle.NOT_CLOSING
        measureChoiceText()
        invalidate()
    }

    /** Gboard's panel letters: 47 px caps at 1080 px, a little under the key's own 50. */
    private fun measureChoiceText() {
        text.typeface = theme.keyLabelFace
        text.textSize = 1000f
        text.getTextBounds("H", 0, 1, bounds)
        val ratio = (bounds.height() / 1000f).let { if (it in 0.3f..0.95f) it else 0.711f }
        choiceCap = theme.metrics.glyph(MoreKeysStyle.GLYPH_CAP_DP)
        choiceTextSize = choiceCap / ratio
    }

    /** [i] is -1 when nothing is selected. */
    fun selectChoice(i: Int) {
        if (i != selected) {
            selected = i
            invalidate()
        }
    }

    /**
     * Closes the panel: at once, or with [linger] (its choice was just typed) after
     * [OverlayStyle.CLOSE_LINGER_MS], still drawn as it was meanwhile while the strip updates under it.
     */
    fun hideChoices(linger: Boolean = false) {
        if (choicesPanel == null) return
        if (linger && choicesClosedAt == OverlayStyle.NOT_CLOSING) {
            choicesClosedAt = SystemClock.uptimeMillis()
            invalidate()
        } else if (!linger) {
            dropChoices()
            invalidate()
        }
    }

    /** Forgets the panel; callers outside onDraw invalidate. */
    private fun dropChoices() {
        choicesPanel = null
        choicesClosedAt = OverlayStyle.NOT_CLOSING
        choices = emptyList()
        choiceKinds = emptyArray()
    }

    fun clearAll() {
        pool.clear()
        glideTrail.clear()
        hideChoices()
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val now = SystemClock.uptimeMillis()
        var needsNextFrame = glideTrail.draw(canvas, now)
        // Oldest first, so the newest bubble is drawn on top. A lingering bubble keeps frames coming
        // (isAnimating) until the frame in which it is gone.
        val count = pool.drawOrder(now, previewOrder)
        for (k in 0 until count) {
            val i = previewOrder[k]
            if (pool.isAnimating(i, now)) needsNextFrame = true
            drawPreview(canvas, previews[i], (pool.alpha(i, now) * 255f).toInt().coerceIn(0, 255), pool.scale(i, now))
        }
        bg.alpha = 255
        text.alpha = 255

        val panel = choicesPanel
        if (panel != null && choicesClosedAt != OverlayStyle.NOT_CLOSING && !OverlayStyle.isLingering(choicesClosedAt, now)) {
            dropChoices()
        } else if (panel != null) {
            if (drawChoices(canvas, panel, now)) needsNextFrame = true
            // A closing panel keeps frames coming until the one in which it is gone.
            if (choicesClosedAt != OverlayStyle.NOT_CLOSING) needsNextFrame = true
        }
        if (needsNextFrame) postInvalidateOnAnimation()
    }

    private fun drawPreview(canvas: Canvas, e: PreviewEntry, alpha: Int, scale: Float) {
        val r = e.rect
        val m = theme.metrics
        val saved = canvas.save()
        canvas.scale(scale, scale, r.centerX(), r.bottom)
        bg.color = theme.key
        bg.alpha = alpha
        // Gboard's bubble casts two soft shadows: a tight contact shadow and a wider one further down
        // (fitted to its light-theme bubble: 193 right under the edge on a 238 strip, gone by 30 px).
        bg.setShadowLayer(m.glyph(PREVIEW_SHADOW_NEAR_RADIUS_DP), 0f, m.glyph(PREVIEW_SHADOW_NEAR_DY_DP), ((PREVIEW_SHADOW_NEAR_ALPHA * alpha) / 255) shl 24)
        canvas.drawCircle(r.centerX(), r.centerY(), r.width() / 2f, bg)
        bg.setShadowLayer(m.glyph(PREVIEW_SHADOW_FAR_RADIUS_DP), 0f, m.glyph(PREVIEW_SHADOW_FAR_DY_DP), ((PREVIEW_SHADOW_FAR_ALPHA * alpha) / 255) shl 24)
        canvas.drawCircle(r.centerX(), r.centerY(), r.width() / 2f, bg)
        bg.clearShadowLayer()
        text.color = theme.ink
        text.alpha = alpha
        text.typeface = theme.keyLabelFace
        val style = e.style
        if (style != null) {
            text.textSize = style.textSize
            canvas.drawText(e.label, r.centerX() + style.dx, r.centerY() + e.baseline, text)
            if (style.dots) {
                // Three dots under the glyph: this key has long-press choices.
                bg.color = theme.ink
                bg.alpha = alpha
                val dotR = m.glyph(1f)
                val step = m.glyph(OverlayStyle.PREVIEW_DOT_STEP_DP)
                val dy = r.centerY() + m.glyph(OverlayStyle.PREVIEW_DOT_DY_DP)
                for (k in -1..1) canvas.drawCircle(r.centerX() + k * step, dy, dotR, bg)
            }
        } else {
            text.textSize = m.glyph(if (e.label.length > 1) 20f else 28f)
            text.getFontMetrics(fm)
            canvas.drawText(e.label, r.centerX(), r.centerY() - (fm.ascent + fm.descent) / 2f, text)
        }
        canvas.restoreToCount(saved)
    }

    /** Draws the panel at [now]; true while it is still popping in. */
    private fun drawChoices(canvas: Canvas, panel: MoreKeysPanel, now: Long): Boolean {
        // Nothing behind the panel is dimmed (Gboard): only the panel and its shadow are drawn.
        val m = theme.metrics
        val dx = choicesDx
        val dy = choicesDy
        panelRect.set(panel.left + dx, panel.top + dy, panel.right + dx, panel.bottom + dy)
        // Gboard's pop-in: from 40% of its size and translucent to full, about the panel's bottom
        // centre. Only the drawing grows; the cells are hit-tested at full size at once.
        choicesShownAt = MoreKeysStyle.popInStart(choicesShownAt, now)
        val elapsed = now - choicesShownAt
        val popping = elapsed < MoreKeysStyle.POP_IN_MS
        val saved = canvas.save()
        if (popping) {
            val s = MoreKeysStyle.popInScale(elapsed)
            canvas.scale(s, s, panelRect.centerX(), panelRect.bottom)
            // One translucent layer over panel, shadow and glyphs, so the twice-drawn fill (once per
            // shadow layer) and the glyphs fade in together. Only for the few pop-in frames.
            val reach = m.glyph(OverlayStyle.shadowExtentDp())
            layerRect.set(panelRect.left - reach, panelRect.top - reach, panelRect.right + reach, panelRect.bottom + reach)
            canvas.saveLayerAlpha(layerRect, (MoreKeysStyle.popInAlpha(elapsed) * 255f).toInt().coerceIn(0, 255))
        }
        bg.color = theme.key
        val radius = MoreKeysStyle.panelRadius(panelRect.height(), m)
        // Two shadow layers, each drawn with the opaque panel on top of it.
        bg.setShadowLayer(m.glyph(OverlayStyle.SHADOW_AMBIENT_RADIUS_DP), 0f, m.glyph(OverlayStyle.SHADOW_AMBIENT_DY_DP), OverlayStyle.SHADOW_AMBIENT_ALPHA shl 24)
        canvas.drawRoundRect(panelRect, radius, radius, bg)
        bg.setShadowLayer(m.glyph(OverlayStyle.SHADOW_KEY_RADIUS_DP), 0f, m.glyph(OverlayStyle.SHADOW_KEY_DY_DP), OverlayStyle.SHADOW_KEY_ALPHA shl 24)
        canvas.drawRoundRect(panelRect, radius, radius, bg)
        bg.clearShadowLayer()
        text.typeface = theme.keyLabelFace
        val unit = m.glyph(1f / 3f)
        val glyphDy = m.glyph(OverlayStyle.CHOICE_GLYPH_DY_DP)
        val panelScale = MoreKeysStyle.glyphScale(panel.columns > MoreKeysPanel.MAX_AUTO_COLUMNS)
        val count = min(min(choices.size, choiceKinds.size), panel.count)
        val sel = selected
        for (i in 0 until count) {
            cellRect.set(panel.cellLeft(i) + dx, panel.cellTop(i) + dy, panel.cellRight(i) + dx, panel.cellBottom(i) + dy)
            val cx = cellRect.centerX()
            val cy = cellRect.centerY()
            if (i == sel) {
                bg.color = theme.enterKey
                canvas.drawCircle(cx, cy, MoreKeysStyle.highlightDiameter(cellRect.width(), cellRect.height()) / 2f, bg)
            }
            // Gboard's look: the default cell keeps its selected look (enlarged, in the Enter key's
            // ink) without its circle once the finger moves on; the newly selected cell is enlarged
            // in the panel ink on the circle ([OverlayStyle.cellInk], legible in every palette).
            val enlarged = MoreKeysStyle.isEnlarged(i, sel)
            val color = OverlayStyle.cellInk(i, sel, theme.ink, choiceInks)
            val kind = choiceKinds[i]
            if (kind != null) {
                val glyph = when (kind) {
                    ShortcutKind.EMOJI -> KeyGlyphs.Glyph.EMOJI
                    ShortcutKind.ONE_HANDED -> KeyGlyphs.Glyph.ONE_HANDED
                    ShortcutKind.SETTINGS -> KeyGlyphs.Glyph.GEAR
                }
                KeyGlyphs.draw(canvas, glyph, cx, cy, unit, color, iconPaint)
                continue
            }
            val s = choices[i]
            val scale = panelScale * (if (s.length > 2) MoreKeysStyle.TEXT_CHOICE_SCALE else 1f) *
                (if (enlarged) MoreKeysStyle.SELECTED_GLYPH_SCALE else 1f)
            if (enlarged && s == ",") {
                // Enlarged, Gboard's comma is the slanted stroke of its comma key, not the font's round one.
                val u = unit * COMMA_CHOICE_SCALE * scale / MoreKeysStyle.SELECTED_GLYPH_SCALE
                KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.COMMA, cx + COMMA_CHOICE_DX * u, cy + COMMA_CHOICE_DY * u, u, color, iconPaint)
                continue
            }
            text.color = color
            text.textSize = choiceTextSize * scale
            canvas.drawText(s, cx, cy + choiceCap * scale / 2f + glyphDy, text)
        }
        canvas.restoreToCount(saved)
        return popping
    }

    private companion object {
        // Two shadow layers (blur radius, drop, alpha), fitted to Gboard's light-theme bubble.
        const val PREVIEW_SHADOW_NEAR_RADIUS_DP = 0.7f
        const val PREVIEW_SHADOW_NEAR_DY_DP = 1.2f
        const val PREVIEW_SHADOW_NEAR_ALPHA = 20
        const val PREVIEW_SHADOW_FAR_RADIUS_DP = 4f
        const val PREVIEW_SHADOW_FAR_DY_DP = 5f
        const val PREVIEW_SHADOW_FAR_ALPHA = 31
        /** Gboard showed at most four bubbles at once; past that the oldest released one goes. */
        const val MAX_PREVIEWS = 4
        /**
         * The enlarged comma: [KeyGlyphs.Glyph.COMMA] at this size against the key's (Gboard's selected
         * comma in the period panel is 13 x 18 px of ink, its top 14 px below the cell centre), and its
         * offset in its own units.
         */
        const val COMMA_CHOICE_SCALE = 1.535f
        const val COMMA_CHOICE_DX = 0.4f
        const val COMMA_CHOICE_DY = -5f
    }
}
