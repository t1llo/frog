package xyz.beffa.frog.companion.keyboard

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import xyz.beffa.frog.companion.keyboard.glide.TrailPoints
import kotlin.math.max
import kotlin.math.min

/**
 * The glide trail Gboard draws under the finger: a translucent ribbon in the accent container tone
 * (the enter key's colour, system_accent1_200 #B0C6FF on the baseline palette, in light and dark
 * alike, so the key labels show through it), [HEAD_WIDTH_DP] wide and nearly opaque at the
 * fingertip. The enter key is accent1_200 in both themes once the round-4 keys palette is merged
 * (its KeyPaletteTest pins it); until then the trail takes whatever colour the enter key has.
 * Every point of it narrows and fades as it ages, down to a ribbon still 16 px wide (never a
 * hairline) that holds for as long as the finger is down ([TrailPoints.widthAt],
 * [TrailPoints.alphaAt], [TrailPoints.heldAge]), so a word's whole path stays on screen while it is
 * drawn, long and slow words too.
 * Once the finger lifts the ribbon stops ageing and, as it was at the lift, narrows and fades away
 * together, gently, over [TrailPoints.LIFT_FADE_MS] ([TrailPoints.liftWidth], [TrailPoints.liftAlpha]).
 *
 * Measured on Gboard's recording (rec_glide, 1080 px wide, h-e-l-l-o and w-o-r-l-d, the same points
 * of the path followed frame by frame): 36 px wide and 97% of the colour at the head, 34 px at 100 ms,
 * 30 px and 80% at 200 ms, 26 px at 300 ms, 23 px and 60% at 400 ms, 19 px and 50% at 500 ms, 16 px
 * at 600 ms; the colour over the keys (185,203,250) in light, #98ADDB in dark. After the lift its ink
 * (pixels differing from the keys) fell to 48% at 200 ms, 17% at 400 ms and 4% at 650 ms, gone by
 * 850 ms, the ribbon keeping its shape while it thinned and lost colour. Where the path crosses itself
 * the newer part covers the older one, it does not darken.
 *
 * Drawn by [KeyOverlay] as one round-capped stroke per smoothed segment into a layer the size of the
 * trail, each replacing what is under it (SRC), so joints and crossings never double up; nothing is
 * allocated while drawing. The newest touch sample, not yet smoothed into the ribbon (that needs the
 * sample after it), is a round dot at the fingertip, as on Gboard, whose ribbon also trails its
 * fingertip dot by one sample: a few px with a finger, a key apart with the eval's sparse events.
 */
