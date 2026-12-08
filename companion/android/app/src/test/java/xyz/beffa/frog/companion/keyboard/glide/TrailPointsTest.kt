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
     *
     * The round-4 brief asked for 26-32 px on the newest segment; these measurements put Gboard's at
     * 34-36 px in matched frames (its head is 36 px across at half its colour, 42 px at the stroke's
     * fastest), so Frog follows the measurement: 33-39 px on the newest 150 ms, see
     * theHeadIsBarelyWiderThanTheRibbonBehindIt.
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

    @Test fun whileTheFingerIsDownNothingAgesPastTheFloor() {
        // A slow or long glide ('everything' on the emulator, whose events come 100 ms or more apart):
        // its start, two seconds or more old, is still a 16 px ribbon at about 30% before the lift.
        val held = TrailPoints.heldAge(Long.MAX_VALUE, life)
        assertEquals(life - TrailPoints.END_FADE_MS.toLong(), held)
        for (age in longArrayOf(900, 1_150, 1_300, 2_000, 5_000, 60_000)) {
            val a = TrailPoints.heldAge(age, life)
            assertTrue("held $age ms at $a", a <= held && a == minOf(age, held))
            assertTrue("width at $age ms", TrailPoints.widthAt(a, life, head) >= 16f)
            assertTrue("opacity at $age ms", TrailPoints.alphaAt(a, life, GlideTrail.HEAD_ALPHA) >= 0.25f)
        }
        // Younger points keep their age, so the taper by age above is what is drawn.
        for (age in 0L..held) assertEquals(age, TrailPoints.heldAge(age, life))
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
     * The trail's constants as round 5 fitted them to Gboard's rec_glide recordings (GlideTrailInkTest
     * holds the fit: peak ink and the ink after the lift, light and dark): a change here is a change to
     * how the trail looks, to be measured again.
     */
    @Test fun theTrailIsDrawnWithTheFittedConstants() {
        assertEquals(13f, GlideTrail.HEAD_WIDTH_DP, 0f)
        assertEquals(0.97f, GlideTrail.HEAD_ALPHA, 0f)
        assertEquals(1f, GlideTrail.HEAD_ALPHA_DARK, 0f)
        assertEquals(1300L, GlideTrail.LIFETIME_MS)
        assertEquals(0.44f, TrailPoints.MIN_WIDTH, 0f)
        assertEquals(925f, TrailPoints.WIDTH_TAPER_MS, 0f)
        assertEquals(850f, TrailPoints.TAPER_MS, 0f)
        assertEquals(0.3f, TrailPoints.MIN_ALPHA, 0f)
        assertEquals(700f, TrailPoints.LIFT_FADE_MS, 0f)
        assertEquals(800f, TrailPoints.LIFT_ALPHA_MS, 0f)
        assertEquals(300f, TrailPoints.LIFT_WIDTH_TAU_MS, 0f)
    }

    @Test fun afterTheLiftTheHeadThinsQuicklyThenGentlyAndLosesColourEvenly() {
        assertEquals(1f, TrailPoints.liftWidth(0), 0f)
        assertEquals(1f, TrailPoints.liftAlpha(0), 0f)
        // Gboard's head colour after the lift (its strongest pixels against those at the lift, round 5):
        // 81% at 200 ms, 53% at 400 ms, about 30% at 600 ms.
        assertEquals(0.81f, TrailPoints.liftAlpha(200), 0.07f)
        assertEquals(0.53f, TrailPoints.liftAlpha(400), 0.05f)
        assertEquals(0.30f, TrailPoints.liftAlpha(600), 0.07f)
        // The width about halves by 200 ms and keeps thinning ever more slowly.
        assertEquals(0.51f, TrailPoints.liftWidth(200), 0.02f)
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

    @Test fun afterTheLiftEveryPartLosesAsMuchColourAsTheHead() {
        val h = GlideTrail.HEAD_ALPHA
        // Down, or at the lift: as drawn.
        assertEquals(0.6f, TrailPoints.pieceAlpha(400, life, h, -1L), 0.06f)
        assertEquals(TrailPoints.pieceAlpha(400, life, h, -1L), TrailPoints.pieceAlpha(400, life, h, 0L), 0f)
        for (t in longArrayOf(100, 200, 300, 500)) {
            val lost = h - TrailPoints.liftedAlpha(h, h, t)
            assertEquals(h * (1f - TrailPoints.liftAlpha(t)), lost, 1e-5f)
            // A part at half the head's colour loses as much, so the faint older parts go first...
            assertEquals(maxOf(0.5f - lost, 0f), TrailPoints.liftedAlpha(0.5f, h, t), 1e-5f)
        }
        // ...the tail at its floor gone by 250 ms, the head lingering until the fade ends.
        assertEquals(0f, TrailPoints.liftedAlpha(TrailPoints.MIN_ALPHA, h, 300), 0f)
        assertTrue(TrailPoints.liftedAlpha(h, h, TrailPoints.LIFT_FADE_MS.toLong() - 10) > 0f)
        assertEquals(0f, TrailPoints.liftedAlpha(h, h, TrailPoints.LIFT_FADE_MS.toLong()), 0f)
    }

    @Test fun aFingerThatRestedBeforeLiftingFadesOverTheSameTime() {
        val h = GlideTrail.HEAD_ALPHA
        // Resting long enough, the whole ribbon (the head too) is held at the tail's floor...
        val held = life + 500
        val base = TrailPoints.alphaAt(TrailPoints.heldAge(held, life), life, h)
        assertEquals(TrailPoints.MIN_ALPHA, base, 1e-5f)
        assertEquals(base, TrailPoints.pieceAlpha(held, life, h, -1L), 0f)
        // ...and it fades from there as the head of a moving finger does, not gone in a quarter second.
        for (t in longArrayOf(100, 300, 500, 650)) {
            val a = TrailPoints.pieceAlpha(held, life, h, t, liftBase = base)
            assertEquals(base * TrailPoints.liftAlpha(t), a, 1e-5f)
            assertTrue("$t ms: $a", a > 0f)
        }
        assertEquals(0f, TrailPoints.pieceAlpha(held, life, h, TrailPoints.LIFT_FADE_MS.toLong(), liftBase = base), 0f)
    }

    @Test fun theRibbonReachesTheFingertip() {
        val p = TrailPoints(256)
        // Sparse samples, a key apart, as the eval's injected events come.
        val xs = floatArrayOf(0f, 107f, 214f, 321f)
        for (i in xs.indices) p.add(xs[i], 0f, i * 33L, minStep = 3f, subStep = 9f)
        assertTrue(p.hasHead)
        val pieces = ArrayList<FloatArray>()
        p.forEachPiece { x0, y0, t0, x1, y1, t1 -> pieces.add(floatArrayOf(x0, y0, t0.toFloat(), x1, y1, t1.toFloat())) }
        assertEquals(p.drawnSize - 1, pieces.size)
        // One after the other, oldest first, from the first sample to the fingertip: no dot a sample ahead.
        assertEquals(0f, pieces.first()[0], 0f)
        for (i in 1 until pieces.size) {
            assertEquals(pieces[i - 1][3], pieces[i][0], 0f)
            assertTrue(pieces[i][2] >= pieces[i - 1][2])
        }
        val last = pieces.last()
        assertEquals(p.headX, last[3], 0f)
        assertEquals(p.headY, last[4], 0f)
        assertEquals(99f, last[5], 0f)
        // Its straight last piece starts where the smoothed ribbon ends (the sample before the head).
        assertEquals(p.x(p.size - 1), last[0], 0f)
        assertEquals(214f, last[0], 1e-3f)
        // A single point has no pieces: GlideTrail draws it as a dot.
        val one = TrailPoints(16)
        one.add(5f, 5f, 0L, minStep = 3f, subStep = 9f)
        var count = 0
        one.forEachPiece { _, _, _, _, _, _ -> count++ }
        assertEquals(1, one.drawnSize)
        assertEquals(0, count)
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
