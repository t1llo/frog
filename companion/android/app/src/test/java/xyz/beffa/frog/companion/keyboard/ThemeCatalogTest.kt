package xyz.beffa.frog.companion.keyboard

import android.content.SharedPreferences
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.ui.ThemeCardSpec
import xyz.beffa.frog.companion.ui.MyThemeOptions
import xyz.beffa.frog.companion.ui.ThemeCatalog
import xyz.beffa.frog.companion.ui.ThemeScrollbar
import kotlin.math.abs
import kotlin.math.roundToInt

class ThemeCatalogTest {

    // Order and ids -------------------------------------------------------------------------------

    @Test
    fun defaultSectionFollowsGboardsOrder() {
        val ids = ThemeCatalog.cards(ThemeCatalog.Section.DEFAULT, dynamicAvailable = true).map { it.id }
        assertEquals(listOf("dynamic", "system", "light", "dark"), ids)
        val labels = ThemeCatalog.cards(ThemeCatalog.Section.DEFAULT, dynamicAvailable = true).map { it.label }
        assertEquals(listOf("Dynamic Color", "System Auto", "Default", "Default Dark"), labels)
    }

    @Test
    fun dynamicColorOnlyWithMaterialYou() {
        val ids = ThemeCatalog.cards(ThemeCatalog.Section.DEFAULT, dynamicAvailable = false).map { it.id }
        assertEquals(listOf("system", "light", "dark"), ids)
    }

    @Test
    fun colorsSectionHasGboardsFirstSixThenFrogsStylesWithoutLabels() {
        val colors = ThemeCatalog.cards(ThemeCatalog.Section.COLORS, dynamicAvailable = true)
        assertEquals(
            listOf(
                "slate", "slate_dark", "cloud", "steel", "red", "green",
                "frog", "clean", "amoled", "sage", "mist", "graphite", "paper", "charcoal", "crimson", "forest", "ocean", "violet",
            ),
            colors.map { it.id },
        )
        assertTrue(colors.all { it.label == null })
        // Whole rows of three, like Gboard's grid.
        assertEquals(0, colors.size % ThemeCardSpec.COLUMNS)
    }

    @Test
    fun firstSixColoursAreGboardsSampledCards() {
        // Gboard's Colors section, sampled from its Theme page: background, space bar, enter key.
        val first = ThemeCatalog.cards(ThemeCatalog.Section.COLORS, dynamicAvailable = true).take(6)
        assertEquals(
            listOf(
                swatch(0xFFECEFF1, 0xFFC9CED1, 0xFF4DB6AC),
                swatch(0xFF263238, 0xFF3B464C, 0xFF80CBC4),
                swatch(0xFFF8F9FA, 0xFFE1E2E2, 0xFF1A73E8),
            ),
            first.take(3).map { it.swatch(darkPage = false) },
        )
        assertEquals(listOf(0xFF363B40, 0xFFC62828, 0xFF43A047).map { it.toInt() }, first.drop(3).map { it.swatch(darkPage = false).background })
        // Each keeps one look on a light or dark page.
        for (card in first) assertEquals(card.id, card.swatch(darkPage = false), card.swatch(darkPage = true))
        assertEquals(listOf(false, true, false, true, true, true), first.map { it.style.fixedDark })
    }

    @Test
    fun everyOldThemeIdStillResolves() {
        // Ids users may have saved before this page changed.
        val saved = listOf(
            "dynamic", "system", "light", "dark", "frog", "clean", "amoled", "sage", "mist", "graphite", "paper",
            "charcoal", "crimson", "forest", "ocean", "violet",
        )
        for (id in saved) assertEquals(id, KeyboardThemeStyle.byId(id).id)
        val ids = KeyboardThemeStyle.entries.map { it.id }
        assertEquals(ids.size, ids.distinct().size)
    }

    @Test
    fun everyBuiltInStyleHasExactlyOneCardAndPageOrderIsDefaultThenColors() {
        val cards = ThemeCatalog.cards(dynamicAvailable = true)
        assertEquals(KeyboardThemeStyle.entries.filter { !it.isMine }.map { it.id }.sorted(), cards.map { it.id }.sorted())
        val firstColor = cards.indexOfFirst { it.section == ThemeCatalog.Section.COLORS }
        assertTrue(cards.take(firstColor).all { it.section == ThemeCatalog.Section.DEFAULT })
        assertTrue(cards.drop(firstColor).all { it.section == ThemeCatalog.Section.COLORS })
    }

    @Test
    fun idsAreStableAndRoundTripThroughTheStoredStyle() {
        for (card in ThemeCatalog.cards(dynamicAvailable = true)) {
            assertEquals(card.style, ThemeCatalog.styleFor(card.id))
            assertEquals(card.style, KeyboardThemeStyle.byId(card.id))
        }
        // Unknown or missing values fall back to Dynamic Color, the default.
        assertEquals(KeyboardThemeStyle.DYNAMIC, KeyboardThemeStyle.byId(null))
        assertEquals(KeyboardThemeStyle.DYNAMIC, KeyboardThemeStyle.byId("nope"))
    }

