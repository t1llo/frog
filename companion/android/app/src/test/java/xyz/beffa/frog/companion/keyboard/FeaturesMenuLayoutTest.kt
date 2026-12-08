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

    @Test fun hintTrackingClosesTheCaptionToGboardsWidth() {
        // At 12 sp (36 px) with no tracking the bundled face set "Hold and drag to customize" from
        // x 303 to 778 (476 px of ink), Gboard from 311 to 770 (460 px), with the same ink mass.
        val text = "Hold and drag to customize"
        val size = FeaturesMenuLayout.HINT_SP * density
        val width = 476f + FeaturesMenuLayout.trackingDelta(text.length, size, FeaturesMenuLayout.HINT_LETTER_SPACING)
        assertEquals(460f, width, 1f)
        // Centred on the menu, both edges move in by half of that, onto Gboard's within 1 px.
        val left = 303f + (476f - width) / 2f
        assertEquals(311f, left, 1f)
    }

    @Test fun tipShowsOnTheFirstOpenOnlyAndDuringDrags() {
        // The first open shows it; the service then remembers it was seen (Gboard's second open,
        // menu dark, has no tip), whether or not the bar was customised.
        var seen = false
        fun open(): Boolean = FeaturesMenuLayout.showTip(seenBefore = seen, dragging = false).also { seen = true }
        assertTrue(open())
        assertFalse(open())
        assertFalse(open())
        // Every drag brings it back to name the slot under the finger.
        assertTrue(FeaturesMenuLayout.showTip(seenBefore = true, dragging = true))
        assertTrue(FeaturesMenuLayout.showTip(seenBefore = false, dragging = true))
    }

    @Test fun tipOpenMarksItSeenAndARebuildKeepsIt() {
        // First open ever: the tip shows and is stored as seen.
        var stored = false
        var thisOpen = false
        fun open(reopen: Boolean): Boolean {
            val t = FeaturesMenuLayout.tipOnOpen(stored, reopen, thisOpen)
            stored = t.shown
            thisOpen = t.enabled
            return t.enabled
        }
        assertTrue(open(reopen = false))
        assertTrue(stored)
        // The keyboard is rebuilt under that same open (resize, theme change): the tip stays.
        assertTrue(open(reopen = true))
        assertTrue(open(reopen = true))
        // The next real open has none, and a rebuild under it does not bring it back.
        assertFalse(open(reopen = false))
        assertFalse(open(reopen = true))
        assertFalse(open(reopen = false))
    }

    @Test fun tipCountsAsSeenForBarsCustomisedBeforeTheFlag() {
        assertTrue(FeaturesMenuLayout.tipSeen(stored = null, customized = true))
        assertFalse(FeaturesMenuLayout.tipSeen(stored = null, customized = false))
        // Once stored, the flag wins either way.
        assertTrue(FeaturesMenuLayout.tipSeen(stored = true, customized = false))
        assertFalse(FeaturesMenuLayout.tipSeen(stored = false, customized = true))
    }

    @Test fun gridHasNoLanguagesTile() {
        // Gboard's grid: Floating, Resize, Emoji after the two pinned tools; no Languages, no Undo.
        val tiles = FeaturesMenuLayout.gridTools(ToolbarConfig.DEFAULT)
        assertFalse(ToolbarTool.LANGUAGES in tiles)
        assertFalse(ToolbarTool.MAC in tiles)
        assertFalse(ToolbarTool.UNDO in tiles)
        assertEquals(listOf(ToolbarTool.FLOATING, ToolbarTool.RESIZE, ToolbarTool.EMOJI), tiles)
    }

    @Test fun tipStaysInsideTheMenuAndPointsAtItsSlot() {
        val width = 1080f
        val margin = FeaturesMenuLayout.TIP_MARGIN_DP * density
        val body = 488f // Gboard's tip, x 585-1072
        // The tip names the last replaceable slot (the 5th pinned one), never the fixed Mac button.
        val leftAnchor = FeaturesMenuLayout.LEFT_ANCHOR_DP * density
        val rightAnchor = width - FeaturesMenuLayout.RIGHT_ANCHOR_INSET_DP * density
        val anchorX = FeaturesMenuLayout.slotCenterX(FeaturesMenuLayout.tipSlot(dragging = false, hoverSlot = -1), leftAnchor, rightAnchor)
        assertEquals(853.5f, anchorX, 0.5f)
        assertTrue(anchorX < rightAnchor)
        // Over it the body is pushed in from the right edge, to Gboard's x 585-1072, with the
        // pointer still under the body.
        val left = FeaturesMenuLayout.tipLeft(anchorX = anchorX, bodyWidth = body, width = width, margin = margin)
        assertEquals(585f, left, 1.5f)
        assertTrue(anchorX in left..(left + body))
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

    @Test fun slotsFollowTheBarsPitch() {
        // The strip's 7 positions between the back circle and the Mac button: slots 1-5 in between.
        val leftAnchor = 68.5f
        val rightAnchor = 1010.5f
        val pitch = (rightAnchor - leftAnchor) / 6f
        for (i in 0 until ToolbarConfig.SLOTS) {
            assertEquals(leftAnchor + pitch * (i + 1), FeaturesMenuLayout.slotCenterX(i, leftAnchor, rightAnchor), 0.01f)
        }
    }

    @Test fun tipNamesTheHoveredSlotWhileDragging() {
        val last = ToolbarConfig.SLOTS - 1
        assertEquals(last, FeaturesMenuLayout.tipSlot(dragging = false, hoverSlot = -1))
        assertEquals(last, FeaturesMenuLayout.tipSlot(dragging = false, hoverSlot = 1))
        assertEquals(1, FeaturesMenuLayout.tipSlot(dragging = true, hoverSlot = 1))
        assertEquals(last, FeaturesMenuLayout.tipSlot(dragging = true, hoverSlot = -1))
        assertEquals(last, FeaturesMenuLayout.tipSlot(dragging = true, hoverSlot = ToolbarConfig.SLOTS))
    }

    @Test fun tipHangsBelowTheRowWhenTheCardIsAtTheScreenTop() {
        val h = FeaturesMenuLayout.TIP_HEIGHT_DP * density
        val gap = FeaturesMenuLayout.TIP_GAP_DP * density
        // Docked, the window's 96 dp headroom always holds it above the keyboard.
        assertFalse(FeaturesMenuLayout.tipBelow(KeyboardGeometry.OVERLAY_HEADROOM_DP * density, h, gap))
        // A floating card with exactly enough room keeps it above.
        assertFalse(FeaturesMenuLayout.tipBelow(h + gap, h, gap))
        // Dragged to the top of the screen, there is no room: it goes below, still on screen.
        assertTrue(FeaturesMenuLayout.tipBelow(h + gap - 1f, h, gap))
        assertTrue(FeaturesMenuLayout.tipBelow(0f, h, gap))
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
