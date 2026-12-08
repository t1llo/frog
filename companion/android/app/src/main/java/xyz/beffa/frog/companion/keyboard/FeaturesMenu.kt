package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.os.Build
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
 * tile to put it in the bar, as on Gboard. On the menu's first open, and during every drag,
 * Gboard's pink "Drag here to replace" tip points at a slot from above the keyboard; the
 * [KeyboardFrame] draws it through [KeyboardFrame.Above] because it lies outside this view.
 *
 * Drawn on one canvas (no child views) so the drag ghost can travel between the grid and the top
 * row; all geometry is computed in [relayout], never in [onDraw].
 */
@SuppressLint("ViewConstructor")
class FeaturesMenu(context: Context, private val theme: KeyboardTheme, private val listener: Listener) :
    View(context),
    KeyboardFrame.Above {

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

    /** The floating keyboard is on: its tile shows the crossed-out glyph, as Gboard's does. */
    var floatingOn = false
        set(value) { if (field != value) { field = value; invalidate() } }

    /** Whether the "Drag here to replace" tip shows when the menu opens (its first open only). */
    var tipEnabled = true
        set(value) { if (field != value) { field = value; invalidateTip() } }

    /** The view that draws the tip ([KeyboardFrame]); invalidated whenever the tip changes. */
    var aboveHost: View? = null

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val labelPaint = TextPaint(Paint.ANTI_ALIAS_FLAG)
    private val hintPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val tipPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val capBounds = Rect()

    private val topRects = Array(ToolbarConfig.SLOTS) { RectF() }
    private var tiles: List<ToolbarTool> = emptyList()
    private var tileRects: Array<RectF> = emptyArray()
    private var tileLabels: Array<String> = emptyArray()
    private var tileLabelWidths = FloatArray(0)
    private val ghost = RectF()
    private val tmp = RectF()

    private val stripH get() = theme.stripHeight
    private val rowCenterY get() = FeaturesMenuLayout.rowCenterY(OneHandedGeometry.barRowCenter(theme.stripRowCenter, theme.widthDpOverride != null))
    // The header row matches the bar's, smaller one-handed ([KeyboardTheme.stripControlScale]).
    private val controlScale get() = theme.stripControlScale
    private val leftAnchorX get() = theme.dp(FeaturesMenuLayout.LEFT_ANCHOR_DP) * controlScale
    private val rightAnchorX get() = width - theme.dp(FeaturesMenuLayout.RIGHT_ANCHOR_INSET_DP) * controlScale
    private var contentHeight = 0f
    private var gridTop = 0f
    private var hintBaseline = 0f

    // The tip: Material 3's tertiary container, from the wallpaper palette like the rest of the theme.
    private val tipFill: Int
    private val tipInk: Int
    private val tipBody = RectF()
    private val tipPointer = Path()
    private var tipWidth = 0f
    private var tipCapHalf = 0f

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
            invalidateTip()
        }
    }

    init {
        if (Build.VERSION.SDK_INT >= 31 && theme.style == KeyboardThemeStyle.DYNAMIC) {
            tipFill = context.getColor(if (theme.dark) android.R.color.system_accent3_700 else android.R.color.system_accent3_100)
            tipInk = context.getColor(if (theme.dark) android.R.color.system_accent3_100 else android.R.color.system_accent3_900)
        } else {
            tipFill = if (theme.dark) TIP_FILL_DARK else TIP_FILL_LIGHT
            tipInk = if (theme.dark) TIP_INK_DARK else TIP_INK_LIGHT
        }
        // The pointer under the tip's body, built once around (0, 0) = its top centre.
        val half = theme.dp(FeaturesMenuLayout.TIP_POINTER_WIDTH_DP) / 2f
        val tall = theme.dp(FeaturesMenuLayout.TIP_POINTER_HEIGHT_DP)
        val tip = theme.dp(0.6f)
        tipPointer.moveTo(-half, -1f)
        tipPointer.lineTo(half, -1f)
        tipPointer.lineTo(tip, tall - tip)
        tipPointer.quadTo(0f, tall, -tip, tall - tip)
        tipPointer.close()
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
        invalidateTip()
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        if (changed) invalidateTip()
    }

    override fun onVisibilityChanged(changedView: View, visibility: Int) {
        super.onVisibilityChanged(changedView, visibility)
        invalidateTip()
    }

    private fun invalidateTip() {
        aboveHost?.invalidate()
    }

    private fun relayout() {
        val w = width
        if (w <= 0) return
        // Top row: the bar's 7-slot pitch, each tool on a 46 x 32 dp tile (Gboard's 139 x 96 px),
        // centred on the bar's own content row so nothing moves when the menu opens.
        val pitch = (rightAnchorX - leftAnchorX) / (ToolbarConfig.SLOTS + 1)
        val tileW = min(theme.dp(FeaturesMenuLayout.TOP_TILE_WIDTH_DP), pitch - theme.dp(6f))
        val tileH = theme.dp(FeaturesMenuLayout.TOP_TILE_HEIGHT_DP)
        val cy = rowCenterY
        for (i in 0 until ToolbarConfig.SLOTS) {
            val cx = FeaturesMenuLayout.slotCenterX(i, leftAnchorX, rightAnchorX)
            topRects[i].set(cx - tileW / 2f, cy - tileH / 2f, cx + tileW / 2f, cy + tileH / 2f)
        }
        // Grid: Gboard's 4 columns of 75 x 47 dp cards, 10 dp apart, 73 dp row pitch.
        tiles = FeaturesMenuLayout.gridTools(config)
        val padL = theme.dp(12.33f)
        val padR = theme.dp(16.67f)
        val gap = theme.dp(10.33f)
        val cardW = (w - padL - padR - gap * (COLUMNS - 1)) / COLUMNS
        val cardH = theme.dp(47.3f)
        val pitchY = theme.dp(72.7f)
        // Gboard's hint and labels are smaller than the bar's text: 12 and 11 sp (caps 25.7 and
        // 23.5 px at 480 dpi). The hint is medium weight, placed by its cap height, as measured.
        hintPaint.typeface = theme.keyMediumFace
        hintPaint.textSize = theme.sp(FeaturesMenuLayout.HINT_SP)
        hintPaint.letterSpacing = FeaturesMenuLayout.HINT_LETTER_SPACING
        hintPaint.getTextBounds(CAP_PROBE, 0, CAP_PROBE.length, capBounds)
        hintBaseline = stripH + theme.dp(FeaturesMenuLayout.HINT_CAP_CENTER_DP) + capBounds.height() / 2f
        val top = stripH + theme.dp(30f)
        gridTop = top
        labelPaint.typeface = theme.keyFace
        labelPaint.textSize = theme.sp(FeaturesMenuLayout.LABEL_SP)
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
        tileLabelWidths = FloatArray(tiles.size) { i -> labelPaint.measureText(tileLabels[i]) }
        val rows = (tiles.size + COLUMNS - 1) / COLUMNS
        contentHeight = top + rows * pitchY + theme.dp(4f)
        scroll = scroll.coerceIn(0f, maxScroll())
        // The tip's text and body.
        tipPaint.typeface = theme.keyFace
        tipPaint.textSize = theme.sp(FeaturesMenuLayout.TIP_SP)
        tipPaint.getTextBounds(CAP_PROBE, 0, CAP_PROBE.length, capBounds)
        tipCapHalf = capBounds.height() / 2f
        tipWidth = tipPaint.measureText(FeaturesMenuLayout.TIP_TEXT) + theme.dp(FeaturesMenuLayout.TIP_PAD_X_DP) * 2f
        invalidateTip()
    }

    private fun maxScroll(): Float = max(0f, contentHeight - height)

    // region drawing

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.background)
        val cy = rowCenterY

        // Back circle where ⊞ was, in the ?123 key's colours (Gboard: #C0C6DC with a #151B2C arrow in both themes).
        paint.color = if (pressed == Target.Back) theme.pressedModeKey else theme.modeKey
        canvas.drawCircle(leftAnchorX, cy, theme.dp(17f) * controlScale, paint)
        ToolbarIcons.draw(canvas, ToolbarIcons.Kind.BACK, leftAnchorX, cy, theme.dp(22.4f) * controlScale, theme.onModeKey, iconPaint)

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
            ToolbarIcons.draw(canvas, ToolbarIcons.forTool(tool, floatingOn), r.centerX(), r.centerY(), theme.dp(22.4f), tint(faded), iconPaint)
        }

        // Gboard's glow around the slot the tip points at: half-strength tip colour, from 2 dp
        // inside the tile's edge to 5 dp outside it.
        if (tipShowing() && hoverSlot < 0) {
            val r = topRects[FeaturesMenuLayout.tipSlot(dragging = dragTool != null, hoverSlot = hoverSlot)]
            val inner = theme.dp(FeaturesMenuLayout.GLOW_INNER_DP)
            val outer = theme.dp(FeaturesMenuLayout.GLOW_OUTER_DP)
            val mid = (outer - inner) / 2f
            tmp.set(r.left - mid, r.top - mid, r.right + mid, r.bottom + mid)
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = inner + outer
            paint.color = ColorUtils.setAlphaComponent(tipFill, 0x80)
            canvas.drawRoundRect(tmp, theme.dp(8f) + mid, theme.dp(8f) + mid, paint)
            paint.style = Paint.Style.FILL
        }

        // Mac button, as in the bar.
        val connected = linkTone == Strip.Tone.GOOD
        paint.color = when {
            pressed == Target.Mac -> theme.pressedKey
            connected -> ColorUtils.blendARGB(theme.key, theme.good, if (theme.dark) 0.26f else 0.16f)
            else -> theme.key
        }
        canvas.drawCircle(rightAnchorX, cy, theme.dp(17f) * controlScale, paint)
        ToolbarIcons.draw(canvas, ToolbarIcons.Kind.MAC, rightAnchorX, cy, theme.dp(21f) * controlScale, if (connected) theme.good else theme.ink, iconPaint)

        // Scrolling area: hint and the grid.
        canvas.save()
        canvas.clipRect(0f, stripH, width.toFloat(), height.toFloat())
        canvas.translate(0f, -scroll)
        hintPaint.color = theme.ink
        canvas.drawText(HINT, width / 2f, hintBaseline, hintPaint)

        for (i in tiles.indices) {
            val r = tileRects[i]
            if (r.bottom + theme.dp(24f) < stripH + scroll || r.top > height + scroll) continue
            val tool = tiles[i]
            paint.color = if ((pressed as? Target.Tile)?.index == i && dragging == null) theme.pressedKey else theme.key
            val rad = theme.dp(10f)
            canvas.drawRoundRect(r, rad, rad, paint)
            val faded = dragging == tool || !tool.availableIn(field)
            ToolbarIcons.draw(canvas, ToolbarIcons.forTool(tool, floatingOn), r.centerX(), r.centerY(), theme.dp(20f), tint(faded), iconPaint)
            labelPaint.color = tint(faded)
            canvas.drawText(tileLabels[i], r.centerX() - tileLabelWidths[i] / 2f, r.bottom + theme.dp(14.7f), labelPaint)
        }
        canvas.restore()

        // Gboard's scrollbar, only while the grid overflows: a flat 4 dp bar 2 dp from the right
        // edge (#8D8C90 over the light background, #707174 over the dark one), from just above the
        // first row of tiles.
        val max = maxScroll()
        if (max > 0f) {
            val trackTop = gridTop - theme.dp(3.33f)
            val trackH = height - trackTop
            val visible = (height - stripH) / (contentHeight - stripH)
            val thumbH = max(theme.dp(32f), trackH * visible.coerceIn(0f, 1f))
            val thumbTop = trackTop + (trackH - thumbH) * (scroll / max)
            paint.color = ColorUtils.setAlphaComponent(theme.ink, if (theme.dark) 0x6B else 0x75)
            val right = width - theme.dp(2f)
            canvas.drawRect(right - theme.dp(4f), thumbTop, right, thumbTop + thumbH, paint)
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
            ToolbarIcons.draw(canvas, ToolbarIcons.forTool(dragging, floatingOn), dragX, dragY, theme.dp(22.4f), theme.ink, iconPaint)
        }
    }

    private fun tint(faded: Boolean) = if (faded) ColorUtils.setAlphaComponent(theme.ink, 0x61) else theme.ink

    private fun tipShowing() = FeaturesMenuLayout.showTip(seenBefore = !tipEnabled, dragging = dragTool != null)

    override val aboveVisible: Boolean get() = width > 0 && tipShowing()

    /**
     * Gboard's tip, above the keyboard's top edge: a 38 dp pink pill with 14 sp text and a pointer
     * down to the slot it names (the last replaceable slot, or the one under a dragged tile). The
     * Mac button holds Gboard's mic position but cannot be replaced, so the tip never names it.
     * When the floating card sits too close to the screen top for that, the tip hangs below the
     * row instead, pointing up.
     */
    override fun drawAbove(canvas: Canvas, room: Float) {
        val slot = FeaturesMenuLayout.tipSlot(dragging = dragTool != null, hoverSlot = hoverSlot)
        val anchorX = topRects[slot].centerX()
        val gap = theme.dp(FeaturesMenuLayout.TIP_GAP_DP)
        val h = theme.dp(FeaturesMenuLayout.TIP_HEIGHT_DP)
        val below = FeaturesMenuLayout.tipBelow(room, h, gap)
        val edge = if (below) topRects[slot].bottom + gap else -gap
        val left = FeaturesMenuLayout.tipLeft(anchorX, tipWidth, width.toFloat(), theme.dp(FeaturesMenuLayout.TIP_MARGIN_DP))
        if (below) tipBody.set(left, edge, left + tipWidth, edge + h) else tipBody.set(left, edge - h, left + tipWidth, edge)
        paint.color = tipFill
        canvas.drawRoundRect(tipBody, h / 2f, h / 2f, paint)
        canvas.save()
        canvas.translate(anchorX, edge)
        if (below) canvas.scale(1f, -1f)
        canvas.drawPath(tipPointer, paint)
        canvas.restore()
        tipPaint.color = tipInk
        canvas.drawText(FeaturesMenuLayout.TIP_TEXT, tipBody.centerX(), tipBody.centerY() + tipCapHalf, tipPaint)
    }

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
                    val slot = slotAt(dragX, dragY)
                    if (slot != hoverSlot) {
                        hoverSlot = slot
                        invalidateTip()
                    }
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
        if (dragTool != null) invalidateTip()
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
        const val CAP_PROBE = "H"

        // Tip colours where the wallpaper palette is not used: Gboard's #FDD7FA on #2A122C in
        // light, and the same hue's dark container tones in dark.
        const val TIP_FILL_LIGHT = 0xFFFDD7FA.toInt()
        const val TIP_INK_LIGHT = 0xFF2A122C.toInt()
        const val TIP_FILL_DARK = 0xFF5D3F5E.toInt()
        const val TIP_INK_DARK = 0xFFFDD7FA.toInt()
    }
}

