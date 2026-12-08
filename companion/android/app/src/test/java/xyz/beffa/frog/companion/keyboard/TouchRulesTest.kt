package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TouchRulesTest {
    private val cfg = TouchConfig(density = 1f)

    @Test fun wordSpansIncludeTheSpacesAfterEachWord() {
        assertEquals(0, TouchRules.spanForWordsFromEnd("hello world", 0))
        assertEquals("world".length, TouchRules.spanForWordsFromEnd("hello world", 1))
        assertEquals("world ".length, TouchRules.spanForWordsFromEnd("hello world ", 1))
        assertEquals("hello world".length, TouchRules.spanForWordsFromEnd("hello world", 2))
        // Asking for more words than exist selects everything.
        assertEquals("  hi there".length, TouchRules.spanForWordsFromEnd("  hi there", 5))
        assertEquals(0, TouchRules.spanForWordsFromEnd("", 3))
    }

    @Test fun swipeWordsStepWithHysteresis() {
        assertEquals(0, TouchRules.swipeWords(10f, 0, cfg))
        assertEquals(1, TouchRules.swipeWords(18f, 0, cfg))
        // The second word needs 12 + 24 + 4 dp.
        assertEquals(1, TouchRules.swipeWords(39f, 1, cfg))
        assertEquals(2, TouchRules.swipeWords(40f, 1, cfg))
        // Coming back, it drops a word only 4 dp past the boundary.
        assertEquals(2, TouchRules.swipeWords(34f, 2, cfg))
        assertEquals(1, TouchRules.swipeWords(32f, 2, cfg))
        assertEquals(0, TouchRules.swipeWords(14f, 1, cfg))
    }

    @Test fun cursorStepsStayInsideTheText() {
        assertEquals(3, TouchRules.clampCursorStep(3, roomBefore = 0, roomAfter = 10))
        assertEquals(2, TouchRules.clampCursorStep(5, roomBefore = 0, roomAfter = 2))
        assertEquals(0, TouchRules.clampCursorStep(1, roomBefore = 4, roomAfter = 0))
        assertEquals(-4, TouchRules.clampCursorStep(-9, roomBefore = 4, roomAfter = 0))
        assertEquals(0, TouchRules.clampCursorStep(-1, roomBefore = 0, roomAfter = 5))
    }

    @Test fun aHeldDeleteNeverSpeedsUpToWords() {
        // Gboard (rec_delete_hold): one character every 50 ms for over 4 s of holding, never a word.
        for (repeat in 0..200) assertFalse(TouchRules.deletesWord(repeat))
    }

    @Test fun onlyAPresssFirstDeleteUndoesAnAutocorrection() {
        // A tap's delete (0) or a hold's first repeat (1); later repeats are plain deletes.
        assertTrue(TouchRules.isFirstOfPress(0))
        assertTrue(TouchRules.isFirstOfPress(1))
        assertFalse(TouchRules.isFirstOfPress(2))
        assertFalse(TouchRules.isFirstOfPress(40))
    }

    @Test fun doubleSpaceWindowIsGboards() {
        assertTrue(TouchRules.isDoubleSpace(now = 10_000L + 1_099L, lastSpaceAt = 10_000L))
        assertFalse(TouchRules.isDoubleSpace(now = 10_000L + 1_100L, lastSpaceAt = 10_000L))
        assertFalse(TouchRules.isDoubleSpace(now = 500L, lastSpaceAt = 0L))
        assertEquals("  ", TouchRules.DOUBLE_SPACE_REVERT)
    }

    @Test fun longPressTimingsAreGboards() {
        assertEquals(300L, cfg.longPressMs)
        // Space opens the language card only with 2+ languages (the service turns it on), after 500 ms.
        assertFalse(cfg.spaceLongPressEnabled)
        assertEquals(500L, cfg.spaceLongPressMs)
        // A drag starts before the trackpad does: slop 8 dp, trackpad 12 dp.
        val dense = TouchConfig(density = 3f)
        assertEquals(24f, dense.touchSlop, 0.001f)
        assertEquals(36f, dense.trackpadStart, 0.001f)
        assertTrue(dense.touchSlop < dense.trackpadStart)
    }

    @Test fun previewPopsThenLingersOpaqueAndGoesInOneFrame() {
        // Shown at 0: 98% then full size after 17 ms.
        assertEquals(0.98f, PreviewTiming.scale(0, shownAt = 0, releasedAt = 0), 0.001f)
        assertEquals(1f, PreviewTiming.scale(17, shownAt = 0, releasedAt = 0), 0.001f)
        // Released at 100: opaque and full size for its whole 100 ms linger...
        for (now in 100L until 200L) {
            assertEquals(1f, PreviewTiming.alpha(now, releasedAt = 100), 0f)
            assertEquals(1f, PreviewTiming.scale(now, shownAt = 0, releasedAt = 100), 0f)
            assertFalse(PreviewTiming.isGone(now, releasedAt = 100))
        }
        // ...then gone at once, with no shrink or fade on the way.
        assertEquals(0L, PreviewTiming.DISMISS_MS)
        assertTrue(PreviewTiming.isGone(200, releasedAt = 100))
        // It keeps asking for frames while it lingers, so its removal frame comes on time.
        assertTrue(PreviewTiming.isAnimating(150, shownAt = 0, releasedAt = 100))
        assertFalse(PreviewTiming.isAnimating(200, shownAt = 0, releasedAt = 100))
        assertFalse(PreviewTiming.isAnimating(50, shownAt = 0, releasedAt = 0))
    }
}