    @Test
    fun selectedCardFollowsStoredStyle() {
        assertEquals("dark", ThemeCatalog.selectedId(KeyboardThemeStyle.DARK, dynamicAvailable = true))
        assertEquals("dynamic", ThemeCatalog.selectedId(KeyboardThemeStyle.DYNAMIC, dynamicAvailable = true))
        // Without Material You, Dynamic Color draws Clean's colours, so Clean carries the check.
        assertEquals("clean", ThemeCatalog.selectedId(KeyboardThemeStyle.DYNAMIC, dynamicAvailable = false))
    }

    // Colours -------------------------------------------------------------------------------------

    private fun swatch(bg: Long, key: Long, enter: Long) = ThemeCatalog.Swatch(bg.toInt(), key.toInt(), enter.toInt())

    @Test
    fun defaultCardsUseGboardsSampledColours() {
        val cards = ThemeCatalog.cards(dynamicAvailable = true).associateBy { it.id }
        val light = swatch(0xFFF0F4F9, 0xFFFFFFFF, 0xFF0B57D0)
        val dark = swatch(0xFF1E1F20, 0xFF444746, 0xFFA8C7FA)
        assertEquals(light, cards.getValue("light").swatch(darkPage = false))
        assertEquals(light, cards.getValue("light").swatch(darkPage = true))
        assertEquals(dark, cards.getValue("dark").swatch(darkPage = false))
        assertEquals(dark, cards.getValue("dark").swatch(darkPage = true))
        val auto = cards.getValue("system")
        assertTrue(auto.split)
        assertEquals(light, auto.light)
        assertEquals(dark, auto.dark)
        assertFalse(cards.getValue("light").split)
    }

    @Test
    fun systemAutoIsSplitLightAndDarkOnBothPages() {
        // Gboard's card is half #F0F4F9, half #1E1F20 on the light and the dark page alike.
        val auto = ThemeCatalog.cards(dynamicAvailable = true).first { it.id == "system" }
        val light = swatch(0xFFF0F4F9, 0xFFFFFFFF, 0xFF0B57D0)
        val dark = swatch(0xFF1E1F20, 0xFF444746, 0xFFA8C7FA)
        for (darkPage in listOf(false, true)) {
            assertEquals("left half, dark page $darkPage", light, auto.swatch(darkPage))
            assertEquals("right half", dark, auto.dark)
        }
    }

    @Test
    fun dynamicCardFallsBackToMaterialBaseline() {
        val card = ThemeCatalog.cards(dynamicAvailable = true).first { it.id == "dynamic" }
        // Gboard's Dynamic Color card: a #C0C6DC bar on the light card, the #33343A key on the dark
        // one, and a #B0C6FF enter dot on both.
        assertEquals(ThemeCatalog.Swatch(0xFFEEEDF4.toInt(), 0xFFFFFFFF.toInt(), 0xFFB0C6FF.toInt(), bar = 0xFFC0C6DC.toInt()), card.swatch(darkPage = false))
        assertEquals(swatch(0xFF1E1F25, 0xFF33343A, 0xFFB0C6FF), card.swatch(darkPage = true))
        assertEquals(0xFF33343A.toInt(), card.swatch(darkPage = true).bar)
    }

    @Test
    fun dynamicCardBarIsTheModeKeyOnLightAndTheKeyOnDark() {
        fun sys(id: Int): Int = 0xFF000000.toInt() or (id and 0x00FFFFFF)
        val light = ThemeCatalog.swatchOf(KeyboardThemeStyle.DYNAMIC, KeyboardPalettes.dynamicPalette(false, 34, ::sys), dark = false)
        assertEquals(sys(android.R.color.system_accent2_200), light.bar)
        assertEquals(sys(android.R.color.system_accent1_200), light.enter)
        val dark = ThemeCatalog.swatchOf(KeyboardThemeStyle.DYNAMIC, KeyboardPalettes.dynamicPalette(true, 34, ::sys), dark = true)
        assertEquals(sys(android.R.color.system_surface_container_highest_dark), dark.bar)
        assertEquals(sys(android.R.color.system_accent1_200), dark.enter)
        // Every other card's bar is its key colour.
        for (card in ThemeCatalog.cards(dynamicAvailable = true).filter { it.style != KeyboardThemeStyle.DYNAMIC }) {
            assertEquals(card.id, card.light.key, card.light.bar)
            assertEquals(card.id, card.dark.key, card.dark.bar)
        }
    }

