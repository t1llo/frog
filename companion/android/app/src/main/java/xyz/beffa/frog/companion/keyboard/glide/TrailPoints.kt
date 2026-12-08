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
 * 60 Hz touch rate. The newest sample ([headX], [headY]) is not smoothed yet and is drawn as the tip.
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
         * Width of the trail at a point [ageMs] old: [headWidth] at the fingertip, narrowing evenly over
         * [TAPER_MS] as Gboard's ribbon does (see GlideTrail for the measurements) down to a thin line,
         * [MIN_WIDTH] of the head, that holds so a long word's start stays on screen while it is drawn,
         * then thins out over the last [END_FADE_MS] before [lifetimeMs].
         */
        fun widthAt(ageMs: Long, lifetimeMs: Long, headWidth: Float): Float {
            if (ageMs >= lifetimeMs) return 0f
            val t = ageMs.coerceAtLeast(0L).toFloat() / TAPER_MS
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
         * [LIFT_ALPHA_MS] (Gboard's head: 78% of its colour at 200 ms, 56% at 400, 32% at 650), and 0
         * from [LIFT_FADE_MS].
         */
        fun liftAlpha(sinceLiftMs: Long): Float {
            val t = sinceLiftMs.coerceAtLeast(0L).toFloat()
            return if (t >= LIFT_FADE_MS) 0f else (1f - t / LIFT_ALPHA_MS).coerceAtLeast(0f)
        }

        private fun endFade(ageMs: Long, lifetimeMs: Long): Float =
            ((lifetimeMs - ageMs).toFloat() / END_FADE_MS).coerceIn(0f, 1f)

        /** Age over which the ribbon narrows from the head to its thin tail. */
        const val TAPER_MS = 850f

        /** The thin tail's width, as a share of the head's (Gboard's thinnest measured: 9 of 39 px). */
        const val MIN_WIDTH = 0.25f

        /** The thin tail's opacity (Gboard's faintest measured: 29% at 665 ms). */
        const val MIN_ALPHA = 0.3f

        /** The tail's own fade before the point's lifetime ends. */
        const val END_FADE_MS = 150f

        /**
         * How long after the lift the ribbon is drawn at all. Gboard's ink, counted on its recording as
         * the pixels that differ from the keys: 48% of it left 200 ms after the lift, 17% at 400 ms, 4%
         * at 650 ms, none at 850 ms; [liftWidth] and [liftAlpha] on the frozen ribbon give about the
         * same (TrailPointsTest).
         */
        const val LIFT_FADE_MS = 850f

        /** Time constant of the narrowing after the lift. */
        const val LIFT_WIDTH_TAU_MS = 250f

        /** When the opacity, falling evenly after the lift, would reach 0. */
        const val LIFT_ALPHA_MS = 900f

        private const val ALPHA_EXPONENT = 1.3
    }
}
