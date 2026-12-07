package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.text.TextPaint
import android.text.TextUtils
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewConfiguration
import android.widget.OverScroller
import androidx.core.graphics.ColorUtils
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Gboard's expanded features menu (the ⊞ button): it takes the place of both the bar and the keys.
 * The top row keeps the bar's layout, with a back circle in place of ⊞, each pinned tool on a
 * rounded tile and the Mac button at the right end. Below, "Hold and drag to customize" and a
 * scrolling 4-column grid of the other features. Long-press any pinnable tile and drop it on a top
 * tile to put it in the bar, as on Gboard.
 *
 * Drawn on one canvas (no child views) so the drag ghost can travel between the grid and the top
 * row; all geometry is computed in [relayout], never in [onDraw].
 */
@SuppressLint("ViewConstructor")
class FeaturesMenu(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {

    interface Listener {
        fun onMenuTool(tool: ToolbarTool)
        fun onBackFromPanel()
        fun onMacButton()
        fun onToolbarChanged(config: ToolbarConfig)
    }

    var fixedHeight = 0
        set(value) { if (field != value) { field = value; requestLayout() } }

    var config: ToolbarConfig = ToolbarConfig.DEFAULT
        set(value) { if (field != value) { field = value; relayout(); invalidate() } }

    var field: FieldKind = FieldKind.TEXT
        set(value) { if (field != value) { field = value; invalidate() } }

    var linkTone: Strip.Tone = Strip.Tone.OFF
        set(value) { if (field != value) { field = value; invalidate() } }

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val labelPaint = TextPaint(Paint.ANTI_ALIAS_FLAG)
    private val hintPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val fm = Paint.FontMetrics()

    private val topRects = Array(ToolbarConfig.SLOTS) { RectF() }
    private var tiles: List<ToolbarTool> = emptyList()
    private var tileRects: Array<RectF> = emptyArray()
    private var tileLabels: Array<String> = emptyArray()
    private val ghost = RectF()
    private val tmp = RectF()

    private val stripH get() = theme.stripHeight
    private val leftAnchorX get() = theme.dp(22.83f)
    private val rightAnchorX get() = width - theme.dp(23.17f)
    private var contentHeight = 0f
    private var hintY = 0f

    // Touch state.
    private val handler = Handler(Looper.getMainLooper())
    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop
    private val scroller = OverScroller(context)
    private var velocity: VelocityTracker? = null
    private var scroll = 0f
    private var downX = 0f
    private var downY = 0f
    private var lastY = 0f
    private var scrolling = false
    private var pressed: Target? = null
    private var dragTool: ToolbarTool? = null
    private var dragX = 0f
    private var dragY = 0f
    private var hoverSlot = -1

    private sealed interface Target {
        data object Back : Target
        data object Mac : Target
        data class Top(val slot: Int) : Target
        data class Tile(val index: Int) : Target
    }

    private val longPress = Runnable {
        val target = pressed
        val tool = when (target) {
            is Target.Top -> config.pinned.getOrNull(target.slot)
            is Target.Tile -> tiles.getOrNull(target.index)
            else -> null
        }
        if (tool != null && tool.pinnable) {
            dragTool = tool
            dragX = downX
            dragY = downY
            hoverSlot = slotAt(dragX, dragY)
            if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
            parent?.requestDisallowInterceptTouchEvent(true)
            invalidate()
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val h = if (fixedHeight > 0) fixedHeight else (stripH + theme.dp(260f)).toInt()
        setMeasuredDimension(w, h)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        relayout()
    }

    /** Resets scroll and any drag; called each time the menu opens. */
    fun reset() {
        scroller.forceFinished(true)
        scroll = 0f
        endDrag()
        pressed = null
        invalidate()
    }

    private fun relayout() {
        val w = width
        if (w <= 0) return
        // Top row: the bar's 7-slot pitch, each tool on a 46 x 32 dp tile (Gboard's 139 x 96 px).
        val slots = ToolbarConfig.SLOTS + 1
        val pitch = (rightAnchorX - leftAnchorX) / slots
        val tileW = min(theme.dp(46.3f), pitch - theme.dp(6f))
        val tileH = theme.dp(32f)
        for (i in 0 until ToolbarConfig.SLOTS) {
            val cx = leftAnchorX + pitch * (i + 1)
            topRects[i].set(cx - tileW / 2f, stripH / 2f - tileH / 2f, cx + tileW / 2f, stripH / 2f + tileH / 2f)
        }
        // Grid: Gboard's 4 columns of 75 x 47 dp cards, 10 dp apart, 73 dp row pitch.
        tiles = config.menuTiles
        val padL = theme.dp(12.33f)
        val padR = theme.dp(16.67f)
        val gap = theme.dp(10.33f)
        val cardW = (w - padL - padR - gap * (COLUMNS - 1)) / COLUMNS
        val cardH = theme.dp(47.3f)
        val pitchY = theme.dp(72.7f)
        hintY = stripH + theme.dp(10f)
        val top = stripH + theme.dp(30f)
        labelPaint.typeface = theme.keyFace
        labelPaint.textSize = theme.sp(12.5f)
        tileRects = Array(tiles.size) { i ->
            val col = i % COLUMNS
            val row = i / COLUMNS
            val l = padL + col * (cardW + gap)
            val t = top + row * pitchY
            RectF(l, t, l + cardW, t + cardH)
        }
        tileLabels = Array(tiles.size) { i ->
            TextUtils.ellipsize(tiles[i].label, labelPaint, cardW + gap * 0.8f, TextUtils.TruncateAt.END).toString()
        }
        val rows = (tiles.size + COLUMNS - 1) / COLUMNS
        contentHeight = top + rows * pitchY + theme.dp(4f)
        scroll = scroll.coerceIn(0f, maxScroll())
    }

    private fun maxScroll(): Float = max(0f, contentHeight - height)

    // region drawing

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.background)
        val cy = stripH / 2f

        // Back circle where ⊞ was.
        paint.color = if (pressed == Target.Back) theme.pressedSpecialKey else theme.specialKey
        canvas.drawCircle(leftAnchorX, cy, theme.dp(17f), paint)
        ToolbarIcons.draw(canvas, ToolbarIcons.Kind.BACK, leftAnchorX, cy, theme.dp(22.4f), theme.onSpecialKey, iconPaint)

        // The bar's tools on tiles.
        val dragging = dragTool
        for (i in 0 until ToolbarConfig.SLOTS) {
            val tool = config.pinned.getOrNull(i) ?: continue
            val r = topRects[i]
            val hovered = dragging != null && hoverSlot == i
            paint.color = when {
                hovered -> ColorUtils.blendARGB(theme.key, theme.accent, 0.22f)
                (pressed as? Target.Top)?.slot == i -> theme.pressedKey
                else -> theme.key
            }
            val rad = theme.dp(8f)
            canvas.drawRoundRect(r, rad, rad, paint)
            if (hovered) {
                paint.style = Paint.Style.STROKE
                paint.strokeWidth = theme.dp(2f)
                paint.color = theme.accent
                canvas.drawRoundRect(r, rad, rad, paint)
                paint.style = Paint.Style.FILL
            }
            val faded = dragging == tool || !tool.availableIn(field)
            ToolbarIcons.draw(canvas, ToolbarIcons.forTool(tool), r.centerX(), r.centerY(), theme.dp(22.4f), tint(faded), iconPaint)
        }

        // Mac button, as in the bar.
        val connected = linkTone == Strip.Tone.GOOD
        paint.color = when {
            pressed == Target.Mac -> theme.pressedKey
            connected -> ColorUtils.blendARGB(theme.key, theme.good, if (theme.dark) 0.26f else 0.16f)
            else -> theme.key
        }
        canvas.drawCircle(rightAnchorX, cy, theme.dp(17f), paint)
        ToolbarIcons.draw(canvas, ToolbarIcons.Kind.MAC, rightAnchorX, cy, theme.dp(21f), if (connected) theme.good else theme.ink, iconPaint)

        // Scrolling area: hint and the grid.
        canvas.save()
        canvas.clipRect(0f, stripH, width.toFloat(), height.toFloat())
        canvas.translate(0f, -scroll)
        hintPaint.typeface = theme.keyFace
        hintPaint.textSize = theme.sp(13.5f)
        hintPaint.color = theme.ink
        hintPaint.getFontMetrics(fm)
        canvas.drawText(HINT, width / 2f, hintY - (fm.ascent + fm.descent) / 2f, hintPaint)

        labelPaint.color = theme.ink
        labelPaint.getFontMetrics(fm)
        for (i in tiles.indices) {
            val r = tileRects[i]
            if (r.bottom + theme.dp(24f) < stripH + scroll || r.top > height + scroll) continue
            val tool = tiles[i]
            paint.color = if ((pressed as? Target.Tile)?.index == i && dragging == null) theme.pressedKey else theme.key
            val rad = theme.dp(10f)
            canvas.drawRoundRect(r, rad, rad, paint)
            val faded = dragging == tool || !tool.availableIn(field)
            ToolbarIcons.draw(canvas, ToolbarIcons.forTool(tool), r.centerX(), r.centerY(), theme.dp(20f), tint(faded), iconPaint)
            labelPaint.color = tint(faded)
            val label = tileLabels[i]
            val lw = labelPaint.measureText(label)
            canvas.drawText(label, r.centerX() - lw / 2f, r.bottom + theme.dp(14.7f), labelPaint)
        }
        canvas.restore()

        // Thin scrollbar, as Gboard shows on its menu.
        val max = maxScroll()
        if (max > 0f) {
            val trackTop = stripH + theme.dp(8f)
            val trackH = height - trackTop - theme.dp(8f)
            val visible = (height - stripH) / (contentHeight - stripH)
            val thumbH = max(theme.dp(32f), trackH * visible.coerceIn(0f, 1f))
            val thumbTop = trackTop + (trackH - thumbH) * (scroll / max)
            paint.color = ColorUtils.setAlphaComponent(theme.muted, 0x99)
            val x = width - theme.dp(5f)
            tmp.set(x - theme.dp(1.8f), thumbTop, x + theme.dp(1.8f), thumbTop + thumbH)
            canvas.drawRoundRect(tmp, theme.dp(1.8f), theme.dp(1.8f), paint)
        }

        // The tile being dragged follows the finger.
        if (dragging != null) {
            val w = topRects[0].width() * 1.12f
            val h = topRects[0].height() * 1.12f
            ghost.set(dragX - w / 2f, dragY - h / 2f, dragX + w / 2f, dragY + h / 2f)
            paint.color = ColorUtils.setAlphaComponent(0xFF000000.toInt(), 0x26)
            tmp.set(ghost)
            tmp.offset(0f, theme.dp(2f))
            canvas.drawRoundRect(tmp, theme.dp(9f), theme.dp(9f), paint)
            paint.color = theme.key
            canvas.drawRoundRect(ghost, theme.dp(9f), theme.dp(9f), paint)
            ToolbarIcons.draw(canvas, ToolbarIcons.forTool(dragging), dragX, dragY, theme.dp(22.4f), theme.ink, iconPaint)
        }
    }

    private fun tint(faded: Boolean) = if (faded) ColorUtils.setAlphaComponent(theme.ink, 0x61) else theme.ink

    // endregion

    // region touch

    private fun targetAt(x: Float, y: Float): Target? {
        if (y < stripH) {
            if (x < theme.dp(46f)) return Target.Back
            if (x > width - theme.dp(46f)) return Target.Mac
            val slot = slotAt(x, y)
            return if (slot >= 0) Target.Top(slot) else null
        }
        val cy = y + scroll
        for (i in tileRects.indices) {
            val r = tileRects[i]
            // The card and its label below it are one target.
            if (x >= r.left && x <= r.right && cy >= r.top && cy <= r.bottom + theme.dp(22f)) return Target.Tile(i)
        }
        return null
    }

    /** Top slot under ([x], [y]), with generous vertical slop so a drop just below the row counts. */
    private fun slotAt(x: Float, y: Float): Int {
        if (y > stripH + theme.dp(12f)) return -1
        var best = -1
        var bestDist = Float.MAX_VALUE
        for (i in 0 until ToolbarConfig.SLOTS) {
            val d = abs(x - topRects[i].centerX())
            if (d < bestDist) {
                best = i
                bestDist = d
            }
        }
        val half = (topRects[0].width() / 2f) + theme.dp(10f)
        return if (bestDist <= half) best else -1
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            velocity?.recycle()
            velocity = VelocityTracker.obtain()
        }
        velocity?.addMovement(event)
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                scroller.forceFinished(true)
                downX = event.x
                downY = event.y
                lastY = event.y
                scrolling = false
                pressed = targetAt(event.x, event.y)
                if (pressed != null && theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                if (pressed is Target.Top || pressed is Target.Tile) {
                    handler.postDelayed(longPress, ViewConfiguration.getLongPressTimeout().toLong())
                }
                invalidate()
            }
            MotionEvent.ACTION_MOVE -> {
                if (dragTool != null) {
                    dragX = event.x
                    dragY = event.y
                    hoverSlot = slotAt(dragX, dragY)
                    invalidate()
                } else {
                    val dy = event.y - downY
                    val dx = event.x - downX
                    if (!scrolling && (abs(dy) > touchSlop || abs(dx) > touchSlop)) {
                        handler.removeCallbacks(longPress)
                        pressed = null
                        scrolling = abs(dy) > abs(dx) && downY > stripH
                        invalidate()
                    }
                    if (scrolling) {
                        scrollTo(scroll + (lastY - event.y))
                    }
                }
                lastY = event.y
            }
            MotionEvent.ACTION_UP -> {
                handler.removeCallbacks(longPress)
                val tool = dragTool
                when {
                    tool != null -> {
                        val slot = slotAt(event.x, event.y)
                        endDrag()
                        if (slot >= 0) {
                            val next = config.drop(tool, slot)
                            if (next != config) {
                                config = next
                                listener.onToolbarChanged(next)
                            }
                        }
                    }
                    scrolling -> {
                        val v = velocity
                        if (v != null) {
                            v.computeCurrentVelocity(1000)
                            scroller.fling(0, scroll.roundToInt(), 0, -v.yVelocity.roundToInt(), 0, 0, 0, maxScroll().roundToInt())
                            postInvalidateOnAnimation()
                        }
                    }
                    else -> pressed?.let { fire(it) }
                }
                pressed = null
                scrolling = false
                velocity?.recycle()
                velocity = null
                invalidate()
            }
            MotionEvent.ACTION_CANCEL -> {
                handler.removeCallbacks(longPress)
                endDrag()
                pressed = null
                scrolling = false
                velocity?.recycle()
                velocity = null
                invalidate()
            }
        }
        return true
    }

    private fun fire(target: Target) {
        when (target) {
            Target.Back -> listener.onBackFromPanel()
            Target.Mac -> listener.onMacButton()
            is Target.Top -> config.pinned.getOrNull(target.slot)?.let(::fireTool)
            is Target.Tile -> tiles.getOrNull(target.index)?.let(::fireTool)
        }
    }

    private fun fireTool(tool: ToolbarTool) {
        if (tool.availableIn(field)) listener.onMenuTool(tool)
    }

    private fun endDrag() {
        dragTool = null
        hoverSlot = -1
    }

    private fun scrollTo(y: Float) {
        val next = y.coerceIn(0f, maxScroll())
        if (next != scroll) {
            scroll = next
            invalidate()
        }
    }

    override fun computeScroll() {
        if (scroller.computeScrollOffset()) {
            scrollTo(scroller.currY.toFloat())
            postInvalidateOnAnimation()
        }
    }

    override fun onDetachedFromWindow() {
        handler.removeCallbacks(longPress)
        super.onDetachedFromWindow()
    }

    // endregion

    private companion object {
        const val COLUMNS = 4
        const val HINT = "Hold and drag to customize"
    }
}
