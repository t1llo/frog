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
import java.util.Locale
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round

enum class ShiftState { OFF, ON, LOCKED }

/** What the Enter key shows; the service picks it from the editor's action. */
enum class EnterLook { NEWLINE, SEARCH, SEND, NEXT, DONE, GO }

/** Sound & haptic category per key, matching Gboard's differentiated feedback. */
enum class KeyFeedback { STANDARD, DELETE, SPACE, ENTER }

/**
 * The key area: draws a pixel-snapped [KeyboardLayout] matching Gboard's Material 3 visual and
 * tactile design: per-pointer lingering key previews, right-anchored 2-row accent popups, 6dp
 * border hysteresis, chorded/slide Shift and ?123 modifiers, selection-based swipe-delete, and
 * spacebar trackpad dimming.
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
        fun onShiftTap()
        fun onShiftDoubleTap()
        fun onShiftHoldStart()
        fun onShiftHoldEnd(typedWhileHeld: Boolean)
        fun onSwitch(type: KeyType)
        fun onSymbolChordEnd()
        fun onCursor(delta: Int)
        fun onSpaceLongPress()
        fun onDeleteRelease()
    }

    /** Draws lingering key previews and 2-row accent popups above the keys and strip. */
    var overlay: KeyOverlay? = null

    var layout: KeyboardLayout = Layouts.letters(FieldKind.TEXT, false)
        set(value) {
            if (field == value) return
            if (!preserveTouchesOnLayoutSwap) cancelAll()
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
     * the corner hint so its glyph (not its advance) sits flush right.
     */
    private class Slot(val key: Key, val hit: RectF, val face: RectF, val row: Int, val col: Int, val lastCol: Boolean) {
        var label: String = ""
        var upper: String = ""
        var lowercaseLetter = false
        var upperLetter = false
        var hintDx = 0f
    }

    private var slots: List<List<Slot>> = emptyList()
    private val pressed = HashSet<Key>()
    private val releaseFade = HashMap<Key, Long>()
    private var preserveTouchesOnLayoutSwap = false
    private var spaceTrackpadActive = false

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
        // Letters set directly (not via the service's config) still become the reference for later pages.
        if (layout.name == "letters") lettersLayout = layout
        if (width == 0) return
        val grid = KeyboardGeometry.layout(layout, width, theme.metrics, referenceWeightsFor(layout))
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
        val regular = theme.keyFace
        val medium = theme.keyMediumFace
        val capR = capRatio(regular)
        val capM = capRatio(medium)
        val pad = layout.padStyle
        // Letters and symbols: 50 px caps on a 121 px face. Pad digits: 65 px caps on 131 px.
        text.letterCap = min(if (pad) 65f * unit else 50f * unit, faceH * if (pad) 0.5f else 0.42f)
        text.letterSize = text.letterCap / capR
        text.letterX = xRatio(regular) * text.letterSize
        text.hintCap = 23f * unit
        text.hintSize = text.hintCap / capR
        text.modCap = 33f * unit
        text.modSize = text.modCap / capM
        text.numKeyCap = 30f * unit
        text.numKeySize = text.numKeyCap / capRatio(theme.keyBoldFace)
        text.subCap = 29f * unit
        text.subSize = text.subCap / capR
        text.padSymCap = 41f * unit
        text.padSymSize = text.padSymCap / capR
        text.spaceSize = m.glyph(13f)
    }

    private val ratioPaint = Paint()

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
        hintPaint.typeface = theme.keyFace
        hintPaint.textSize = text.hintSize
        labelPaint.typeface = theme.keyFace
        labelPaint.textSize = text.subSize
        for (row in slots) for (slot in row) {
            val key = slot.key
            val base = key.label ?: key.text
            slot.label = base
            slot.upper = if (key.type == KeyType.CHAR && layout.name == "letters" && base != "ß") base.uppercase(locale) else base
            slot.lowercaseLetter = base.length == 1 && base[0].isLowerCase()
            slot.upperLetter = base.length == 1 && slot.upper.length == 1 && slot.upper[0].isUpperCase()
            slot.hintDx = key.hint?.let { hint ->
                // Right-align the glyph's ink, not its advance, 6.5 reference px inside the face.
                hintPaint.getTextBounds(hint, 0, hint.length, textBounds)
                hintPaint.measureText(hint) - textBounds.right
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

    private fun isSpecial(slot: Slot): Boolean {
        val type = slot.key.type
        if (layout.padStyle) return slot.lastCol
        return (type != KeyType.CHAR && type != KeyType.SPACE && type != KeyType.EMOJI &&
            type != KeyType.LANGUAGE && type != KeyType.TO_NUMBERS) || isBottomPunctuation(slot)
    }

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

    /** 1 while pressed, falling to 0 over [PRESS_FADE_MS] after release; -1 when idle. */
    private fun pressAmount(key: Key, now: Long): Float {
        if (key in pressed) return 1f
        val releasedAt = releaseFade[key] ?: return -1f
        val elapsed = now - releasedAt
        if (elapsed in 0 until PRESS_FADE_MS) return 1f - elapsed.toFloat() / PRESS_FADE_MS
        releaseFade.remove(key)
        return -1f
    }

    private fun drawKey(canvas: Canvas, slot: Slot, now: Long): Boolean {
        val key = slot.key
        val face = slot.face
        val special = isSpecial(slot)
        val radius = if (isPill(slot)) face.height() / 2f else theme.radius
        val press = pressAmount(key, now)
        val restColor = when {
            key.type == KeyType.ENTER -> theme.enterKey
            special -> theme.specialKey
            else -> theme.key
        }
        val glyphAlpha = if (spaceTrackpadActive && key.type != KeyType.SPACE) 90 else 255
        var labelAlpha = glyphAlpha
        if (press > 0f && hidesUnderPreview(slot)) {
            // The preview bubble shows the letter; the key underneath is just a faint label.
            keyPaint.color = restColor
            keyPaint.alpha = ((1f - press) * 255f).toInt()
            if (keyPaint.alpha > 0) canvas.drawRoundRect(face, radius, radius, keyPaint)
            keyPaint.alpha = 255
            labelAlpha = (glyphAlpha * (1f - PRESSED_LABEL_FADE * press)).toInt()
        } else {
            val pressColor = if (special || key.type == KeyType.ENTER) theme.pressedSpecialKey else theme.pressedKey
            keyPaint.color = if (press > 0f) ColorUtils.blendARGB(restColor, pressColor, press) else restColor
            canvas.drawRoundRect(face, radius, radius, keyPaint)
        }

        val cx = face.centerX()
        val cy = face.centerY()
        val unit = text.glyphUnit
        val onSpecial = withAlpha(theme.onSpecialKey, glyphAlpha)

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
            // Gboard's backspace sits 2.5 px left of the key centre.
            KeyType.DELETE -> KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.DELETE, cx - 2.5f * unit, cy, unit, onSpecial, iconPaint)
            KeyType.EMOJI -> KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.EMOJI, cx - 0.5f * unit, cy - 0.5f * unit, unit, withAlpha(theme.ink, glyphAlpha), iconPaint)
            KeyType.LANGUAGE -> KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.GLOBE, cx, cy, unit, withAlpha(theme.ink, glyphAlpha), iconPaint)
            KeyType.TO_NUMBERS -> {
                labelPaint.color = withAlpha(theme.ink, glyphAlpha)
                labelPaint.typeface = theme.keyBoldFace
                labelPaint.textSize = text.numKeySize
                labelPaint.letterSpacing = 0.1f
                val half = text.numKeyCap / 2f
                val lineOffset = 19.5f * unit
                canvas.drawText(NUM_KEY_TOP, cx, cy - lineOffset + half, labelPaint)
                canvas.drawText(NUM_KEY_BOTTOM, cx, cy + lineOffset + half, labelPaint)
                labelPaint.letterSpacing = 0f
            }
            KeyType.ENTER -> {
                val glyph = when (enterLook) {
                    EnterLook.NEWLINE -> KeyGlyphs.Glyph.ENTER
                    EnterLook.SEARCH -> KeyGlyphs.Glyph.SEARCH
                    EnterLook.SEND -> KeyGlyphs.Glyph.SEND
                    EnterLook.NEXT, EnterLook.GO -> KeyGlyphs.Glyph.NEXT
                    EnterLook.DONE -> KeyGlyphs.Glyph.DONE
                }
                KeyGlyphs.draw(canvas, glyph, cx, cy, unit, withAlpha(theme.onEnterKey, glyphAlpha), iconPaint)
            }
            KeyType.SPACE -> when {
                layout.padStyle -> KeyGlyphs.draw(canvas, KeyGlyphs.Glyph.SPACE, cx, cy, unit, onSpecial, iconPaint)
                spaceLabel.isNotEmpty() && face.width() > theme.dp(90f) -> {
                    labelPaint.color = theme.muted
                    labelPaint.alpha = glyphAlpha
                    labelPaint.typeface = theme.keyFace
                    labelPaint.textSize = text.spaceSize
                    drawCentered(canvas, spaceLabel, cx, cy, labelPaint)
                }
            }
            else -> {
                // ?123, ABC, =\<, *# and the pad's 123: medium-weight caps centred on the key.
                labelPaint.color = if (layout.padStyle && !special) withAlpha(theme.ink, glyphAlpha) else onSpecial
                if (layout.padStyle && key.type == KeyType.TO_MORE_SYMBOLS) {
                    // The phone pad's "* #" key uses regular symbols at near-digit size.
                    labelPaint.typeface = theme.keyFace
                    labelPaint.textSize = text.padSymSize
                    canvas.drawText(slot.label, cx, cy + text.padSymCap / 2f, labelPaint)
                } else {
                    labelPaint.typeface = theme.keyMediumFace
                    labelPaint.textSize = text.modSize
                    labelPaint.letterSpacing = if (key.type == KeyType.TO_SYMBOLS && slot.row == slots.lastIndex) -0.02f else 0f
                    canvas.drawText(slot.label, cx, cy + text.modCap / 2f - unit, labelPaint)
                    labelPaint.letterSpacing = 0f
                }
            }
        }
        labelPaint.alpha = 255
        return press >= 0f && key !in pressed
    }

    /**
     * Character keys sit on a shared baseline like Gboard's: lowercase letters centre their x-height on
     * the key, everything else (capitals, digits, symbols, punctuation) centres the cap height, so
     * commas, periods and underscores land where the font puts them rather than in the middle.
     */
    private fun drawCharKey(canvas: Canvas, slot: Slot, special: Boolean, cx: Float, cy: Float, alpha: Int) {
        val key = slot.key
        val shifted = shift != ShiftState.OFF
        val label = if (shifted) slot.upper else slot.label
        labelPaint.color = if (special) theme.onSpecialKey else theme.ink
        labelPaint.alpha = alpha
        labelPaint.typeface = theme.keyFace
        val unit = text.glyphUnit
        if (label.length > 1) {
            // Multi-character faces ("Pause", "Wait") use the small caption size.
            labelPaint.textSize = text.subSize
            canvas.drawText(label, cx, cy + text.subCap / 2f, labelPaint)
            return
        }
        // Digits in the (shorter) number row are drawn smaller, in proportion to the row.
        val scale = if (layout.hasNumberRow && slot.row == 0) KeyboardGeometry.NUMBER_ROW_WEIGHT else 1f
        labelPaint.textSize = text.letterSize * scale
        val lower = if (shifted) !slot.upperLetter && slot.lowercaseLetter else slot.lowercaseLetter
        val baseline = if (lower) cy + (text.letterX / 2f + unit) * scale else cy + text.letterCap / 2f * scale
        val sub = key.sub
        if (sub == null) {
            canvas.drawText(label, cx, baseline, labelPaint)
        } else {
            // Phone pad: digit left of centre, its letters (or +) to the right in the hint colour.
            canvas.drawText(label, cx - 23f * unit, baseline, labelPaint)
            labelPaint.color = theme.hintInk
            labelPaint.alpha = alpha
            labelPaint.textSize = text.subSize
            canvas.drawText(sub, cx + 62.5f * unit, cy + text.subCap / 2f, labelPaint)
        }
        key.hint?.let { hint ->
            hintPaint.color = theme.hintInk
            hintPaint.alpha = alpha
            hintPaint.typeface = theme.keyFace
            hintPaint.textSize = text.hintSize
            canvas.drawText(hint, slot.face.right - 6.5f * unit + slot.hintDx, slot.face.top + 11f * unit + text.hintCap, hintPaint)
        }
    }

    private fun withAlpha(color: Int, alpha: Int): Int = (color and 0x00FFFFFF) or ((alpha and 0xFF) shl 24)

    private fun drawCentered(canvas: Canvas, text: String, cx: Float, cy: Float, paint: Paint) {
        val fm = paint.fontMetrics
        canvas.drawText(text, cx, cy - (fm.ascent + fm.descent) / 2f, paint)
    }

    /**
     * Shows the key's preview bubble. Gboard draws the glyph 1.167x the key label on the same
     * baseline rule, with three dots under it when the key has long-press choices. Numpads show none.
     */
    private fun showPreviewFor(pointerId: Int, slot: Slot) {
        val o = overlay ?: return
        if (layout.padStyle) return
        val shifted = shift != ShiftState.OFF
        val lower = if (shifted) !slot.upperLetter && slot.lowercaseLetter else slot.lowercaseLetter
        val label = display(slot.key.text)
        val size = if (label.length > 1) text.subSize * PREVIEW_SCALE else text.letterSize * PREVIEW_SCALE
        val baseline = when {
            label.length > 1 -> text.subCap / 2f
            lower -> text.letterX / 2f
            else -> text.letterCap / 2f
        } * PREVIEW_SCALE
        o.showPreview(pointerId, faceInOverlay(slot), label, KeyOverlay.PreviewStyle(size, baseline, slot.key.popup.isNotEmpty()))
    }

    /** A character as typed now: upper case while Shift is on, preserving ß in popups cleanly. */
    fun display(text: String): String = when {
        shift == ShiftState.OFF || layout.name != "letters" -> text
        text == "ß" -> "ß"
        else -> text.uppercase(locale)
    }

    // endregion

    // region touch

    private inner class Touch(val id: Int, var slot: Slot, val downX: Float, val downY: Float) {
        var done = false
        var longPressed = false
        var popupMoved = false
        var choices: List<String> = emptyList()
        var choice = 0
        var dragging = false
        var cursorAnchorX = downX
        var deleteRepeats = 0
        var deleteSwipeWords = 0
        var deleteDidRepeat = false
        var chordShift = false
        var chordTyped = false
        var chordSymbol = false
        var slideFromModifier = false
        var slidOff = false
        val longPress = Runnable { onLongPress(this) }
        val repeat = object : Runnable {
            override fun run() {
                deleteDidRepeat = true
                deleteRepeats++
                if (deleteRepeats > WORD_DELETE_AFTER) {
                    tickHaptic(HapticFeedbackConstants.CLOCK_TICK)
                    listener.onDelete(deleteRepeats)
                    handler.postDelayed(this, REPEAT_WORD_MS)
                } else {
                    tickHaptic(HapticFeedbackConstants.CLOCK_TICK)
                    listener.onDelete(deleteRepeats)
                    handler.postDelayed(this, REPEAT_CHAR_MS)
                }
            }
        }
    }

    private val touches = HashMap<Int, Touch>()
    private var lastShiftTap = 0L

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                val i = event.actionIndex
                down(event.getPointerId(i), event.getX(i), event.getY(i), event.eventTime)
            }
            MotionEvent.ACTION_MOVE -> for (i in 0 until event.pointerCount) {
                touches[event.getPointerId(i)]?.let { move(it, event.getX(i), event.getY(i)) }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP -> {
                val i = event.actionIndex
                touches.remove(event.getPointerId(i))?.let { up(it, event.getX(i), event.getY(i)) }
            }
            MotionEvent.ACTION_CANCEL -> cancelAll()
        }
        return true
    }

    private fun slotAt(x: Float, y: Float): Slot? {
        if (slots.isEmpty()) return null
        val row = slots.firstOrNull { r -> y < r.first().hit.bottom } ?: slots.last()
        return row.firstOrNull { x < it.hit.right } ?: row.last()
    }

    private fun isOutsideWithSlop(rect: RectF, x: Float, y: Float, slop: Float): Boolean =
        x < rect.left - slop || x > rect.right + slop || y < rect.top - slop || y > rect.bottom + slop

    private fun down(id: Int, x: Float, y: Float, time: Long) {
        val slot = slotAt(x, y) ?: return
        // Rollover: flush any older held CHAR, SPACE, or single-tap DELETE so two-thumb order is always exact.
        touches.values.filter { !it.done && !it.longPressed && !it.dragging }.forEach { other ->
            when (other.slot.key.type) {
                KeyType.CHAR -> {
                    commitChar(other)
                    press(other.slot.key, false)
                    overlay?.hidePreview(other.id, linger = true)
                }
                KeyType.SPACE -> if (slot.key.type == KeyType.CHAR || slot.key.type == KeyType.SPACE) {
                    other.done = true
                    handler.removeCallbacks(other.longPress)
                    press(other.slot.key, false)
                    listener.onSpace()
                }
                KeyType.DELETE -> if (slot.key.type == KeyType.CHAR || slot.key.type == KeyType.SPACE) {
                    other.done = true
                    handler.removeCallbacks(other.repeat)
                    press(other.slot.key, false)
                    listener.onDeleteRelease()
                }
                else -> Unit
            }
        }
        // Mark any held Shift or ?123 modifier as having chorded with another key.
        if (slot.key.type == KeyType.CHAR) {
            touches.values.forEach { other ->
                if (other.chordShift || other.chordSymbol) other.chordTyped = true
            }
        }

        val touch = Touch(id, slot, x, y)
        touches[id] = touch
        press(slot.key, true)
        val feedback = when (slot.key.type) {
            KeyType.DELETE -> KeyFeedback.DELETE
            KeyType.SPACE -> KeyFeedback.SPACE
            KeyType.ENTER -> KeyFeedback.ENTER
            else -> KeyFeedback.STANDARD
        }
        listener.onKeyFeedback(feedback)
        when (slot.key.type) {
            KeyType.CHAR -> {
                showPreviewFor(id, slot)
                if (slot.key.popup.isNotEmpty()) handler.postDelayed(touch.longPress, LONG_PRESS_MS)
            }
            KeyType.DELETE -> {
                // Delete immediately on touch-down like Gboard so single taps feel instant, then repeat on hold.
                listener.onDelete(0)
                handler.postDelayed(touch.repeat, REPEAT_START_MS)
            }
            KeyType.SHIFT -> {
                if (time - lastShiftTap < DOUBLE_TAP_MS) {
                    lastShiftTap = 0
                    listener.onShiftDoubleTap()
                } else {
                    lastShiftTap = time
                    touch.chordShift = true
                    listener.onShiftHoldStart()
                }
            }
            KeyType.TO_SYMBOLS -> {
                // Switch to symbols while keeping the touch live for Gboard's slide-to-one-symbol gesture.
                touch.chordSymbol = true
                listener.onSwitch(KeyType.TO_SYMBOLS)
            }
            KeyType.TO_LETTERS, KeyType.TO_MORE_SYMBOLS, KeyType.TO_NUMBERS -> {
                touch.done = true
                listener.onSwitch(slot.key.type)
            }
            KeyType.EMOJI -> Unit // Fires on release, like Gboard.
            KeyType.LANGUAGE -> handler.postDelayed(touch.longPress, SPACE_LONG_PRESS_MS)
            KeyType.SPACE -> handler.postDelayed(touch.longPress, SPACE_LONG_PRESS_MS)
            KeyType.ENTER -> Unit
        }
    }

    private fun move(t: Touch, x: Float, y: Float) {
        when {
            t.longPressed && t.choices.isNotEmpty() -> {
                val slop = theme.dp(10f)
                if (!t.popupMoved && (abs(x - t.downX) > slop || abs(y - t.downY) > slop)) {
                    t.popupMoved = true
                }
                if (t.popupMoved) {
                    val idx = overlay?.choiceAt(x + overlayDx(), y + overlayDy()) ?: t.choice
                    if (idx != t.choice) {
                        t.choice = idx
                        tickHaptic(HapticFeedbackConstants.CLOCK_TICK)
                        overlay?.selectChoice(idx)
                    }
                }
            }
            t.chordShift && !t.chordTyped -> {
                // Sliding from Shift onto a letter key types one capital letter on release (Gboard Shift-slide).
                val now = slotAt(x, y) ?: return
                if (now.key.type == KeyType.CHAR && isOutsideWithSlop(t.slot.face, x, y, theme.dp(6f))) {
                    press(t.slot.key, false)
                    t.slot = now
                    t.slideFromModifier = true
                    press(now.key, true)
                    showPreviewFor(t.id, now)
                }
            }
            t.chordSymbol && !t.chordTyped -> {
                // Sliding from ?123 onto any symbol types that symbol on release and bounces back to letters.
                val now = slotAt(x, y) ?: return
                if (now.key.type == KeyType.CHAR && isOutsideWithSlop(t.slot.face, x, y, theme.dp(6f))) {
                    press(t.slot.key, false)
                    t.slot = now
                    t.slideFromModifier = true
                    press(now.key, true)
                    showPreviewFor(t.id, now)
                }
            }
            t.slot.key.type == KeyType.SPACE -> {
                val step = theme.dp(CURSOR_STEP_DP)
                if (!t.dragging && abs(x - t.downX) > theme.dp(18f)) {
                    t.dragging = true
                    t.cursorAnchorX = x
                    handler.removeCallbacks(t.longPress)
                    if (!spaceTrackpadActive) {
                        spaceTrackpadActive = true
                        invalidate()
                    }
                }
                if (t.dragging) {
                    val steps = ((x - t.cursorAnchorX) / step).toInt()
                    if (steps != 0) {
                        t.cursorAnchorX += steps * step
                        tickHaptic(HapticFeedbackConstants.CLOCK_TICK)
                        listener.onCursor(steps)
                    }
                } else {
                    val off = isOutsideWithSlop(t.slot.face, x, y, theme.dp(20f))
                    if (off != t.slidOff) {
                        t.slidOff = off
                        press(t.slot.key, !off)
                    }
                }
            }
            t.slot.key.type == KeyType.DELETE -> {
                // Selection-based swipe-delete: slide left to highlight words, slide right to unselect, commit on lift.
                val step = theme.dp(WORD_DELETE_STEP_DP)
                val dx = t.downX - x
                if (!t.dragging && !t.deleteDidRepeat && dx > theme.dp(18f)) {
                    t.dragging = true
                    handler.removeCallbacks(t.repeat)
                }
                if (t.dragging) {
                    // Add 4dp hysteresis at word boundaries so thumb jitter never buzzes back and forth.
                    val hyst = theme.dp(4f)
                    val target = if (dx <= theme.dp(14f)) {
                        0
                    } else {
                        val raw = ((dx - theme.dp(12f)) / step).toInt() + 1
                        if (raw > t.deleteSwipeWords) {
                            if (dx >= theme.dp(12f) + (t.deleteSwipeWords) * step + hyst) raw else t.deleteSwipeWords
                        } else if (raw < t.deleteSwipeWords) {
                            if (dx <= theme.dp(12f) + (t.deleteSwipeWords - 1) * step - hyst) raw else t.deleteSwipeWords
                        } else {
                            t.deleteSwipeWords
                        }
                    }
                    if (target != t.deleteSwipeWords) {
                        t.deleteSwipeWords = target
                        tickHaptic(HapticFeedbackConstants.CLOCK_TICK)
                        listener.onDeleteSwipeUpdate(target)
                    }
                }
            }
            t.slot.key.type == KeyType.ENTER || t.slot.key.type == KeyType.EMOJI -> {
                val off = isOutsideWithSlop(t.slot.face, x, y, theme.dp(18f))
                if (off != t.slidOff) {
                    t.slidOff = off
                    press(t.slot.key, !off)
                }
            }
            t.slot.key.type == KeyType.CHAR && !t.done -> {
                // Slide-to-neighbor with 6dp border hysteresis so natural thumb roll never misfires.
                if (isOutsideWithSlop(t.slot.hit, x, y, theme.dp(6f))) {
                    val now = slotAt(x, y) ?: return
                    if (now !== t.slot && now.key.type == KeyType.CHAR) {
                        press(t.slot.key, false)
                        handler.removeCallbacks(t.longPress)
                        t.slot = now
                        press(now.key, true)
                        showPreviewFor(t.id, now)
                        if (now.key.popup.isNotEmpty()) handler.postDelayed(t.longPress, LONG_PRESS_MS)
                    }
                }
            }
        }
    }

    private fun up(t: Touch, x: Float, y: Float) {
        handler.removeCallbacks(t.longPress)
        handler.removeCallbacks(t.repeat)
        press(t.slot.key, false)
        if (spaceTrackpadActive && touches.values.none { it.slot.key.type == KeyType.SPACE && it.dragging }) {
            spaceTrackpadActive = false
            invalidate()
        }
        when {
            t.chordShift && !t.slideFromModifier -> {
                // Commit any chorded CHAR pointer still held before dropping Shift so Shift-up-first types uppercase!
                touches.values.filter { it.slot.key.type == KeyType.CHAR && !it.done && !it.longPressed }.forEach { other ->
                    commitChar(other)
                    press(other.slot.key, false)
                    overlay?.hidePreview(other.id, linger = true)
                    t.chordTyped = true
                }
                listener.onShiftHoldEnd(t.chordTyped)
            }
            t.chordSymbol && !t.slideFromModifier -> {
                // Commit any chorded symbol still held before bouncing back to letters.
                touches.values.filter { it.slot.key.type == KeyType.CHAR && !it.done && !it.longPressed }.forEach { other ->
                    commitChar(other)
                    press(other.slot.key, false)
                    overlay?.hidePreview(other.id, linger = true)
                    t.chordTyped = true
                }
                if (t.chordTyped) listener.onSymbolChordEnd()
            }
            t.slot.key.type == KeyType.CHAR -> {
                if (t.longPressed) {
                    t.choices.getOrNull(t.choice)?.let { listener.onText(display(it)) }
                    overlay?.hideChoices()
                } else {
                    commitChar(t)
                }
                overlay?.hidePreview(t.id, linger = true)
                if (t.slideFromModifier) {
                    if (t.chordShift) listener.onShiftHoldEnd(true)
                    if (t.chordSymbol) listener.onSymbolChordEnd()
                }
                listener.onKeyReleaseFeedback()
            }
            t.slot.key.type == KeyType.SPACE -> if (!t.done && !t.dragging && !t.longPressed && !t.slidOff) listener.onSpace()
            t.slot.key.type == KeyType.LANGUAGE -> if (!t.longPressed) listener.onSwitch(KeyType.LANGUAGE)
            t.slot.key.type == KeyType.EMOJI -> if (!t.slidOff) listener.onSwitch(KeyType.EMOJI)
            t.slot.key.type == KeyType.ENTER -> if (!t.slidOff) listener.onEnter()
            t.slot.key.type == KeyType.DELETE -> {
                if (t.dragging) {
                    listener.onDeleteSwipeCommit(t.deleteSwipeWords > 0)
                } else if (!t.done) {
                    listener.onDeleteRelease()
                }
            }
            else -> Unit
        }
    }

    private fun commitChar(t: Touch) {
        if (t.done) return
        t.done = true
        handler.removeCallbacks(t.longPress)
        listener.onText(display(t.slot.key.text))
    }

    private fun onLongPress(t: Touch) {
        if (t.done) return
        when (t.slot.key.type) {
            KeyType.SPACE, KeyType.LANGUAGE -> {
                t.longPressed = true
                tickHaptic(HapticFeedbackConstants.LONG_PRESS)
                listener.onSpaceLongPress()
            }
            KeyType.CHAR -> {
                t.longPressed = true
                t.popupMoved = false
                val raw = t.slot.key.popup
                val face = faceInOverlay(t.slot)
                val rightSide = face.centerX() > width / 2f
                // Keep index 0 as default; KeyOverlay mirrors columns per row on right half so default sits
                // directly above the finger in the bottom row for both 1-row and 2-row popups!
                t.choices = raw
                t.choice = 0
                tickHaptic(HapticFeedbackConstants.LONG_PRESS)
                overlay?.hidePreview(t.id, linger = false)
                overlay?.showChoices(face, raw.map(::display), 0, rightSide)
            }
            else -> Unit
        }
    }

    fun cancelAll() {
        var hadShiftHold = false
        for (t in touches.values) {
            handler.removeCallbacks(t.longPress)
            handler.removeCallbacks(t.repeat)
            if (t.chordShift) hadShiftHold = true
            if (t.slot.key.type == KeyType.DELETE && t.dragging) {
                listener.onDeleteSwipeCommit(false)
            }
        }
        touches.clear()
        pressed.clear()
        releaseFade.clear()
        spaceTrackpadActive = false
        overlay?.clearAll()
        if (hadShiftHold) listener.onShiftHoldEnd(true)
        invalidate()
    }

    override fun onDetachedFromWindow() {
        cancelAll()
        super.onDetachedFromWindow()
    }

    private fun press(key: Key, down: Boolean) {
        if (down) {
            releaseFade.remove(key)
            pressed.add(key)
        } else if (pressed.remove(key)) {
            releaseFade[key] = SystemClock.uptimeMillis()
        }
        postInvalidateOnAnimation()
    }

    private val loc = IntArray(2)
    private val overlayLoc = IntArray(2)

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

    private fun faceInOverlay(slot: Slot): RectF {
        val o = overlay ?: return RectF(slot.face)
        getLocationInWindow(loc)
        o.getLocationInWindow(overlayLoc)
        return RectF(slot.face).apply { offset((loc[0] - overlayLoc[0]).toFloat(), (loc[1] - overlayLoc[1]).toFloat()) }
    }

    // endregion

    private companion object {
        const val PRESS_FADE_MS = 75L

        /** A pressed letter under its preview keeps 30% of its label contrast (Gboard). */
        const val PRESSED_LABEL_FADE = 0.7f
        const val PREVIEW_SCALE = 1.167f
        const val NUM_KEY_TOP = "12"
        const val NUM_KEY_BOTTOM = "34"
        const val LONG_PRESS_MS = 280L
        const val SPACE_LONG_PRESS_MS = 380L
        const val DOUBLE_TAP_MS = 320L
        const val REPEAT_START_MS = 340L
        const val REPEAT_CHAR_MS = 55L
        const val REPEAT_WORD_MS = 180L
        const val WORD_DELETE_AFTER = 14
        const val CURSOR_STEP_DP = 11f
        const val WORD_DELETE_STEP_DP = 24f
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
    var numKeySize = 0f
    var numKeyCap = 0f
    var subSize = 0f
    var subCap = 0f
    var padSymSize = 0f
    var padSymCap = 0f
    var spaceSize = 0f
}

