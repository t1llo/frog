package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Handler
import android.os.Looper
import android.view.MotionEvent
import android.view.View
import java.util.Locale
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

enum class ShiftState { OFF, ON, LOCKED }

/** What the Enter key shows; the service picks it from the editor's action. */
enum class EnterLook { NEWLINE, SEARCH, SEND, NEXT, DONE, GO }

/**
 * The key area: draws a [KeyboardLayout] and turns touches into key events. Built on a plain View, not
 * Compose, so a key press reaches the editor within one frame.
 *
 * Gboard-like touch rules: letters type on release (so a long press can open accents), a second finger
 * landing types the first finger's key at once (fast two-thumb typing), sliding along the space bar moves
 * the cursor, delete repeats and then deletes whole words, and Shift tapped twice locks caps.
 */
@SuppressLint("ViewConstructor")
class KeyboardView(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {

    interface Listener {
        fun onKeyFeedback()
        fun onText(text: String)
        fun onDelete(repeat: Int)
        fun onDeleteWord()
        fun onSpace()
        fun onEnter()
        fun onShiftTap()
        fun onShiftDoubleTap()
        fun onSwitch(type: KeyType)
        fun onCursor(delta: Int)
        fun onSpaceLongPress()
        fun onDeleteRelease()
    }

    /** Draws key previews and accent popups above the keys, including over the suggestion strip. */
    var overlay: KeyOverlay? = null

    var layout: KeyboardLayout = Layouts.letters(FieldKind.TEXT, false)
        set(value) {
            if (field == value) return
            cancelAll()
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

    private class Slot(val key: Key, val hit: RectF, val face: RectF)

    private var slots: List<List<Slot>> = emptyList()
    private val pressed = HashSet<Key>()

    private val keyPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val shadowPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val labelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val hintPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val mediumFace = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    private val shadowRect = RectF()

    private val handler = Handler(Looper.getMainLooper())

    init {
        isHapticFeedbackEnabled = true
    }

    // region layout and drawing

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val height = (layout.rows.size * theme.rowHeight + theme.dp(4f)).toInt()
        setMeasuredDimension(width, height)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) = computeRects()

    private fun computeRects() {
        if (width == 0) return
        val side = theme.sidePadding
        val usable = (width - side * 2f).coerceAtLeast(1f)
        val unit = usable / layout.units
        val gapX = if (layout.units > 10.5f) theme.dp(2.0f) else theme.gapX
        val top = theme.dp(2f)
        slots = layout.rows.mapIndexed { r, row ->
            var x = side + layout.indent[r] * unit
            val y = top + r * theme.rowHeight
            row.mapIndexed { i, key ->
                val w = key.width * unit
                // Hit areas reach the edges and fill the indent, so a touch never lands between keys.
                val hit = RectF(
                    if (i == 0) 0f else x,
                    if (r == 0) 0f else y,
                    if (i == row.lastIndex) width.toFloat() else x + w,
                    if (r == layout.rows.lastIndex) height.toFloat() else y + theme.rowHeight,
                )
                val face = RectF(x + gapX, y + theme.gapY, x + w - gapX, y + theme.rowHeight - theme.gapY)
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
        (key.type != KeyType.CHAR && key.type != KeyType.SPACE && key.type != KeyType.EMOJI && key.type != KeyType.LANGUAGE) ||
            isBottomPunctuation(key, rowIndex)

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.background)
        slots.forEachIndexed { rowIndex, row ->
            for (slot in row) drawKey(canvas, slot, rowIndex)
        }
    }

    private fun drawKey(canvas: Canvas, slot: Slot, rowIndex: Int) {
        val key = slot.key
        val face = slot.face
        val isEnter = key.type == KeyType.ENTER
        val isShiftActive = key.type == KeyType.SHIFT && shift != ShiftState.OFF
        val radius = if (isPill(key)) face.height() / 2f else theme.radius
        val isPressed = key in pressed

        keyPaint.color = when {
            isPressed -> theme.pressedKey
            isEnter -> theme.enterKey
            isShiftActive -> theme.accent
            isSpecial(key, rowIndex) -> theme.specialKey
            else -> theme.key
        }
        canvas.drawRoundRect(face, radius, radius, keyPaint)

        val cx = face.centerX()
        val cy = face.centerY()
        val icon = min(face.height() * 0.50f, theme.dp(23f))
        when (key.type) {
            KeyType.CHAR -> {
                val text = display(key.text)
                labelPaint.color = theme.ink
                labelPaint.typeface = Typeface.DEFAULT
                val charSp = when {
                    text.length > 1 -> 15.5f
                    isBottomPunctuation(key, rowIndex) -> 21f
                    layout.units > 10.5f -> 20.5f
                    else -> 23f
                }
                labelPaint.textSize = theme.sp(charSp)
                drawCentered(canvas, text, cx, cy, labelPaint)
                key.hint?.let { hint ->
                    hintPaint.color = theme.hintInk
                    hintPaint.textSize = theme.sp(10.5f)
                    canvas.drawText(hint, face.right - theme.dp(5.5f), face.top + theme.sp(12f), hintPaint)
                }
            }
            KeyType.SHIFT -> Icons.draw(
                canvas,
                when (shift) {
                    ShiftState.OFF -> Icons.Kind.SHIFT
                    ShiftState.ON -> Icons.Kind.SHIFT_ON
                    ShiftState.LOCKED -> Icons.Kind.SHIFT_LOCKED
                },
                cx, cy, icon, if (isShiftActive) theme.onAccent else theme.ink, iconPaint,
            )
            KeyType.DELETE -> Icons.draw(canvas, Icons.Kind.DELETE, cx, cy, icon, theme.ink, iconPaint)
            KeyType.EMOJI -> Icons.draw(canvas, Icons.Kind.EMOJI, cx, cy, icon * 0.92f, theme.ink, iconPaint)
            KeyType.LANGUAGE -> Icons.draw(canvas, Icons.Kind.GLOBE, cx, cy, icon * 0.92f, theme.ink, iconPaint)
            KeyType.ENTER -> {
                val kind = when (enterLook) {
                    EnterLook.NEWLINE -> Icons.Kind.ENTER
                    EnterLook.SEARCH -> Icons.Kind.SEARCH
                    EnterLook.SEND -> Icons.Kind.SEND
                    EnterLook.NEXT, EnterLook.GO -> Icons.Kind.NEXT
                    EnterLook.DONE -> Icons.Kind.DONE
                }
                Icons.draw(canvas, kind, cx, cy, icon, theme.onEnterKey, iconPaint)
            }
            KeyType.SPACE -> if (spaceLabel.isNotEmpty() && face.width() > theme.dp(90f)) {
                labelPaint.color = theme.muted
                labelPaint.typeface = Typeface.DEFAULT
                labelPaint.textSize = theme.sp(12f)
                drawCentered(canvas, spaceLabel, cx, cy, labelPaint)
            }
            else -> {
                labelPaint.color = theme.ink
                labelPaint.typeface = mediumFace
                labelPaint.textSize = theme.sp(14.5f)
                drawCentered(canvas, key.text, cx, cy, labelPaint)
            }
        }
    }

    private fun drawCentered(canvas: Canvas, text: String, cx: Float, cy: Float, paint: Paint) {
        val fm = paint.fontMetrics
        canvas.drawText(text, cx, cy - (fm.ascent + fm.descent) / 2, paint)
    }

    /** A character as typed now: upper case while Shift is on. */
    fun display(text: String): String = if (shift != ShiftState.OFF && layout.name == "letters") text.uppercase(locale) else text

    // endregion

    // region touch

    private inner class Touch(val id: Int, var slot: Slot, val downX: Float) {
        var done = false
        var longPressed = false
        var choices: List<String> = emptyList()
        var choice = 0
        var dragging = false
        var cursorAnchorX = downX
        var deleteRepeats = 0
        val longPress = Runnable { onLongPress(this) }
        val repeat = object : Runnable {
            override fun run() {
                deleteRepeats++
                listener.onDelete(deleteRepeats)
                handler.postDelayed(this, if (deleteRepeats > 12) REPEAT_FAST_MS else REPEAT_MS)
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
                touches.remove(event.getPointerId(i))?.let { up(it) }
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

    private fun down(id: Int, x: Float, y: Float, time: Long) {
        val slot = slotAt(x, y) ?: return
        // Rollover: a new finger types the key still held by another finger.
        touches.values.filter { it.slot.key.type == KeyType.CHAR && !it.done && !it.longPressed }.forEach { other ->
            commitChar(other)
        }
        val touch = Touch(id, slot, x)
        touches[id] = touch
        press(slot.key, true)
        listener.onKeyFeedback()
        when (slot.key.type) {
            KeyType.CHAR -> {
                overlay?.showPreview(faceInOverlay(slot), display(slot.key.text))
                if (slot.key.popup.isNotEmpty()) handler.postDelayed(touch.longPress, LONG_PRESS_MS)
            }
            KeyType.DELETE -> {
                listener.onDelete(0)
                handler.postDelayed(touch.repeat, REPEAT_START_MS)
            }
            KeyType.SHIFT -> {
                if (time - lastShiftTap < DOUBLE_TAP_MS) {
                    lastShiftTap = 0
                    listener.onShiftDoubleTap()
                } else {
                    lastShiftTap = time
                    listener.onShiftTap()
                }
            }
            KeyType.TO_SYMBOLS, KeyType.TO_LETTERS, KeyType.TO_MORE_SYMBOLS, KeyType.TO_NUMBERS, KeyType.EMOJI -> {
                touch.done = true
                listener.onSwitch(slot.key.type)
            }
            KeyType.LANGUAGE -> handler.postDelayed(touch.longPress, SPACE_LONG_PRESS_MS)
            KeyType.SPACE -> handler.postDelayed(touch.longPress, SPACE_LONG_PRESS_MS)
            KeyType.ENTER -> Unit
        }
    }

    private fun move(t: Touch, x: Float, y: Float) {
        when {
            t.longPressed && t.choices.isNotEmpty() -> {
                val idx = overlay?.choiceAt(x + overlayDx()) ?: 0
                if (idx != t.choice) {
                    t.choice = idx
                    overlay?.selectChoice(idx)
                }
            }
            t.slot.key.type == KeyType.SPACE -> {
                val step = theme.dp(CURSOR_STEP_DP)
                if (!t.dragging && abs(x - t.downX) > theme.dp(14f)) {
                    t.dragging = true
                    t.cursorAnchorX = x
                    handler.removeCallbacks(t.longPress)
                }
                if (t.dragging) {
                    val steps = ((x - t.cursorAnchorX) / step).toInt()
                    if (steps != 0) {
                        t.cursorAnchorX += steps * step
                        performHapticFeedback(android.view.HapticFeedbackConstants.CLOCK_TICK)
                        listener.onCursor(steps)
                    }
                }
            }
            t.slot.key.type == KeyType.DELETE -> {
                // Swipe left on Delete to delete whole words, Gboard-style.
                val step = theme.dp(WORD_DELETE_STEP_DP)
                if (!t.dragging && t.downX - x > theme.dp(20f)) {
                    t.dragging = true
                    t.cursorAnchorX = x
                    handler.removeCallbacks(t.repeat)
                    performHapticFeedback(android.view.HapticFeedbackConstants.CLOCK_TICK)
                    listener.onDeleteWord()
                } else if (t.dragging && t.cursorAnchorX - x >= step) {
                    t.cursorAnchorX -= step
                    performHapticFeedback(android.view.HapticFeedbackConstants.CLOCK_TICK)
                    listener.onDeleteWord()
                }
            }
            t.slot.key.type == KeyType.CHAR && !t.done -> {
                // Sliding to a neighbour before release types the neighbour, as on Gboard.
                val now = slotAt(x, y) ?: return
                if (now !== t.slot && now.key.type == KeyType.CHAR) {
                    press(t.slot.key, false)
                    handler.removeCallbacks(t.longPress)
                    t.slot = now
                    press(now.key, true)
                    overlay?.showPreview(faceInOverlay(now), display(now.key.text))
                    if (now.key.popup.isNotEmpty()) handler.postDelayed(t.longPress, LONG_PRESS_MS)
                }
            }
        }
    }

    private fun up(t: Touch) {
        handler.removeCallbacks(t.longPress)
        handler.removeCallbacks(t.repeat)
        press(t.slot.key, false)
        when (t.slot.key.type) {
            KeyType.CHAR -> {
                if (t.longPressed) {
                    t.choices.getOrNull(t.choice)?.let { listener.onText(display(it)) }
                    overlay?.hideChoices()
                } else {
                    commitChar(t)
                }
                overlay?.hidePreview()
            }
            KeyType.SPACE -> if (!t.dragging && !t.longPressed) listener.onSpace()
            KeyType.LANGUAGE -> if (!t.longPressed) listener.onSwitch(KeyType.LANGUAGE)
            KeyType.ENTER -> listener.onEnter()
            KeyType.DELETE -> listener.onDeleteRelease()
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
                listener.onSpaceLongPress()
            }
            KeyType.CHAR -> {
                t.longPressed = true
                t.choices = t.slot.key.popup
                t.choice = 0
                performHapticFeedback(android.view.HapticFeedbackConstants.LONG_PRESS)
                overlay?.hidePreview()
                overlay?.showChoices(faceInOverlay(t.slot), t.choices.map(::display))
            }
            else -> Unit
        }
    }

    fun cancelAll() {
        for (t in touches.values) {
            handler.removeCallbacks(t.longPress)
            handler.removeCallbacks(t.repeat)
        }
        touches.clear()
        pressed.clear()
        overlay?.hidePreview()
        overlay?.hideChoices()
        invalidate()
    }

    override fun onDetachedFromWindow() {
        cancelAll()
        super.onDetachedFromWindow()
    }

    private fun press(key: Key, down: Boolean) {
        if (down) pressed.add(key) else pressed.remove(key)
        invalidate()
    }

    private val loc = IntArray(2)
    private val overlayLoc = IntArray(2)

    private fun overlayDx(): Float {
        val o = overlay ?: return 0f
        getLocationInWindow(loc)
        o.getLocationInWindow(overlayLoc)
        return (loc[0] - overlayLoc[0]).toFloat()
    }

    private fun faceInOverlay(slot: Slot): RectF {
        val o = overlay ?: return RectF(slot.face)
        getLocationInWindow(loc)
        o.getLocationInWindow(overlayLoc)
        return RectF(slot.face).apply { offset((loc[0] - overlayLoc[0]).toFloat(), (loc[1] - overlayLoc[1]).toFloat()) }
    }

    // endregion

    private companion object {
        const val LONG_PRESS_MS = 320L
        const val SPACE_LONG_PRESS_MS = 550L
        const val DOUBLE_TAP_MS = 320L
        const val REPEAT_START_MS = 380L
        const val REPEAT_MS = 55L
        const val REPEAT_FAST_MS = 90L
        const val CURSOR_STEP_DP = 11f
        const val WORD_DELETE_STEP_DP = 24f
    }
}

/** Key previews and the long-press accent row, drawn above everything in the keyboard window. */
@SuppressLint("ViewConstructor")
class KeyOverlay(context: Context, private val theme: KeyboardTheme) : View(context) {
    private var preview: RectF? = null
    private var previewText = ""
    private var choicesRect: RectF? = null
    private var choices: List<String> = emptyList()
    private var selected = 0
    private var cell = 0f

    private val bg = Paint(Paint.ANTI_ALIAS_FLAG)
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }

    init {
        isClickable = false
        isFocusable = false
    }

    override fun onTouchEvent(event: MotionEvent?) = false

    /** Takes no room of its own: the parent stretches it over the strip and keys once they are measured. */
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val h = if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.EXACTLY) MeasureSpec.getSize(heightMeasureSpec) else 0
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), h)
    }

    fun showPreview(key: RectF, label: String) {
        val h = theme.dp(54f)
        val w = max(key.width() + theme.dp(10f), theme.dp(42f))
        val bottom = key.top + theme.dp(4f)
        val left = (key.centerX() - w / 2).coerceIn(0f, max(0f, width - w))
        preview = RectF(left, max(0f, bottom - h), left + w, bottom)
        previewText = label
        invalidate()
    }

    fun hidePreview() {
        if (preview != null) { preview = null; invalidate() }
    }

    fun showChoices(key: RectF, items: List<String>) {
        choices = items
        selected = 0
        cell = max(key.width(), theme.dp(34f))
        val w = cell * items.size + theme.dp(8f)
        val h = theme.dp(50f)
        val bottom = key.top + theme.dp(4f)
        var left = key.left - theme.dp(4f)
        if (left + w > width) left = width - w
        left = max(0f, left)
        choicesRect = RectF(left, max(0f, bottom - h), left + w, bottom)
        invalidate()
    }

    /** Index of the choice under [x] (overlay coordinates). */
    fun choiceAt(x: Float): Int {
        val r = choicesRect ?: return 0
        return floor((x - r.left - theme.dp(4f)) / cell).toInt().coerceIn(0, max(0, choices.lastIndex))
    }

    fun selectChoice(i: Int) {
        selected = i
        invalidate()
    }

    fun hideChoices() {
        if (choicesRect != null) { choicesRect = null; choices = emptyList(); invalidate() }
    }

    override fun onDraw(canvas: Canvas) {
        preview?.let { r ->
            bg.color = theme.popup
            bg.setShadowLayer(theme.dp(6f), 0f, theme.dp(2f), 0x40000000)
            canvas.drawRoundRect(r, theme.dp(10f), theme.dp(10f), bg)
            bg.clearShadowLayer()
            text.color = theme.ink
            text.textSize = theme.sp(if (previewText.length > 1) 20f else 28f)
            val fm = text.fontMetrics
            canvas.drawText(previewText, r.centerX(), r.centerY() - (fm.ascent + fm.descent) / 2, text)
        }
        choicesRect?.let { r ->
            bg.color = theme.popup
            bg.setShadowLayer(theme.dp(8f), 0f, theme.dp(3f), 0x48000000)
            canvas.drawRoundRect(r, theme.dp(10f), theme.dp(10f), bg)
            bg.clearShadowLayer()
            choices.forEachIndexed { i, s ->
                val cellRect = RectF(r.left + theme.dp(4f) + i * cell, r.top + theme.dp(4f), r.left + theme.dp(4f) + (i + 1) * cell, r.bottom - theme.dp(4f))
                if (i == selected) {
                    bg.color = theme.accent
                    canvas.drawRoundRect(cellRect, theme.dp(7f), theme.dp(7f), bg)
                }
                text.color = if (i == selected) theme.onAccent else theme.ink
                text.textSize = theme.sp(if (s.length > 2) 15f else 20f)
                val fm = text.fontMetrics
                canvas.drawText(s, cellRect.centerX(), cellRect.centerY() - (fm.ascent + fm.descent) / 2, text)
            }
        }
    }
}
