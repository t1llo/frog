package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.hypot

class TrailPointsTest {
    @Test fun widthTapersWithAgeAndEndsAtTheLifetime() {
        assertEquals(6f, TrailPoints.widthAt(0, 260, 6f), 1e-4f)
        val mid = TrailPoints.widthAt(130, 260, 6f)
        assertTrue(mid in 3f..4f)
        assertTrue(TrailPoints.widthAt(250, 260, 6f) < 1.2f)
        assertEquals(0f, TrailPoints.widthAt(260, 260, 6f), 0f)
        assertEquals(0f, TrailPoints.widthAt(999, 260, 6f), 0f)
        // Monotonic: older is never wider.
        var last = Float.MAX_VALUE
        for (age in 0L..259L) {
            val w = TrailPoints.widthAt(age, 260, 6f)
            assertTrue(w <= last)
            last = w
        }
    }

    @Test fun trailFadesOutAfterLift() {
        assertEquals(1f, TrailPoints.fadeAfterLift(0, 200), 0f)
        assertEquals(0.5f, TrailPoints.fadeAfterLift(100, 200), 1e-4f)
        assertEquals(0f, TrailPoints.fadeAfterLift(250, 200), 0f)
    }

    @Test fun smoothedPointsFollowTheSamplesInOrder() {
        val p = TrailPoints(256)
        // A right angle sampled coarsely: (0,0) → (40,0) → (80,0) → (80,40) → (80,80).
        val xs = floatArrayOf(0f, 40f, 80f, 80f, 80f)
        val ys = floatArrayOf(0f, 0f, 0f, 40f, 80f)
        for (i in xs.indices) p.add(xs[i], ys[i], i * 10L, minStep = 1f, subStep = 5f)
        assertTrue(p.hasHead)
        assertEquals(80f, p.headX, 0f)
        assertEquals(80f, p.headY, 0f)
        p.finish(subStep = 5f)
        assertFalse(p.hasHead)
        // Starts and ends on the samples, passes every sample, times never go back.
        assertEquals(0f, p.x(0), 0f)
        assertEquals(80f, p.y(p.size - 1), 1e-3f)
        for (i in xs.indices) {
            val hit = (0 until p.size).any { abs(p.x(it) - xs[i]) < 1e-3f && abs(p.y(it) - ys[i]) < 1e-3f }
            assertTrue("sample $i on the curve", hit)
        }
        for (i in 1 until p.size) {
            assertTrue(p.time(i) >= p.time(i - 1))
            assertTrue("gap at $i", hypot(p.x(i) - p.x(i - 1), p.y(i) - p.y(i - 1)) <= 8f)
        }
    }

    @Test fun samplesCloserThanTheMinimumStepAreSkipped() {
        val p = TrailPoints(64)
        p.add(0f, 0f, 0, minStep = 3f, subStep = 5f)
        p.add(1f, 1f, 8, minStep = 3f, subStep = 5f)
        assertEquals(1, p.size)
        assertFalse(p.hasHead)
    }

    @Test fun oldPointsAreDroppedAndTheRingNeverOverflows() {
        val p = TrailPoints(32)
        for (i in 0 until 200) p.add(i * 10f, 0f, i.toLong(), minStep = 1f, subStep = 100f)
        assertEquals(32, p.size)
        p.dropOlderThan(190)
        assertTrue(p.size <= 10)
        for (i in 0 until p.size) assertTrue(p.time(i) >= 190)
        p.clear()
        assertEquals(0, p.size)
        assertFalse(p.hasHead)
    }
}
