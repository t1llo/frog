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
        // Gboard's "e" panel (r03 rec_accent_cursor, light): about 43%, 62%, 96% and full size in the
        // frames 0, 34, 55 and 77 ms after its first, translucent at first. Frog's frames after the
        // first reach the screen about 20 ms behind their clock, so its curve at t - 20 ms is compared.
        near(0.40f, MoreKeysStyle.popInScale(0), 0.04f, "first frame")
        near(0.62f, MoreKeysStyle.popInScale(34 - 20), 0.05f, "scale shown at 34 ms")
        near(0.96f, MoreKeysStyle.popInScale(55 - 20), 0.05f, "scale shown at 55 ms")
        assertEquals(1f, MoreKeysStyle.popInScale(77 - 20), 0f)
        assertEquals(1f, MoreKeysStyle.popInScale(MoreKeysStyle.POP_IN_MS), 0f)
        assertEquals(1f, MoreKeysStyle.popInScale(500), 0f)
        near(0.4f, MoreKeysStyle.popInAlpha(0), 0.01f, "alpha at 0 ms")
        assertEquals(1f, MoreKeysStyle.popInAlpha(MoreKeysStyle.POP_IN_MS), 0f)
        // It decelerates: most of the growth happens early.
        assertTrue(MoreKeysStyle.popInScale(15) - MoreKeysStyle.popInScale(0) > MoreKeysStyle.popInScale(50) - MoreKeysStyle.popInScale(35))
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
        // Default selected: only it is enlarged, in the selection ink.
        assertTrue(MoreKeysStyle.isEnlarged(0, selected = 0))
        assertTrue(MoreKeysStyle.usesAccentInk(0, selected = 0))
        assertTrue(!MoreKeysStyle.isEnlarged(2, selected = 0))
        // "é" selected: it is enlarged in the panel ink, and "3" keeps its selection-ink look without the
        // circle (navy on Gboard's light panel, r03 frames 11-14).
        assertTrue(MoreKeysStyle.isEnlarged(2, selected = 2))
        assertTrue(!MoreKeysStyle.usesAccentInk(2, selected = 2))
        assertTrue(MoreKeysStyle.isEnlarged(0, selected = 2))
        assertTrue(MoreKeysStyle.usesAccentInk(0, selected = 2))
        assertTrue(!MoreKeysStyle.isEnlarged(1, selected = 2))
    }

    @Test fun withNothingSelectedTheDefaultCellStaysVisible() {
        // Past the slide allowance lifting types nothing: no cell is enlarged or drawn in the selection
        // ink, so the default digit does not vanish.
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
        near(0.62f, MoreKeysStyle.popInScale(5_030L - first), 0.05f, "scale shown 34 ms after the first frame")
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

    private val ink = 0xFF1B1C1F.toInt()
    private val navy = 0xFF001945.toInt()

    @Test fun selectionUsesTheEnterKeyColoursAndTheDefaultStaysVisible() {
        // Gboard, both themes: a #B0C6FF circle (the Enter key's fill) with the default "3" in #001945.
        assertEquals(navy, OverlayStyle.cellInk(0, selected = 0, ink = ink, selectionInk = navy))
        assertEquals(ink, OverlayStyle.cellInk(2, selected = 0, ink = ink, selectionInk = navy))
        // After sliding to "é" (r03 rec_accent_cursor, light): "é" in the panel ink on the circle, the "3"
        // still navy, which shows on the white panel (Frog's white on-accent ink used to vanish there).
        assertEquals(ink, OverlayStyle.cellInk(2, selected = 2, ink = ink, selectionInk = navy))
        assertEquals(navy, OverlayStyle.cellInk(0, selected = 2, ink = ink, selectionInk = navy))
        for (i in 0 until 6) assertEquals(ink, OverlayStyle.cellInk(i, selected = -1, ink = ink, selectionInk = navy))
    }

    @Test fun panelShadowIsGboardsTwoLayers() {
        // Fitted to Gboard's accent and punctuation panels, both themes (3 px per dp).
        assertEquals(5.5f, ref.glyph(OverlayStyle.SHADOW_KEY_RADIUS_DP), 0.1f)
        assertEquals(2.1f, ref.glyph(OverlayStyle.SHADOW_KEY_DY_DP), 0.1f)
        assertEquals(24, OverlayStyle.SHADOW_KEY_ALPHA)
        assertEquals(15.6f, ref.glyph(OverlayStyle.SHADOW_AMBIENT_RADIUS_DP), 0.1f)
        assertEquals(15.9f, ref.glyph(OverlayStyle.SHADOW_AMBIENT_DY_DP), 0.1f)
        assertEquals(39, OverlayStyle.SHADOW_AMBIENT_ALPHA)
        // Straight under the bottom edge both layers lie mostly under the panel, so the strip there is
        // darkened by about a fifth (Gboard: 238 to 188-192 light, 30 to 25 dark).
        near(190f, 238f * strip(0.5f), 6f, "light strip right under the panel")
        near(25f, 30f * strip(0.5f), 1.5f, "dark strip right under the panel")
        // 18 px down most of it has gone (Gboard 221), and the reach covers where it ends (~33 px).
        near(221f, 238f * strip(17.5f), 6f, "light strip 18 px under the panel")
        assertTrue(ref.glyph(OverlayStyle.shadowExtentDp()) >= 33f)
    }

    /** What is left of the background [d] px below a long straight bottom edge of the panel at 480 dpi. */
    private fun strip(d: Float): Float {
        val key = OverlayStyle.SHADOW_KEY_ALPHA / 255f *
            tail(d - ref.glyph(OverlayStyle.SHADOW_KEY_DY_DP), OverlayStyle.blurSigma(ref.glyph(OverlayStyle.SHADOW_KEY_RADIUS_DP)))
        val ambient = OverlayStyle.SHADOW_AMBIENT_ALPHA / 255f *
            tail(d - ref.glyph(OverlayStyle.SHADOW_AMBIENT_DY_DP), OverlayStyle.blurSigma(ref.glyph(OverlayStyle.SHADOW_AMBIENT_RADIUS_DP)))
        return (1f - key) * (1f - ambient)
    }

    /** Fraction of a Gaussian (sigma [s]) past [d]: a blurred edge's shadow [d] px beyond it. */
    private fun tail(d: Float, s: Float): Float {
        // Abramowitz-Stegun erf approximation, ample for a few levels of 255.
        val z = d / (s * kotlin.math.sqrt(2f))
        val t = 1f / (1f + 0.3275911f * abs(z))
        val y = 1f - (((((1.061405429f * t - 1.453152027f) * t) + 1.421413741f) * t - 0.284496736f) * t + 0.254829592f) * t * kotlin.math.exp(-z * z)
        return 0.5f * (1f - if (z >= 0f) y else -y)
    }

    @Test fun panelGlyphsSitWhereGboardsDo() {
        // Gboard's accent glyphs end 2 px, its punctuation 1 px above Frog's cap-centred rule (r03).
        assertEquals(-1.5f, ref.glyph(OverlayStyle.CHOICE_GLYPH_DY_DP), 0.01f)
    }

    @Test fun aTypedChoiceKeepsThePanelForAMoment() {
        // Gboard: the "e" panel went 44 ms after the frame that showed the lift, the strip updated under it.
        assertTrue(OverlayStyle.isLingering(closedAt = 1_000L, now = 1_000L))
        assertTrue(OverlayStyle.isLingering(closedAt = 1_000L, now = 1_000L + OverlayStyle.CLOSE_LINGER_MS - 1))
        assertTrue(!OverlayStyle.isLingering(closedAt = 1_000L, now = 1_000L + OverlayStyle.CLOSE_LINGER_MS))
        assertTrue(!OverlayStyle.isLingering(closedAt = OverlayStyle.NOT_CLOSING, now = 1_000L))
        assertTrue(OverlayStyle.CLOSE_LINGER_MS in 30L..50L)
    }

    @Test fun previewLettersWithoutDotsAreCentredByTheirInk() {
        // preview_g (r03): Gboard's "g" (62 px of ink: x-height and descender) spans 1691..1753 and its
        // "h" 1689..1751, in bubbles centred at 1722.5. With ink bounds relative to the baseline:
        val dy = ref.glyph(OverlayStyle.PREVIEW_INK_DY_DP)
        val g = OverlayStyle.inkCentredBaseline(inkTop = -44f, inkBottom = 18f, dy = dy)
        near(1691f, 1722.5f + g - 44f, 2f, "g top")
        near(1753f, 1722.5f + g + 18f, 2f, "g bottom")
        val h = OverlayStyle.inkCentredBaseline(inkTop = -62f, inkBottom = 0f, dy = dy)
        near(1689f, 1722.5f + h - 62f, 2f, "h top")
        near(1751f, 1722.5f + h, 2f, "h bottom")
    }
}
