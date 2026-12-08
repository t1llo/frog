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

    @Test fun panelGlyphsAreALittleSmallerThanKeyLetters() {
        // 47 px caps against the key's 50 at 1080 px.
        assertEquals(47f, ref.glyph(MoreKeysStyle.GLYPH_CAP_DP), 0.01f)
        assertTrue(MoreKeysStyle.TEXT_CHOICE_SCALE < 1f)
    }
}
