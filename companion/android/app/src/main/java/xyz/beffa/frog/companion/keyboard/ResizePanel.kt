package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.Build
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import androidx.core.content.ContextCompat
import androidx.core.graphics.ColorUtils

/**
 * Gboard's Resize mode, laid by the [KeyboardFrame] over the live keyboard (docked: the keyboard above
 * its navigation band; floating: the card): a scrim lets the bar and keys show through faintly, a
 * frame with tabs on its edges marks what can be dragged, and Reset, Move and Done sit in the middle.
 * The keys under it take no touches. Drags change the keyboard live ([Listener.onResizeChange], at most
 * once a frame) through [ResizeState]; the geometry is in [ResizeLayout], the colours in [ResizeColors].
 */
@SuppressLint("ViewConstructor")
class ResizePanel(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {

    interface Listener {
        /** The key rows' height scale or the lift changed: live while dragging, [settled] once it ends (or on Reset). */
        fun onResizeChange(scale: Float, liftDp: Float, settled: Boolean)

        /** Floating only: the card's width fraction changed; [settled] as above. */
        fun onResizeWidth(fraction: Float, settled: Boolean)

        /** Floating only: Reset puts the card back where and as wide as a new one ([FloatingState.resetPlacement]). */
        fun onResizeFloatingReset()

        /** Done: keep the changes and leave Resize mode. */
        fun onResizeDone()

        /** The key rows' current height, px: the top and bottom tabs scale it. */
        fun resizeRowsPx(): Int
    }

    /** Floating, Move drags the card itself; set by the [KeyboardFrame] hosting this overlay. */
    var cardMover: FloatingCard.Host? = null

    /** What is being edited; null until [start]. */
    var state: ResizeState? = null
        private set

    private val floating = theme.floating
    private val unit = theme.referenceUnit
    private val cornerPx = if (floating) theme.dp(FloatingState.CORNER_DP) else Float.NaN
    private val colors = resolveColors(context, theme)
    private val scrimColor = ColorUtils.setAlphaComponent(colors.scrim, ResizeColors.scrimAlpha(theme.dark))
    private val strokeColor = ColorUtils.setAlphaComponent(colors.primary, ResizeColors.STROKE_ALPHA)
    private val pressedContainer = ColorUtils.blendARGB(colors.container, colors.onContainer, PRESSED_MIX)
    private val pressedMove = ColorUtils.blendARGB(colors.moveFill, colors.moveGlyph, PRESSED_MIX)

    private var layout = ResizeLayout(0f, 0f, unit, floating, cornerPx)
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.BUTT
    }
    private val glyphPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.BUTT
        strokeJoin = Paint.Join.MITER
    }
    private val rect = RectF()

    private var rootWidth = 0
    private var target = ResizeLayout.Target.NONE
    private var pressed = ResizeLayout.Target.NONE
    private var downX = 0f
    private var downY = 0f
    private var lastWidth = Float.NaN
    private var livePosted = false
    private val liveFrame = Runnable {
        livePosted = false
        state?.let { listener.onResizeChange(it.scale, it.liftDp, settled = false) }
    }

    init {
        contentDescription = "Resize keyboard"
    }

    /** Starts editing [s] in a window [rootWidthPx] wide. */
    fun start(s: ResizeState, rootWidthPx: Int) {
        removeCallbacks(liveFrame)
        livePosted = false
        state = s
        rootWidth = rootWidthPx
        target = ResizeLayout.Target.NONE
        pressed = ResizeLayout.Target.NONE
        lastWidth = s.widthFraction
        invalidate()
    }

    /** Measured by its [KeyboardFrame] to the keyboard's bounds; nothing otherwise. */
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        fun size(spec: Int) = if (MeasureSpec.getMode(spec) == MeasureSpec.EXACTLY) MeasureSpec.getSize(spec) else 0
        setMeasuredDimension(size(widthMeasureSpec), size(heightMeasureSpec))
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        layout = ResizeLayout(w.toFloat(), h.toFloat(), unit, floating, cornerPx)
    }

    override fun onDraw(canvas: Canvas) {
        if (state == null) return
        val l = layout
        val w = width.toFloat()
        val h = height.toFloat()
        // The frame draws its children unclipped: clip here, so the tabs show only their inner halves.
        val saved = canvas.save()
        canvas.clipRect(0f, 0f, w, h)
        paint.color = scrimColor
        if (floating) {
            // Over the card only, never over the app beside its rounded corners.
            canvas.drawRoundRect(0f, 0f, w, h, l.outerCorner, l.outerCorner, paint)
        } else {
            canvas.drawRect(0f, 0f, w, h, paint)
        }

        // The frame, its straight top and bottom runs a second time (Gboard's read darker there).
        val half = l.stroke / 2f
        strokePaint.color = strokeColor
        strokePaint.strokeWidth = l.stroke
        rect.set(half, half, w - half, h - half)
        val r = (l.outerCorner - half).coerceAtLeast(0f)
        canvas.drawRoundRect(rect, r, r, strokePaint)
        if (l.doubleRight > l.doubleLeft) {
            canvas.drawLine(l.doubleLeft, half, l.doubleRight, half, strokePaint)
            canvas.drawLine(l.doubleLeft, h - half, l.doubleRight, h - half, strokePaint)
        }

        // Tabs: half-discs on the edges (the view clips their outer halves).
        paint.color = colors.primary
        canvas.drawCircle(l.centerX, l.tabInset, l.tabRadius, paint)
        if (floating) {
            canvas.drawCircle(l.tabInset, l.centerY, l.tabRadius, paint)
            canvas.drawCircle(w - l.tabInset, l.centerY, l.tabRadius, paint)
        } else {
            canvas.drawCircle(l.centerX, h - l.tabInset, l.tabRadius, paint)
        }

        drawSquare(canvas, l.resetX, l.centerY, pressed == ResizeLayout.Target.RESET)
        drawSquare(canvas, l.doneX, l.centerY, pressed == ResizeLayout.Target.DONE)
        paint.color = if (pressed == ResizeLayout.Target.MOVE) pressedMove else colors.moveFill
        canvas.drawCircle(l.centerX, l.centerY, l.moveRadius, paint)

        drawGlyph(canvas, Glyphs.reset, Glyphs.RESET_STROKE, l.resetX, l.centerY, colors.onContainer)
        drawGlyph(canvas, Glyphs.move, Glyphs.MOVE_STROKE, l.centerX, l.centerY, colors.moveGlyph)
        drawGlyph(canvas, Glyphs.done, Glyphs.DONE_STROKE, l.doneX, l.centerY, colors.onContainer)
        canvas.restoreToCount(saved)
    }

    private fun drawSquare(canvas: Canvas, cx: Float, cy: Float, isPressed: Boolean) {
        val l = layout
        paint.color = if (isPressed) pressedContainer else colors.container
        rect.set(cx - l.square / 2f, cy - l.square / 2f, cx + l.square / 2f, cy + l.square / 2f)
        canvas.drawRoundRect(rect, l.squareCorner, l.squareCorner, paint)
    }

    private fun drawGlyph(canvas: Canvas, path: Path, stroke: Float, cx: Float, cy: Float, color: Int) {
        glyphPaint.color = color
        glyphPaint.strokeWidth = stroke
        val saved = canvas.save()
        canvas.translate(cx, cy)
        canvas.scale(unit, unit)
        canvas.drawPath(path, glyphPaint)
        canvas.restoreToCount(saved)
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        val s = state ?: return false
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                target = layout.hit(event.x, event.y)
                // Raw coordinates: the overlay itself moves while the keyboard resizes under the finger.
                downX = event.rawX
                downY = event.rawY
                pressed = when (target) {
                    ResizeLayout.Target.RESET, ResizeLayout.Target.DONE, ResizeLayout.Target.MOVE -> target
                    else -> ResizeLayout.Target.NONE
                }
                when (target) {
                    ResizeLayout.Target.TOP -> s.begin(ResizeState.Handle.TOP, listener.resizeRowsPx())
                    ResizeLayout.Target.BOTTOM -> s.begin(ResizeState.Handle.BOTTOM, listener.resizeRowsPx())
                    ResizeLayout.Target.LEFT -> s.begin(ResizeState.Handle.LEFT, 0)
                    ResizeLayout.Target.RIGHT -> s.begin(ResizeState.Handle.RIGHT, 0)
                    ResizeLayout.Target.MOVE -> if (floating) {
                        cardMover?.onCardDragStart(event.rawX, event.rawY)
                    } else {
                        s.begin(ResizeState.Handle.MOVE, 0)
                    }
                    else -> Unit
                }
                if (target != ResizeLayout.Target.NONE && theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                invalidate()
            }
            MotionEvent.ACTION_MOVE -> when (target) {
                ResizeLayout.Target.RESET, ResizeLayout.Target.DONE -> if (pressed != ResizeLayout.Target.NONE && layout.hit(event.x, event.y) != target) {
                    pressed = ResizeLayout.Target.NONE
                    invalidate()
                }
                ResizeLayout.Target.MOVE -> if (floating) cardMover?.onCardDrag(event.rawX, event.rawY) else dragTo(s, event)
                ResizeLayout.Target.NONE -> Unit
                else -> dragTo(s, event)
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                val cancelled = event.actionMasked == MotionEvent.ACTION_CANCEL
                val t = target
                val p = pressed
                target = ResizeLayout.Target.NONE
                pressed = ResizeLayout.Target.NONE
                invalidate()
                when (t) {
                    ResizeLayout.Target.RESET -> if (p == t && !cancelled) reset(s)
                    ResizeLayout.Target.DONE -> if (p == t && !cancelled) listener.onResizeDone()
                    // Floating, Move only moves: a card dropped on the bottom stays a card (no docking
                    // from Resize), which ending the drag as cancelled gives; its place is kept.
                    ResizeLayout.Target.MOVE -> if (floating) cardMover?.onCardDragEnd(cancelled = true) else settle(s)
                    ResizeLayout.Target.NONE -> Unit
                    else -> settle(s)
                }
            }
        }
        return true
    }

    private fun dragTo(s: ResizeState, event: MotionEvent) {
        val wasDefault = s.scale == KeyboardResize.DEFAULT_SCALE
        if (s.drag(event.rawX - downX, downY - event.rawY, rootWidth)) {
            if (!wasDefault && s.scale == KeyboardResize.DEFAULT_SCALE && theme.vibrateEnabled) {
                performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
            }
            if (!livePosted) {
                livePosted = true
                postOnAnimation(liveFrame)
            }
        }
        if (s.widthFraction != lastWidth && !s.widthFraction.isNaN()) {
            lastWidth = s.widthFraction
            listener.onResizeWidth(s.widthFraction, settled = false)
        }
    }

    /** The drag ended: whatever is pending applies now, and is kept. */
    private fun settle(s: ResizeState) {
        val widthDrag = s.handle == ResizeState.Handle.LEFT || s.handle == ResizeState.Handle.RIGHT
        s.end()
        removeCallbacks(liveFrame)
        livePosted = false
        if (widthDrag) {
            listener.onResizeWidth(s.widthFraction, settled = true)
        } else {
            listener.onResizeChange(s.scale, s.liftDp, settled = true)
        }
    }

    private fun reset(s: ResizeState) {
        removeCallbacks(liveFrame)
        livePosted = false
        s.reset()
        listener.onResizeChange(s.scale, s.liftDp, settled = true)
        if (floating) {
            lastWidth = s.widthFraction
            listener.onResizeFloatingReset()
        }
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        removeCallbacks(liveFrame)
        livePosted = false
    }

    /**
     * Frog's own glyphs, in Gboard reference px around their button's centre: a circular arrow for
     * Reset (48 x 54 px of ink), four arrows for Move (58 x 58) and a check for Done (47 x 34).
     */
    private object Glyphs {
        const val RESET_STROKE = 6f
        const val MOVE_STROKE = 6f
        const val DONE_STROKE = 5.33f

        val reset = Path().apply {
            // A ring with a gap at the bottom, centred a little low; its right half ends at the top
            // in an arrowhead pointing left.
            val cx = 0.5f
            val cy = 4f
            val r = 21f
            val ring = RectF(cx - r, cy - r, cx + r, cy + r)
            arcTo(ring, 82f, -172f, true)
            lineTo(-6.3f, cy - r)
            arcTo(ring, 98f, 128f, true)
            moveTo(1.6f, cy - r - 7.9f)
            lineTo(-6.3f, cy - r)
            lineTo(1.6f, cy - r + 7.9f)
        }

        val move = Path().apply {
            for (i in 0 until 4) {
                // Up, right, down, left: (dx, dy) along the arrow, (px, py) across it.
                val dx = floatArrayOf(0f, 1f, 0f, -1f)[i]
                val dy = floatArrayOf(-1f, 0f, 1f, 0f)[i]
                val px = -dy
                val py = dx
                moveTo(dx * 6f, dy * 6f)
                lineTo(dx * 25.8f, dy * 25.8f)
                moveTo(dx * 15.8f + px * 10f, dy * 15.8f + py * 10f)
                lineTo(dx * 25.8f, dy * 25.8f)
                lineTo(dx * 15.8f - px * 10f, dy * 15.8f - py * 10f)
            }
        }

        val done = Path().apply {
            moveTo(-21f, -0.5f)
            lineTo(-6.5f, 13.5f)
            lineTo(21.5f, -15f)
        }
    }

    private companion object {
        const val PRESSED_MIX = 0.12f

        /**
         * Material You's roles while the theme follows the wallpaper; Gboard's baseline values for its
         * baseline theme; other themes take their own accent and tonal colours.
         */
        fun resolveColors(context: Context, theme: KeyboardTheme): ResizeColors {
            val dark = theme.dark
            val base = ResizeColors.fallback(dark)
            return when {
                theme.style == KeyboardThemeStyle.DYNAMIC && Build.VERSION.SDK_INT >= 31 -> {
                    fun c(id: Int) = ContextCompat.getColor(context, id)
                    val scrim = when {
                        Build.VERSION.SDK_INT >= 34 ->
                            c(if (dark) android.R.color.system_surface_bright_dark else android.R.color.system_surface_bright_light)
                        dark -> ColorUtils.blendARGB(c(android.R.color.system_neutral1_800), c(android.R.color.system_neutral1_700), 0.3f)
                        else -> c(android.R.color.system_neutral1_10)
                    }
                    ResizeColors(
                        scrim = scrim,
                        primary = c(if (dark) android.R.color.system_accent1_200 else android.R.color.system_accent1_600),
                        container = c(if (dark) android.R.color.system_accent1_700 else android.R.color.system_accent1_100),
                        onContainer = c(if (dark) android.R.color.system_accent1_100 else android.R.color.system_accent1_700),
                        moveFill = if (dark) theme.background else c(android.R.color.system_neutral1_100),
                        moveGlyph = theme.ink,
                    )
                }
                theme.style == KeyboardThemeStyle.DYNAMIC || theme.style == KeyboardThemeStyle.CLEAN -> base
                else -> ResizeColors(
                    scrim = ColorUtils.blendARGB(theme.background, Color.WHITE, if (dark) 0.12f else 0.75f),
                    primary = theme.accent,
                    container = theme.panelTonal,
                    onContainer = theme.onPanelTonal,
                    moveFill = if (dark) theme.background else theme.pressedKey,
                    moveGlyph = theme.ink,
                )
            }
        }
    }
}
