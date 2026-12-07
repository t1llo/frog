package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup

/**
 * Hosts the whole keyboard (bar, keys and panels) and, in one-handed mode, narrows it to one side
 * with Gboard's control rail on the other: expand to full width, move to the other side, resize.
 * Switching sides or turning the mode on and off is a relayout, not a rebuild.
 */
@SuppressLint("ViewConstructor")
class OneHandedFrame(
    context: Context,
    private val theme: KeyboardTheme,
    private val content: View,
    listener: Rail.Listener,
) : ViewGroup(context) {

    var side: OneHandedSide = OneHandedSide.OFF
        set(value) {
            if (field == value) return
            field = value
            rail.side = value
            rail.visibility = if (value == OneHandedSide.OFF) GONE else VISIBLE
            requestLayout()
        }

    private val rail = Rail(context, theme, listener).apply { visibility = GONE }
    private var spans = OneHandedGeometry.Spans(0, 0, 0, 0)

    init {
        addView(content)
        addView(rail)
    }

    private fun minRail() = theme.dp(56f).toInt()

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        spans = OneHandedGeometry.compute(w, side, minRail())
        content.measure(
            MeasureSpec.makeMeasureSpec(spans.keysWidth, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED),
        )
        val h = content.measuredHeight
        if (rail.visibility != GONE) {
            rail.measure(
                MeasureSpec.makeMeasureSpec(spans.railWidth, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY),
            )
        }
        setMeasuredDimension(w, h)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        content.layout(spans.keysLeft, 0, spans.keysRight, content.measuredHeight)
        if (rail.visibility != GONE) rail.layout(spans.railLeft, 0, spans.railRight, content.measuredHeight)
    }

    /** Gboard's one-handed rail: expand at the top, switch side in the middle, resize below. */
    @SuppressLint("ViewConstructor")
    class Rail(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {
        interface Listener {
            fun onOneHandedExpand()
            fun onOneHandedSwitchSide()
            fun onOneHandedResize()
        }

        var side: OneHandedSide = OneHandedSide.OFF
            set(value) { if (field != value) { field = value; invalidate() } }

        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private var pressed = -1

        private fun centerY(i: Int): Float {
            // Spread over the key area below the bar, as Gboard spaces its three controls.
            val top = theme.stripHeight
            val span = (height - top).coerceAtLeast(0f)
            return top + span * (i + 1) / 4f
        }

        private fun buttonAt(y: Float): Int {
            var best = -1
            var bestD = theme.dp(30f)
            for (i in 0 until 3) {
                val d = kotlin.math.abs(y - centerY(i))
                if (d < bestD) {
                    best = i
                    bestD = d
                }
            }
            return best
        }

        override fun onDraw(canvas: Canvas) {
            canvas.drawColor(theme.background)
            val cx = width / 2f
            for (i in 0 until 3) {
                val cy = centerY(i)
                if (pressed == i) {
                    paint.color = theme.pressedKey
                    canvas.drawCircle(cx, cy, theme.dp(20f), paint)
                }
                val kind = when (i) {
                    0 -> ToolbarIcons.Kind.EXPAND
                    1 -> if (side == OneHandedSide.RIGHT) ToolbarIcons.Kind.CHEVRON_LEFT else ToolbarIcons.Kind.CHEVRON_RIGHT
                    else -> ToolbarIcons.Kind.RESIZE
                }
                ToolbarIcons.draw(canvas, kind, cx, cy, theme.dp(24f), theme.ink, iconPaint)
            }
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    pressed = buttonAt(event.y)
                    if (pressed >= 0 && theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                    invalidate()
                }
                MotionEvent.ACTION_MOVE -> if (pressed >= 0 && buttonAt(event.y) != pressed) {
                    pressed = -1
                    invalidate()
                }
                MotionEvent.ACTION_UP -> {
                    val p = pressed
                    pressed = -1
                    invalidate()
                    when (p) {
                        0 -> listener.onOneHandedExpand()
                        1 -> listener.onOneHandedSwitchSide()
                        2 -> listener.onOneHandedResize()
                    }
                }
                MotionEvent.ACTION_CANCEL -> { pressed = -1; invalidate() }
            }
            return true
        }
    }
}