/**
 * The features menu's measurements and rules, kept free of Android types so they are tested on the
 * JVM. Measured on Gboard's menu at 1080 px and 480 dpi (3 px = 1 dp), keyboard top at y = 1515.
 */
object FeaturesMenuLayout {
    /** Grid tile labels: Gboard's 'E' is 23.5 px tall, Frog's was 26.7 px at 12.5 sp. */
    const val LABEL_SP = 11f

    /** "Hold and drag to customize": Gboard's 'H' is 25.7 px tall, Frog's was 29 px at 13.5 sp. */
    const val HINT_SP = 12f

    /**
     * The hint's tracking: at 12 sp the bundled medium face set it 476 px wide (x 303-778) with the
     * same ink as Gboard's 460 px (x 311-770), so its 25 gaps between letters close by 0.64 px each.
     */
    const val HINT_LETTER_SPACING = -0.0178f

    /** Ink width change of a [chars] long line at [textSizePx] when its letter spacing moves by [deltaEm]. */
    fun trackingDelta(chars: Int, textSizePx: Float, deltaEm: Float): Float = (chars - 1) * deltaEm * textSizePx

    /** The hint's cap centre: y = 1697.8 on Gboard, 8.93 dp below the 52 dp bar row. */
    const val HINT_CAP_CENTER_DP = 8.93f

