package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.text.TextPaint
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View

/**
 * Gboard's Text editing panel, in the keys' place: an arrow pad around a Select toggle with Home and
 * End below it on the left, and Select all, Copy, Paste and Backspace down the right. Arrows and
 * Backspace repeat while held. The service applies each [TextEditAction] through [TextEditState].
 */
@SuppressLint("ViewConstructor")
class TextEditPanel(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {

    interface Listener {
        fun onTextEdit(action: TextEditAction)
    }

    var fixedHeight = 0
        set(value) { if (field != value) { field = value; requestLayout() } }

    /** Whether Select is on (the arrows extend the selection). */
    var selecting = false
        set(value) { if (field != value) { field = value; invalidate() } }

    private class Cell(val action: TextEditAction, val rect: RectF = RectF())

    private val cells = listOf(
        Cell(TextEditAction.UP), Cell(TextEditAction.LEFT), Cell(TextEditAction.SELECT), Cell(TextEditAction.RIGHT),
        Cell(TextEditAction.DOWN), Cell(TextEditAction.HOME), Cell(TextEditAction.END),
        Cell(TextEditAction.SELECT_ALL), Cell(TextEditAction.COPY), Cell(TextEditAction.PASTE), Cell(TextEditAction.BACKSPACE),
    )
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val textPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val fm = Paint.FontMetrics()
    private val handler = Handler(Looper.getMainLooper())
    private var pressed: Cell? = null
    private var pointerId = -1

    private val repeat = object : Runnable {
        override fun run() {
            val c = pressed ?: return
            listener.onTextEdit(c.action)
            handler.postDelayed(this, REPEAT_MS)
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val h = if (fixedHeight > 0) fixedHeight else (theme.rowHeight * 4).toInt()
        setMeasuredDimension(w, h)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        val m = theme.metrics
        val pad = m.sidePad + m.halfGap
        val gx = m.halfGap * 2f
        val gy = m.padRows.gap
        val top = gy / 2f
        val rowH = (h - gy) / 4f
        val unit = (w - pad * 2f) / 4.4f
        val leftW = unit * 3f
        val colW = leftW / 3f
        val rightL = pad + leftW
        fun place(c: Cell, l: Float, row: Int, r: Float, rows: Int = 1) =
            c.rect.set(l + gx / 2f, top + row * rowH + gy / 2f, r - gx / 2f, top + (row + rows) * rowH - gy / 2f)
        for (c in cells) {
            when (c.action) {
                TextEditAction.UP -> place(c, pad, 0, pad + leftW)
                TextEditAction.LEFT -> place(c, pad, 1, pad + colW)
                TextEditAction.SELECT -> place(c, pad + colW, 1, pad + colW * 2f)
                TextEditAction.RIGHT -> place(c, pad + colW * 2f, 1, pad + leftW)
                TextEditAction.DOWN -> place(c, pad, 2, pad + leftW)
                TextEditAction.HOME -> place(c, pad, 3, pad + leftW / 2f)
                TextEditAction.END -> place(c, pad + leftW / 2f, 3, pad + leftW)
                TextEditAction.SELECT_ALL -> place(c, rightL, 0, w - pad)
                TextEditAction.COPY -> place(c, rightL, 1, w - pad)
                TextEditAction.PASTE -> place(c, rightL, 2, w - pad)
                TextEditAction.BACKSPACE -> place(c, rightL, 3, w - pad)
            }
        }
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.background)
        textPaint.textSize = theme.sp(15f)
        val iconBox = theme.dp(24f)
        for (c in cells) {
            val isPressed = pressed === c
            val select = c.action == TextEditAction.SELECT
            val special = select || c.action in RIGHT_COLUMN
            val on = select && selecting
            paint.color = when {
                on -> if (isPressed) theme.pressedSpecialKey else theme.accent
                isPressed -> if (special) theme.pressedSpecialKey else theme.pressedKey
                special -> theme.specialKey
                else -> theme.key
            }
            val rad = if (select) c.rect.height() / 2f else theme.radius
            canvas.drawRoundRect(c.rect, rad, rad, paint)
            val ink = when {
                on -> theme.onAccent
                special -> theme.onSpecialKey
                else -> theme.ink
            }
            val icon = when (c.action) {
                TextEditAction.UP -> ToolbarIcons.Kind.CHEVRON_UP
                TextEditAction.DOWN -> ToolbarIcons.Kind.CHEVRON_DOWN
                TextEditAction.LEFT -> ToolbarIcons.Kind.CHEVRON_LEFT
                TextEditAction.RIGHT -> ToolbarIcons.Kind.CHEVRON_RIGHT
                TextEditAction.HOME -> ToolbarIcons.Kind.HOME
                TextEditAction.END -> ToolbarIcons.Kind.END
                TextEditAction.BACKSPACE -> ToolbarIcons.Kind.BACKSPACE
                else -> null
            }
            if (icon != null) {
                ToolbarIcons.draw(canvas, icon, c.rect.centerX(), c.rect.centerY(), iconBox, ink, iconPaint)
            } else {
                textPaint.typeface = theme.keyMediumFace
                textPaint.color = ink
                textPaint.getFontMetrics(fm)
                canvas.drawText(label(c.action), c.rect.centerX(), c.rect.centerY() - (fm.ascent + fm.descent) / 2f, textPaint)
            }
        }
    }

    private fun label(action: TextEditAction) = when (action) {
        TextEditAction.SELECT -> "Select"
        TextEditAction.SELECT_ALL -> "Select all"
        TextEditAction.COPY -> "Copy"
        TextEditAction.PASTE -> "Paste"
        else -> ""
    }

    private fun cellAt(x: Float, y: Float): Cell? {
        val slop = theme.metrics.halfGap * 2f
        return cells.firstOrNull { x >= it.rect.left - slop && x <= it.rect.right + slop && y >= it.rect.top - slop && y <= it.rect.bottom + slop }
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                val c = cellAt(event.x, event.y) ?: return true
                pointerId = event.getPointerId(0)
                pressed = c
                if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                if (c.action.repeats) {
                    listener.onTextEdit(c.action)
                    handler.postDelayed(repeat, REPEAT_START_MS)
                }
                invalidate()
            }
            MotionEvent.ACTION_MOVE -> {
                val c = pressed ?: return true
                val i = event.findPointerIndex(pointerId)
                if (i < 0) return true
                if (cellAt(event.getX(i), event.getY(i)) !== c) {
                    handler.removeCallbacks(repeat)
                    pressed = null
                    invalidate()
                }
            }
            MotionEvent.ACTION_UP -> {
                val c = pressed
                handler.removeCallbacks(repeat)
                pressed = null
                if (c != null && !c.action.repeats) listener.onTextEdit(c.action)
                invalidate()
            }
            MotionEvent.ACTION_CANCEL -> {
                handler.removeCallbacks(repeat)
                pressed = null
                invalidate()
            }
        }
        return true
    }

    override fun onDetachedFromWindow() {
        handler.removeCallbacks(repeat)
        super.onDetachedFromWindow()
    }

    override fun onVisibilityChanged(changedView: View, visibility: Int) {
        super.onVisibilityChanged(changedView, visibility)
        if (visibility != VISIBLE) {
            handler.removeCallbacks(repeat)
            pressed = null
        }
    }

    private companion object {
        const val REPEAT_START_MS = 400L
        const val REPEAT_MS = 50L
        val RIGHT_COLUMN = setOf(TextEditAction.SELECT_ALL, TextEditAction.COPY, TextEditAction.PASTE, TextEditAction.BACKSPACE)
    }
}
