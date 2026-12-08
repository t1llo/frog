package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Root of the input view, laid out like Gboard's window: the keyboard [panel] sits at the bottom and
 * a transparent headroom band above it lets key previews and long-press panels rise past the
 * keyboard's top edge. The band also carries Gboard's elevation shadow, drawn above the top edge
 * (over the app) rather than inside the keyboard. The service reports [keyboardTopInWindow] as the
 * content inset, so apps lay out down to the keyboard and taps in the band reach the app.
 *
 * With [floating] set, the window spans the screen instead and [panel] is a [FloatingCard] placed
 * where [FloatingState] says; the key overlay follows the card, so previews and long-press panels
 * behave exactly as when docked. The service then reports only the card as touchable.
 */
@SuppressLint("ViewConstructor")
class KeyboardFrame(
    context: Context,
    private val theme: KeyboardTheme,
    val panel: View,
    private val overlay: View,
    private val floating: FloatingState? = null,
) : FrameLayout(context), FloatingCard.Host {

    /** What the floating card reports back: a move to save, or a drop that docks the keyboard. */
    interface FloatingListener {
        fun onFloatingMoved()
        fun onFloatingDock()
    }

    /**
     * Something a view inside the keyboard draws over the app above the keyboard's top edge, like
     * the features menu's "Drag here to replace" tip. Drawn in that view's own coordinates; [room]
     * is how far this window reaches above the view's top (px), so it can stay on screen.
     */
    interface Above {
        val aboveVisible: Boolean
        fun drawAbove(canvas: Canvas, room: Float)
    }

    var floatingListener: FloatingListener? = null

    /** Drawn after everything else while its view is shown; see [Above]. */
    var above: Above? = null

    /** The navigation bar's height at the bottom of the window; a floating card stays above it. */
    var bottomInset = 0
        set(value) {
            if (field != value) {
                field = value
                if (floating != null) requestLayout()
            }
        }

    val isFloating: Boolean get() = floating != null

    private val headroom = (KeyboardGeometry.OVERLAY_HEADROOM_DP * theme.density).toInt()
    private val shadowHeight = theme.metrics.topShadow
    private val shadowPaint = Paint()
    private var shadowFor = Int.MIN_VALUE
    private val loc = IntArray(2)
    private val aboveLoc = IntArray(2)
    private val dockThreshold = theme.dp(FloatingState.DOCK_THRESHOLD_DP).roundToInt()
    private var dragRawX = 0f
    private var dragRawY = 0f
    private var dragLeft = 0f
    private var dragBottom = 0f

    init {
        clipChildren = false
        if (floating == null) {
            addView(
                panel,
                LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM).apply {
                    topMargin = headroom
                },
            )
        } else {
            addView(panel, LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            (panel as? FloatingCard)?.host = this
            // The card is elevated, which would draw it over a later sibling: lift the overlay
            // above it so previews and long-press panels stay on top. It has no outline, so no shadow.
            overlay.translationZ = theme.dp(FloatingState.ELEVATION_DP + 1f)
            // The overlay is not clipped to the card: round its long-press scrim to the card's corners.
            (overlay as? KeyOverlay)?.scrimRadius = theme.dp(FloatingState.CORNER_DP)
        }
        addView(overlay, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val f = floating
        if (f == null) {
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            return
        }
        // Floating: take the whole window, so the card can go anywhere on it.
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val h = if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.UNSPECIFIED) {
            resources.displayMetrics.heightPixels
        } else {
            MeasureSpec.getSize(heightMeasureSpec)
        }
        val cardW = f.cardWidth(w)
        panel.measure(
            MeasureSpec.makeMeasureSpec(cardW, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(h, MeasureSpec.AT_MOST),
        )
        overlay.measure(
            MeasureSpec.makeMeasureSpec(cardW, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(panel.measuredHeight + headroom, MeasureSpec.EXACTLY),
        )
        setMeasuredDimension(w, h)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val f = floating
        if (f == null) {
            super.onLayout(changed, left, top, right, bottom)
        } else {
            val cardW = panel.measuredWidth
            val cardH = panel.measuredHeight
            f.place(right - left, usableBottom(), cardW, cardH, FloatingState.defaultLift(bottom - top, dockThreshold))
            panel.layout(f.placedLeft, f.placedTop, f.placedLeft + cardW, f.placedTop + cardH)
            overlay.layout(f.placedLeft, f.placedTop - headroom, f.placedLeft + cardW, f.placedTop + cardH)
            // The tip above the card is drawn by this view at the card's position.
            if (above != null) invalidate()
        }
        // The long-press scrim dims the keyboard only, never the app behind the headroom band.
        (overlay as? KeyOverlay)?.scrimTop = (panel.top - overlay.top).toFloat()
    }

    private fun usableBottom(): Int = (height - bottomInset).coerceAtLeast(0)

    /** Window y of the keyboard's top edge, or -1 when the keyboard is not on screen. */
    fun keyboardTopInWindow(): Int {
        if (!panel.isShown) return -1
        panel.getLocationInWindow(loc)
        return loc[1]
    }

    /**
     * Fills [out] with the floating card's bounds in window coordinates (left, top, right, bottom).
     * False when not floating or the card is not on screen.
     */
    fun cardBoundsInWindow(out: IntArray): Boolean {
        if (floating == null || !panel.isShown) return false
        panel.getLocationInWindow(loc)
        out[0] = loc[0]
        out[1] = loc[1]
        out[2] = loc[0] + panel.width
        out[3] = loc[1] + panel.height
        return true
    }

    /** Window y of this view's bottom edge. */
    fun bottomInWindow(): Int {
        getLocationInWindow(loc)
        return loc[1] + height
    }

    override fun dispatchDraw(canvas: Canvas) {
        if (floating == null && panel.visibility == View.VISIBLE && shadowHeight > 0f) drawTopShadow(canvas, panel.top.toFloat())
        super.dispatchDraw(canvas)
        drawAboveLayer(canvas)
    }

    private fun drawAboveLayer(canvas: Canvas) {
        val a = above ?: return
        val v = a as? View ?: return
        if (!v.isShown || !a.aboveVisible) return
        v.getLocationInWindow(aboveLoc)
        getLocationInWindow(loc)
        val saved = canvas.save()
        val room = (aboveLoc[1] - loc[1]).toFloat()
        canvas.translate((aboveLoc[0] - loc[0]).toFloat(), room)
        a.drawAbove(canvas, room)
        canvas.restoreToCount(saved)
    }

    /**
     * Gboard's shadow: about 11 px (at 1080 px) above the edge, up to 4% black at the edge in both
     * themes (#E5E4EB over #EEEDF4 in light, a faint #1D1E23 in dark), fading out with an ease-in.
     */
    private fun drawTopShadow(canvas: Canvas, edge: Float) {
        val top = edge - shadowHeight
        if (shadowFor != edge.toInt()) {
            shadowFor = edge.toInt()
            val stops = FloatArray(SHADOW_STOPS) { it / (SHADOW_STOPS - 1f) }
            val colors = IntArray(SHADOW_STOPS) { i ->
                val a = SHADOW_EDGE_ALPHA * stops[i].toDouble().pow(1.5).toFloat()
                (a.toInt().coerceIn(0, 255)) shl 24
            }
            shadowPaint.shader = LinearGradient(0f, top, 0f, edge, colors, stops, Shader.TileMode.CLAMP)
        }
        canvas.drawRect(0f, top, width.toFloat(), edge, shadowPaint)
    }

    // region floating card drag

    override fun onCardDragStart(rawX: Float, rawY: Float) {
        val f = floating ?: return
        dragRawX = rawX
        dragRawY = rawY
        dragLeft = f.placedLeft.toFloat()
        dragBottom = (f.placedTop + panel.height).toFloat()
    }

    override fun onCardDrag(rawX: Float, rawY: Float) {
        val f = floating ?: return
        f.moveTo(dragLeft + rawX - dragRawX, dragBottom + rawY - dragRawY, width, usableBottom(), panel.width, panel.height)
        requestLayout()
    }

    override fun onCardDragEnd(cancelled: Boolean) {
        val f = floating ?: return
        if (!cancelled && f.shouldDock(usableBottom(), dockThreshold)) {
            floatingListener?.onFloatingDock()
        } else {
            floatingListener?.onFloatingMoved()
        }
    }

    // endregion

    private companion object {
        const val SHADOW_STOPS = 6
        const val SHADOW_EDGE_ALPHA = 10f
    }
}
