package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

/**
 * The long-press panel's shape against Gboard's at 1080 px wide: a 420 x 300 px accent panel with
 * 81.5 px corners and a 120 px round selection (the capture device is 480 dpi, 360 dp).
 */
class OverlayStyleTest {

    private val ref = KeyboardMetrics(density = 3f, widthDp = 360f, heightDp = 804f)

    private fun near(expected: Float, actual: Float, tolerance: Float, what: String) =
        assertTrue("$what: expected $expected ±$tolerance, was $actual", abs(expected - actual) <= tolerance)

    /** Gboard's "e" panel: 3 and five accents, two rows of three, above the key. */
    private fun accentPanel(density: Float): MoreKeysPanel = MoreKeysPanel().apply {
        layout(6, keyCenterX = 271f, keyTop = 1000f, boardWidth = 1080f, minTop = -1000f, metrics = MoreKeysMetrics.forDensity(density))
    }

    @Test fun panelCornersMatchGboard() {
        val panel = accentPanel(3f)
        assertEquals(300f, panel.bottom - panel.top, 0.5f)
        near(80f, MoreKeysStyle.panelRadius(panel.bottom - panel.top, ref), 3f, "radius at 480 dpi")
        // Corners follow the width like key glyphs, so another 1080 px phone (420 dpi, 411 dp) matches too.
        val pixel = KeyboardMetrics(density = 2.625f, widthDp = 411f, heightDp = 914f)
        near(80f, MoreKeysStyle.panelRadius(300f, pixel), 3f, "radius at 420 dpi")
    }

    @Test fun shortPanelsBecomePills() {
        assertEquals(50f, MoreKeysStyle.panelRadius(100f, ref), 0f)
        // A one-row panel (120 px cells + padding) keeps the full radius.
        val oneRow = MoreKeysPanel().apply {
            layout(3, keyCenterX = 540f, keyTop = 1000f, boardWidth = 1080f, minTop = -1000f, metrics = MoreKeysMetrics.forDensity(3f))
        }
        val h = oneRow.bottom - oneRow.top
        assertEquals(180f, h, 0.5f)
        near(81f, MoreKeysStyle.panelRadius(h, ref), 0.5f, "one-row radius")
    }

    @Test fun selectionIsACircleAsWideAsACell() {
        val panel = accentPanel(3f)
        val d = MoreKeysStyle.highlightDiameter(panel.cellWidth, panel.cellHeight)
        near(120f, d, 3f, "selection diameter")
        // The cell pitch: neighbouring cells start one diameter apart.
        assertEquals(d, abs(panel.cellLeft(1) - panel.cellLeft(0)), 0.5f)
        assertEquals(80f, MoreKeysStyle.highlightDiameter(80f, 120f), 0f)
    }

    @Test fun panelPopsInLikeGboards() {
        // Gboard's "e" panel (rec_accent_cursor, light): about 35%, 65%, 97% and full size at 0, 20, 58
        // and 75 ms, translucent at first.
        near(0.35f, MoreKeysStyle.popInScale(0), 0.02f, "scale at 0 ms")
        near(0.65f, MoreKeysStyle.popInScale(20), 0.02f, "scale at 20 ms")
        near(0.97f, MoreKeysStyle.popInScale(58), 0.02f, "scale at 58 ms")
        assertEquals(1f, MoreKeysStyle.popInScale(75), 0f)
        assertEquals(1f, MoreKeysStyle.popInScale(500), 0f)
        near(0.4f, MoreKeysStyle.popInAlpha(0), 0.01f, "alpha at 0 ms")
        assertEquals(1f, MoreKeysStyle.popInAlpha(75), 0f)
        // It decelerates: most of the growth happens early.
        assertTrue(MoreKeysStyle.popInScale(20) - MoreKeysStyle.popInScale(0) > MoreKeysStyle.popInScale(75) - MoreKeysStyle.popInScale(55))
    }