    @Test
    fun colourCardsMatchTheirKeyboardPalettes() {
        val expected = mapOf(
            "frog" to (swatch(0xFFEBF0EC, 0xFFFFFFFF, 0xFF4E895B) to swatch(0xFF1B1E1C, 0xFF2F3430, 0xFF4E895B)),
            "clean" to (swatch(0xFFEEEDF4, 0xFFFFFFFF, 0xFFB0C6FF) to swatch(0xFF1E1F25, 0xFF33343A, 0xFFB0C6FF)),
            "amoled" to (swatch(0xFFF4F5F7, 0xFFFFFFFF, 0xFFE3E6EC) to swatch(0xFF000000, 0xFF1D1E22, 0xFF2D313B)),
            "sage" to (swatch(0xFFE8F0EA, 0xFFFCFEFC, 0xFFD1E4D6) to swatch(0xFF171D19, 0xFF2A332D, 0xFF34473A)),
            "mist" to (swatch(0xFFE3E9EC, 0xFFF7F9FA, 0xFF1F7A70) to null),
            "graphite" to (swatch(0xFF202629, 0xFF343C40, 0xFF7FCBBF) to null),
            "paper" to (swatch(0xFFECECE6, 0xFFFFFFFF, 0xFF2F62D0) to null),
            "charcoal" to (swatch(0xFF2B2D30, 0xFF414448, 0xFF8AB4F8) to null),
            "crimson" to (swatch(0xFF9F2A26, 0xFFB8443F, 0xFFFFC9C2) to null),
            "forest" to (swatch(0xFF2E6B43, 0xFF3F8257, 0xFFCDEFD5) to null),
            "ocean" to (swatch(0xFF1C4F8A, 0xFF2F66A6, 0xFFCFE3FF) to null),
            "violet" to (swatch(0xFF4E3A86, 0xFF64509E, 0xFFE4D9FF) to null),
            "slate" to (swatch(0xFFECEFF1, 0xFFC9CED1, 0xFF4DB6AC) to null),
            "slate_dark" to (swatch(0xFF263238, 0xFF3B464C, 0xFF80CBC4) to null),
            "cloud" to (swatch(0xFFF8F9FA, 0xFFE1E2E2, 0xFF1A73E8) to null),
            "steel" to (swatch(0xFF363B40, 0xFF565A5E, 0xFF5E97F6) to null),
            "red" to (swatch(0xFFC62828, 0xFFD23E3E, 0xFFF44336) to null),
            "green" to (swatch(0xFF43A047, 0xFF56A95A, 0xFF2D7D32) to null),
        )
        for (card in ThemeCatalog.cards(ThemeCatalog.Section.COLORS, dynamicAvailable = true)) {
            val (light, dark) = expected.getValue(card.id)
            assertEquals(card.id, light, card.swatch(darkPage = false))
            // Solid colours keep one look on a dark page; Frog's styles follow it.
            assertEquals(card.id, dark ?: light, card.swatch(darkPage = true))
        }
    }

    @Test
    fun cardSwatchesAreTheKeyboardsOwnColours() {
        for (style in KeyboardThemeStyle.entries) {
            for (dark in listOf(false, true)) {
                val p = KeyboardPalettes.fixedPalette(style, dark)
                val bar = if (style == KeyboardThemeStyle.DYNAMIC && !dark) p.modeKey else p.key
                assertEquals(ThemeCatalog.Swatch(p.background, p.key, p.enterKey, bar), ThemeCatalog.swatchOf(style, dark))
            }
        }
    }

    @Test
    fun solidPresetsKeepReadableInkOnTheEnterKey() {
        for (style in KeyboardThemeStyle.entries.filter { it.ordinal >= KeyboardThemeStyle.MIST.ordinal && !it.isMine }) {
            val p = KeyboardPalettes.fixedPalette(style, dark = false)
            val contrast = abs(KeyboardPalettes.luminance(p.enterKey) - KeyboardPalettes.luminance(p.onEnterKey))
            assertTrue("${style.id} enter contrast $contrast", contrast > 0.35f)
            assertNotEquals(style.id, p.background, p.key)
        }
    }

    // Geometry, against Gboard's page in the 1080 px, 480 dpi capture (3 px per dp) ------------------

    private val density = 3f
    private val screenDp = 1080f / density

    private fun px(dp: Float) = (dp * density).roundToInt()

    private fun assertPx(what: String, expected: Int, actualPx: Int) =
        assertTrue("$what: expected $expected px ±2, got $actualPx", abs(expected - actualPx) <= 2)

    @Test
    fun cardGridMatchesGboard() {
        val w = ThemeCardSpec.cardWidthDp(screenDp)
        val h = ThemeCardSpec.cardHeightDp(screenDp)
        assertPx("card width", 296, px(w))
        assertPx("card height", 222, px(h))
        assertPx("first card x", 72, px(ThemeCardSpec.cardLeftDp(screenDp, 0)))
        assertPx("second card x", 392, px(ThemeCardSpec.cardLeftDp(screenDp, 1)))
        assertPx("third card x", 712, px(ThemeCardSpec.cardLeftDp(screenDp, 2)))
        assertPx("third card right", 1008, px(ThemeCardSpec.cardLeftDp(screenDp, 2) + w))
        assertPx("gutter", 24, px(ThemeCardSpec.GUTTER_DP))
        assertPx("ring", 9, px(ThemeCardSpec.RING_DP))
        assertPx("corner", 55, px(ThemeCardSpec.CORNER_DP))
    }

