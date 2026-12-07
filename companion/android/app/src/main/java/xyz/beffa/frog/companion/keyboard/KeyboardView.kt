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
        fun onDeleteRelease()
        /** Whether a held Delete still has something to remove (no repeat buzz at the start of the field). */
        fun canDeleteBeforeCursor(): Boolean = true
        /** The space bar became a cursor trackpad, and stopped being one. */
        fun onCursorDragStart() {}
        fun onCursorDragEnd() {}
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

    var spaceLabel: String = ""
        set(value) {
            if (field != value) { field = value; invalidate() }
        }

    var locale: Locale = Locale.getDefault()

    var vibrateEnabled: Boolean = false

    private fun tickHaptic(constant: Int) {
        if (vibrateEnabled) performHapticFeedback(constant)
    }

    private class Slot(val key: Key, val hit: RectF, val face: RectF) {
        /** Press state lives on the slot, so touches and frames never box, hash or look up keys. */
        var pressed = false
        /** When the key was let go, for its fade back; 0 = not fading. */
        var releasedAt = 0L
    }

    private var slots: List<List<Slot>> = emptyList()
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
        val isPressed = slot.pressed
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
            val releasedAt = slot.releasedAt
            if (releasedAt != 0L) {
                val elapsed = now - releasedAt
                if (elapsed in 0 until PRESS_FADE_MS) {
                    fadeActive = true
                    val frac = 1f - (elapsed.toFloat() / PRESS_FADE_MS)
                    ColorUtils.blendARGB(restColor, pressColor, frac)
                } else {
                    slot.releasedAt = 0L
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

    /** Long-press delay for accents, space and globe; Gboard's default is 300 ms (a future setting). */
    var longPressDelayMs: Long
        get() = touchConfig.longPressMs
        set(value) {
            touchConfig.longPressMs = value.coerceIn(100L, 1_000L)
        }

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
        override fun showPreview(pointer: Int, slot: Slot) {
            overlay?.showPreview(pointer, faceInOverlay(slot), display(slot.key.text))
        }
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
        override fun commitChoice(text: String) {
            listener.onText(display(text))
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
        override fun trackpad(active: Boolean) {
            if (active) {
                listener.onCursorDragStart()
            } else {
                flushCursor()
                listener.onCursorDragEnd()
            }
            if (spaceTrackpadActive != active) {
                spaceTrackpadActive = active
                invalidate()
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
    }

    private val machine = KeyTouchMachine(board, output, touchConfig)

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
                    // A new gesture: any pointer still tracked lost its UP.
                    if (machine.pointerCount > 0) machine.cancelAll()
                    machine.down(event.getPointerId(0), event.getX(0), event.getY(0), event.eventTime)
                }
                MotionEvent.ACTION_POINTER_DOWN -> {
                    val i = event.actionIndex
                    machine.down(event.getPointerId(i), event.getX(i), event.getY(i), event.eventTime)
                }
                MotionEvent.ACTION_MOVE -> {
                    // Replay batched samples too, so fast flicks on the trackpad and slides lose no travel.
                    val history = event.historySize
                    for (i in 0 until event.pointerCount) {
                        val id = event.getPointerId(i)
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
                        machine.cancel(id)
                    } else {
                        machine.up(id, event.getX(i), event.getY(i), event.eventTime)
                    }
                }
                MotionEvent.ACTION_CANCEL -> machine.cancelAll()
            }
        } finally {
            dispatching = false
        }
        afterDispatch()
        return true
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
        spaceTrackpadActive = false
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
        const val PRESS_FADE_MS = 75L
        const val RESET_NONE = 0
        const val RESET_TOUCHES = 1
        const val RESET_ALL = 2
    }
}

/**
 * Key previews and long-press panels drawn above the keyboard and strip. Previews pop in, linger
 * 70 ms after release and shrink away ([PreviewTiming]); while a long-press panel is open the whole
 * keyboard is dimmed behind it, as Gboard does.
 */
@SuppressLint("ViewConstructor")
class KeyOverlay(context: Context, private val theme: KeyboardTheme) : View(context) {
    private class PreviewEntry {
        val rect = RectF()
        var label = ""
        var pointer = -1
        var shownAt = 0L
        var releaseAt = 0L
        var active = false
    }

    /** A small pool: a released preview keeps fading while the next key's preview shows; nothing is allocated per key. */
    private val previews = Array(MAX_PREVIEWS) { PreviewEntry() }
    private var choicesPanel: MoreKeysPanel? = null
    private var choicesDx = 0f
    private var choicesDy = 0f
    private var choices: List<String> = emptyList()
    private var selected = 0

