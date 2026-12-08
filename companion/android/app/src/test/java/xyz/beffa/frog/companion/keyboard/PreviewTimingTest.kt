package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Key preview bookkeeping: no translucent ghosts when typing fast, and keys come back at once. */
class PreviewTimingTest {

    @Test fun fastTypingNeverShowsMoreThanOneBubble() {
        val pool = PreviewTiming.Pool(8)
        // Alternating thumbs, a key down every 60 ms, each lifted 30 ms after it went down.
        val downs = LongArray(20) { 1_000L + it * 60L }
        var next = 0
        for (now in 1_000L..2_400L) {
            if (next < downs.size && now == downs[next]) {
                pool.show(pointerId = next % 2, now = now)
                next++
            }
            for (k in 0 until next) if (downs[k] + 30L == now) pool.release(pointerId = k % 2, now = now, linger = true)
            assertTrue("at $now ms: ${pool.visibleCount(now)} bubbles", pool.visibleCount(now) <= 1)
        }
    }

    @Test fun overlappingFingersEachKeepTheirBubbleUntilLifted() {
        val pool = PreviewTiming.Pool(8)
        pool.show(0, 0L)
        pool.show(1, 40L)
        assertEquals(2, pool.visibleCount(41L))
        pool.release(0, 80L, linger = true)
        assertEquals(2, pool.visibleCount(81L))
        // The next key down clears the lifted finger's bubble right away.
        pool.show(0, 90L)
        assertEquals(2, pool.visibleCount(91L))
    }

    @Test fun rolledOverKeysLeaveOnlyTheLastLiftedBubbleLingering() {
        val pool = PreviewTiming.Pool(8)
        // A down, B down while A is held, A up, B up: Gboard's two-thumb rollover.
        val a = pool.show(0, 0L)
        val b = pool.show(1, 60L)
        assertEquals(2, pool.visibleCount(61L))
        pool.release(0, 90L, linger = true)
        assertEquals(2, pool.visibleCount(91L))
        pool.release(1, 120L, linger = true)
        assertFalse("A's lingering bubble goes when B lifts", pool.isVisible(a, 120L))
        assertTrue(pool.isVisible(b, 120L))
        for (now in 120L..400L) assertTrue("at $now ms", pool.visibleCount(now) <= 1)
    }

    @Test fun rolloverTypingNeverLeavesTwoBubblesFading() {
        val pool = PreviewTiming.Pool(8)
        // Two thumbs, a key down every 60 ms, each held 90 ms: every press overlaps the next.
        val downs = LongArray(20) { 1_000L + it * 60L }
        var next = 0
        for (now in 1_000L..2_600L) {
            for (k in 0 until next) if (downs[k] + 90L == now) pool.release(pointerId = k % 2, now = now, linger = true)
            if (next < downs.size && now == downs[next]) {
                pool.show(pointerId = next % 2, now = now)
                next++
            }
            // At most the two held fingers' bubbles, and never more than one that is lifted.
            assertTrue("at $now ms: ${pool.visibleCount(now)} bubbles", pool.visibleCount(now) <= 2)
        }
        assertEquals(0, pool.visibleCount(2_600L))
    }

    @Test fun aLoneBubbleLingersSeventyMsThenGoesQuickly() {
        val pool = PreviewTiming.Pool(8)
        val i = pool.show(0, 0L)
        pool.release(0, 100L, linger = true)
        assertTrue(pool.isVisible(i, 169L))
        assertEquals(1f, pool.alpha(i, 170L), 0f)
        assertTrue(pool.alpha(i, 185L) < 1f)
        assertTrue(PreviewTiming.DISMISS_MS <= 50L)
        assertFalse(pool.isVisible(i, 100L + PreviewTiming.LINGER_MS + PreviewTiming.DISMISS_MS))
        assertEquals(0, pool.visibleCount(200L))
    }

    @Test fun aBubbleCanGoWithoutLingering() {
        val pool = PreviewTiming.Pool(8)
        val i = pool.show(3, 0L)
        assertEquals(i, pool.release(3, 10L, linger = false))
        assertFalse(pool.isVisible(i, 10L))
        assertEquals(-1, pool.release(3, 20L, linger = true))
    }

    @Test fun aSlidingFingerMovesItsOwnBubble() {
        val pool = PreviewTiming.Pool(8)
        val first = pool.show(0, 0L)
        assertEquals(first, pool.show(0, 50L))
        assertEquals(1, pool.visibleCount(51L))
    }

    @Test fun moreFingersThanBubblesTakeOverTheOldest() {
        val pool = PreviewTiming.Pool(2)
        val a = pool.show(0, 0L)
        pool.show(1, 10L)
        assertEquals(a, pool.show(2, 20L))
        assertEquals(2, pool.visibleCount(21L))
    }

    @Test fun aPreviewedKeyIsBackAtFullStrengthTheFrameAfterRelease() {
        val releasedAt = 1_000L
        // Held under its bubble: faded label.
        val held = PreviewTiming.pressAmount(pressed = true, releasedAt = 0L, now = 990L, previewed = true)
        assertTrue(PreviewTiming.labelAlpha(held, underPreview = true) < 255)
        // Next frame after release: idle, full label.
        val after = PreviewTiming.pressAmount(pressed = false, releasedAt = releasedAt, now = releasedAt + 16L, previewed = true)
        assertEquals(-1f, after, 0f)
        assertEquals(255, PreviewTiming.labelAlpha(after, underPreview = after > 0f))
        // Even on the very release frame.
        assertEquals(-1f, PreviewTiming.pressAmount(pressed = false, releasedAt = releasedAt, now = releasedAt, previewed = true), 0f)
    }

    @Test fun keysWithoutABubbleStillFadeTheirPressedColour() {
        val mid = PreviewTiming.pressAmount(pressed = false, releasedAt = 1_000L, now = 1_000L + PreviewTiming.PRESS_FADE_MS / 2, previewed = false)
        assertTrue(mid > 0f && mid < 1f)
        assertEquals(-1f, PreviewTiming.pressAmount(false, 1_000L, 1_000L + PreviewTiming.PRESS_FADE_MS, previewed = false), 0f)
        // Their labels never dim.
        assertEquals(255, PreviewTiming.labelAlpha(mid, underPreview = false))
        assertEquals(255, PreviewTiming.labelAlpha(1f, underPreview = false))
    }

    @Test fun nothingDimsAtRestOrOnTheTrackpad() {
        // The space-bar trackpad has no say in label alpha any more: a resting or pressed non-preview key is opaque.
        assertEquals(255, PreviewTiming.labelAlpha(-1f, underPreview = false))
        assertEquals(255, PreviewTiming.labelAlpha(0f, underPreview = true))
    }
}