    @Test
    fun thumbnailMarksMatchGboard() {
        val w = ThemeCardSpec.cardWidthDp(screenDp) * density
        val h = ThemeCardSpec.cardHeightDp(screenDp) * density
        assertPx("pill left", 90, (w * ThemeCardSpec.PILL_LEFT).roundToInt())
        assertPx("pill right", 206, (w * ThemeCardSpec.PILL_RIGHT).roundToInt())
        assertPx("pill top", 162, (h * ThemeCardSpec.PILL_TOP).roundToInt())
        assertPx("pill bottom", 186, (h * ThemeCardSpec.PILL_BOTTOM).roundToInt())
        assertPx("enter left", 234, (w * ThemeCardSpec.ENTER_LEFT).roundToInt())
        assertPx("enter right", 271, (w * ThemeCardSpec.ENTER_RIGHT).roundToInt())
        assertPx("enter top", 159, (h * ThemeCardSpec.ENTER_TOP).roundToInt())
        assertPx("enter bottom", 189, (h * ThemeCardSpec.ENTER_BOTTOM).roundToInt())
        assertPx("badge diameter", 96, (w * ThemeCardSpec.BADGE_DIAMETER).roundToInt())
        assertPx("badge centre x", 148, (w / 2).roundToInt())
        assertPx("badge centre y", 111, (h / 2).roundToInt())
    }

    @Test
    fun verticalRhythmMatchesGboard() {
        // Gboard: card 1206-1427, label baseline 1465, next card 1502; Colors baseline 1921.5 after the
        // last label at 1761; cards start 68 px under a section's baseline.
        assertPx("section baseline to cards", 68, px(ThemeCardSpec.SECTION_TO_CARDS_DP))
        assertPx("card bottom to label baseline", 37, px(ThemeCardSpec.LABEL_BASELINE_DP))
        assertPx("label baseline to next row", 37, px(ThemeCardSpec.LABEL_TO_NEXT_ROW_DP))
        assertPx("label to next section", 161, px(ThemeCardSpec.NEXT_SECTION_BASELINE_DP))
        assertPx("collapse button", 72, px(ThemeCardSpec.CHEVRON_BUTTON_DP))
        assertPx("collapse button right edge", 971, 1080 - px(ThemeCardSpec.CHEVRON_END_DP))
    }

    @Test
    fun pageLinesUpWithGboardsCapture() {
        // The page as Compose lays it out, each gap rounded to whole pixels, from the top bar's bottom
        // (y = 324: the 132 px status bar and the 64 dp bar, whose arrow centre is Gboard's y 227.5).
        var y = 132 + px(ThemeCardSpec.TOP_BAR_DP)
        assertEquals(227.5f, 132 + ThemeCardSpec.TOP_BAR_DP * density / 2f, 0.5f)
        val card = px(ThemeCardSpec.cardHeightDp(screenDp))
        fun next(dp: Float): Int { y += px(dp); return y }
        assertPx("title baseline", 540, next(ThemeCardSpec.TITLE_BASELINE_DP))
        assertPx("My themes baseline", 699, next(ThemeCardSpec.FIRST_SECTION_BASELINE_DP))
        assertPx("+ card top", 768, next(ThemeCardSpec.SECTION_TO_CARDS_DP))
        y += card
        assertPx("+ card bottom", 990, y)
        assertPx("Default baseline", 1138, next(ThemeCardSpec.MINE_TO_DEFAULT_BASELINE_DP))
        assertPx("Default cards", 1206, next(ThemeCardSpec.SECTION_TO_CARDS_DP))
        y += card
        assertPx("label baseline", 1465, next(ThemeCardSpec.LABEL_BASELINE_DP))
        assertPx("second row", 1502, next(ThemeCardSpec.LABEL_TO_NEXT_ROW_DP))
        y += card
        val lastLabel = next(ThemeCardSpec.LABEL_BASELINE_DP)
        assertPx("second label baseline", 1761, lastLabel)
        val colors = next(ThemeCardSpec.NEXT_SECTION_BASELINE_DP)
        assertPx("Colors baseline", 1921, colors)
        assertPx("Colors cards", 1990, next(ThemeCardSpec.SECTION_TO_CARDS_DP))
        // The collapse button sits on the Colors title's row (centre y 1905.5), not above it.
        val chevronCentre = lastLabel + px(ThemeCardSpec.NEXT_SECTION_BASELINE_DP - ThemeCardSpec.CHEVRON_ABOVE_BASELINE_DP - 24f) + px(24f)
        assertPx("chevron centre", 1906, chevronCentre)
        // The 48 dp button fits its row (the title's row down to the cards); a row only as tall as the
        // baseline squeezed it and lifted the chevron 29 px (capture r3: centre 1876.5).
        val buttonTop = ThemeCardSpec.NEXT_SECTION_BASELINE_DP - ThemeCardSpec.CHEVRON_ABOVE_BASELINE_DP - 24f
        assertTrue(buttonTop + 48f <= ThemeCardSpec.NEXT_SECTION_BASELINE_DP + ThemeCardSpec.SECTION_TO_CARDS_DP)
        assertTrue(buttonTop + 48f > ThemeCardSpec.NEXT_SECTION_BASELINE_DP)
        // Its chevron: 40 x 23 px of ink.
        assertPx("chevron width", 40, px(2 * ThemeCardSpec.CHEVRON_HALF_WIDTH_DP + ThemeCardSpec.CHEVRON_STROKE_DP))
        assertPx("chevron height", 23, px(2 * ThemeCardSpec.CHEVRON_HALF_HEIGHT_DP + ThemeCardSpec.CHEVRON_STROKE_DP))
        // The "+" card's plus: 96 px of 12 px bars; the back arrow 48 px of ink at x 60-107.
        assertPx("plus", 96, px(ThemeCardSpec.PLUS_DP))
        assertPx("plus bar", 12, px(ThemeCardSpec.PLUS_BAR_DP))
        assertPx("arrow ink", 48, px(ThemeCardSpec.BACK_ICON_DP * 2f / 3f))
        assertPx("arrow left", 60, px(ThemeCardSpec.BACK_CENTER_DP - ThemeCardSpec.BACK_ICON_DP / 3f))
    }

