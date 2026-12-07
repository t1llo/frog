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
 */
@SuppressLint("ViewConstructor")
class ResizePanel(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {

    interface Listener {
        fun onResizeDone(scale: Float)
    }

    /** The scale being edited. */
    var scale = KeyboardResize.DEFAULT_SCALE
        private set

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
    private var startY = 0f
    private var startScale = 1f
    private var startHeight = 0
    private var pressed = 0 // 0 none, 1 reset, 2 done
    private var msgPct = -1
    private var msg = ""

    /** Starts editing a key area that is [keysHeight] px tall at [current] scale. */
    fun start(keysHeight: Int, current: Float) {
        scale = KeyboardResize.clamp(current)
        heightAtScale1 = (keysHeight / scale).roundToInt()
        dragging = false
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

        textPaint.typeface = theme.keyFace
        textPaint.textSize = theme.sp(14f)
        textPaint.color = theme.muted
        textPaint.getFontMetrics(fm)
        val pct = (scale * 100).roundToInt()
        if (pct != msgPct) {
            msgPct = pct
            msg = if (pct == 100) "Drag the top edge to resize" else "Drag the top edge to resize · $pct%"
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
            isPressed -> theme.pressedSpecialKey
            else -> theme.specialKey
        }
        canvas.drawRoundRect(r, r.height() / 2f, r.height() / 2f, paint)
        textPaint.typeface = theme.keyMediumFace
        textPaint.textSize = theme.sp(14f)
        textPaint.color = if (primary) theme.onAccent else theme.onSpecialKey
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
                    // Raw Y: the view itself moves while the window resizes under the finger.
                    startY = event.rawY
                    startScale = scale
                    startHeight = height
                }
                if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                invalidate()
            }
            MotionEvent.ACTION_MOVE -> {
                if (dragging) {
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
                pressed = 0
                dragging = false
                invalidate()
                when (p) {
                    1 -> {
                        scale = KeyboardResize.DEFAULT_SCALE
                        requestLayout()
                    }
                    2 -> listener.onResizeDone(scale)
                }
            }
            MotionEvent.ACTION_CANCEL -> {
                pressed = 0
                dragging = false
                invalidate()
            }
        }
        return true
    }
}
