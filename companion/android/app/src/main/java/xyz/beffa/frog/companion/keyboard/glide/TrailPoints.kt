package xyz.beffa.frog.companion.keyboard.glide

import kotlin.math.ceil
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * The points of a glide trail, smoothed and timestamped, in a fixed ring (no allocation after
 * construction). Touch samples come in with [add]; each segment between samples is filled in along a
 * Catmull-Rom curve once the sample after it is known, so the drawn trail is a smooth curve even at a
 * 60 Hz touch rate. The newest sample ([headX], [headY]) is not smoothed yet; [forEachPiece] joins it
 * to the ribbon with a straight piece, so the ribbon always reaches the fingertip.
 */
class TrailPoints(private val capacity: Int = 512) {
    private val px = FloatArray(capacity)
    private val py = FloatArray(capacity)
    private val pt = LongArray(capacity)
    private var first = 0

    /** Smoothed points held, oldest first ([x], [y], [time] index 0 until [size]). */
    var size = 0
        private set

    // The last raw samples, newest last.
    private val rx = FloatArray(4)
    private val ry = FloatArray(4)
    private val rt = LongArray(4)
    private var raw = 0
    private var pendingHead = false

    /** True while the newest sample is not yet among the smoothed points. */
    val hasHead: Boolean get() = pendingHead
    val headX: Float get() = rx[(raw - 1).coerceAtLeast(0).coerceAtMost(3)]
    val headY: Float get() = ry[(raw - 1).coerceAtLeast(0).coerceAtMost(3)]
    val headTime: Long get() = rt[(raw - 1).coerceAtLeast(0).coerceAtMost(3)]

    fun x(i: Int): Float = px[(first + i) % capacity]
    fun y(i: Int): Float = py[(first + i) % capacity]
    fun time(i: Int): Long = pt[(first + i) % capacity]

    /** Points drawn: the smoothed ones, then the head while there is one ([pointX], [pointY], [pointTime]). */
    val drawnSize: Int get() = size + if (pendingHead) 1 else 0
    fun pointX(i: Int): Float = if (i < size) x(i) else headX
    fun pointY(i: Int): Float = if (i < size) y(i) else headY
    fun pointTime(i: Int): Long = if (i < size) time(i) else headTime

    /**
     * The pieces of the trail as drawn, oldest first: each pair of neighbouring smoothed points, then a
     * straight piece from the newest of them to the head, so the ribbon reaches the fingertip instead of
     * trailing it by a sample with a dot ahead (once the next sample comes the head is smoothed in and the
     * piece becomes part of the curve). [piece] gets each piece's ends and their times; a trail of one
     * point has none (it is drawn as a dot).
     */
    inline fun forEachPiece(piece: (x0: Float, y0: Float, t0: Long, x1: Float, y1: Float, t1: Long) -> Unit) {
        for (i in 1 until drawnSize) piece(pointX(i - 1), pointY(i - 1), pointTime(i - 1), pointX(i), pointY(i), pointTime(i))
    }

    fun clear() {
        first = 0
        size = 0
        raw = 0
        pendingHead = false
    }

    /**
     * Adds a touch sample. Samples closer than [minStep] to the previous one are skipped; segments
     * are subdivided every [subStep] (at most 8 pieces).
     */
    fun add(x: Float, y: Float, time: Long, minStep: Float, subStep: Float) {
        if (raw > 0) {
            val l = (raw - 1).coerceAtMost(3)
            val dx = x - rx[l]
            val dy = y - ry[l]
            if (dx * dx + dy * dy < minStep * minStep) return
        }
        if (raw == 4) {
            for (i in 0 until 3) {
                rx[i] = rx[i + 1]
                ry[i] = ry[i + 1]
                rt[i] = rt[i + 1]
            }
            raw = 3
        }
        rx[raw] = x
        ry[raw] = y
        rt[raw] = time
        raw++
        when {
            raw == 1 -> push(x, y, time)
            // The segment before the previous sample is now fully known: smooth it in.
            raw >= 3 -> emitSegment(raw - 3, subStep, closing = false)
        }
        pendingHead = raw >= 2
    }