    // Scrollbar ---------------------------------------------------------------------------------------

    @Test
    fun scrollbarThumbMatchesGboardsOnOpenAndRunsTheWholeTrack() {
        // The scrolling area runs from the top bar's bottom (y = 324) to the screen's bottom; Frog's
        // page is about 1087 dp (3261 px) of titles and cards.
        val viewport = 2412f - 324f
        val content = 3261f
        val trackTop = ThemeScrollbar.TRACK_TOP_DP * density
        val length = ThemeScrollbar.thumbLength(viewport, content, trackTop)
        val top = 324f + ThemeScrollbar.thumbTop(viewport, content, 0f, trackTop, length)
        // Gboard's thumb on open: x 1068-1079, y 588-1531.
        assertPx("thumb top", 588, top.roundToInt())
        assertPx("thumb bottom", 1532, (top + length).roundToInt())
        assertPx("thumb left", 1068, (1080f - ThemeScrollbar.WIDTH_DP * density).roundToInt())
        // It moves down with the page and ends on the bottom edge.
        val max = content - viewport
        val half = ThemeScrollbar.thumbTop(viewport, content, max / 2f, trackTop, length)
        assertTrue(half > trackTop)
        assertEquals((trackTop + viewport - length) / 2f, half, 0.01f)
        assertEquals(viewport, ThemeScrollbar.thumbTop(viewport, content, max, trackTop, length) + length, 0.01f)
        // A longer page (a full My themes) gets a shorter thumb, sized by the page as Android's is.
        assertEquals((viewport - trackTop) * viewport / 6000f, ThemeScrollbar.thumbLength(viewport, 6000f, trackTop), 0.01f)
        // Nothing to scroll: no thumb.
        assertEquals(0f, ThemeScrollbar.thumbLength(viewport, viewport, trackTop), 0f)
    }

    @Test
    fun scrollbarHasGboardsColourAndTiming() {
        fun assertNear(expected: Int, actual: Int) {
            for (shift in intArrayOf(16, 8, 0)) {
                val e = (expected shr shift) and 0xFF
                val a = (actual shr shift) and 0xFF
                assertTrue("channel ${shift / 8}: expected $e ±4, got $a", abs(e - a) <= 4)
            }
        }
        // The page's own tones without Material You (background, label), as in ThemeScreen.
        assertNear(0xFF96969F.toInt(), ThemeScrollbar.color(0xFFEEEDF4.toInt(), 0xFF44464F.toInt(), dark = false))
        assertNear(0xFF45474D.toInt(), ThemeScrollbar.color(0xFF1E1F25.toInt(), 0xFFC5C6D0.toInt(), dark = true))
        // Shown 1.2 s on open, 300 ms after the page stops, then a 250 ms fade.
        assertTrue(ThemeScrollbar.holdMs(opening = true) in 1200L..1500L)
        assertEquals(300L, ThemeScrollbar.holdMs(opening = false))
        assertEquals(250, ThemeScrollbar.FADE_MS)
    }

    @Test
    fun scrollbarShowsOnOpenAndWhileScrollingThenFades() {
        val fade = ThemeScrollbar.Fade()
        val settled = ThemeScrollbar.Fade.SETTLED
        // Open at t = 1000: shown for 1.2 s, so still fully there at the ~1 s capture.
        fade.open(1000L, 0)
        // The first report (offset unchanged, still) keeps the open's timing.
        fade.update(1016L, 0, moving = false)
        assertEquals(1f, fade.alpha(2000L), 0f)
        assertEquals(1200L, fade.next(1000L))
        assertEquals(1f, fade.alpha(2200L), 0f)
        // Then a 250 ms linear fade, a frame at a time, and gone.
        assertEquals(ThemeScrollbar.Fade.NEXT_FRAME, fade.next(2300L))
        assertEquals(0.5f, fade.alpha(2325L), 0.001f)
        assertEquals(0f, fade.alpha(2450L), 0f)
        assertEquals(settled, fade.next(2450L))
        // A scroll brings it back and keeps it while the page moves.
        fade.update(5000L, 0, moving = true)
        assertEquals(1f, fade.alpha(5000L), 0f)
        fade.update(5100L, 120, moving = true)
        assertEquals(1f, fade.alpha(9000L), 0f)
        assertEquals(settled, fade.next(9000L))
        // It stops at t = 9000: held 300 ms, then the same fade.
        fade.update(9000L, 400, moving = false)
        assertEquals(300L, fade.next(9000L))
        assertEquals(1f, fade.alpha(9300L), 0f)
        assertEquals(0.5f, fade.alpha(9425L), 0.001f)
        assertEquals(0f, fade.alpha(9550L), 0f)
        // A fling's last offsets after the touch ends (moving false, offset changing) restart the hold.
        fade.update(10000L, 420, moving = false)
        assertEquals(1f, fade.alpha(10300L), 0f)
        assertEquals(0f, fade.alpha(10550L), 0f)
        // Scrolling during the open's hold shortens it to the usual 300 ms after the page stops.
        val early = ThemeScrollbar.Fade()
        early.open(0L, 0)
        early.update(100L, 30, moving = true)
        early.update(200L, 60, moving = false)
        assertEquals(300L, early.next(200L))
        assertEquals(0f, early.alpha(750L), 0f)
    }

