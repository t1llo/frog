package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.RectF
import android.text.TextPaint
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import androidx.core.graphics.ColorUtils
import kotlin.math.roundToInt

/**
 * Gboard's Resize mode, in the keys' place: a framed area with a handle on its top edge. Dragging
 * the handle (or anywhere in the frame) makes the keyboard taller or shorter live; Done keeps the
 * new height, Reset goes back to normal. The scale is applied to the key rows on Done.
 *
 * For the floating keyboard the frame also has handles on its left and right edges: dragging one
 * narrows or widens the card live, both edges moving together around its centre.
 */
@SuppressLint("ViewConstructor")
class ResizePanel(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {

    interface Listener {
        fun onResizeDone(scale: Float)

        /**
         * Floating only: the card's width, as a fraction of the screen, changed. [settled] is false
         * while a side handle is being dragged and true once the finger lifts (or on Reset).
         */
        fun onResizeWidth(fraction: Float, settled: Boolean)
    }

    /** The scale being edited. */
    var scale = KeyboardResize.DEFAULT_SCALE
        private set

    /** The floating card's width fraction being edited, or NaN when the keyboard is docked. */
    var widthFraction = Float.NaN
        private set

    private val floating get() = !widthFraction.isNaN()
    private var screenWidth = 0
    private var heightAtScale1 = 0

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val framePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        pathEffect = DashPathEffect(floatArrayOf(theme.dp(6f), theme.dp(4f)), 0f)
    }
    private val textPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val fm = Paint.FontMetrics()
    private val frame = RectF()
    private val resetRect = RectF()
    private val doneRect = RectF()

    private var dragging = false
    /** What the drag changes: the height, or the width from the left (-1) or right (+1) edge. */
    private var widthEdge = 0
    private var startX = 0f
    private var startY = 0f
    private var startScale = 1f
    private var startWidth = 1f
    private var startHeight = 0
    private var pressed = 0 // 0 none, 1 reset, 2 done
    private var msgPct = -1
    private var msg = ""

    /**
     * Starts editing a key area that is [keysHeight] px tall at [current] scale. For the floating
     * keyboard, [floatingWidth] is the card's width fraction of a [screenWidthPx] wide screen.
     */
    fun start(keysHeight: Int, current: Float, floatingWidth: Float = Float.NaN, screenWidthPx: Int = 0) {
        scale = KeyboardResize.clamp(current)
        heightAtScale1 = (keysHeight / scale).roundToInt()
        widthFraction = if (floatingWidth.isNaN()) Float.NaN else FloatingState.clampWidth(floatingWidth)
        screenWidth = screenWidthPx
        dragging = false
        widthEdge = 0
        msgPct = -1
        requestLayout()
        invalidate()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val h = if (heightAtScale1 > 0) KeyboardResize.heightFor(heightAtScale1, scale) else (theme.rowHeight * 4).toInt()
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), h)
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.background)
        val inset = theme.dp(6f)
        frame.set(inset, inset + theme.dp(4f), width - inset, height - inset)
        paint.color = ColorUtils.setAlphaComponent(theme.accent, if (dragging) 0x2E else 0x1A)
        canvas.drawRoundRect(frame, theme.dp(12f), theme.dp(12f), paint)
        framePaint.color = theme.accent
        framePaint.strokeWidth = theme.dp(2f)
        canvas.drawRoundRect(frame, theme.dp(12f), theme.dp(12f), framePaint)

        // Top handle.
        val hw = theme.dp(56f)
        val hh = theme.dp(6f)
        paint.color = theme.accent
        val cx = width / 2f
        canvas.drawRoundRect(cx - hw / 2f, frame.top - hh / 2f, cx + hw / 2f, frame.top + hh / 2f, hh / 2f, hh / 2f, paint)
        if (floating) {
            // Side handles: the floating card's width.
            val cy = frame.centerY() - theme.dp(24f)
            val sh = theme.dp(40f)
            canvas.drawRoundRect(frame.left - hh / 2f, cy - sh / 2f, frame.left + hh / 2f, cy + sh / 2f, hh / 2f, hh / 2f, paint)
            canvas.drawRoundRect(frame.right - hh / 2f, cy - sh / 2f, frame.right + hh / 2f, cy + sh / 2f, hh / 2f, hh / 2f, paint)
        }

        textPaint.typeface = theme.keyFace
        textPaint.textSize = theme.sp(14f)
        textPaint.color = theme.muted
        textPaint.getFontMetrics(fm)
        val pct = (scale * 100).roundToInt()
        if (pct != msgPct) {
            msgPct = pct
            val hint = if (floating) "Drag the edges to resize" else "Drag the top edge to resize"
            msg = if (pct == 100) hint else "$hint · $pct%"
        }
        canvas.drawText(msg, cx, frame.top + (frame.height() - theme.dp(48f)) / 2f - (fm.ascent + fm.descent) / 2f, textPaint)

        // Reset and Done.
        val bh = theme.dp(36f)
        val bw = theme.dp(96f)
        val by = frame.bottom - theme.dp(14f) - bh
        resetRect.set(cx - theme.dp(6f) - bw, by, cx - theme.dp(6f), by + bh)
        doneRect.set(cx + theme.dp(6f), by, cx + theme.dp(6f) + bw, by + bh)
        drawButton(canvas, resetRect, "Reset", primary = false, isPressed = pressed == 1)
        drawButton(canvas, doneRect, "Done", primary = true, isPressed = pressed == 2)
    }

    private fun drawButton(canvas: Canvas, r: RectF, label: String, primary: Boolean, isPressed: Boolean) {
        paint.color = when {
            primary && isPressed -> ColorUtils.blendARGB(theme.accent, theme.ink, 0.15f)
            primary -> theme.accent
            isPressed -> theme.pressedPanelTonal
            else -> theme.panelTonal
        }
        canvas.drawRoundRect(r, r.height() / 2f, r.height() / 2f, paint)
        textPaint.typeface = theme.keyMediumFace
        textPaint.textSize = theme.sp(14f)
        textPaint.color = if (primary) theme.onAccent else theme.onPanelTonal
        textPaint.getFontMetrics(fm)
        canvas.drawText(label, r.centerX(), r.centerY() - (fm.ascent + fm.descent) / 2f, textPaint)
    }

    private fun hitButton(x: Float, y: Float): Int {
        val slop = theme.dp(6f)
        return when {
            x in resetRect.left - slop..resetRect.right + slop && y in resetRect.top - slop..resetRect.bottom + slop -> 1
            x in doneRect.left - slop..doneRect.right + slop && y in doneRect.top - slop..doneRect.bottom + slop -> 2
            else -> 0
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                pressed = hitButton(event.x, event.y)
                if (pressed == 0) {
                    dragging = true
                    // Raw coordinates: the view itself moves while the window resizes under the finger.
                    startX = event.rawX
                    startY = event.rawY
                    startScale = scale
                    startWidth = widthFraction
                    startHeight = height
                    val edge = theme.dp(EDGE_DP)
                    widthEdge = when {
                        !floating -> 0
                        event.x < edge -> -1
                        event.x > width - edge -> 1
                        else -> 0
                    }
                }
                if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                invalidate()
            }
            MotionEvent.ACTION_MOVE -> {
                if (dragging && widthEdge != 0) {
                    val next = FloatingState.widthForDrag(startWidth, (event.rawX - startX) * widthEdge, screenWidth)
                    if (next != widthFraction) {
                        widthFraction = next
                        listener.onResizeWidth(next, settled = false)
                    }
                } else if (dragging) {
                    val next = KeyboardResize.scaleForDrag(startScale, startHeight, startY - event.rawY)
                    if (next != scale) {
                        val snapped = next == KeyboardResize.DEFAULT_SCALE && scale != KeyboardResize.DEFAULT_SCALE
                        scale = next
                        if (snapped && theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                        requestLayout()
                        invalidate()
                    }
                } else if (pressed != 0 && hitButton(event.x, event.y) != pressed) {
                    pressed = 0
                    invalidate()
                }
            }
            MotionEvent.ACTION_UP -> {
                val p = pressed
                val widthDrag = dragging && widthEdge != 0
                pressed = 0
                dragging = false
                widthEdge = 0
                invalidate()
                if (widthDrag) listener.onResizeWidth(widthFraction, settled = true)
                when (p) {
                    1 -> {
                        scale = KeyboardResize.DEFAULT_SCALE
                        requestLayout()
                        if (floating) {
                            widthFraction = FloatingState.DEFAULT_WIDTH
                            listener.onResizeWidth(widthFraction, settled = true)
                        }
                    }
                    2 -> listener.onResizeDone(scale)
                }
            }
            MotionEvent.ACTION_CANCEL -> {
                val widthDrag = dragging && widthEdge != 0
                pressed = 0
                dragging = false
                widthEdge = 0
                invalidate()
                if (widthDrag) listener.onResizeWidth(widthFraction, settled = true)
            }
        }
        return true
    }

    private companion object {
        /** A drag starting this close to a side edge resizes the floating card's width. */
        const val EDGE_DP = 32f
    }
}