    @Test fun panelSitsWhereGboardsDoes() {
        // Gboard's "e" panel covers rows 1353..1652. Frog's r02 panel ended at 1651 with the 19.5 px
        // gap, so its "e" face top is at 1670.5; the 17.5 px gap puts the edges where Gboard's are.
        val panel = MoreKeysPanel().apply {
            layout(6, keyCenterX = 271f, keyTop = 1670.5f, boardWidth = 1080f, minTop = -1000f, metrics = MoreKeysMetrics.forDensity(3f))
        }
        near(1653f, panel.bottom, 0.5f, "panel bottom")
        near(1353f, panel.top, 0.5f, "panel top")
    }

    @Test fun selectionEnlargesItsGlyphAndTheDefaultCellKeepsItsLook() {
        // A selected "3" or "é" is 62 px tall against 49 unselected.
        near(62f / 49f, MoreKeysStyle.SELECTED_GLYPH_SCALE, 0.02f, "selected glyph scale")
        // Default selected: only it is enlarged, in the on-accent colour.
        assertTrue(MoreKeysStyle.isEnlarged(0, selected = 0))
        assertTrue(MoreKeysStyle.usesAccentInk(0, selected = 0))
        assertTrue(!MoreKeysStyle.isEnlarged(2, selected = 0))
        // "é" selected: it is enlarged in the ink colour, and "3" keeps its on-accent look without the
        // circle, so on the light theme it disappears into the panel as on Gboard.
        assertTrue(MoreKeysStyle.isEnlarged(2, selected = 2))
        assertTrue(!MoreKeysStyle.usesAccentInk(2, selected = 2))
        assertTrue(MoreKeysStyle.isEnlarged(0, selected = 2))
        assertTrue(MoreKeysStyle.usesAccentInk(0, selected = 2))
        assertTrue(!MoreKeysStyle.isEnlarged(1, selected = 2))
    }

    @Test fun withNothingSelectedTheDefaultCellStaysVisible() {
        // Past the slide allowance lifting types nothing: no cell is enlarged or drawn in the on-accent
        // colour (white on the white light panel), so the default digit does not vanish.
        for (i in 0 until 6) {
            assertTrue("cell $i enlarged", !MoreKeysStyle.isEnlarged(i, selected = -1))
            assertTrue("cell $i on-accent", !MoreKeysStyle.usesAccentInk(i, selected = -1))
        }
    }

    @Test fun thePopInStartsOnTheFirstDrawnFrame() {
        // However late the first frame is drawn after the long-press, it shows the pop-in's start.
        val first = MoreKeysStyle.popInStart(MoreKeysStyle.POP_IN_NOT_DRAWN, now = 5_016L)
        assertEquals(5_016L, first)
        near(MoreKeysStyle.POP_IN_FROM_SCALE, MoreKeysStyle.popInScale(5_016L - first), 0.001f, "first frame scale")
        // Later frames keep that start.
        assertEquals(first, MoreKeysStyle.popInStart(first, now = 5_033L))
        near(0.65f, MoreKeysStyle.popInScale(5_036L - first), 0.02f, "scale 20 ms after the first frame")
    }

    @Test fun widePanelGlyphsAreSmaller() {
        // Gboard's period panel: "&" 43 px, "%" 42, "?" 42, "(" 54 tall against 49, 49, 48 and 60 at the accent size.
        for ((gboard, full) in listOf(43f to 49f, 42f to 49f, 42f to 48f, 54f to 60f)) {
            near(gboard, full * MoreKeysStyle.glyphScale(wide = true), 1.5f, "wide glyph of $full px")
        }
        assertEquals(1f, MoreKeysStyle.glyphScale(wide = false), 0f)
    }

    @Test fun panelGlyphsAreALittleSmallerThanKeyLetters() {
        // 47 px caps against the key's 50 at 1080 px.
        assertEquals(47f, ref.glyph(MoreKeysStyle.GLYPH_CAP_DP), 0.01f)
        assertTrue(MoreKeysStyle.TEXT_CHOICE_SCALE < 1f)
    }
}
