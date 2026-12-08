package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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

    private val gboardInks = OverlayStyle.choiceInks(
        panel = 0xFFFFFFFF.toInt(), ink = ink, circle = 0xFFB0C6FF.toInt(), circleInk = navy, gboardScheme = true,
    )

    @Test fun selectionUsesTheEnterKeyColoursAndTheDefaultStaysVisible() {
        // Gboard, both themes: a #B0C6FF circle (the Enter key's fill) with the default "3" in #001945.
        assertEquals(navy, OverlayStyle.cellInk(0, selected = 0, ink = ink, inks = gboardInks))
        assertEquals(ink, OverlayStyle.cellInk(2, selected = 0, ink = ink, inks = gboardInks))
        // After sliding to "é" (r03 rec_accent_cursor, light): "é" in the panel ink on the circle, the "3"
        // still navy, which shows on the white panel (Frog's white on-accent ink used to vanish there).
        assertEquals(ink, OverlayStyle.cellInk(2, selected = 2, ink = ink, inks = gboardInks))
        assertEquals(navy, OverlayStyle.cellInk(0, selected = 2, ink = ink, inks = gboardInks))
        for (i in 0 until 6) assertEquals(ink, OverlayStyle.cellInk(i, selected = -1, ink = ink, inks = gboardInks))
    }

    @Test fun gboardsSchemeKeepsItsExactRolesInTheDarkToo() {
        // r03 rec_accent_cursor dark: the "3" left behind stays navy on the dark panel and "é" is drawn in
        // the light panel ink on the #B0C6FF circle, faint as both are on Gboard.
        val light = 0xFFE2E2E9.toInt()
        val dark = OverlayStyle.choiceInks(panel = 0xFF33343A.toInt(), ink = light, circle = 0xFFB0C6FF.toInt(), circleInk = navy, gboardScheme = true)
        assertEquals(navy, OverlayStyle.cellInk(0, selected = 2, ink = light, inks = dark))
        assertEquals(light, OverlayStyle.cellInk(2, selected = 2, ink = light, inks = dark))
        assertEquals(navy, OverlayStyle.cellInk(0, selected = 0, ink = light, inks = dark))
    }

    @Test fun otherPalettesFallBackWhereTheEnterInkWouldVanish() {
        // Default light: a white panel, #0B57D0 circle with white ink. The "3" left behind would be
        // white-on-white, so it takes the panel ink; "é" on the blue circle takes the white Enter ink.
        val white = 0xFFFFFFFF.toInt()
        val grey = 0xFF1F1F1F.toInt()
        val inks = OverlayStyle.choiceInks(panel = white, ink = grey, circle = 0xFF0B57D0.toInt(), circleInk = white, gboardScheme = false)
        assertEquals(white, OverlayStyle.cellInk(0, selected = 0, ink = grey, inks = inks))
        assertEquals(grey, OverlayStyle.cellInk(0, selected = 2, ink = grey, inks = inks))
        assertEquals(white, OverlayStyle.cellInk(2, selected = 2, ink = grey, inks = inks))
        assertEquals(grey, OverlayStyle.cellInk(1, selected = 2, ink = grey, inks = inks))
        // Where Gboard's roles read, a palette keeps them.
        val clean = OverlayStyle.choiceInks(panel = white, ink = ink, circle = 0xFFB0C6FF.toInt(), circleInk = navy, gboardScheme = false)
        assertEquals(navy, clean.leftBehind)
        assertEquals(ink, clean.selected)
    }

    @Test fun everyPaletteKeepsPanelGlyphsLegible() {
        // Every shipped palette but Gboard's own scheme (Clean, Dynamic Color, which keeps Gboard's faint
        // dark pairing), light and dark, and the solid recipe My themes use: the default cell on its
        // circle, the default left behind on the panel and any other selected cell on the circle read at
        // 3:1 or better, or at least as well as the palette's own labels there (Green's white letters on
        // its #56A95A keys are 2.9:1).
        val customs = listOf(
            MyTheme(0xFFFFFFFF.toInt(), 0xFFFFFFFF.toInt(), 0xFF202020.toInt()),
            MyTheme(0xFFF2F2F2.toInt(), 0xFFFFFFFF.toInt(), 0xFF3050C0.toInt()),
            MyTheme(0xFFF2F2F2.toInt(), 0xFFFFFFFF.toInt(), 0xFFFFD54F.toInt()),
            MyTheme(0xFF101010.toInt(), 0xFF202020.toInt(), 0xFFE0E0E0.toInt()),
            MyTheme(0xFF101010.toInt(), 0xFF202020.toInt(), 0xFF303A60.toInt()),
        )
        val fixed = KeyboardThemeStyle.entries.filter { it != KeyboardThemeStyle.DYNAMIC && it != KeyboardThemeStyle.CLEAN && !it.isMine }
        val palettes = fixed.flatMap { style -> listOf(false, true).map { dark -> "$style dark=$dark" to KeyboardPalettes.fixedPalette(style, dark) } } +
            customs.map { "custom $it" to KeyboardPalettes.customPalette(it) }
        for ((name, p) in palettes) {
            val inks = OverlayStyle.choiceInks(p.key, p.ink, p.enterKey, p.onEnterKey, gboardScheme = false)
            fun legible(what: String, fg: Int, bg: Int, label: Int) {
                val c = OverlayStyle.contrast(fg, bg)
                val floor = minOf(OverlayStyle.MIN_CHOICE_CONTRAST, OverlayStyle.contrast(label, bg))
                assertTrue("$name: $what at $c:1", c >= floor)
            }
            legible("default on the circle", inks.onCircle, p.enterKey, p.onEnterKey)
            legible("default left behind", inks.leftBehind, p.key, p.ink)
            legible("selected on the circle", inks.selected, p.enterKey, p.onEnterKey)
            // And no glyph is ever drawn in its own background's colour.
            assertTrue("$name: left behind", OverlayStyle.contrast(inks.leftBehind, p.key) >= 2f)
            assertTrue("$name: selected", OverlayStyle.contrast(inks.selected, p.enterKey) >= 2f)
        }
    }

    @Test fun contrastIsWcags() {
        assertEquals(21f, OverlayStyle.contrast(0xFF000000.toInt(), 0xFFFFFFFF.toInt()), 0.01f)
        assertEquals(1f, OverlayStyle.contrast(0xFF777777.toInt(), 0xFF777777.toInt()), 0.001f)
        // #767676 on white is the classic 4.54:1.
        assertEquals(4.54f, OverlayStyle.contrast(0xFF767676.toInt(), 0xFFFFFFFF.toInt()), 0.01f)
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

    @Test fun nothingBehindALongPressPanelIsDimmed() {
        // Gboard 15.1 (accent_e, accent_period, rec_accent_cursor; both themes): the keys and the strip
        // behind the panel stay exactly as they were; only the panel and its own shadow are drawn.
        assertFalse(OverlayStyle.DIM_BEHIND)
        // The one exception is the long-pressed key itself, still held under the panel: its label fades.
        assertTrue(PreviewTiming.labelAlpha(press = 1f, underPreview = true) < 255)
        // Every other key keeps its label at full strength, the space bar during a cursor drag too.
        assertEquals(255, PreviewTiming.labelAlpha(press = -1f, underPreview = true))
        assertEquals(255, PreviewTiming.labelAlpha(press = 1f, underPreview = false))
    }

    @Test fun previewBubblesSitWhereGboardsDo() {
        // preview_q, preview_g (r04, both themes, 1080 px): Gboard's bubbles are 162 px across, centred
        // at (81.0, 1572.0) over "q" (face 13..105 x 1671..1792, centre 59 x 1731.5) and at
        // (538.5, 1723.1..1723.3) over "g" (face 492..585 x 1822..1943), their dots' centres 11.5 px
        // apart at 1631.2. Frog's at a 160 px rise sat 0.7-0.8 px higher.
        val d = ref.glyph(OverlayStyle.PREVIEW_DIAMETER_DP)
        assertEquals(162f, d, 0.01f)
        val rise = ref.glyph(OverlayStyle.PREVIEW_RISE_DP)
        near(81f, OverlayStyle.previewCentreX(59f, d, 1080f), 0.5f, "q bubble x (kept on screen)")
        near(1572f, 1731.5f - rise, 0.5f, "q bubble y")
        near(538.5f, OverlayStyle.previewCentreX(538.5f, d, 1080f), 0.5f, "g bubble x")
        near(1723.2f, 1882.5f - rise, 0.5f, "g bubble y")
        near(1631.2f, 1731.5f - rise + ref.glyph(OverlayStyle.PREVIEW_DOT_DY_DP), 0.5f, "q dots y")
        assertEquals(11.5f, ref.glyph(OverlayStyle.PREVIEW_DOT_STEP_DP), 0.01f)
        // The right edge keeps it on screen too ("p").
        assertEquals(999f, OverlayStyle.previewCentreX(1020f, d, 1080f), 0.01f)
    }

    @Test fun previewGlyphsAreCentredByTheirInkLikeGboards() {
        // rec_typing (r04): against Frog's advance-centred glyphs, Gboard's "r" sat 2.35 px left, "q"
        // 0.8 px right (preview_q, both themes), "t" 0.6 px right: it centres the ink. Frog Key Sans at
        // 1000 px: "r" advance 348, ink 64..336; "q" advance 579, ink 39..512. Key labels are 69.8 px
        // (50 px caps), previews 1.167 times that.
        val letterSize = 50f / 0.716f
        val scale = 1.167f
        fun dx(left: Float, right: Float, advance: Float): Float =
            OverlayStyle.previewGlyphDx(KeyLabels.inkCentreDx(left, right, advance) * letterSize / 1000f, scale)
        /** The ink's middle, relative to the bubble centre, of a glyph drawn centre-aligned there plus its dx. */
        fun inkMiddle(left: Float, right: Float, advance: Float): Float {
            val s = letterSize * scale / 1000f
            return dx(left, right, advance) - advance * s / 2f + (left + right) / 2f * s
        }
        assertEquals(0f, inkMiddle(64f, 336f, 348f), 0.01f)
        assertEquals(0f, inkMiddle(39f, 512f, 579f), 0.01f)
        near(-2.35f, dx(64f, 336f, 348f), 0.5f, "r")
        near(0.8f, dx(39f, 512f, 579f), 0.5f, "q")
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

    @Test fun previewLettersWithADescenderAreCentredByTheirInk() {
        // preview_g (r03): Gboard's "g" (62 px of ink: x-height and descender) spans 1691..1753 and its
        // "h" 1689..1751, in bubbles centred at 1722.5. With ink bounds relative to the baseline, at a
        // 92 px preview text size:
        val size = 92f
        val dy = ref.glyph(OverlayStyle.PREVIEW_INK_DY_DP)
        val shared = 29f
        val g = OverlayStyle.previewBaseline(shared, inkTop = -44f, inkBottom = 18f, textSize = size, dy = dy)
        near(1691f, 1722.5f + g - 44f, 2f, "g top")
        near(1753f, 1722.5f + g + 18f, 2f, "g bottom")
        assertEquals(OverlayStyle.inkCentredBaseline(-44f, 18f, dy), g, 0f)
        // Letters without a descender keep the shared baseline: "h" (which matches Gboard on it) and the
        // x-height letters (m, x, z, v; no capture shows Gboard lifting them), whose round or flat
        // bottoms overshoot the baseline by a pixel or two at most.
        assertEquals(shared, OverlayStyle.previewBaseline(shared, inkTop = -62f, inkBottom = 0f, textSize = size, dy = dy), 0f)
        assertEquals(shared, OverlayStyle.previewBaseline(shared, inkTop = -44f, inkBottom = 1f, textSize = size, dy = dy), 0f)
        assertEquals(shared, OverlayStyle.previewBaseline(shared, inkTop = -44f, inkBottom = 2f, textSize = size, dy = dy), 0f)
    }
}