    /** The finger lifted: smooth in the last segment too. */
    fun finish(subStep: Float) {
        if (raw >= 2) emitSegment(raw - 2, subStep, closing = true)
        pendingHead = false
    }

    /** Forgets smoothed points older than [cutoff]. */
    fun dropOlderThan(cutoff: Long) {
        while (size > 0 && pt[first] < cutoff) {
            first = (first + 1) % capacity
            size--
        }
    }

    /** Smooths the segment from raw sample [a] to [a] + 1 into the ring (the start is already there). */
    private fun emitSegment(a: Int, subStep: Float, closing: Boolean) {
        val b = a + 1
        val z = if (a > 0) a - 1 else a
        val c = if (closing) b else b + 1
        val dx = rx[b] - rx[a]
        val dy = ry[b] - ry[a]
        val len = sqrt(dx * dx + dy * dy)
        val pieces = ceil(len / subStep.coerceAtLeast(0.5f)).toInt().coerceIn(1, 8)
        for (s in 1..pieces) {
            val t = s.toFloat() / pieces
            push(
                catmullRom(rx[z], rx[a], rx[b], rx[c], t),
                catmullRom(ry[z], ry[a], ry[b], ry[c], t),
                rt[a] + ((rt[b] - rt[a]) * t).toLong(),
            )
        }
    }

    private fun push(x: Float, y: Float, time: Long) {
        val i: Int
        if (size == capacity) {
            i = first
            first = (first + 1) % capacity
        } else {
            i = (first + size) % capacity
            size++
        }
        px[i] = x
        py[i] = y
        pt[i] = time
    }

