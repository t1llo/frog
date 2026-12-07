package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class VariantPopupGestureTest {

    private val slop = 24f

    @Test fun jitterWhileHeldStillDoesNotPickOnLift() {
        val g = VariantPopupGesture(slop)
        g.start(100f, 200f)
        // The popup covers the finger (a six-row card) and the screen reports tiny moves.
        assertFalse(g.move(103f, 198f))
        assertFalse(g.move(98f, 205f))
        assertFalse(g.slid)
        // Lifting over a variant leaves the popup open for a tap instead of inserting it.
        assertEquals(VariantPopupGesture.Release.STAY_OPEN, g.release(101f, 201f, index = 7))
        assertEquals(VariantPopupGesture.Release.STAY_OPEN, g.release(101f, 201f, index = -1))
    }

    @Test fun slideAndLiftPicksTheVariantUnderTheFinger() {
        val g = VariantPopupGesture(slop)
        g.start(100f, 200f)
        assertTrue(g.move(100f, 160f))
        // Once sliding, small moves back still count.
        assertTrue(g.move(100f, 195f))
        assertEquals(VariantPopupGesture.Release.PICK, g.release(100f, 195f, index = 3))
    }

    @Test fun slideOffThePopupAndLiftCloses() {
        val g = VariantPopupGesture(slop)
        g.start(100f, 200f)
        g.move(300f, 200f)
        assertEquals(VariantPopupGesture.Release.DISMISS, g.release(300f, 200f, index = -1))
    }

    @Test fun aLiftFarFromTheDownPointCountsAsASlide() {
        // No move event arrived before the lift (fast flick onto a variant).
        val g = VariantPopupGesture(slop)
        g.start(100f, 200f)
        assertEquals(VariantPopupGesture.Release.PICK, g.release(100f, 140f, index = 0))
    }

    @Test fun startResetsTheSlide() {
        val g = VariantPopupGesture(slop)
        g.start(0f, 0f)
        g.move(100f, 0f)
        g.start(50f, 50f)
        assertFalse(g.slid)
        assertEquals(VariantPopupGesture.Release.STAY_OPEN, g.release(52f, 50f, index = 2))
    }

    @Test fun placementPrefersAboveThenBelowAndNeverLeavesTheContainer() {
        // Fits above the emoji.
        assertEquals(96f, VariantPopupGesture.top(200f, 245f, 100f, 400f, 4f, 4f))
        // Emoji in the top row: below it.
        assertEquals(59f, VariantPopupGesture.top(10f, 55f, 100f, 400f, 4f, 4f))
        // Taller than either side: on the roomier side, kept inside the container.
        val h = 276f
        val t = VariantPopupGesture.top(150f, 195f, h, 320f, 4f, 4f)
        assertTrue(t >= 4f && t + h <= 316f)
        val tLow = VariantPopupGesture.top(260f, 305f, h, 320f, 4f, 4f)
        assertEquals(4f, tLow)
        // Taller than the container: pinned to the top margin.
        assertEquals(4f, VariantPopupGesture.top(100f, 145f, 400f, 320f, 4f, 4f))
    }
}