    private val bg = Paint(Paint.ANTI_ALIAS_FLAG)
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val fm = Paint.FontMetrics()
    private val panelRect = RectF()
    private val cellRect = RectF()
    private val highlightRect = RectF()
    /** Gboard dims the keys and strip behind a long-press panel with the keyboard background at about 60%. */
    private val scrim = ColorUtils.setAlphaComponent(theme.background, SCRIM_ALPHA)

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
        val now = SystemClock.uptimeMillis()
        val h = theme.dp(56f)
        val w = max(key.width() + theme.dp(12f), theme.dp(46f))
        val bottom = key.top - theme.dp(2f)
        val left = (key.centerX() - w / 2f).coerceIn(theme.dp(2f), max(theme.dp(2f), width - w - theme.dp(2f)))
        val top = max(0f, bottom - h)
        val e = entryFor(pointerId, now)
        e.rect.set(round(left), round(top), round(left + w), round(top + h))
        // A bubble still fading at the same spot (the same key typed again) gives way to the new one.
        for (other in previews) {
            if (other !== e && other.active && other.releaseAt != 0L && other.rect == e.rect) other.active = false
        }
        e.label = label
        e.pointer = pointerId
        e.shownAt = now
        e.releaseAt = 0L
        e.active = true
        invalidate()
    }

    fun hidePreview(pointerId: Int, linger: Boolean = true) {
        val e = heldEntry(pointerId) ?: return
        if (linger) e.releaseAt = SystemClock.uptimeMillis() else e.active = false
        invalidate()
    }

    private fun heldEntry(pointerId: Int): PreviewEntry? {
        for (e in previews) if (e.active && e.releaseAt == 0L && e.pointer == pointerId) return e
        return null
    }

    /** The finger's own bubble (it moves when the finger slides), else a free one, else the one fading out longest. */
    private fun entryFor(pointerId: Int, now: Long): PreviewEntry {
        heldEntry(pointerId)?.let { return it }
        var pick: PreviewEntry? = null
        for (e in previews) {
            if (!e.active || PreviewTiming.isGone(now, e.releaseAt)) return e
            if (e.releaseAt != 0L && (pick == null || e.releaseAt < pick.releaseAt)) pick = e
        }
        return pick ?: previews[0]
    }

    /** Shows [panel] (laid out in keyboard coordinates, offset by [dx], [dy] into this view) with the default selected. */
    fun showChoices(panel: MoreKeysPanel, dx: Float, dy: Float, items: List<String>) {
        choicesPanel = panel
        choicesDx = dx
        choicesDy = dy
        choices = items
        selected = panel.selected
        invalidate()
    }

    /** [i] is -1 when nothing is selected. */
    fun selectChoice(i: Int) {
        if (i != selected) {
            selected = i
            invalidate()
        }
    }

    fun hideChoices() {
        if (choicesPanel != null) {
            choicesPanel = null
            choices = emptyList()
            invalidate()
        }
    }

    fun clearAll() {
        for (e in previews) e.active = false
        hideChoices()
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val now = SystemClock.uptimeMillis()
        var needsNextFrame = false
        for (e in previews) {
            if (!e.active) continue
            if (PreviewTiming.isGone(now, e.releaseAt)) {
                e.active = false
                continue
            }
            if (PreviewTiming.isAnimating(now, e.shownAt, e.releaseAt)) needsNextFrame = true
            val alpha = (PreviewTiming.alpha(now, e.releaseAt) * 255f).toInt().coerceIn(0, 255)
            val scale = PreviewTiming.scale(now, e.shownAt, e.releaseAt)
            val r = e.rect
            val saved = canvas.save()
            canvas.scale(scale, scale, r.centerX(), r.bottom)
            bg.color = theme.popup
            bg.alpha = alpha
            bg.setShadowLayer(theme.dp(5f), 0f, theme.dp(2f), ((0x32 * alpha) / 255) shl 24)
            canvas.drawRoundRect(r, theme.dp(12f), theme.dp(12f), bg)
            bg.clearShadowLayer()
            text.color = theme.onSpecialKey
            text.alpha = alpha
            text.typeface = theme.keyFace
            text.textSize = theme.sp(if (e.label.length > 1) 20f else 30f)
            text.getFontMetrics(fm)
            canvas.drawText(e.label, r.centerX(), r.centerY() - (fm.ascent + fm.descent) / 2f, text)
            canvas.restoreToCount(saved)
        }
        bg.alpha = 255
        text.alpha = 255

        val panel = choicesPanel
        if (panel != null) {
            canvas.drawColor(scrim)
            val dx = choicesDx
            val dy = choicesDy
            panelRect.set(panel.left + dx, panel.top + dy, panel.right + dx, panel.bottom + dy)
            bg.color = theme.popup
            bg.setShadowLayer(theme.dp(8f), 0f, theme.dp(3f), 0x44000000)
            canvas.drawRoundRect(panelRect, theme.dp(14f), theme.dp(14f), bg)
            bg.clearShadowLayer()
            val count = min(choices.size, panel.count)
            for (i in 0 until count) {
                val s = choices[i]
                cellRect.set(panel.cellLeft(i) + dx, panel.cellTop(i) + dy, panel.cellRight(i) + dx, panel.cellBottom(i) + dy)
                if (i == selected) {
                    bg.color = theme.accent
                    highlightRect.set(cellRect)
                    highlightRect.inset(theme.dp(2f), theme.dp(2f))
                    canvas.drawRoundRect(highlightRect, theme.dp(10f), theme.dp(10f), bg)
                }
                text.color = if (i == selected) theme.onAccent else theme.onSpecialKey
                text.typeface = theme.keyFace
                text.textSize = theme.sp(if (s.length > 2) 15f else 22f)
                text.getFontMetrics(fm)
                canvas.drawText(s, cellRect.centerX(), cellRect.centerY() - (fm.ascent + fm.descent) / 2f, text)
            }
        }
        if (needsNextFrame) postInvalidateOnAnimation()
    }

    private companion object {
        const val MAX_PREVIEWS = 8
        const val SCRIM_ALPHA = 153
    }
}