    companion object {
        fun catmullRom(p0: Float, p1: Float, p2: Float, p3: Float, t: Float): Float {
            val t2 = t * t
            val t3 = t2 * t
            return 0.5f * (2f * p1 + (p2 - p0) * t + (2f * p0 - 5f * p1 + 4f * p2 - p3) * t2 + (3f * p1 - p0 - 3f * p2 + p3) * t3)
        }

        /**
         * Width of the trail at a point [ageMs] old: [headWidth] at the fingertip, narrowing evenly (as
         * if to nothing at [WIDTH_TAPER_MS]) as Gboard's ribbon does (see GlideTrail for the
         * measurements) down to [MIN_WIDTH] of the head, a ribbon still, never a hairline, that holds so
         * a word's whole path stays on screen while it is drawn, then thins out over the last
         * [END_FADE_MS] before [lifetimeMs].
         */
        fun widthAt(ageMs: Long, lifetimeMs: Long, headWidth: Float): Float {
            if (ageMs >= lifetimeMs) return 0f
            val t = ageMs.coerceAtLeast(0L).toFloat() / WIDTH_TAPER_MS
            return headWidth * max(1f - t, MIN_WIDTH) * endFade(ageMs, lifetimeMs)
        }

        /**
         * Opacity (0..1) of the trail at a point [ageMs] old: [headAlpha] at the fingertip, fading slowly
         * at first and faster later (1 - t^1.3 of the age over [TAPER_MS]) down to [MIN_ALPHA], which
         * holds like the width, then 0 by [lifetimeMs].
         */
        fun alphaAt(ageMs: Long, lifetimeMs: Long, headAlpha: Float): Float {
            if (ageMs >= lifetimeMs) return 0f
            val t = (ageMs.coerceAtLeast(0L).toFloat() / TAPER_MS).coerceAtMost(1f)
            val a = headAlpha * (1f - t.toDouble().pow(ALPHA_EXPONENT).toFloat())
            return max(a, min(MIN_ALPHA, headAlpha)) * endFade(ageMs, lifetimeMs)
        }

        /**
         * After the lift the whole ribbon, its taper frozen as it was at the lift, narrows and fades
         * together, as Gboard's does: the factor for its width [sinceLiftMs] after the lift, exp(-t /
         * [LIFT_WIDTH_TAU_MS]), quick at first and ever gentler, 0 from [LIFT_FADE_MS].
         */
        fun liftWidth(sinceLiftMs: Long): Float {
            val t = sinceLiftMs.coerceAtLeast(0L).toFloat()
            return if (t >= LIFT_FADE_MS) 0f else exp(-t / LIFT_WIDTH_TAU_MS)
        }

        /**
         * The factor for the ribbon's opacity [sinceLiftMs] after the lift: falling evenly to 0 at
         * [LIFT_ALPHA_MS] (Gboard's head: 78% of its colour at 200 ms, 56% at 400, 32% at 650; this
         * gives 79%, 58% and 32%), and 0
         * from [LIFT_FADE_MS].
         */
        fun liftAlpha(sinceLiftMs: Long): Float {
            val t = sinceLiftMs.coerceAtLeast(0L).toFloat()
            return if (t >= LIFT_FADE_MS) 0f else (1f - t / LIFT_ALPHA_MS).coerceAtLeast(0f)
        }

        /**
         * The age a point [ageMs] old is drawn at while the finger is down (and, frozen, after the lift):
         * no older than where its end fade would begin, so the floor of [widthAt] and [alphaAt] holds
         * for as long as the finger is down, however slow or long the word, and only the ring's
         * capacity limits how much of the path stays on screen.
         */
        fun heldAge(ageMs: Long, lifetimeMs: Long): Long = min(ageMs, lifetimeMs - END_FADE_MS.toLong())

        private fun endFade(ageMs: Long, lifetimeMs: Long): Float =
            ((lifetimeMs - ageMs).toFloat() / END_FADE_MS).coerceIn(0f, 1f)

        /** Age over which the ribbon's opacity falls from the head's to the tail's ([alphaAt]). */
        const val TAPER_MS = 850f

        /**
         * The age at which the ribbon's width, narrowing evenly from the head, would reach nothing; it
         * stops at [MIN_WIDTH] first, from about 590 ms. Gboard's ribbon (rec_glide, the same points
         * followed frame by frame): 36 px at the head, 34 at 100 ms, 30 at 200, 26 at 300, 23 at 400,
         * 19 at 500, 16 at 600.
         */
        const val WIDTH_TAPER_MS = 1050f

        /**
         * The older part's width, as a share of the head's: 17 px of 39, so a word's older segments stay
         * a ribbon of 16 px or more for as long as the finger is down, as Gboard's do while a word is drawn.
         */
        const val MIN_WIDTH = 0.44f

        /** The thin tail's opacity (Gboard's faintest measured: 29% at 665 ms). */
        const val MIN_ALPHA = 0.3f

        /** The tail's own fade before the point's lifetime ends. */
        const val END_FADE_MS = 150f

        /**
         * How long after the lift the ribbon is drawn at all. Gboard's ink, counted on its recordings as
         * the pixels whose grey differs from the keyboard's by more than 30, in the same pale colour
         * Frog draws: light about 39% of it left 200 ms after the lift, 10% at 400 ms, 2% at 650 ms;
         * dark (where the colour stands out three times as much) 54%, 22% and 5%; none by 850 ms in
         * either. [liftWidth] and [liftAlpha] on the frozen ribbon give about the same in each theme
         * (TrailPointsTest).
         */
        const val LIFT_FADE_MS = 850f

        /** Time constant of the narrowing after the lift. */
        const val LIFT_WIDTH_TAU_MS = 320f

        /** When the opacity, falling evenly after the lift, would reach 0. */
        const val LIFT_ALPHA_MS = 950f

        private const val ALPHA_EXPONENT = 1.3
    }
}