    @Test
    fun flexCaptionsTakeGboardsSizeAndTracking() {
        // Flex's caption line lengths as the r4 capture measured them at 12 sp and -0.03 em, refit to
        // 11 sp and +0.018 em: each moves to Gboard's within 2 px. Letter spacing adds (n - 1) x em x size.
        fun refit(width: Int, chars: Int): Float {
            val old = ThemeCardSpec.LABEL_SP * density
            val new = ThemeCardSpec.FLEX_LABEL_SP * density
            val glyphs = (width + (chars - 1) * 0.03f * old) / old
            return glyphs * new + (chars - 1) * ThemeCardSpec.FLEX_LABEL_TRACKING_EM * new
        }
        assertPx("Dynamic Color", 217, refit(215, 13).roundToInt())
        assertPx("System Auto", 184, refit(184, 11).roundToInt())
        assertPx("Default Dark", 183, refit(180, 12).roundToInt())
        assertPx("Default", 104, refit(104, 7).roundToInt())
    }

    // My themes ---------------------------------------------------------------------------------------

    @Test
    fun myThemesPersistInTheirSlotsAndReadBack() {
        val store = FakePrefs()
        val mine = MyThemeStore(store)
        assertTrue(mine.all().isEmpty())
        val a = MyTheme(0xFFECEFF1.toInt(), 0xFFFFFFFF.toInt(), 0xFF1A73E8.toInt())
        val b = MyTheme(0xFF263238.toInt(), 0xFF3B464C.toInt(), 0xFF80CBC4.toInt())
        val slotA = mine.add(a)
        val slotB = mine.add(b)
        assertEquals(KeyboardThemeStyle.MY1, slotA)
        assertEquals(KeyboardThemeStyle.MY2, slotB)
        // A fresh store (the keyboard's process) reads the same themes, oldest first.
        val again = MyThemeStore(store)
        assertEquals(listOf(KeyboardThemeStyle.MY1 to a, KeyboardThemeStyle.MY2 to b), again.all())
        // The stored id round-trips like any other theme, and the keyboard's palette is the card's.
        assertEquals(KeyboardThemeStyle.MY2, KeyboardThemeStyle.byId(slotB!!.id))
        val cards = ThemeCatalog.myCards(again.all())
        assertEquals(listOf("my1", "my2"), cards.map { it.id })
        assertTrue(cards.all { it.section == ThemeCatalog.Section.MINE && it.label == null })
        val p = KeyboardPalettes.customPalette(b)
        assertEquals(ThemeCatalog.Swatch(p.background, p.key, p.enterKey), cards[1].swatch(darkPage = false))
        assertEquals(cards[1].swatch(darkPage = false), cards[1].swatch(darkPage = true))
        // Ink follows the theme's own background, not the system's dark mode.
        assertTrue(KeyboardPalettes.luminance(p.ink) > 0.8f)
        assertTrue(KeyboardPalettes.luminance(KeyboardPalettes.customPalette(a).ink) < 0.2f)
    }

    @Test
    fun deletingAMyThemeFreesItsSlotAndResetsTheKeyboardIfInUse() {
        val mine = MyThemeStore(FakePrefs())
        val t = MyTheme(0xFFC62828.toInt(), 0xFFD23E3E.toInt(), 0xFFFFCDD2.toInt())
        val first = mine.add(t)!!
        val second = mine.add(t)!!
        mine.remove(first)
        assertEquals(listOf(second), mine.all().map { it.first })
        // The freed slot is handed out last, so a keyboard still in the old theme never mixes them up.
        assertEquals(KeyboardThemeStyle.MY3, mine.add(t))
        assertEquals(KeyboardThemeStyle.DYNAMIC, ThemeCatalog.afterDelete(first, first))
        assertEquals(KeyboardThemeStyle.SAGE, ThemeCatalog.afterDelete(KeyboardThemeStyle.SAGE, first))
        // Six slots; the "+" card goes once they are full.
        while (mine.hasRoom) assertTrue(mine.add(t) != null)
        assertEquals(KeyboardThemeStyle.MY_SLOTS.size, mine.all().size)
        assertNull(mine.add(t))
    }