    /** Top-row tiles: 139 x 96 px on Gboard. */
    const val TOP_TILE_WIDTH_DP = 46.3f
    const val TOP_TILE_HEIGHT_DP = 32f

    /**
     * Gboard's tip: a #FDD7FA pill 38 dp tall (y 1377-1490), its bottom 8 dp above the keyboard,
     * 16 dp of padding around 14 sp text (caps 30 px), a 12 x 7 dp pointer down to the slot and a
     * 2.3 dp margin from the screen edge (x 585-1072).
     */
    const val TIP_TEXT = "Drag here to replace"
    const val TIP_SP = 14f
    const val TIP_HEIGHT_DP = 38f
    const val TIP_PAD_X_DP = 16f
    const val TIP_GAP_DP = 8f
    const val TIP_POINTER_WIDTH_DP = 12f
    const val TIP_POINTER_HEIGHT_DP = 7f
    const val TIP_MARGIN_DP = 2.33f

    /** The glow ring around the named slot: from 2 dp inside its edge to 5 dp outside. */
    const val GLOW_INNER_DP = 2f
    const val GLOW_OUTER_DP = 5f

    /**
     * Centre of the menu's top row (back circle, pinned tiles, Mac button) from the menu's top: the
     * bar's own content row, so opening the menu moves nothing (Gboard: tiles y 1533-1628).
     */
    fun rowCenterY(stripRowCenter: Float): Float = stripRowCenter

