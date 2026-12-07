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
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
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

    var vibrateEnabled: Boolean = false

    private fun tickHaptic(constant: Int) {
        if (vibrateEnabled) performHapticFeedback(constant)
    }

    private class Slot(val key: Key, val hit: RectF, val face: RectF)

    private var slots: List<List<Slot>> = emptyList()
    private val pressed = HashSet<Key>()
    private val releaseFade = HashMap<Key, Long>()
    private var preserveTouchesOnLayoutSwap = false
    private var spaceTrackpadActive = false

    private val keyPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val labelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val hintPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val xBounds = Rect()
    private var cachedXSize = -1f
    private var cachedXHeight = 0f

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
        val height = round(layout.rows.size * theme.rowHeight).toInt()
        setMeasuredDimension(width, height)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) = computeRects()

    private fun computeRects() {
        glideKeys = null
        if (width == 0) return
        val side = theme.sidePadding
        val usable = (width - side * 2f).coerceAtLeast(1f)
        val unit = usable / layout.units
        val gapX = if (layout.units > 10.5f) theme.dp(2.0f) else theme.gapX
        slots = layout.rows.mapIndexed { r, row ->
            var x = side + layout.indent[r] * unit
            val y = r * theme.rowHeight
            row.mapIndexed { i, key ->
                val w = key.width * unit
                // Hit areas reach the edges and fill the indent, so a touch never lands between keys.
                val hit = RectF(
                    if (i == 0) 0f else x,
                    if (r == 0) 0f else y,
                    if (i == row.lastIndex) width.toFloat() else x + w,
                    if (r == layout.rows.lastIndex) height.toFloat() else y + theme.rowHeight,
                )
                // Snap faces to whole pixels so corners match Gboard's crisp 7dp radius with zero edge fuzz.
                val face = RectF(
                    round(x + gapX),
                    round(y + theme.gapY),
                    round(x + w - gapX),
                    round(y + theme.rowHeight - theme.gapY),
                )
                x += w
                Slot(key, hit, face)
            }
        }
    }

    private fun isBottomPunctuation(key: Key, rowIndex: Int): Boolean =
        rowIndex == slots.lastIndex && key.type == KeyType.CHAR && key.text in setOf(",", ".", "@", "/")

    private fun isPill(key: Key): Boolean =
        key.type == KeyType.ENTER || key.type == KeyType.TO_SYMBOLS || key.type == KeyType.TO_LETTERS

    private fun isSpecial(key: Key, rowIndex: Int): Boolean =
        (key.type != KeyType.CHAR && key.type != KeyType.SPACE && key.type != KeyType.EMOJI &&
            key.type != KeyType.LANGUAGE && key.type != KeyType.TO_NUMBERS) ||
            isBottomPunctuation(key, rowIndex)

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.background)
        val now = SystemClock.uptimeMillis()
        var animating = false
        slots.forEachIndexed { rowIndex, row ->
            for (slot in row) {
                if (drawKey(canvas, slot, rowIndex, now)) animating = true
            }
        }
        if (animating) postInvalidateOnAnimation()
    }

    private fun drawKey(canvas: Canvas, slot: Slot, rowIndex: Int, now: Long): Boolean {
        val key = slot.key
        val face = slot.face
        val isEnter = key.type == KeyType.ENTER
        val isShiftLocked = key.type == KeyType.SHIFT && shift == ShiftState.LOCKED
        val special = isSpecial(key, rowIndex)
        val radius = if (isPill(key)) face.height() / 2f else theme.radius
        val isPressed = key in pressed
        val restColor = when {
            isEnter -> theme.enterKey
            isShiftLocked -> theme.accent
            special -> theme.specialKey
            else -> theme.key
        }
        val pressColor = if (special || isEnter) theme.pressedSpecialKey else theme.pressedKey
        var fadeActive = false
        keyPaint.color = if (isPressed) {
            pressColor
        } else {
            val releasedAt = releaseFade[key]
            if (releasedAt != null) {
                val elapsed = now - releasedAt
                if (elapsed in 0 until PRESS_FADE_MS) {
                    fadeActive = true
                    val frac = 1f - (elapsed.toFloat() / PRESS_FADE_MS)
                    ColorUtils.blendARGB(restColor, pressColor, frac)
                } else {
                    releaseFade.remove(key)
                    restColor
                }
            } else {
                restColor
            }
        }
        canvas.drawRoundRect(face, radius, radius, keyPaint)

        val cx = face.centerX()
        val cy = face.centerY()
        val icon = min(face.height() * 0.56f, theme.dp(26.5f))
        val stroke = theme.dp(1.9f)
        val glyphAlpha = if (spaceTrackpadActive && key.type != KeyType.SPACE) 90 else 255

        when (key.type) {
            KeyType.CHAR -> {
                val text = display(key.text)
                val bottomPunct = isBottomPunctuation(key, rowIndex)
                labelPaint.color = if (bottomPunct) theme.onSpecialKey else theme.ink
                labelPaint.alpha = glyphAlpha
                labelPaint.typeface = theme.keyFace
                labelPaint.letterSpacing = 0f
                // Size keycap labels proportionally to key face (dp-based like Gboard, never inflated by fontScale).
                val charPx = when {
                    text.length > 1 -> min(face.height() * 0.34f, theme.dp(15f))
                    bottomPunct -> min(face.height() * 0.45f, theme.dp(22f))
                    layout.units > 10.5f -> min(face.height() * 0.44f, face.width() * 0.68f)
                    else -> min(face.height() * 0.47f, face.width() * 0.68f)
                }
                labelPaint.textSize = charPx
                if (text.length == 1 && !bottomPunct && text[0].isLowerCase()) {
                    drawOpticalCentered(canvas, text, cx, cy, labelPaint)
                } else {
                    drawCentered(canvas, text, cx, cy, labelPaint)
                }
                key.hint?.let { hint ->
                    hintPaint.color = theme.hintInk
                    hintPaint.alpha = glyphAlpha
                    hintPaint.typeface = theme.keyFace
                    hintPaint.textSize = theme.dp(10f)
                    canvas.drawText(hint, face.right - theme.dp(5f), face.top + theme.dp(11.5f), hintPaint)
                }
            }
            KeyType.SHIFT -> {
                val tint = if (isShiftLocked) theme.onAccent else theme.onSpecialKey
                iconPaint.alpha = glyphAlpha
                Icons.draw(
                    canvas,
                    when (shift) {
                        ShiftState.OFF -> Icons.Kind.SHIFT
                        ShiftState.ON -> Icons.Kind.SHIFT_ON
                        ShiftState.LOCKED -> Icons.Kind.SHIFT_LOCKED
                    },
                    cx, cy, icon, withAlpha(tint, glyphAlpha), iconPaint, stroke,
                )
            }
            KeyType.DELETE -> Icons.draw(canvas, Icons.Kind.DELETE, cx, cy, icon, withAlpha(theme.onSpecialKey, glyphAlpha), iconPaint, stroke)
            KeyType.EMOJI -> Icons.draw(canvas, Icons.Kind.EMOJI, cx, cy, icon * 0.81f, withAlpha(theme.ink, glyphAlpha), iconPaint, stroke)
            KeyType.LANGUAGE -> Icons.draw(canvas, Icons.Kind.GLOBE, cx, cy, icon * 0.81f, withAlpha(theme.ink, glyphAlpha), iconPaint, stroke)
            KeyType.TO_NUMBERS -> {
                labelPaint.color = withAlpha(theme.ink, glyphAlpha)
                labelPaint.typeface = theme.keyMediumFace
                labelPaint.letterSpacing = 0.08f
                labelPaint.textSize = min(face.height() * 0.27f, theme.dp(12.5f))
                val offset = theme.dp(6.0f)
                drawCentered(canvas, "12", cx, cy - offset, labelPaint)
                drawCentered(canvas, "34", cx, cy + offset, labelPaint)
                labelPaint.letterSpacing = 0f
            }
            KeyType.ENTER -> {
                val kind = when (enterLook) {
                    EnterLook.NEWLINE -> Icons.Kind.ENTER
                    EnterLook.SEARCH -> Icons.Kind.SEARCH
                    EnterLook.SEND -> Icons.Kind.SEND
                    EnterLook.NEXT, EnterLook.GO -> Icons.Kind.NEXT
                    EnterLook.DONE -> Icons.Kind.DONE
                }
                Icons.draw(canvas, kind, cx, cy, icon, withAlpha(theme.onEnterKey, glyphAlpha), iconPaint, stroke)
            }
            KeyType.SPACE -> if (spaceLabel.isNotEmpty() && face.width() > theme.dp(90f)) {
                labelPaint.color = theme.muted
                labelPaint.typeface = theme.keyFace
                labelPaint.textSize = theme.sp(12.5f)
                drawCentered(canvas, spaceLabel, cx, cy, labelPaint)
            }
            else -> {
                labelPaint.color = withAlpha(theme.onSpecialKey, glyphAlpha)
                labelPaint.typeface = theme.keyMediumFace
                labelPaint.letterSpacing = if (key.type == KeyType.TO_SYMBOLS) -0.04f else 0f
                val labelPx = if (key.type == KeyType.TO_MORE_SYMBOLS) {
                    min(face.height() * 0.32f, theme.dp(15f))
                } else {
                    min(face.height() * 0.35f, theme.dp(16.5f))
                }
                labelPaint.textSize = labelPx
                drawCentered(canvas, key.text, cx, cy, labelPaint)
                labelPaint.letterSpacing = 0f
            }
        }
        labelPaint.alpha = 255
        hintPaint.alpha = 255
        return fadeActive
    }

    private fun withAlpha(color: Int, alpha: Int): Int = (color and 0x00FFFFFF) or ((alpha and 0xFF) shl 24)

    /** Centers single letters by optical x-height so lowercase keys align evenly like Gboard. */
    private fun drawOpticalCentered(canvas: Canvas, text: String, cx: Float, cy: Float, paint: Paint) {
        if (cachedXSize != paint.textSize) {
            cachedXSize = paint.textSize
            paint.getTextBounds("x", 0, 1, xBounds)
            cachedXHeight = xBounds.height().toFloat()
        }
        canvas.drawText(text, cx, cy + cachedXHeight * 0.52f, paint)
    }

    private fun drawCentered(canvas: Canvas, text: String, cx: Float, cy: Float, paint: Paint) {
        val fm = paint.fontMetrics
        canvas.drawText(text, cx, cy - (fm.ascent + fm.descent) / 2f, paint)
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
                // Glide: another finger never interrupts a glide in progress.
                if (glide.isGliding) { if (event.actionMasked == MotionEvent.ACTION_DOWN) glide.cancel() else return true }
                down(event.getPointerId(i), event.getX(i), event.getY(i), event.eventTime)
            }
            MotionEvent.ACTION_MOVE -> for (i in 0 until event.pointerCount) {
                touches[event.getPointerId(i)]?.let { t ->
                    // Glide: once a touch glides, its moves are the glide's.
                    if (!glide.move(event, i, blocked = t.done || t.longPressed)) move(t, event.getX(i), event.getY(i))
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP -> {
                val i = event.actionIndex
                val id = event.getPointerId(i)
                // Glide: a finished glide types its word, not the key it ends on (or hands the touch back as a key).
                val glided = touches.containsKey(id) && glide.up(id, event.getX(i), event.getY(i), event.eventTime)
                touches.remove(id)?.let { t -> if (!glided) up(t, event.getX(i), event.getY(i)) }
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
        glide.down(id, x, y, time, isGlideLetter(slot.key))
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
                overlay?.showPreview(id, faceInOverlay(slot), display(slot.key.text))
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
                    overlay?.showPreview(t.id, faceInOverlay(now), display(now.key.text))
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
                    overlay?.showPreview(t.id, faceInOverlay(now), display(now.key.text))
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
                        overlay?.showPreview(t.id, faceInOverlay(now), display(now.key.text))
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
        glide.cancel()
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

    // region glide

    /** Glides start only on letters of the letters layout (never on Shift, ?123, space, delete, or , .). */
    private fun isGlideLetter(key: Key): Boolean =
        key.type == KeyType.CHAR && layout.name == "letters" && key.text.length == 1 && key.text[0].isLetter()

    private fun buildGlideKeyboard(): GlideKeyboard? {
        if (layout.name != "letters") return null
        val builder = GlideKeyboard.Builder()
        var pitch = 0f
        for (row in slots) {
            var prev: Slot? = null
            for (slot in row) {
                if (!isGlideLetter(slot.key)) {
                    prev = null
                    continue
                }
                builder.add(slot.key.text[0], slot.face.centerX(), slot.face.centerY())
                if (prev != null && pitch == 0f) pitch = slot.face.centerX() - prev.face.centerX()
                prev = slot
            }
        }
        return builder.build(pitch, theme.rowHeight)
    }

    private inner class GlideHost : GlideInput.Host {
        override fun glideKeyboard(): GlideKeyboard? = glideKeys ?: buildGlideKeyboard()?.also { glideKeys = it }

        override fun onGlideStarted(pointerId: Int) {
            val t = touches[pointerId] ?: return
            // The key lets go silently: Gboard gives no haptic, sound or preview while gliding. Done, so
            // nothing else (a Shift or ?123 chord let go first, rollover) types the key under the glide.
            t.done = true
            handler.removeCallbacks(t.longPress)
            pressed.remove(t.slot.key)
            releaseFade.remove(t.slot.key)
            overlay?.hidePreview(pointerId, linger = false)
            postInvalidateOnAnimation()
        }

        override fun onGlideReverted(pointerId: Int, x: Float, y: Float, retarget: Boolean) {
            val t = touches[pointerId] ?: return
            t.done = false
            if (retarget) slotAt(x, y)?.takeIf { isGlideLetter(it.key) }?.let { t.slot = it }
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

    // endregion

    private companion object {
        const val PRESS_FADE_MS = 75L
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

/**
 * Per-pointer lingering Material 3 key previews (65ms dwell + 45ms fade) and right-anchored
 * multi-row long-press accent popups drawn above the keyboard and strip.
 */
@SuppressLint("ViewConstructor")
class KeyOverlay(context: Context, private val theme: KeyboardTheme) : View(context) {
    private data class PreviewEntry(val rect: RectF, val label: String, var releaseAt: Long = 0L)

    private val previews = LinkedHashMap<Int, PreviewEntry>()
    private var choicesRect: RectF? = null
    private var choices: List<String> = emptyList()
    private var choiceCells: List<RectF> = emptyList()
    private var selected = 0

    private val bg = Paint(Paint.ANTI_ALIAS_FLAG)
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }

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

    fun showPreview(pointerId: Int, key: RectF, label: String) {
        val h = theme.dp(56f)
        val w = max(key.width() + theme.dp(12f), theme.dp(46f))
        val bottom = key.top - theme.dp(2f)
        val left = (key.centerX() - w / 2f).coerceIn(theme.dp(2f), max(theme.dp(2f), width - w - theme.dp(2f)))
        val top = max(0f, bottom - h)
        previews[pointerId] = PreviewEntry(RectF(round(left), round(top), round(left + w), round(top + h)), label)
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
        glideTrail.clear()
        hideChoices()
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val now = SystemClock.uptimeMillis()
        var needsNextFrame = glideTrail.draw(canvas, now)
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
            bg.color = theme.popup
            bg.alpha = alpha
            bg.setShadowLayer(theme.dp(5f), 0f, theme.dp(2f), ((0x32 * alpha) / 255) shl 24)
            canvas.drawRoundRect(r, theme.dp(12f), theme.dp(12f), bg)
            bg.clearShadowLayer()
            text.color = theme.onSpecialKey
            text.alpha = alpha
            text.typeface = theme.keyFace
            text.textSize = theme.sp(if (e.label.length > 1) 20f else 30f)
            val fm = text.fontMetrics
            canvas.drawText(e.label, r.centerX(), r.centerY() - (fm.ascent + fm.descent) / 2f, text)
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
        const val PREVIEW_FADE_MS = 45L
    }
}