    @Test
    fun myThemeEncodingRejectsBrokenValues() {
        val t = MyTheme(0xFF102030.toInt(), 0xFF405060.toInt(), 0xFF708090.toInt())
        assertEquals(t, MyTheme.decode(t.encode()))
        assertEquals(t, MyTheme.decode("102030,405060,708090"))
        assertNull(MyTheme.decode(null))
        assertNull(MyTheme.decode("1,2"))
        assertNull(MyTheme.decode("zz,00,00"))
        // An empty slot falls back to the Clean palette instead of crashing the keyboard.
        assertEquals(KeyboardPalettes.fixedPalette(KeyboardThemeStyle.CLEAN, false), KeyboardPalettes.fixedPalette(KeyboardThemeStyle.MY4, false))
        // The editor starts from colours it offers.
        assertTrue(MyThemeOptions.start.background in MyThemeOptions.backgrounds)
        assertTrue(MyThemeOptions.start.key in MyThemeOptions.keys)
        assertTrue(MyThemeOptions.start.accent in MyThemeOptions.accents)
    }

    @Test
    fun aMyThemeIsDarkByItsOwnBackgroundWhateverTheSystemSays() {
        val darkTheme = MyTheme(0xFF263238.toInt(), 0xFF3B464C.toInt(), 0xFF80CBC4.toInt())
        val lightTheme = MyTheme(0xFFECEFF1.toInt(), 0xFFFFFFFF.toInt(), 0xFF1A73E8.toInt())
        // KeyboardTheme.dark drives the navigation bar's buttons and the panels' tones, so it must
        // agree with the palette: a dark custom theme is dark in light mode, a light one light at night.
        assertTrue(MyTheme.isDark(KeyboardThemeStyle.MY1, darkTheme, systemNight = false))
        assertFalse(MyTheme.isDark(KeyboardThemeStyle.MY1, lightTheme, systemNight = true))
        // An empty slot draws Clean, which follows the system.
        assertTrue(MyTheme.isDark(KeyboardThemeStyle.MY2, null, systemNight = true))
        assertFalse(MyTheme.isDark(KeyboardThemeStyle.MY2, null, systemNight = false))
        // Every other theme is untouched: one look, or the system's mode.
        assertTrue(MyTheme.isDark(KeyboardThemeStyle.DARK, null, systemNight = false))
        assertFalse(MyTheme.isDark(KeyboardThemeStyle.LIGHT, null, systemNight = true))
        assertTrue(MyTheme.isDark(KeyboardThemeStyle.DYNAMIC, null, systemNight = true))
        assertFalse(MyTheme.isDark(KeyboardThemeStyle.SYSTEM, darkTheme, systemNight = false))
        assertEquals(darkTheme.dark, KeyboardPalettes.luminance(KeyboardPalettes.customPalette(darkTheme).ink) > 0.5f)
    }

    @Test
    fun everyKeyTheEditorOffersCarriesReadableLetters() {
        // The palette takes one ink from the background, so the editor only offers keys on the same
        // side of light and dark. Every offered combination must read: WCAG's 4.5 for the bar's small
        // text on the background, its large-text 3 for the key labels (22 sp letters; white on the
        // red keys is 4.2) and the special and enter keys. A mismatched pair scored about 1.1.
        for (bg in MyThemeOptions.backgrounds) {
            val keys = MyThemeOptions.keysFor(bg)
            assertTrue("keys for #%06X".format(bg and 0xFFFFFF), keys.isNotEmpty())
            for (key in keys) for (accent in MyThemeOptions.accents) {
                val p = KeyboardPalettes.customPalette(MyTheme(bg, key, accent))
                val name = "#%06X/#%06X/#%06X".format(bg and 0xFFFFFF, key and 0xFFFFFF, accent and 0xFFFFFF)
                assertTrue("$name letters ${contrast(p.ink, p.key)}", contrast(p.ink, p.key) >= 3.0)
                assertTrue("$name bar ${contrast(p.ink, p.background)}", contrast(p.ink, p.background) >= 4.5)
                assertTrue("$name special ${contrast(p.onSpecialKey, p.specialKey)}", contrast(p.onSpecialKey, p.specialKey) >= 3.0)
                assertTrue("$name enter ${contrast(p.onEnterKey, p.enterKey)}", contrast(p.onEnterKey, p.enterKey) >= 3.0)
            }
        }
        // Each key colour is offered with some background.
        assertEquals(MyThemeOptions.keys.toSet(), MyThemeOptions.backgrounds.flatMap(MyThemeOptions::keysFor).toSet())
    }

    @Test
    fun theEditorSwapsAKeyThatNoLongerFitsTheBackground() {
        val black = 0xFF000000.toInt()
        val white = 0xFFFFFFFF.toInt()
        val swapped = MyThemeOptions.fit(MyTheme(black, white, 0xFF1A73E8.toInt()))
        assertEquals(MyThemeOptions.keysFor(black).first(), swapped.key)
        assertEquals(black, swapped.background)
        val kept = MyTheme(0xFFECEFF1.toInt(), white, 0xFF1A73E8.toInt())
        assertEquals(kept, MyThemeOptions.fit(kept))
        assertEquals(MyThemeOptions.start, MyThemeOptions.fit(MyThemeOptions.start))
    }

