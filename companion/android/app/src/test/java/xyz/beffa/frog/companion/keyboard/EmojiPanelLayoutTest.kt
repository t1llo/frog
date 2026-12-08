package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Positions measured on Gboard's emoji panel captures (1080 x 2412 px, 360 dp at density 3). */
class EmojiPanelLayoutTest {
    private val eps = 1f

    @Test fun panelRisesGboardsHeightAboveTheKeyboard() {
        // 1080 px at density 2.625 (411 dp) and at density 3 (360 dp): Gboard's +372 px either way.
        val m411 = KeyboardMetrics(2.625f, 411f, 870f)
        assertEquals(372, EmojiPanelLayout.extraHeight(m411.density, m411.rowScale, 753, m411.maxBodyPx / m411.maxBodyFraction, m411.landscape))
        val m360 = KeyboardMetrics(3f, 360f, 780f)
        assertEquals(372, EmojiPanelLayout.extraHeight(m360.density, m360.rowScale, 753, m360.maxBodyPx / m360.maxBodyFraction, m360.landscape))
        // With 45 dp (135 px) rows under a 25 dp label, the 859 px grid shows about 5.5 rows of emoji.
        val gridPx = 753 + 372 - 132 - 132
        val rows = (gridPx - 75) / 135f
        assertTrue("rows $rows", rows in 5.3f..6f)
    }

    @Test fun extraHeightFollowsAResizedKeyboard() {
        val tall = KeyboardMetrics(2.625f, 411f, 870f, heightFactor = 1.2f)
        assertEquals(446, EmojiPanelLayout.extraHeight(tall.density, tall.rowScale, 800, Float.MAX_VALUE, false))
        val short = KeyboardMetrics(2.625f, 411f, 870f, heightFactor = 0.8f)
        assertEquals(297, EmojiPanelLayout.extraHeight(short.density, short.rowScale, 700, Float.MAX_VALUE, false))
    }

    @Test fun extraHeightStaysWithinTheWindow() {
        // A short window leaves only what fits under 60 % of it; landscape gets nothing.
        assertEquals(1200 * 6 / 10 - 600, EmojiPanelLayout.extraHeight(3f, 1f, 600, 1200f, false))
        assertEquals(0, EmojiPanelLayout.extraHeight(3f, 1f, 900, 1200f, false))
        assertEquals(0, EmojiPanelLayout.extraHeight(3f, 1f, 500, 1080f, true))
    }

    @Test fun headerMatchesGboardPositions() {
        val h = EmojiPanelLayout.header(3f, 1f, titleWidth = 150f)
        assertEquals(80.5f, h.backCx, eps)
        assertEquals(162f, h.titleX, eps)
        assertEquals(376f, h.pillLeft, eps)
        assertEquals(706f, h.pillRight, eps)
        assertEquals(786.5f, h.tabCenter(0), eps)
        assertEquals(888.5f, h.tabCenter(1), eps)
        assertEquals(990.5f, h.tabCenter(2), eps)
        // The fourth tab is cut by the screen edge, so the row visibly scrolls (icons are 46 px wide).
        val fourth = h.tabCenter(3)
        assertTrue(fourth - 23f < 1080f && fourth + 23f > 1080f)
    }

    @Test fun headerScalesWithWidthAndMakesRoomForALongTitle() {
        val wide = EmojiPanelLayout.header(2.625f, 411f / 360f, titleWidth = 150f)
        assertEquals(376f, wide.pillLeft, eps) // the same 1080 px screen at another density
        val long = EmojiPanelLayout.header(3f, 1f, titleWidth = 300f)
        assertEquals(162f + 300f + 36f, long.pillLeft, eps)
        // Pill and tabs move together.
        assertEquals(long.pillLeft + 330f, long.pillRight, eps)
        assertEquals(786.5f + (long.pillLeft - 376f), long.tabCenter(0), eps)
    }

    @Test fun bottomBarIsBalancedBetweenGboardsEdgeItems() {
        val c = EmojiPanelLayout.barCenters(1080f, 3f, 1f)
        assertEquals(5, c.size)
        assertEquals(74.5f, c[EmojiPanelLayout.BAR_ABC], eps)
        assertEquals(1001.5f, c[EmojiPanelLayout.BAR_DELETE], eps)
        assertEquals(306.25f, c[EmojiPanelLayout.BAR_SEARCH], eps)
        assertEquals(538f, c[EmojiPanelLayout.BAR_EMOJI], eps)
        assertEquals(769.75f, c[EmojiPanelLayout.BAR_EMOTICON], eps)
        // Gboard's selected tab: 115 x 108 px, fully rounded.
        assertEquals(115f, EmojiPanelLayout.SELECTION_WIDTH_DP * 3f, eps)
        assertEquals(108f, EmojiPanelLayout.SELECTION_HEIGHT_DP * 3f, eps)
    }

    @Test fun bottomBarHitsSplitHalfwayBetweenItems() {
        val c = EmojiPanelLayout.barCenters(1080f, 3f, 1f)
        assertEquals(EmojiPanelLayout.BAR_ABC, EmojiPanelLayout.barItemAt(0f, c))
        assertEquals(EmojiPanelLayout.BAR_ABC, EmojiPanelLayout.barItemAt(190f, c))
        assertEquals(EmojiPanelLayout.BAR_SEARCH, EmojiPanelLayout.barItemAt(191f, c))
        assertEquals(EmojiPanelLayout.BAR_EMOJI, EmojiPanelLayout.barItemAt(538f, c))
        assertEquals(EmojiPanelLayout.BAR_EMOTICON, EmojiPanelLayout.barItemAt(880f, c))
        assertEquals(EmojiPanelLayout.BAR_DELETE, EmojiPanelLayout.barItemAt(1079f, c))
    }

    @Test fun opensOnRecentsWhenThereAreAny() {
        // Recently used (tab 0) first, then the nine categories (tabs 1..9).
        val o = EmojiPanelLayout.opening(intArrayOf(0, 1, 2, 3), intArrayOf(5, 120, 300, 90))
        assertEquals(EmojiPanelLayout.TAB_RECENT, o.tab)
        assertEquals(0, o.section)
    }

    @Test fun opensOnSmileysWithoutRecents() {
        // The panel leaves the Recently used section out when it is empty...
        val absent = EmojiPanelLayout.opening(intArrayOf(1, 2, 3), intArrayOf(120, 300, 90))
        assertEquals(EmojiPanelLayout.TAB_SMILEYS, absent.tab)
        assertEquals(0, absent.section)
        // ...and an empty one is skipped as well.
        val empty = EmojiPanelLayout.opening(intArrayOf(0, 1, 2), intArrayOf(0, 120, 300))
        assertEquals(EmojiPanelLayout.TAB_SMILEYS, empty.tab)
        assertEquals(1, empty.section)
    }

    @Test fun opensOnRecentsWhereverTheSectionSits() {
        val o = EmojiPanelLayout.opening(intArrayOf(1, 0, 2), intArrayOf(120, 4, 300))
        assertEquals(EmojiPanelLayout.TAB_RECENT, o.tab)
        assertEquals(1, o.section)
    }

    @Test fun emptyGridHighlightsSmileysAndScrollsNowhere() {
        val o = EmojiPanelLayout.opening(IntArray(0), IntArray(0))
        assertEquals(EmojiPanelLayout.TAB_SMILEYS, o.tab)
        assertEquals(-1, o.section)
    }
}
