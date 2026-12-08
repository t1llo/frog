package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Gboard's menu, measured at 1080 px and 480 dpi (3 px per dp) with the keyboard top at y = 1515. */
class FeaturesMenuLayoutTest {
    private val density = 3f
    private val keyboardTop = 1515f

    @Test fun topRowSitsOnTheStripsContentRow() {
        // Gboard's pinned tiles fill y 1533-1628 at x = 539: centred at 1580.5, the strip row's centre.
        val stripRowCenter = KeyboardGeometry.STRIP_ROW_CENTER_DP * density
        val cy = FeaturesMenuLayout.rowCenterY(stripRowCenter)
        assertEquals(stripRowCenter, cy, 0f)
        val tileH = FeaturesMenuLayout.TOP_TILE_HEIGHT_DP * density
        assertEquals(1533f, keyboardTop + cy - tileH / 2f, 0.5f)
        assertEquals(1628f, keyboardTop + cy + tileH / 2f - 1f, 0.5f)
    }

    @Test fun labelsAndHintAreGboardsSize() {
        // Cap heights at 3 px per dp, for a face whose caps are 0.716 em (Google Sans): Gboard's tile
        // labels have 23.5 px caps and its hint 25.7 px.
        val cap = 0.716f
        assertEquals(23.5f, FeaturesMenuLayout.LABEL_SP * density * cap, 0.5f)
        assertEquals(25.7f, FeaturesMenuLayout.HINT_SP * density * cap, 0.5f)
        assertEquals(30f, FeaturesMenuLayout.TIP_SP * density * cap, 0.5f)
        // Both are clearly smaller than the 12.5 and 13.5 sp they replaced.
        assertTrue(FeaturesMenuLayout.LABEL_SP / 12.5f < 0.9f)
        assertTrue(FeaturesMenuLayout.HINT_SP / 13.5f < 0.9f)
        // The hint's caps centre on Gboard's y = 1697.8, below the 52 dp bar.
        val capCentre = keyboardTop + KeyboardGeometry.STRIP_DP * density + FeaturesMenuLayout.HINT_CAP_CENTER_DP * density
        assertEquals(1697.8f, capCentre, 0.5f)
    }

    @Test fun tipShowsUntilTheBarIsCustomisedAndDuringDrags() {
        assertTrue(FeaturesMenuLayout.showTip(customized = false, dragging = false))
        assertFalse(FeaturesMenuLayout.showTip(customized = true, dragging = false))
        assertTrue(FeaturesMenuLayout.showTip(customized = true, dragging = true))
        assertTrue(FeaturesMenuLayout.showTip(customized = false, dragging = true))
    }

    @Test fun tipStaysInsideTheMenuAndPointsAtItsSlot() {
        val width = 1080f
        val margin = FeaturesMenuLayout.TIP_MARGIN_DP * density
        val body = 488f // Gboard's tip, x 585-1072
        // Over the last slot the body is pushed in from the right edge, as on Gboard.
        val left = FeaturesMenuLayout.tipLeft(anchorX = 1010.5f, bodyWidth = body, width = width, margin = margin)
        assertEquals(585f, left, 1.5f)
        // In the middle it is centred on the slot.
        assertEquals(540f - body / 2f, FeaturesMenuLayout.tipLeft(540f, body, width, margin), 0f)
        // At the far left it is kept off the edge.
        assertEquals(margin, FeaturesMenuLayout.tipLeft(20f, body, width, margin), 0f)
        // A menu narrower than the tip pins it to the left margin.
        assertEquals(margin, FeaturesMenuLayout.tipLeft(100f, body, 300f, margin), 0f)
        // Gboard's body is 38 dp tall and ends 8 dp above the keyboard (y 1377-1490).
        assertEquals(114f, FeaturesMenuLayout.TIP_HEIGHT_DP * density, 0.5f)
        assertEquals(keyboardTop - 1491f, FeaturesMenuLayout.TIP_GAP_DP * density, 1f)
    }

    @Test fun theGridNeverOffersTheMac() {
        assertFalse(ToolbarTool.MAC in FeaturesMenuLayout.gridTools(ToolbarConfig.DEFAULT))
        for (tool in ToolbarTool.entries.filter { it.pinnable }) {
            for (slot in 0 until ToolbarConfig.SLOTS) {
                assertFalse(ToolbarTool.MAC in FeaturesMenuLayout.gridTools(ToolbarConfig.DEFAULT.drop(tool, slot)))
            }
        }
        assertEquals(ToolbarTool.FLOATING, FeaturesMenuLayout.gridTools(ToolbarConfig.DEFAULT).first())
    }
}