    /** WCAG 2 contrast ratio of two opaque colours. */
    private fun contrast(a: Int, b: Int): Double {
        fun lin(c: Int): Double {
            val v = c / 255.0
            return if (v <= 0.03928) v / 12.92 else Math.pow((v + 0.055) / 1.055, 2.4)
        }
        fun lum(c: Int) = 0.2126 * lin((c shr 16) and 0xFF) + 0.7152 * lin((c shr 8) and 0xFF) + 0.0722 * lin(c and 0xFF)
        val la = lum(a)
        val lb = lum(b)
        return (maxOf(la, lb) + 0.05) / (minOf(la, lb) + 0.05)
    }

    // Preferences -----------------------------------------------------------------------------------

    @Test
    fun prefsDefaultsKeepOwnerDecisions() {
        val prefs = KeyboardPrefs(FakePrefs())
        assertFalse("auto-capitalisation is off by default", prefs.autoCapitalize)
        assertFalse("key vibration is off by default", prefs.vibrate)
        assertFalse(prefs.numberRow)
        assertEquals(KeyboardThemeStyle.DYNAMIC, prefs.themeStyle)
        assertEquals(KeyboardHeight.NORMAL, prefs.heightPreset)
        assertEquals(KeyboardLift.NORMAL, prefs.bottomLift)
    }

    @Test
    fun themeAndLayoutPrefsUseTheirStoredKeys() {
        val store = FakePrefs()
        val prefs = KeyboardPrefs(store)
        prefs.themeStyle = KeyboardThemeStyle.CRIMSON
        prefs.heightPreset = KeyboardHeight.TALL
        prefs.bottomLift = KeyboardLift.RAISED
        prefs.numberRow = true
        assertEquals("crimson", store.values[KeyboardPrefs.KEY_THEME_STYLE])
        assertEquals("theme_style", KeyboardPrefs.KEY_THEME_STYLE)
        assertEquals("tall", store.values["height_preset"])
        assertEquals("raised", store.values["bottom_lift"])
        assertEquals(true, store.values["number_row"])
        // A fresh reader sees what Settings or the Theme page stored.
        val again = KeyboardPrefs(store)
        assertEquals(KeyboardThemeStyle.CRIMSON, again.themeStyle)
        assertEquals(KeyboardHeight.TALL, again.heightPreset)
        assertEquals(KeyboardLift.RAISED, again.bottomLift)
        assertTrue(again.numberRow)
    }

    @Test
    fun valuesStoredBeforeTheGalleryStillLoad() {
        val store = FakePrefs()
        store.values["theme_style"] = "sage"
        store.values["height_preset"] = "compact"
        store.values["bottom_lift"] = "low"
        val prefs = KeyboardPrefs(store)
        assertEquals(KeyboardThemeStyle.SAGE, prefs.themeStyle)
        assertEquals(KeyboardHeight.COMPACT, prefs.heightPreset)
        assertEquals(KeyboardLift.LOW, prefs.bottomLift)
        assertNull(KeyboardThemeStyle.SAGE.fixedDark)
    }

    /** In-memory SharedPreferences, enough for KeyboardPrefs. */
    private class FakePrefs : SharedPreferences {
        val values = mutableMapOf<String, Any?>()

        override fun getAll(): MutableMap<String, *> = values
        override fun getString(key: String, defValue: String?): String? = values[key] as? String ?: defValue
        @Suppress("UNCHECKED_CAST")
        override fun getStringSet(key: String, defValues: MutableSet<String>?): MutableSet<String>? =
            values[key] as? MutableSet<String> ?: defValues
        override fun getInt(key: String, defValue: Int): Int = values[key] as? Int ?: defValue
        override fun getLong(key: String, defValue: Long): Long = values[key] as? Long ?: defValue
        override fun getFloat(key: String, defValue: Float): Float = values[key] as? Float ?: defValue
        override fun getBoolean(key: String, defValue: Boolean): Boolean = values[key] as? Boolean ?: defValue
        override fun contains(key: String): Boolean = key in values
        override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit

        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            private val pending = mutableMapOf<String, Any?>()
            private var clear = false
            override fun putString(key: String, value: String?) = apply { pending[key] = value }
            override fun putStringSet(key: String, values: MutableSet<String>?) = apply { pending[key] = values }
            override fun putInt(key: String, value: Int) = apply { pending[key] = value }
            override fun putLong(key: String, value: Long) = apply { pending[key] = value }
            override fun putFloat(key: String, value: Float) = apply { pending[key] = value }
            override fun putBoolean(key: String, value: Boolean) = apply { pending[key] = value }
            override fun remove(key: String) = apply { pending[key] = null }
            override fun clear() = apply { clear = true }
            override fun commit(): Boolean {
                apply()
                return true
            }
            override fun apply() {
                if (clear) values.clear()
                for ((k, v) in pending) if (v == null) values.remove(k) else values[k] = v
            }
        }
    }
}
