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
    /**
     * Gboard's ribbon width by the age of the trail point, measured again on rec_glide (round 3, light)
     * at eleven fixed points of 'world', each followed frame by frame while the finger was down: the
     * ribbon's width across its axis at half its colour, in px. Frog's 39 px head measures 36 px the
     * same way on its own recording, so the widths are scaled by 39/36 to compare with
     * [TrailPoints.widthAt]. (Gboard keeps narrowing past 600 ms; Frog holds 16 px from there, see
     * aWholeWordStaysVisibleWhileItIsDrawn.)
     */
    private val gboardWidth = listOf(
        0L to 36f,
        100L to 34f,
        200L to 30.5f,
        300L to 26.5f,
        400L to 23f,
        500L to 19f,
        600L to 16f,
    )
    private val head = 39f
    private val life = GlideTrail.LIFETIME_MS

    @Test fun widthFollowsGboardsRibbon() {
        assertEquals(39f, GlideTrail.HEAD_WIDTH_DP * 3f, 0.5f) // 13 dp at the 360 dp reference = 39 px
        for ((age, measured) in gboardWidth) {
            val w = TrailPoints.widthAt(age, life, head)
            assertEquals("width at $age ms", measured * head / 36f, w, 3f)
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

    @Test fun theHeadIsBarelyWiderThanTheRibbonBehindIt() {
        // Gboard's head is a round end on a near-constant ribbon, not a blob: at most 1.15x the newest
        // segment (the last 150 ms of the path).
        val newest = (0L..150L).map { TrailPoints.widthAt(it, life, head) }.average().toFloat()
        assertTrue("newest segment $newest px", newest in 33f..39f)
        assertTrue("head ${head / newest}x the newest segment", head / newest <= 1.15f)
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
        // older segments as a ribbon of 16 px or more, never a hairline, at about 30% opacity, so a
        // slow 'everything' glided in 1.1 s still shows its start.
        assertTrue(life in 1100L..1300L)
        for (age in 0L..(life - TrailPoints.END_FADE_MS.toLong())) {
            assertTrue("width at $age ms", TrailPoints.widthAt(age, life, head) >= 16f)
        }
        for (age in longArrayOf(700, 900, 1100)) {
            assertTrue("opacity at $age ms", TrailPoints.alphaAt(age, life, GlideTrail.HEAD_ALPHA) >= 0.25f)
        }
        assertEquals(17f, TrailPoints.widthAt(900, life, head), 0.5f)
        // The thin tail itself thins out over the last moments of its lifetime instead of popping off.
        assertTrue(TrailPoints.widthAt(life - 50, life, head) < TrailPoints.widthAt(life - 300, life, head))
    }

    /**
     * The ink of a ribbon [sinceLift] ms after the lift, as counted on the recordings: the area (px²)
     * of the trail whose colour differs from the keys by more than 30 of 255. The accent differs from
     * the light keys by about 160 at full strength, so a part counts while its opacity is above 30/160.
     * The stroke is Gboard's 'world' in rec_glide: 930 ms at an even pace, lifted at its end; the
     * ribbon stops ageing at the lift (GlideTrail), so each part keeps the age it had then.
     */
    private fun inkAfterLift(sinceLift: Long, strokeMs: Long = 930): Float {
        var ink = 0f
        for (age in 0..strokeMs) {
            val alpha = TrailPoints.alphaAt(age, life, GlideTrail.HEAD_ALPHA) * TrailPoints.liftAlpha(sinceLift)
            if (alpha * 160f > 30f) ink += TrailPoints.widthAt(age, life, head) * TrailPoints.liftWidth(sinceLift)
        }
        return ink
    }

    @Test fun afterTheLiftTheInkFadesGentlyAsGboards() {
        // Gboard (rec_glide, both glides): 48% of the ink left 200 ms after the lift, 17% at 400 ms, 4%
        // at 650 ms, none by 850 ms; a gentle fade, neither a cut nor a slow age-out.
        val atLift = inkAfterLift(0)
        for ((t, share) in listOf(200L to 0.48f, 400L to 0.17f, 650L to 0.04f)) {
            assertEquals("ink at +$t ms", share, inkAfterLift(t) / atLift, 0.06f)
        }
        assertEquals(0f, inkAfterLift(850), 0f)
        assertEquals(0f, inkAfterLift(2_000), 0f)
        // A shorter stroke ('hello' on Gboard took ~700 ms) fades the same way.
        val hello = inkAfterLift(0, strokeMs = 700)
        assertEquals(0.48f, inkAfterLift(200, strokeMs = 700) / hello, 0.08f)
        var last = Float.MAX_VALUE
        for (t in 0L..900L step 10) {
            val ink = inkAfterLift(t)
            assertTrue("never grows back at +$t ms", ink <= last)
            last = ink
        }
    }

    @Test fun afterTheLiftTheHeadThinsQuicklyThenGentlyAndLosesColourEvenly() {
        assertEquals(1f, TrailPoints.liftWidth(0), 0f)
        assertEquals(1f, TrailPoints.liftAlpha(0), 0f)
        // Gboard's head colour after the lift (its strongest pixel against the one at the lift): 78% at
        // 200 ms, 56% at 400 ms, 32% at 650 ms.
        assertEquals(0.78f, TrailPoints.liftAlpha(200), 0.03f)
        assertEquals(0.56f, TrailPoints.liftAlpha(400), 0.03f)
        assertEquals(0.32f, TrailPoints.liftAlpha(650), 0.05f)
        // The width halves in under 200 ms and keeps thinning ever more slowly.
        assertEquals(0.45f, TrailPoints.liftWidth(200), 0.02f)
        assertTrue(TrailPoints.liftWidth(100) - TrailPoints.liftWidth(200) > TrailPoints.liftWidth(500) - TrailPoints.liftWidth(600))
        assertEquals(0f, TrailPoints.liftWidth(TrailPoints.LIFT_FADE_MS.toLong()), 0f)
        assertEquals(0f, TrailPoints.liftAlpha(TrailPoints.LIFT_FADE_MS.toLong()), 0f)
        var lastW = Float.MAX_VALUE
        var lastA = Float.MAX_VALUE
        for (t in -10L..1_000L) {
            val w = TrailPoints.liftWidth(t)
            val a = TrailPoints.liftAlpha(t)
            assertTrue(w <= lastW && a <= lastA)
            lastW = w
            lastA = a
        }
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
