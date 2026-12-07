package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Synthetic touch streams (8 ms apart, like a 120 Hz panel) against the glide start rules. */
class GestureStartDetectorTest {
    private val kw = 100f // key width in px

    /**
     * Moves from (0,0) to ([toKw], 0) key widths over [ms] after resting [restMs] at the down point;
     * returns the time (ms since down) the glide started, or -1.
     */
    private fun run(toKw: Float, ms: Long, restMs: Long = 0, lastTapAgo: Long? = null, jitterPx: Float = 0f, holdMs: Long = 320): Long {
        val d = GestureStartDetector()
        val down = 10_000L
        d.down(0f, 0f, down, kw, lastLetterUpTime = lastTapAgo?.let { down - it } ?: Long.MIN_VALUE / 2)
        var t = 0L
        while (t < restMs) {
            t += 8
            val j = if ((t / 8) % 2 == 0L) jitterPx else -jitterPx
            if (d.move(j, j, down + t)) return t
        }
        val start = t
        while (t < start + ms) {
            t += 8
            val f = (t - start).toFloat() / ms
            if (d.move(toKw * kw * f, 0f, down + t)) return t
        }
        // Hold at the end for a while: resting there must not start anything either.
        val end = t + holdMs
        while (t < end) {
            t += 8
            if (d.move(toKw * kw, 0f, down + t)) return t
        }
        return -1
    }

    @Test fun aJitteryTapIsNotAGlide() {
        assertEquals(-1, run(toKw = 0f, ms = 0, restMs = 120, jitterPx = 3f))
    }

    @Test fun holdingStillIsNotAGlide() {
        assertEquals(-1, run(toKw = 0f, ms = 0, restMs = 400))
    }

    @Test fun aQuickHalfKeyMoveStartsAGlide() {
        val started = run(toKw = 0.6f, ms = 40)
        assertTrue("started at $started", started in 0..60)
    }

    @Test fun aQuickMoveOfAThirdOfAKeyIsStillATap() {
        // The finger rolls a little as it lifts: below the distance threshold, nothing starts.
        assertEquals(-1, run(toKw = 0.35f, ms = 30))
    }

    @Test fun aSlowSlideToTheNeighbourStaysASlide() {
        // One key in a full second (1 key width/s) is a deliberate correction, not a glide.
        assertEquals(-1, run(toKw = 1f, ms = 1000))
    }

    @Test fun aQuickSlideToTheNeighbourGlides() {
        // One key in 100-300 ms is a two-letter glide ("in", "on", "we"), as on Gboard. If no word
        // fits, GlideInput hands the touch back and the letter it ended on is typed (GlideInputTest).
        for (ms in listOf(100L, 150L, 200L, 250L, 300L)) {
            val started = run(toKw = 1f, ms = ms)
            assertTrue("$ms ms: started at $started", started in 1..ms)
        }
    }

    @Test fun anUnhurriedSlideToTheNeighbourStaysASlide() {
        // Half a second or more for one key: a correction to the neighbouring letter, not a glide.
        for (ms in listOf(600L, 800L)) assertEquals("$ms ms", -1, run(toKw = 1f, ms = ms))
    }

    @Test fun aSlowLongTraceBecomesAGlide() {
        // Two key widths at the same slow pace: sustained movement across letters glides.
        val started = run(toKw = 2f, ms = 2000)
        assertTrue("started at $started", started > 0)
    }

    @Test fun aQuickMoveAfterRestingStillGlides() {
        val started = run(toKw = 1.5f, ms = 120, restMs = 250)
        assertTrue("started at $started", started in 250..400)
    }

    @Test fun rightAfterFastTypingTheThresholdStartsHighAndDecays() {
        // A key-wide flick 60 ms long, 100 ms after the last tapped letter, then lifting: the roll of fast typing.
        assertEquals(-1, run(toKw = 1f, ms = 60, lastTapAgo = 100, holdMs = 40))
        // The same flick without recent typing glides.
        assertTrue(run(toKw = 1f, ms = 60) > 0)
        // A real glide right after typing still starts, once the threshold has decayed.
        val started = run(toKw = 5f, ms = 500, lastTapAgo = 100)
        assertTrue("started at $started", started in 150..500)
    }

    @Test fun typingLongAgoDoesNotRaiseTheThreshold() {
        assertTrue(run(toKw = 1f, ms = 60, lastTapAgo = 2_000) > 0)
    }

    @Test fun startsOnlyOnce() {
        val d = GestureStartDetector()
        d.down(0f, 0f, 0L, kw)
        var starts = 0
        for (i in 1..30) if (d.move(i * 20f, 0f, i * 8L)) starts++
        assertEquals(1, starts)
        assertTrue(d.started)
        d.down(0f, 0f, 1_000L, kw)
        assertFalse(d.started)
    }
}
