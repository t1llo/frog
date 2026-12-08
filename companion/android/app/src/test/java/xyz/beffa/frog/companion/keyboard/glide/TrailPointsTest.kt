package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.keyboard.GlideTrail
import kotlin.math.abs
import kotlin.math.hypot

class TrailPointsTest {
    /**
     * Gboard's ribbon measured across its width in the rec_glide recording (1080 px wide phone, light
     * theme, h-e-l-l-o then w-o-r-l-d), by the age of the trail point in ms: (width px, accent opacity).
     * Past 665 ms the ribbon holds as a thin line (see aWholeWordStaysVisibleWhileItIsDrawn).
     */
    private val gboard = listOf(
        0L to (39f to 0.97f),
        150L to (34f to 0.89f),
        215L to (29f to 0.80f),
        280L to (26f to 0.73f),
        350L to (23f to 0.66f),
        415L to (21f to 0.58f),
        480L to (17f to 0.50f),
        580L to (14f to 0.40f),
        665L to (9f to 0.29f),
    )
    private val head = 39f
    private val life = GlideTrail.LIFETIME_MS

    @Test fun widthFollowsGboardsRibbon() {
        assertEquals(39f, GlideTrail.HEAD_WIDTH_DP * 3f, 0.5f) // 13 dp at the 360 dp reference = 39 px
        for ((age, measured) in gboard) {
            val w = TrailPoints.widthAt(age, life, head)
            assertEquals("width at $age ms", measured.first, w, 3.5f)
        }
        // Gone by the lifetime, and older is never wider.
        assertEquals(0f, TrailPoints.widthAt(life, life, head), 0f)
        assertEquals(0f, TrailPoints.widthAt(5_000, life, head), 0f)
        var last = Float.MAX_VALUE
        for (age in 0L until life) {
            val w = TrailPoints.widthAt(age, life, head)
            assertTrue(w <= last)
            last = w
        }
    }

    @Test fun opacityFollowsGboardsRibbon() {
        for ((age, measured) in gboard) {
            val a = TrailPoints.alphaAt(age, life, GlideTrail.HEAD_ALPHA)
            assertEquals("opacity at $age ms", measured.second, a, 0.06f)
        }
        assertEquals(0f, TrailPoints.alphaAt(life, life, GlideTrail.HEAD_ALPHA), 0f)
        var last = Float.MAX_VALUE
        for (age in 0L until life) {
            val a = TrailPoints.alphaAt(age, life, GlideTrail.HEAD_ALPHA)
            assertTrue(a <= last)
            last = a
        }
    }

    @Test fun aWholeWordStaysVisibleWhileItIsDrawn() {
        // Gboard keeps a word's whole path on screen during the stroke (h-e-l-l-o all visible), the
        // older part as a thin line: past the measured taper the ribbon holds a quarter of its width
        // (Gboard's thinnest measured: 9 of 39 px) and about 30% opacity, so a slow 'everything'
        // glided in 1.1 s still shows its start.
        assertTrue(life in 1100L..1300L)
        for (age in longArrayOf(700, 900, 1100)) {
            assertTrue("width at $age ms", TrailPoints.widthAt(age, life, head) >= 0.2f * head)
            assertTrue("opacity at $age ms", TrailPoints.alphaAt(age, life, GlideTrail.HEAD_ALPHA) >= 0.25f)
        }
        assertEquals(0.25f * head, TrailPoints.widthAt(900, life, head), 0.5f)
        // The thin tail itself thins out over the last moments of its lifetime instead of popping off.
        assertTrue(TrailPoints.widthAt(life - 50, life, head) < TrailPoints.widthAt(life - 300, life, head))
    }

    @Test fun afterTheLiftTheRibbonNarrowsAndFadesAway() {
        // Gboard, 'world' (~250 ms stroke): every trace of the ribbon, the newest end included, gone
        // about 370 ms after the lift; 'gentle fade after lift', not a cut and not a slow age-out.
        assertEquals(1f, TrailPoints.liftFade(0), 0f)
        assertEquals(0.5f, TrailPoints.liftFade(150), 0.01f)
        assertEquals(0f, TrailPoints.liftFade(300), 0f)
        assertEquals(0f, TrailPoints.liftFade(1_000), 0f)
        assertTrue(TrailPoints.LIFT_FADE_MS in 250f..300f)
        var last = Float.MAX_VALUE
        for (t in 0L..320L) {
            val f = TrailPoints.liftFade(t)
            assertTrue(f <= last)
            last = f
        }
        // The head at the lift (39 px, 97%) is half as wide and half as strong 150 ms later.
        val f = TrailPoints.liftFade(150)
        assertEquals(19.5f, TrailPoints.widthAt(0, life, head) * f, 0.5f)
        assertEquals(0.485f, TrailPoints.alphaAt(0, life, GlideTrail.HEAD_ALPHA) * f, 0.01f)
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