/**
 * Per-pointer lingering Material 3 key previews (65ms dwell + 45ms fade) and right-anchored
 * multi-row long-press accent popups drawn above the keyboard and strip.
 */
@SuppressLint("ViewConstructor")
class KeyOverlay(context: Context, private val theme: KeyboardTheme) : View(context) {
    /** How a key preview draws its glyph: text size, baseline below the bubble centre, more-keys dots. */
    class PreviewStyle(val textSize: Float, val baseline: Float, val dots: Boolean)

    private data class PreviewEntry(val rect: RectF, val label: String, val style: PreviewStyle?, var releaseAt: Long = 0L)

    private val previews = LinkedHashMap<Int, PreviewEntry>()
    private var choicesRect: RectF? = null
    private var choices: List<String> = emptyList()
    private var choiceCells: List<RectF> = emptyList()
    private var selected = 0

    private val bg = Paint(Paint.ANTI_ALIAS_FLAG)
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }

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
     * Shows Gboard's key preview: a 54 dp circle in the key colour, centred 53.3 dp above the key and
     * free to rise above the keyboard's top edge, shifted sideways only to stay on screen.
     */
    fun showPreview(pointerId: Int, key: RectF, label: String, style: PreviewStyle? = null) {
        val m = theme.metrics
        val d = m.glyph(PREVIEW_DIAMETER_DP)
        val cx = key.centerX().coerceIn(d / 2f, max(d / 2f, width - d / 2f))
        val cy = key.centerY() - m.glyph(PREVIEW_RISE_DP)
        previews[pointerId] = PreviewEntry(RectF(cx - d / 2f, cy - d / 2f, cx + d / 2f, cy + d / 2f), label, style)
        invalidate()
    }

    fun hidePreview(pointerId: Int, linger: Boolean = true) {
        val entry = previews[pointerId] ?: return
        if (!linger) {
            previews.remove(pointerId)
            invalidate()
        } else if (entry.releaseAt == 0L) {
            entry.releaseAt = SystemClock.uptimeMillis()
            invalidate()
        }
    }

    fun showChoices(key: RectF, items: List<String>, defaultIndex: Int, rightAligned: Boolean) {
        choices = items
        selected = defaultIndex.coerceIn(0, max(0, items.lastIndex))
        val pad = theme.dp(5f)
        val cellW = max(key.width() * 1.05f, theme.dp(38f))
        val cellH = theme.dp(46f)
        val cols = if (items.size > 5) ceil(items.size / 2.0).toInt() else items.size
        val rows = if (items.size > 5) 2 else 1
        val totalW = cols * cellW + pad * 2f
        val totalH = rows * cellH + pad * 2f
        val bottom = key.top - theme.dp(2f)
        // Anchor directly over the pressed key: grow right on left half, grow left on right half.
        var left = if (rightAligned) key.right - totalW + pad else key.left - pad
        left = left.coerceIn(theme.dp(4f), max(theme.dp(4f), width - totalW - theme.dp(4f)))
        val top = max(theme.dp(2f), bottom - totalH)
        choicesRect = RectF(round(left), round(top), round(left + totalW), round(top + totalH))

        // Lay out cells with row 0 on the bottom (closest to thumb); mirror columns on the right half
        // so index 0 (default hint e.g. 7, 8, 9, 0) ALWAYS sits in the bottom-right cell above the finger!
        val cells = ArrayList<RectF>(items.size)
        for (i in items.indices) {
            val rowFromBottom = i / cols
            val colInRow = i % cols
            val col = if (rightAligned) (cols - 1) - colInRow else colInRow
            val visualRow = (rows - 1) - rowFromBottom
            val l = left + pad + col * cellW
            val t = top + pad + visualRow * cellH
            cells.add(RectF(round(l), round(t), round(l + cellW), round(t + cellH)))
        }
        choiceCells = cells
        invalidate()
    }

    /** Index of the choice closest to ([x], [y]) in overlay coordinates. */
    fun choiceAt(x: Float, y: Float): Int {
        if (choiceCells.isEmpty()) return 0
        var best = selected.coerceIn(0, choiceCells.lastIndex)
        var bestDist = Float.MAX_VALUE
        choiceCells.forEachIndexed { i, r ->
            if (r.contains(x, y)) return i
            val dx = x - r.centerX()
            val dy = y - r.centerY()
            val d = dx * dx + dy * dy
            if (d < bestDist) {
                bestDist = d
                best = i
            }
        }
        return best
    }

    fun selectChoice(i: Int) {
        if (i != selected) {
            selected = i
            invalidate()
        }
    }

    fun hideChoices() {
        if (choicesRect != null) {
            choicesRect = null
            choices = emptyList()
            choiceCells = emptyList()
            invalidate()
        }
    }

    fun clearAll() {
        previews.clear()
        hideChoices()
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val now = SystemClock.uptimeMillis()
        var needsNextFrame = false
        val iter = previews.entries.iterator()
        while (iter.hasNext()) {
            val e = iter.next().value
            val alpha = if (e.releaseAt == 0L) {
                255
            } else {
                val elapsed = now - e.releaseAt
                when {
                    elapsed < PREVIEW_LINGER_MS -> { needsNextFrame = true; 255 }
                    elapsed < PREVIEW_LINGER_MS + PREVIEW_FADE_MS -> {
                        needsNextFrame = true
                        ((1f - (elapsed - PREVIEW_LINGER_MS).toFloat() / PREVIEW_FADE_MS) * 255f).toInt().coerceIn(0, 255)
                    }
                    else -> { iter.remove(); continue }
                }
            }
            val r = e.rect
            val m = theme.metrics
            bg.color = theme.key
            bg.alpha = alpha
            bg.setShadowLayer(m.glyph(6f), 0f, m.glyph(4f), ((PREVIEW_SHADOW_ALPHA * alpha) / 255) shl 24)
            canvas.drawCircle(r.centerX(), r.centerY(), r.width() / 2f, bg)
            bg.clearShadowLayer()
            text.color = theme.ink
            text.alpha = alpha
            text.typeface = theme.keyFace
            val style = e.style
            if (style != null) {
                text.textSize = style.textSize
                canvas.drawText(e.label, r.centerX(), r.centerY() + style.baseline, text)
                if (style.dots) {
                    // Three dots under the glyph: this key has long-press choices.
                    bg.color = theme.ink
                    bg.alpha = alpha
                    val dotR = m.glyph(1f)
                    val step = m.glyph(PREVIEW_DOT_STEP_DP)
                    val dy = r.centerY() + m.glyph(PREVIEW_DOT_DY_DP)
                    for (k in -1..1) canvas.drawCircle(r.centerX() + k * step, dy, dotR, bg)
                }
            } else {
                text.textSize = m.glyph(if (e.label.length > 1) 20f else 28f)
                val fm = text.fontMetrics
                canvas.drawText(e.label, r.centerX(), r.centerY() - (fm.ascent + fm.descent) / 2f, text)
            }
        }
        bg.alpha = 255
        text.alpha = 255

        choicesRect?.let { r ->
            bg.color = theme.popup
            bg.setShadowLayer(theme.dp(8f), 0f, theme.dp(3f), 0x44000000)
            canvas.drawRoundRect(r, theme.dp(14f), theme.dp(14f), bg)
            bg.clearShadowLayer()
            choices.forEachIndexed { i, s ->
                val cellRect = choiceCells.getOrNull(i) ?: return@forEachIndexed
                if (i == selected) {
                    bg.color = theme.accent
                    canvas.drawRoundRect(
                        RectF(cellRect.left + theme.dp(2f), cellRect.top + theme.dp(2f), cellRect.right - theme.dp(2f), cellRect.bottom - theme.dp(2f)),
                        theme.dp(10f),
                        theme.dp(10f),
                        bg,
                    )
                }
                text.color = if (i == selected) theme.onAccent else theme.onSpecialKey
                text.typeface = theme.keyFace
                text.textSize = theme.sp(if (s.length > 2) 15f else 22f)
                val fm = text.fontMetrics
                canvas.drawText(s, cellRect.centerX(), cellRect.centerY() - (fm.ascent + fm.descent) / 2f, text)
            }
        }
        if (needsNextFrame) postInvalidateOnAnimation()
    }

    private companion object {
        const val PREVIEW_LINGER_MS = 65L
        const val PREVIEW_DIAMETER_DP = 54f
        const val PREVIEW_RISE_DP = 160f / 3f
        const val PREVIEW_DOT_STEP_DP = 11.5f / 3f
        const val PREVIEW_DOT_DY_DP = 59.5f / 3f
        const val PREVIEW_SHADOW_ALPHA = 0x48
        const val PREVIEW_FADE_MS = 45L
    }
}
