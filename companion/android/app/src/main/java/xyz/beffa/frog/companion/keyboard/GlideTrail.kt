package xyz.beffa.frog.companion.keyboard

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import xyz.beffa.frog.companion.keyboard.glide.TrailPoints
import kotlin.math.sqrt

/**
 * The glide trail Gboard draws under the finger: a comet in the theme's accent colour, round at the
 * fingertip and tapering to a thin tail, each part fading out [LIFETIME_MS] after the finger passed and
 * the whole trail fading over [LIFT_FADE_MS] once it lifts. Drawn by [KeyOverlay] as one filled
 * outline per frame; nothing is allocated while drawing.
 */
class GlideTrail(private val theme: KeyboardTheme) {
    private val points = TrailPoints(CAPACITY)
    private val path = Path()
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val lx = FloatArray(CAPACITY + 1)
    private val ly = FloatArray(CAPACITY + 1)
    private val rx = FloatArray(CAPACITY + 1)
    private val ry = FloatArray(CAPACITY + 1)
    private val maxWidth = theme.dp(MAX_WIDTH_DP)
    private val minStep = theme.dp(1f)
    private val subStep = theme.dp(3f)
    private var liftedAt = 0L

    /** Starts a new trail, dropping what is left of the last one. */
    fun start() {
        points.clear()
        liftedAt = 0L
    }

    fun add(x: Float, y: Float, time: Long) {
        if (liftedAt != 0L) return
        points.add(x, y, time, minStep, subStep)
    }

    /** The finger lifted at [time]: the trail fades out from here. */
    fun lift(time: Long) {
        if (liftedAt != 0L) return
        points.finish(subStep)
        liftedAt = time
    }

    fun clear() {
        points.clear()
        liftedAt = 0L
    }

    /** Draws the trail as of [now]; true while it still needs frames. */
    fun draw(canvas: Canvas, now: Long): Boolean {
        points.dropOlderThan(now - LIFETIME_MS)
        val fade = if (liftedAt == 0L) 1f else TrailPoints.fadeAfterLift(now - liftedAt, LIFT_FADE_MS)
        val n = points.size + if (points.hasHead) 1 else 0
        // Nothing left to see (lifted and faded, or the finger has rested longer than a trail lives).
        if (n == 0 || fade <= 0f || now - timeAt(n - 1) >= LIFETIME_MS) {
            if (liftedAt != 0L) clear()
            return false
        }
        paint.color = theme.accent
        paint.alpha = (fade * 255f).toInt().coerceIn(0, 255)

        // Offset each point sideways by half its width along the local normal: left edge forward,
        // right edge back, one closed outline.
        var count = 0
        for (i in 0 until n) {
            val w = TrailPoints.widthAt(now - timeAt(i), LIFETIME_MS, maxWidth) / 2f
            val prev = if (i > 0) i - 1 else i
            val next = if (i < n - 1) i + 1 else i
            var dx = xAt(next) - xAt(prev)
            var dy = yAt(next) - yAt(prev)
            val len = sqrt(dx * dx + dy * dy)
            if (len < 1e-3f) {
                if (count == 0) {
                    dx = 1f
                    dy = 0f
                } else {
                    // A turn back on itself: keep the previous normal.
                    dx = lx[count - 1] - rx[count - 1]
                    dy = ly[count - 1] - ry[count - 1]
                    val l = sqrt(dx * dx + dy * dy).coerceAtLeast(1e-3f)
                    val nx = dx / l
                    val ny = dy / l
                    lx[count] = xAt(i) + nx * w
                    ly[count] = yAt(i) + ny * w
                    rx[count] = xAt(i) - nx * w
                    ry[count] = yAt(i) - ny * w
                    count++
                    continue
                }
            } else {
                dx /= len
                dy /= len
            }
            lx[count] = xAt(i) - dy * w
            ly[count] = yAt(i) + dx * w
            rx[count] = xAt(i) + dy * w
            ry[count] = yAt(i) - dx * w
            count++
        }
        if (count >= 2) {
            path.rewind()
            path.moveTo(lx[0], ly[0])
            for (i in 1 until count) path.lineTo(lx[i], ly[i])
            for (i in count - 1 downTo 0) path.lineTo(rx[i], ry[i])
            path.close()
            canvas.drawPath(path, paint)
        }
        // Round fingertip.
        val tipW = TrailPoints.widthAt(now - timeAt(n - 1), LIFETIME_MS, maxWidth) / 2f
        if (tipW > 0f) canvas.drawCircle(xAt(n - 1), yAt(n - 1), tipW, paint)
        return true
    }

    private fun xAt(i: Int): Float = if (i < points.size) points.x(i) else points.headX
    private fun yAt(i: Int): Float = if (i < points.size) points.y(i) else points.headY
    private fun timeAt(i: Int): Long = if (i < points.size) points.time(i) else points.headTime

    private companion object {
        const val CAPACITY = 512
        const val MAX_WIDTH_DP = 5.5f
        const val LIFETIME_MS = 260L
        const val LIFT_FADE_MS = 200L
    }
}