class GlideTrail(private val theme: KeyboardTheme) {
    private val points = TrailPoints(CAPACITY)
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
        xfermode = PorterDuffXfermode(PorterDuff.Mode.SRC)
    }
    private val headWidth = theme.metrics.glyph(HEAD_WIDTH_DP)
    private val minStep = theme.dp(1f)
    private val subStep = theme.dp(3f)
    private var lifted = false
    private var liftedAt = 0L

    /** The lift's factors for width and opacity in the frame being drawn (1 while the finger is down). */
    private var widthFade = 1f
    private var alphaFade = 1f

    /** Starts a new trail, dropping what is left of the last one. */
    fun start() {
        points.clear()
        lifted = false
    }

    fun add(x: Float, y: Float, time: Long) {
        if (lifted) return
        points.add(x, y, time, minStep, subStep)
    }

    /** The finger lifted at [time]: the trail stops growing and fades away. */
    fun lift(time: Long) {
        if (lifted) return
        points.finish(subStep)
        lifted = true
        liftedAt = time
    }

    fun clear() {
        points.clear()
        lifted = false
    }

    /** Draws the trail as of [now]; true while it still needs frames. */
    fun draw(canvas: Canvas, now: Long): Boolean {
        // After the lift the ribbon keeps the taper it had then (it stops ageing) and fades as a whole.
        // While the finger is down nothing ages out: older parts hold at the floor (TrailPoints.heldAge),
        // so a slow or long word keeps its whole path; the ring's capacity bounds what is kept.
        val agedAt = if (lifted) min(now, liftedAt) else now
        val n = points.size + if (points.hasHead) 1 else 0
        widthFade = if (lifted) TrailPoints.liftWidth(now - liftedAt) else 1f
        alphaFade = if (lifted) TrailPoints.liftAlpha(now - liftedAt) else 1f
        // Nothing left to see (nothing drawn yet, or faded after the lift).
        if (n == 0 || widthFade <= 0f || alphaFade <= 0f) {
            if (lifted) clear()
            return false
        }
        var left = Float.MAX_VALUE
        var top = Float.MAX_VALUE
        var right = -Float.MAX_VALUE
        var bottom = -Float.MAX_VALUE
        for (i in 0 until n) {
            left = min(left, xAt(i))
            right = max(right, xAt(i))
            top = min(top, yAt(i))
            bottom = max(bottom, yAt(i))
        }
        val pad = headWidth
        val saved = canvas.saveLayer(left - pad, top - pad, right + pad, bottom + pad, null)
        paint.color = theme.enterKey
        if (n == 1) {
            setStyleFor(agedAt - timeAt(0), agedAt - timeAt(0))
            canvas.drawPoint(xAt(0), yAt(0), paint)
        } else {
            // Oldest first: each segment replaces whatever older part of the trail lies under it.
            for (i in 1 until n) {
                if (i == n - 1 && points.hasHead) {
                    // The newest sample isn't smoothed in yet: a dot at the fingertip, as Gboard draws it,
                    // ahead of the ribbon by up to one touch sample.
                    setStyleFor(agedAt - timeAt(i), agedAt - timeAt(i))
                    if (paint.strokeWidth > 0f) canvas.drawPoint(xAt(i), yAt(i), paint)
                    continue
                }
                setStyleFor(agedAt - timeAt(i - 1), agedAt - timeAt(i))
                if (paint.strokeWidth <= 0f) continue
                canvas.drawLine(xAt(i - 1), yAt(i - 1), xAt(i), yAt(i), paint)
            }
        }
        canvas.restoreToCount(saved)
        // A resting finger: once even the newest point is held at the floor nothing changes until it moves
        // (a new sample invalidates the trail again).
        return lifted || agedAt - timeAt(n - 1) < TrailPoints.heldAge(Long.MAX_VALUE, LIFETIME_MS)
    }

    /** Width and opacity of a segment between points [olderAge] and [newerAge] ms old. */
    private fun setStyleFor(olderAge: Long, newerAge: Long) {
        val older = TrailPoints.heldAge(olderAge, LIFETIME_MS)
        val newer = TrailPoints.heldAge(newerAge, LIFETIME_MS)
        val w = (TrailPoints.widthAt(older, LIFETIME_MS, headWidth) + TrailPoints.widthAt(newer, LIFETIME_MS, headWidth)) / 2f
        paint.strokeWidth = w * widthFade
        paint.alpha = (TrailPoints.alphaAt(newer, LIFETIME_MS, HEAD_ALPHA) * alphaFade * 255f).toInt().coerceIn(0, 255)
    }

    private fun xAt(i: Int): Float = if (i < points.size) points.x(i) else points.headX
    private fun yAt(i: Int): Float = if (i < points.size) points.y(i) else points.headY
    private fun timeAt(i: Int): Long = if (i < points.size) points.time(i) else points.headTime

    companion object {
        /**
         * Points held, one per 3 dp of path: about 2300 dp, six widths of the keyboard, more than the
         * longest word's path; past that the oldest part of the path is dropped first.
         */
        const val CAPACITY = 768
        /** Width at the fingertip in key-area dp: 39 px on a 1080 px wide phone, drawn, it measures as Gboard's head on the recordings (36 px across at half its colour). */
        const val HEAD_WIDTH_DP = 13f
        /** Opacity of the colour at the fingertip. */
        const val HEAD_ALPHA = 0.97f
        /**
         * The age scale of [TrailPoints.widthAt] and [TrailPoints.alphaAt]: a point is drawn no older
         * than [LIFETIME_MS] - [TrailPoints.END_FADE_MS] ([TrailPoints.heldAge]), where it is at the floor.
         */
        const val LIFETIME_MS = 1300L
    }
}