    /** The top row's ends: the back circle's centre from the left, the Mac button's from the right. */
    const val LEFT_ANCHOR_DP = 22.83f
    const val RIGHT_ANCHOR_INSET_DP = 23.17f

    /** Centre x of pinned [slot]: the bar's 7-position pitch between the two anchors, as in the strip. */
    fun slotCenterX(slot: Int, leftAnchor: Float, rightAnchor: Float): Float =
        leftAnchor + (rightAnchor - leftAnchor) / (ToolbarConfig.SLOTS + 1) * (slot + 1)

    /**
     * The pinned slot the tip and its glow name: the one under a dragged tile, otherwise the last
     * replaceable slot. Gboard names its mic at the far right; Frog's Mac button holds that place
     * but is fixed, so "Drag here to replace" names the slot a drop really replaces.
     */
    fun tipSlot(dragging: Boolean, hoverSlot: Int): Int =
        if (dragging && hoverSlot in 0 until ToolbarConfig.SLOTS) hoverSlot else ToolbarConfig.SLOTS - 1

    /**
     * Whether the tip hangs below the top row (pointer up) rather than above the keyboard: when the
     * [room] above the menu, inside the keyboard window, cannot hold the tip and its gap. Only a
     * floating card near the screen top lacks it; docked, the window's headroom always fits it.
     */
    fun tipBelow(room: Float, tipHeight: Float, gap: Float): Boolean = room < tipHeight + gap

