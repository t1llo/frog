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

    @Test fun deleteRemovesWordsAfterTwentyCharacterRepeats() {
        assertFalse(TouchRules.deletesWord(0))
        assertFalse(TouchRules.deletesWord(TouchConfig.DELETE_WORDS_AFTER_REPEATS))
        assertTrue(TouchRules.deletesWord(TouchConfig.DELETE_WORDS_AFTER_REPEATS + 1))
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

    @Test fun previewPopsLingersAndShrinksAway() {
        // Shown at 0: 98% then full size after 17 ms.
        assertEquals(0.98f, PreviewTiming.scale(0, shownAt = 0, releasedAt = 0), 0.001f)
        assertEquals(1f, PreviewTiming.scale(17, shownAt = 0, releasedAt = 0), 0.001f)
        // Released at 100: fully visible for 70 ms...
        assertEquals(1f, PreviewTiming.alpha(169, releasedAt = 100), 0.001f)
        assertEquals(1f, PreviewTiming.scale(169, shownAt = 0, releasedAt = 100), 0.001f)
        assertFalse(PreviewTiming.isGone(169, releasedAt = 100))
        // ...then shrinks to 94% and fades out over 53 ms.
        assertEquals(0.94f, PreviewTiming.scale(223, shownAt = 0, releasedAt = 100), 0.001f)
        assertEquals(0f, PreviewTiming.alpha(223, releasedAt = 100), 0.001f)
        assertTrue(PreviewTiming.isGone(223, releasedAt = 100))
        assertTrue(PreviewTiming.isAnimating(150, shownAt = 0, releasedAt = 100))
        assertFalse(PreviewTiming.isAnimating(50, shownAt = 0, releasedAt = 0))
    }
}
