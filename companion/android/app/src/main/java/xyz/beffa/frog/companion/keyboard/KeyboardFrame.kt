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

/**
 * Root of the input view, laid out like Gboard's window: the keyboard [panel] sits at the bottom and
 * a transparent headroom band above it lets key previews and long-press panels rise past the
 * keyboard's top edge. The band also carries Gboard's elevation shadow, drawn above the top edge
 * (over the app) rather than inside the keyboard. The service reports [keyboardTopInWindow] as the
 * content inset, so apps lay out down to the keyboard and taps in the band reach the app.
 */
@SuppressLint("ViewConstructor")
class KeyboardFrame(
    context: Context,
    private val theme: KeyboardTheme,
    val panel: View,
    private val overlay: View,
) : FrameLayout(context) {

    private val headroom = (KeyboardGeometry.OVERLAY_HEADROOM_DP * theme.density).toInt()
    private val shadowHeight = theme.metrics.topShadow
    private val shadowPaint = Paint()
    private var shadowFor = Int.MIN_VALUE
    private val loc = IntArray(2)

    init {
        clipChildren = false
        addView(
            panel,
            LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM).apply {
                topMargin = headroom
            },
        )
        addView(overlay, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        // The long-press scrim dims the keyboard only, never the app behind the headroom band.
        (overlay as? KeyOverlay)?.scrimTop = (panel.top - overlay.top).toFloat()
    }

    /** Window y of the keyboard's top edge, or -1 when the keyboard is not on screen. */
    fun keyboardTopInWindow(): Int {
        if (!panel.isShown) return -1
        panel.getLocationInWindow(loc)
        return loc[1]
    }

    override fun dispatchDraw(canvas: Canvas) {
        if (panel.visibility == View.VISIBLE && shadowHeight > 0f) drawTopShadow(canvas, panel.top.toFloat())
        super.dispatchDraw(canvas)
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

    private companion object {
        const val SHADOW_STOPS = 6
        const val SHADOW_EDGE_ALPHA = 10f
    }
}
