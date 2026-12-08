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
 * fingertip ([HEAD_ALPHA]; [HEAD_ALPHA_DARK] over dark keys, where Gboard's core reads a little
 * stronger). The enter key is accent1_200 in both themes once the round-4 keys palette is merged
 * (its KeyPaletteTest pins it); until then the trail takes whatever colour the enter key has.
 * Every point of it narrows and fades as it ages, down to a ribbon still 16 px wide (never a
 * hairline) that holds for as long as the finger is down ([TrailPoints.widthAt],
 * [TrailPoints.alphaAt], [TrailPoints.heldAge]), so a word's whole path stays on screen while it is
 * drawn, long and slow words too.
 * Once the finger lifts the ribbon stops ageing and, as it was at the lift, narrows and loses colour
 * over [TrailPoints.LIFT_FADE_MS], every part as much as the head, so the faint older parts go first
 * and the head lingers ([TrailPoints.liftWidth], [TrailPoints.liftedAlpha]).
 *
 * Measured on Gboard's recording (rec_glide, 1080 px wide, h-e-l-l-o and w-o-r-l-d, the same points
 * of the path followed frame by frame): 36 px wide and 97% of the colour at the head, 34 px at 100 ms,
 * 30 px and 80% at 200 ms, 26 px at 300 ms, 23 px and 60% at 400 ms, 19 px and 50% at 500 ms, 16 px
 * at 600 ms; the colour over the keys (185,203,250) in light, #98ADDB in dark. Its ink after the lift
 * (trail.py) is in [TrailPoints.LIFT_FADE_MS]: none left by 600 ms. Where the path crosses itself the
 * newer part covers the older one, it does not darken.
 *
 * Drawn by [KeyOverlay] as one round-capped stroke per piece of the smoothed path into a layer the size
 * of the trail, each replacing what is under it (SRC), so joints and crossings never double up; nothing
 * is allocated while drawing. The newest touch sample, not yet smoothed in (that needs the sample after
 * it), is joined to the ribbon by a straight piece ([TrailPoints.forEachPiece]), so the ribbon reaches
 * the fingertip: no dot a sample ahead of it, a key apart with the eval's sparse events. A trail of a
 * single point is a round dot.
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
    private val headAlpha = if (theme.dark) HEAD_ALPHA_DARK else HEAD_ALPHA
    private val minStep = theme.dp(1f)
    private val subStep = theme.dp(3f)
    private var lifted = false
    private var liftedAt = 0L

    /**
     * The head's opacity at the lift, what every part of the ribbon loses over the fade
     * ([TrailPoints.liftedAlpha]): [headAlpha] after a moving finger, the tail's floor after one that
     * rested before lifting, whose ribbon then fades over the same time rather than at once.
     */
    private var liftBase = 0f

    /** The lift's factor for the width in the frame being drawn (1 while the finger is down)... */
    private var widthFade = 1f

    /** ...and the time since the lift (negative while the finger is down). */
    private var sinceLift = -1L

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
        val n = points.drawnSize
        liftBase = if (n == 0) 0f else TrailPoints.alphaAt(TrailPoints.heldAge(time - points.pointTime(n - 1), LIFETIME_MS), LIFETIME_MS, headAlpha)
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
        val n = points.drawnSize
        widthFade = if (lifted) TrailPoints.liftWidth(now - liftedAt) else 1f
        sinceLift = if (lifted) now - liftedAt else -1L
        // Nothing left to see (nothing drawn yet, or faded after the lift: the head, the most opaque, gone).
        if (n == 0 || widthFade <= 0f || (lifted && TrailPoints.liftedAlpha(liftBase, liftBase, sinceLift) <= 0f)) {
            if (lifted) clear()
            return false
        }
        var left = Float.MAX_VALUE
        var top = Float.MAX_VALUE
        var right = -Float.MAX_VALUE
        var bottom = -Float.MAX_VALUE
        for (i in 0 until n) {
            left = min(left, points.pointX(i))
            right = max(right, points.pointX(i))
            top = min(top, points.pointY(i))
            bottom = max(bottom, points.pointY(i))
        }
        val pad = headWidth
        val saved = canvas.saveLayer(left - pad, top - pad, right + pad, bottom + pad, null)
        paint.color = theme.enterKey
        if (n == 1) {
            setStyleFor(agedAt - points.pointTime(0), agedAt - points.pointTime(0))
            canvas.drawPoint(points.pointX(0), points.pointY(0), paint)
        } else {
            // Oldest first: each piece replaces whatever older part of the trail lies under it; the last
            // one reaches the fingertip.
            points.forEachPiece { x0, y0, t0, x1, y1, t1 ->
                setStyleFor(agedAt - t0, agedAt - t1)
                if (paint.strokeWidth > 0f) canvas.drawLine(x0, y0, x1, y1, paint)
            }
        }
        canvas.restoreToCount(saved)
        // A resting finger: once even the newest point is held at the floor nothing changes until it moves
        // (a new sample invalidates the trail again).
        return lifted || agedAt - points.pointTime(n - 1) < TrailPoints.heldAge(Long.MAX_VALUE, LIFETIME_MS)
    }

    /** Width and opacity of a piece between points [olderAge] and [newerAge] ms old. */
    private fun setStyleFor(olderAge: Long, newerAge: Long) {
        paint.strokeWidth = TrailPoints.pieceWidth(olderAge, newerAge, LIFETIME_MS, headWidth) * widthFade
        paint.alpha = (TrailPoints.pieceAlpha(newerAge, LIFETIME_MS, headAlpha, sinceLift, liftBase) * 255f).toInt().coerceIn(0, 255)
    }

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
         * The same over dark keys: rec_glide's core (the trail's strongest pixels) reads (167,189,243) on
         * Gboard and (164,184,235) on Frog at [HEAD_ALPHA], about 0.945 of the colour over the keys
         * against 0.915; 3% more opacity, so the fingertip is fully opaque, closes it.
         */
        const val HEAD_ALPHA_DARK = 1f
        /**
         * The age scale of [TrailPoints.widthAt] and [TrailPoints.alphaAt]: a point is drawn no older
         * than [LIFETIME_MS] - [TrailPoints.END_FADE_MS] ([TrailPoints.heldAge]), where it is at the floor.
         */
        const val LIFETIME_MS = 1300L
    }
}