    /**
     * The tip shows on the menu's first open only ([seenBefore] is false then) and again during
     * every drag, as on Gboard, whose second open has no tip.
     */
    fun showTip(seenBefore: Boolean, dragging: Boolean): Boolean = !seenBefore || dragging

    /** What an open of the menu does with the tip: whether it shows, and the stored "seen" flag after. */
    data class TipOpen(val enabled: Boolean, val shown: Boolean)

    /**
     * The tip on an open: the first open ever ([shownBefore] false) shows it and marks it seen. A
     * [reopen] (the keyboard rebuilt under an open menu) keeps what that open showed ([tipThisOpen]),
     * so a resize or theme change during the first open does not take the tip away.
     */
    fun tipOnOpen(shownBefore: Boolean, reopen: Boolean, tipThisOpen: Boolean): TipOpen =
        if (reopen) TipOpen(enabled = tipThisOpen, shown = true) else TipOpen(enabled = !shownBefore, shown = true)

    /** The stored "tip seen" flag, or for a keyboard from before it existed, whether the bar was customised. */
    fun tipSeen(stored: Boolean?, customized: Boolean): Boolean = stored ?: customized

    /** Left edge of a [bodyWidth] tip centred on [anchorX], kept [margin] inside a [width] wide menu. */
    fun tipLeft(anchorX: Float, bodyWidth: Float, width: Float, margin: Float): Float =
        (anchorX - bodyWidth / 2f).coerceIn(margin, max(margin, width - margin - bodyWidth))

    /** The grid: every menu tool not in the bar. The Mac has its own button, never a tile. */
    fun gridTools(config: ToolbarConfig): List<ToolbarTool> = config.menuTiles
}
