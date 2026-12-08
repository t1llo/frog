package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup

/**
 * Hosts the whole keyboard (bar, keys and panels) and, in one-handed mode, puts it on one side with
 * Gboard's column of three round controls on the other: expand to full width, move to the other
 * side, resize ([OneHandedGeometry]). The keyboard itself is laid out smaller by its theme
 * ([KeyboardTheme.widthDpOverride]); this frame only places it. Switching sides is a relayout.
 *
 * Gboard's keys stop 18 px short of the screen edge, 6 px more than the keyboard's own margin, so
 * the keyboard ends 6 px before the edge here; touches in that gap still reach it.
 */
@SuppressLint("ViewConstructor")
class OneHandedFrame(
    context: Context,
    theme: KeyboardTheme,
    private val content: View,
    /**
     * The view under the bar holding the keys or a panel, a direct child of [content]: the controls
     * spread over its height, whether the bar is shown, collapsed (stand-alone pads) or followed by
     * the emoji search bar.
     */
    private val keyArea: View,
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

    private val unit = OneHandedGeometry.referenceUnit(theme.density, resources.configuration.screenWidthDp)
    private val rail = Rail(context, theme, unit, listener).apply { visibility = GONE }
    private var spans = OneHandedGeometry.Spans(0, 0, 0, 0)
    // Reused for the rare touch event with a pointer in the edge gap ([dispatchTouchEvent]).
    private var pointerProps = emptyArray<MotionEvent.PointerProperties>()
    private var pointerCoords = emptyArray<MotionEvent.PointerCoords>()

    init {
        addView(content)
        addView(rail)
    }

    private fun minRail() = (OneHandedGeometry.BUTTON_DIAMETER_REF * unit).toInt()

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
        if (rail.visibility != GONE) {
            rail.layout(spans.railLeft, 0, spans.railRight, content.measuredHeight)
            // The key area's top inside the content (which starts at the rail's top), whatever sits above it.
            val margin = (keyArea.layoutParams as? MarginLayoutParams)?.topMargin ?: 0
            rail.keysTop = OneHandedGeometry.keyAreaTop(keyArea.top, margin)
        }
    }

    /**
     * Touches in the gap between the keyboard and its screen edge belong to the keyboard, as Gboard's
     * edge keys reach the edge: such pointers are moved just inside it before the normal dispatch, so
     * the keyboard owns every pointer of a gesture (rolling two-thumb typing included) and the rail
     * keeps its own.
     */
    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        if (side == OneHandedSide.OFF || !anyPointerInEdgeGap(ev)) return super.dispatchTouchEvent(ev)
        val moved = movedIntoKeyboard(ev)
        try {
            return super.dispatchTouchEvent(moved)
        } finally {
            moved.recycle()
        }
    }

    private fun anyPointerInEdgeGap(ev: MotionEvent): Boolean {
        for (i in 0 until ev.pointerCount) {
            if (!OneHandedGeometry.edgeTouchX(ev.getX(i), spans, side).isNaN()) return true
        }
        return false
    }

    /** A copy of [ev] with its edge-gap pointers moved into the keyboard; raw coordinates stay consistent. */
    private fun movedIntoKeyboard(ev: MotionEvent): MotionEvent {
        val n = ev.pointerCount
        if (pointerProps.size < n) {
            pointerProps = Array(n) { MotionEvent.PointerProperties() }
            pointerCoords = Array(n) { MotionEvent.PointerCoords() }
        }
        // Built in screen coordinates, then offset back to this view's, as the framework does.
        val ox = ev.rawX - ev.x
        val oy = ev.rawY - ev.y
        for (i in 0 until n) {
            ev.getPointerProperties(i, pointerProps[i])
            val c = pointerCoords[i]
            ev.getPointerCoords(i, c)
            c.x = OneHandedGeometry.clampIntoKeyboard(c.x, spans, side) + ox
            c.y += oy
        }
        val out = MotionEvent.obtain(
            ev.downTime, ev.eventTime, ev.action, n, pointerProps, pointerCoords, ev.metaState, ev.buttonState,
            ev.xPrecision, ev.yPrecision, ev.deviceId, ev.edgeFlags, ev.source, ev.flags,
        )
        out.offsetLocation(-ox, -oy)
        return out
    }

    /**
     * Gboard's one-handed controls: three circles in the key colour beside the key rows, expand at
     * the top, switch side (a chevron toward the other side) in the middle, resize below.
     */
    @SuppressLint("ViewConstructor")
    class Rail(
        context: Context,
        private val theme: KeyboardTheme,
        /** Reference px (1080 px at 360 dp) to px. */
        private val unit: Float,
        private val listener: Listener,
    ) : View(context) {
        interface Listener {
            fun onOneHandedExpand()
            fun onOneHandedSwitchSide()
            fun onOneHandedResize()
        }

        var side: OneHandedSide = OneHandedSide.OFF
            set(value) { if (field != value) { field = value; invalidate() } }

        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.BUTT
        }
        private var pressed = -1

        /** Top of the key area below the bar (and the emoji search bar), set by the frame on layout. */
        var keysTop: Float = theme.stripHeight
            set(value) { if (field != value) { field = value; invalidate() } }
        private val keysBottom get() = height.toFloat()

        override fun onDraw(canvas: Canvas) {
            canvas.drawColor(theme.background)
            val cx = OneHandedGeometry.buttonCenterX(width, side, unit)
            val r = OneHandedGeometry.BUTTON_DIAMETER_REF * unit / 2f
            for (i in 0 until 3) {
                val cy = OneHandedGeometry.buttonCenterY(i, keysTop.coerceAtMost(keysBottom), keysBottom)
                paint.color = if (pressed == i) theme.pressedKey else theme.key
                canvas.drawCircle(cx, cy, r, paint)
                Glyphs.draw(canvas, i, side, cx, cy, unit, theme.hintInk, paint, strokePaint)
            }
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    pressed = OneHandedGeometry.buttonAt(event.y, keysTop, keysBottom)
                    if (pressed >= 0 && theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                    invalidate()
                }
                MotionEvent.ACTION_MOVE -> if (pressed >= 0 && OneHandedGeometry.buttonAt(event.y, keysTop, keysBottom) != pressed) {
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

        /**
         * Frog's own glyphs, sized to Gboard's ink at 1080 px: expand 48 x 49 (four corner arrows),
         * the switch-side chevron 26 x 44 with a 5.7 px stroke, resize 60 x 49 (a frame with two
         * inner corners). Built once in reference px around the circle centre.
         */
        private object Glyphs {
            private const val CHEVRON_STROKE = 5.66f
            private const val SHAFT_STROKE = 5.7f
            private const val FRAME_STROKE = 5.2f

            /** Expand: an L bracket in each corner, plus its diagonal shaft toward the centre. */
            private val expandFill = Path()
            private val expandShafts = Path()
            private val chevron = Path().apply {
                // Points left; drawn mirrored to point right.
                moveTo(10.2f, -20f)
                lineTo(-9.8f, 0f)
                lineTo(10.2f, 20f)
            }
            private val frame = RectF(-27.4f, -21.9f, 27.4f, 21.9f)
            private val corners = Path()

            init {
                for (sx in intArrayOf(-1, 1)) {
                    for (sy in intArrayOf(-1, 1)) {
                        bracket(expandFill, sx.toFloat(), sy.toFloat(), 24.2f, 24.6f, 7.5f, 8.3f, 5.3f)
                        expandShafts.moveTo(sx * 21.5f, sy * 21.5f)
                        expandShafts.lineTo(sx * 9.75f, sy * 9.75f)
                    }
                }
                bracket(corners, -1f, -1f, 20.3f, 13.8f, 5.5f, 0f, 5.6f)
                bracket(corners, 1f, 1f, 20.3f, 13.8f, 5.5f, 0f, 5.6f)
            }

            /**
             * An L whose outer corner is at ([sx] * [ox], [sy] * [oy]), its horizontal arm reaching
             * x = [sx] * [hx] and its vertical arm y = [sy] * [vy], both [t] thick.
             */
            private fun bracket(p: Path, sx: Float, sy: Float, ox: Float, oy: Float, hx: Float, vy: Float, t: Float) {
                p.moveTo(sx * ox, sy * oy)
                p.lineTo(sx * hx, sy * oy)
                p.lineTo(sx * hx, sy * (oy - t))
                p.lineTo(sx * (ox - t), sy * (oy - t))
                p.lineTo(sx * (ox - t), sy * vy)
                p.lineTo(sx * ox, sy * vy)
                p.close()
            }

            fun draw(canvas: Canvas, i: Int, side: OneHandedSide, cx: Float, cy: Float, unit: Float, color: Int, fill: Paint, stroke: Paint) {
                canvas.save()
                canvas.translate(cx, cy)
                canvas.scale(unit, unit)
                fill.color = color
                stroke.color = color
                when (i) {
                    0 -> {
                        canvas.drawPath(expandFill, fill)
                        stroke.strokeWidth = SHAFT_STROKE
                        stroke.strokeJoin = Paint.Join.MITER
                        canvas.drawPath(expandShafts, stroke)
                    }
                    1 -> {
                        // Toward the side the keyboard moves to.
                        if (side == OneHandedSide.LEFT) canvas.scale(-1f, 1f)
                        stroke.strokeWidth = CHEVRON_STROKE
                        stroke.strokeJoin = Paint.Join.MITER
                        canvas.drawPath(chevron, stroke)
                    }
                    else -> {
                        stroke.strokeWidth = FRAME_STROKE
                        stroke.strokeJoin = Paint.Join.ROUND
                        canvas.drawRoundRect(frame, 3.4f, 3.4f, stroke)
                        canvas.drawPath(corners, fill)
                    }
                }
                canvas.restore()
            }
        }
    }
}
