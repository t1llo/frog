package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.text.TextPaint
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup

/**
 * Gboard's Text editing panel, in the keys' place ([TextEditLayout]): tall Left and Right cells around
 * Up, Select and Down, Select all / Copy / Paste down the right, Home, End and Delete along the
 * bottom. Arrows and Delete repeat while held. Controls the field can't use are greyed out and
 * ignore taps, as on Gboard ([TextEditState.enabledMask]): the service reports the field with
 * [setField], the panel watches the clipboard for Paste itself while it is shown.
 *
 * Gboard's grid starts [TextEditLayout.LIFT_DP] above the key area, in the bar's empty bottom band.
 * While shown, the panel is that much taller than [fixedHeight] and pulls its container up by as
 * much, so the grid sits there and taps on its top edge still reach the panel; hidden, the
 * container goes back. The keyboard's height does not change.
 */
@SuppressLint("ViewConstructor")
class TextEditPanel(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {

    interface Listener {
        fun onTextEdit(action: TextEditAction)
    }

    /** The key area's height; the panel adds its lift on top. */
    var fixedHeight = 0
        set(value) { if (field != value) { field = value; requestLayout() } }

    /** Whether Select is on (the arrows extend the selection). */
    var selecting = false
        set(value) { if (field != value) { field = value; invalidate() } }

    private val metrics = theme.metrics
    private val lift = Math.round(TextEditLayout.liftPx(metrics))
    private val radius = TextEditLayout.radiusPx(metrics)
    /** Reference px (3 per dp at 360 dp) to px, for the glyphs. */
    private val unit = metrics.glyph(1f / 3f)

    private val actions = TextEditAction.entries
    private val rects = Array(actions.size) { RectF() }
    private var hasText = false
    private var hasSelection = false
    private var canPaste = false
    private var enabled = TextEditState.enabledMask(hasText = false, hasSelection = false, canPaste = false)

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    private val textPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        textAlign = Paint.Align.CENTER
        typeface = theme.keyFace
        textSize = theme.sp(LABEL_SP) * metrics.labelScale
    }
    private val baselineDy = textPaint.fontMetrics.let { -(it.ascent + it.descent) / 2f }

    private val colors = Colors(theme)

    private val handler = Handler(Looper.getMainLooper())
    private var pressed = -1
    private var pointerId = -1

    private val repeat = object : Runnable {
        override fun run() {
            val i = pressed
            if (i < 0 || !isEnabled(i)) return
            listener.onTextEdit(actions[i])
            handler.postDelayed(this, REPEAT_MS)
        }
    }

    private val clipboard = context.getSystemService(ClipboardManager::class.java)
    private val clipListener = ClipboardManager.OnPrimaryClipChangedListener { readClipboard() }
    private var watchingClipboard = false

    /** What the field allows right now; called on open and whenever the selection moves. */
    fun setField(hasText: Boolean, hasSelection: Boolean) {
        this.hasText = hasText
        this.hasSelection = hasSelection
        updateEnabled()
    }

    private fun updateEnabled() {
        val mask = TextEditState.enabledMask(hasText, hasSelection, canPaste)
        if (mask == enabled) return
        enabled = mask
        // A control that just went grey stops repeating.
        if (pressed >= 0 && !isEnabled(pressed)) {
            handler.removeCallbacks(repeat)
            pressed = -1
        }
        invalidate()
    }

    private fun isEnabled(i: Int) = TextEditState.isEnabled(enabled, actions[i])

    /** Paste is live with text on the clipboard; the description is read, never the clip itself. */
    private fun readClipboard() {
        canPaste = runCatching { clipboard?.primaryClipDescription?.hasMimeType("text/*") == true }.getOrDefault(false)
        updateEnabled()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val keys = if (fixedHeight > 0) fixedHeight else theme.rowHeight.toInt() * 4
        setMeasuredDimension(w, keys + lift)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        val cells = TextEditLayout.cells(w.toFloat(), (h - lift).toFloat(), metrics)
        for (i in actions.indices) {
            val c = cells[i]
            rects[i].set(c.left, c.top, c.right, c.bottom)
        }
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.background)
        for (i in actions.indices) {
            val a = actions[i]
            val r = rects[i]
            val tonal = TextEditLayout.isTonal(a)
            val live = isEnabled(i)
            val on = a == TextEditAction.SELECT && selecting && live
            paint.color = when {
                on -> if (pressed == i) colors.selectedPressed else colors.selected
                pressed == i -> if (tonal) colors.tonalPressed else colors.keyPressed
                tonal -> colors.tonal
                else -> theme.key
            }
            canvas.drawRoundRect(r, radius, radius, paint)
            val ink = when {
                on -> colors.onSelected
                !live -> if (tonal) colors.tonalDisabledText else colors.keyDisabledText
                tonal -> colors.onTonal
                else -> theme.ink
            }
            val cx = r.centerX()
            val cy = r.centerY()
            when (val label = label(a)) {
                null -> {
                    // Icons are thinner than text, so Gboard's grey reads lighter on them.
                    val iconInk = if (live || on) ink else if (tonal) colors.tonalDisabledIcon else colors.keyDisabledIcon
                    Glyphs.draw(canvas, a, cx, cy, unit, iconInk, paint, strokePaint)
                }
                else -> {
                    textPaint.color = ink
                    canvas.drawText(label, cx, cy + baselineDy, textPaint)
                }
            }
        }
    }

    private fun label(action: TextEditAction): String? = when (action) {
        TextEditAction.SELECT -> "Select"
        TextEditAction.SELECT_ALL -> "Select all"
        TextEditAction.COPY -> "Copy"
        TextEditAction.PASTE -> "Paste"
        else -> null
    }

    /** The cell under ([x], [y]), or the nearest one within a gap's width (taps in the gaps count). */
    private fun cellAt(x: Float, y: Float): Int {
        val slop = TextEditLayout.GAP_DP * metrics.density * metrics.scale
        var best = -1
        var bestD = slop * slop
        for (i in rects.indices) {
            val r = rects[i]
            val dx = if (x < r.left) r.left - x else if (x > r.right) x - r.right else 0f
            val dy = if (y < r.top) r.top - y else if (y > r.bottom) y - r.bottom else 0f
            val d = dx * dx + dy * dy
            if (d <= bestD) {
                best = i
                bestD = d
                if (d == 0f) break
            }
        }
        return best
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                val i = cellAt(event.x, event.y)
                // Grey controls do nothing, not even the tap feedback.
                if (i < 0 || !isEnabled(i)) return true
                pointerId = event.getPointerId(0)
                pressed = i
                if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                if (actions[i].repeats) {
                    listener.onTextEdit(actions[i])
                    handler.postDelayed(repeat, REPEAT_START_MS)
                }
                invalidate()
            }
            MotionEvent.ACTION_MOVE -> {
                val i = pressed
                if (i < 0) return true
                val p = event.findPointerIndex(pointerId)
                if (p < 0) return true
                if (cellAt(event.getX(p), event.getY(p)) != i) {
                    handler.removeCallbacks(repeat)
                    pressed = -1
                    invalidate()
                }
            }
            MotionEvent.ACTION_UP -> {
                val i = pressed
                handler.removeCallbacks(repeat)
                pressed = -1
                if (i >= 0 && isEnabled(i) && !actions[i].repeats) listener.onTextEdit(actions[i])
                invalidate()
            }
            MotionEvent.ACTION_CANCEL -> {
                handler.removeCallbacks(repeat)
                pressed = -1
                invalidate()
            }
        }
        return true
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        syncShown()
    }

    override fun onDetachedFromWindow() {
        handler.removeCallbacks(repeat)
        stopWatchingClipboard()
        super.onDetachedFromWindow()
    }

    override fun onVisibilityChanged(changedView: View, visibility: Int) {
        super.onVisibilityChanged(changedView, visibility)
        if (visibility != VISIBLE) {
            handler.removeCallbacks(repeat)
            pressed = -1
        }
        if (changedView === this) syncShown()
    }

    /** Shown: lift the container and watch the clipboard. Hidden: put both back. */
    private fun syncShown() {
        val shown = visibility == VISIBLE && isAttachedToWindow
        val container = (parent as? View)?.layoutParams as? ViewGroup.MarginLayoutParams
        val margin = if (shown) -lift else 0
        if (container != null && container.topMargin != margin) {
            container.topMargin = margin
            (parent as View).requestLayout()
        }
        if (shown && !watchingClipboard) {
            watchingClipboard = true
            clipboard?.addPrimaryClipChangedListener(clipListener)
            readClipboard()
        } else if (!shown) {
            stopWatchingClipboard()
        }
    }

    private fun stopWatchingClipboard() {
        if (!watchingClipboard) return
        watchingClipboard = false
        clipboard?.removePrimaryClipChangedListener(clipListener)
    }

    /**
     * Gboard's tones: column 4 and Delete use the secondary container in light, the neutral-variant
     * container (#44464F on the baseline palette) in dark for the Material You palettes. A grey
     * control is its colour mixed into the cell: 24 % for labels, 19 % for the thinner icons
     * (measured: #CFD3D5 / #D9DCDD on white, #B6BDD2 / #BEC4DA on #DCE2F9, #5D5E64 / #54555B on
     * #33343A, #6A6B74 on #44464F).
     */
    private class Colors(theme: KeyboardTheme) {
        private val materialDark = theme.dark &&
            (theme.style == KeyboardThemeStyle.DYNAMIC || theme.style == KeyboardThemeStyle.CLEAN)
        val tonal = if (materialDark) theme.separator else theme.specialKey
        val onTonal = if (materialDark) theme.ink else theme.onSpecialKey
        val tonalPressed = if (materialDark) KeyboardPalettes.mix(tonal, theme.ink, 0.14f) else theme.pressedSpecialKey
        val keyPressed = theme.pressedKey
        val selected = theme.panelTonal
        val onSelected = theme.onPanelTonal
        val selectedPressed = theme.pressedPanelTonal
        private val greyBase = if (theme.dark) theme.ink else theme.onSpecialKey
        val keyDisabledText = KeyboardPalettes.mix(theme.key, greyBase, DISABLED_TEXT)
        val keyDisabledIcon = KeyboardPalettes.mix(theme.key, greyBase, DISABLED_ICON)
        val tonalDisabledText = KeyboardPalettes.mix(tonal, greyBase, DISABLED_TEXT)
        val tonalDisabledIcon = KeyboardPalettes.mix(tonal, greyBase, DISABLED_ICON)
    }

    /**
     * Frog's own glyphs, sized to Gboard's ink boxes at 1080 px: arrows 27 x 44 with a 7.5 px stroke,
     * Home and End 40 x 39, Delete 75 x 60 (sitting 3 px low, as Gboard's does). Built once in
     * reference px around the cell centre; drawing only scales the canvas.
     */
    private object Glyphs {
        private const val ARROW_STROKE = 7.5f
        private const val ARROW_ARM = 19.35f
        private const val ARROW_APEX = 9.75f
        private const val EDGE_STROKE = 6.5f
        private const val EDGE_ARM = 16.8f
        private const val DELETE_STROKE = 6.3f

        private val left = Path().apply { chevron(this, -ARROW_APEX, 0f, -1f, 0f, ARROW_ARM) }
        private val right = Path().apply { chevron(this, ARROW_APEX, 0f, 1f, 0f, ARROW_ARM) }
        private val up = Path().apply { chevron(this, 0f, -8f, 0f, -1f, ARROW_ARM) }
        private val down = Path().apply { chevron(this, 0f, 8f, 0f, 1f, ARROW_ARM) }
        private val homeArrow = Path().apply { chevron(this, 1.8f, 0f, -1f, 0f, EDGE_ARM) }
        private val endArrow = Path().apply { chevron(this, -1.8f, 0f, 1f, 0f, EDGE_ARM) }
        private val homeBar = RectF(-19.5f, -19.5f, -13f, 19.5f)
        private val endBar = RectF(13f, -19.5f, 19.5f, 19.5f)
        private val deleteOutline = Path().apply {
            val top = -23.35f
            val bottom = 29.9f
            val right = 33.15f
            val r = 4.5f
            moveTo(-35.3f, 3.3f)
            lineTo(-18.1f, top)
            lineTo(right - r, top)
            quadTo(right, top, right, top + r)
            lineTo(right, bottom - r)
            quadTo(right, bottom, right - r, bottom)
            lineTo(-18.1f, bottom)
            close()
        }
        private val deleteCross = Path().apply {
            val cx = 3.4f
            val cy = 3.3f
            val a = 10.65f
            moveTo(cx - a, cy - a); lineTo(cx + a, cy + a)
            moveTo(cx + a, cy - a); lineTo(cx - a, cy + a)
        }

        /**
         * A right-angled chevron pointing along ([dx], [dy]) with its centreline apex at ([ax], [ay])
         * and arms [arm] long on each axis.
         */
        private fun chevron(p: Path, ax: Float, ay: Float, dx: Float, dy: Float, arm: Float) {
            // Arms go back from the apex (against the direction) and out to both sides.
            val bx = -dx * arm
            val by = -dy * arm
            val sx = dy * arm
            val sy = dx * arm
            p.moveTo(ax + bx + sx, ay + by + sy)
            p.lineTo(ax, ay)
            p.lineTo(ax + bx - sx, ay + by - sy)
        }

        fun draw(canvas: Canvas, action: TextEditAction, cx: Float, cy: Float, unit: Float, color: Int, fill: Paint, stroke: Paint) {
            canvas.save()
            canvas.translate(cx, cy)
            canvas.scale(unit, unit)
            fill.color = color
            stroke.color = color
            stroke.strokeCap = Paint.Cap.BUTT
            stroke.strokeJoin = Paint.Join.MITER
            when (action) {
                TextEditAction.LEFT -> drawStroke(canvas, left, ARROW_STROKE, stroke)
                TextEditAction.RIGHT -> drawStroke(canvas, right, ARROW_STROKE, stroke)
                TextEditAction.UP -> drawStroke(canvas, up, ARROW_STROKE, stroke)
                TextEditAction.DOWN -> drawStroke(canvas, down, ARROW_STROKE, stroke)
                TextEditAction.HOME -> {
                    canvas.drawRect(homeBar, fill)
                    drawStroke(canvas, homeArrow, EDGE_STROKE, stroke)
                }
                TextEditAction.END -> {
                    canvas.drawRect(endBar, fill)
                    drawStroke(canvas, endArrow, EDGE_STROKE, stroke)
                }
                TextEditAction.BACKSPACE -> {
                    stroke.strokeJoin = Paint.Join.ROUND
                    drawStroke(canvas, deleteOutline, DELETE_STROKE, stroke)
                    stroke.strokeCap = Paint.Cap.ROUND
                    drawStroke(canvas, deleteCross, DELETE_STROKE, stroke)
                }
                else -> Unit
            }
            canvas.restore()
        }

        private fun drawStroke(canvas: Canvas, path: Path, width: Float, paint: Paint) {
            paint.strokeWidth = width
            canvas.drawPath(path, paint)
        }
    }

    private companion object {
        const val REPEAT_START_MS = 400L
        const val REPEAT_MS = 50L
        /** Gboard's labels: 16 sp Google Sans Text; the bundled Flex font needs 16.5 sp for the same ink. */
        const val LABEL_SP = 16.5f
        const val DISABLED_TEXT = 0.24f
        const val DISABLED_ICON = 0.19f
    }
}
