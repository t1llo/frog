package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

/**
 * Gboard's Material You key colours: which system colour each palette role reads, Clean's plain
 * numbers (the same roles on the baseline wallpaper, as measured on Gboard's r03 captures) and which
 * keys take the Enter, ?123 / ABC and pad Delete fills.
 */
class KeyPaletteTest {

    /** A system colour per android.R.color id that names the id, so a role shows where it came from. */
    private fun sys(id: Int): Int = 0xFF000000.toInt() or (id and 0x00FFFFFF)

    private fun dynamic(dark: Boolean, sdk: Int = 34) = KeyboardPalettes.dynamicPalette(dark, sdk, ::sys)

    @Test
    fun enterModeAndPadDeleteReadTheirSystemColoursInBothThemes() {
        for (dark in listOf(false, true)) {
            val p = dynamic(dark)
            assertEquals(sys(android.R.color.system_accent1_200), p.enterKey)
            assertEquals(sys(android.R.color.system_accent1_900), p.onEnterKey)
            assertEquals(sys(android.R.color.system_accent2_200), p.modeKey)
            assertEquals(sys(android.R.color.system_accent2_900), p.onModeKey)
            assertEquals(sys(android.R.color.system_accent3_100), p.padDeleteKey)
            assertEquals(sys(android.R.color.system_accent3_900), p.onPadDeleteKey)
            // Pressed, each moves 12% of the way to its own ink.
            assertEquals(KeyboardPalettes.blendArgb(p.enterKey, p.onEnterKey, 0.12f), p.pressedEnterKey)
            assertEquals(KeyboardPalettes.blendArgb(p.modeKey, p.onModeKey, 0.12f), p.pressedModeKey)
            assertEquals(KeyboardPalettes.blendArgb(p.padDeleteKey, p.onPadDeleteKey, 0.12f), p.pressedPadDeleteKey)
        }
    }

    @Test
    fun lightFunctionKeysAreSecondaryContainers() {
        val p = dynamic(dark = false)
        assertEquals(sys(android.R.color.system_accent2_100), p.specialKey)
        assertEquals(sys(android.R.color.system_accent2_700), p.onSpecialKey)
        assertEquals(sys(android.R.color.system_neutral1_0), p.key)
        assertEquals(sys(android.R.color.system_neutral1_900), p.ink)
        assertEquals(sys(android.R.color.system_surface_container_light), p.background)
        assertEquals(sys(android.R.color.system_surface_container_highest_light), p.pressedKey)
    }

    @Test
    fun darkFunctionKeysAreNeutral() {
        val p = dynamic(dark = true)
        assertEquals(sys(android.R.color.system_neutral2_700), p.specialKey)
        assertEquals(sys(android.R.color.system_neutral1_100), p.onSpecialKey)
        assertEquals(sys(android.R.color.system_neutral2_700), p.pressedKey)
        assertEquals(sys(android.R.color.system_neutral1_100), p.ink)
        assertEquals(sys(android.R.color.system_surface_container_dark), p.background)
        assertEquals(sys(android.R.color.system_surface_container_highest_dark), p.key)
        // A pressed function key is M3's outline tone (Gboard's held Delete, r04b video), not a mix.
        assertNotEquals(p.specialKey, p.pressedSpecialKey)
        assertEquals(sys(android.R.color.system_neutral2_400), p.pressedSpecialKey)
        assertEquals(android.R.color.system_neutral2_400, KeyboardPalettes.DARK_PRESSED_FUNCTION)
    }

    @Test
    fun accentRolesKeepTheirSystemColours() {
        // The emoji tabs, clipboard, resize, language popup and quick panel use these unchanged.
        val light = dynamic(dark = false)
        assertEquals(sys(android.R.color.system_accent1_600), light.accent)
        assertEquals(light.key, light.onAccent)
        val dark = dynamic(dark = true)
        assertEquals(sys(android.R.color.system_accent1_200), dark.accent)
        assertEquals(sys(android.R.color.system_accent1_900), dark.onAccent)
    }

    @Test
    fun beforeApi34TheSurfacesAreMixedFromNeutrals() {
        val p = dynamic(dark = true, sdk = 31)
        assertEquals(
            KeyboardPalettes.blendArgb(sys(android.R.color.system_neutral1_900), sys(android.R.color.system_neutral2_800), 0.22f),
            p.background,
        )
        assertEquals(sys(android.R.color.system_accent1_200), p.enterKey)
    }

    @Test
    fun blendMatchesAndroidxColorUtils() {
        // ColorUtils.blendARGB truncates every channel.
        assertEquals(0xFF5D5E67.toInt(), KeyboardPalettes.blendArgb(0xFF44464F.toInt(), 0xFFE2E2E9.toInt(), 0.16f))
        assertEquals(0x80FF0000.toInt(), KeyboardPalettes.blendArgb(0x00FF0000, 0xFFFF0000.toInt(), 0.505f))
    }

    // Clean: the baseline wallpaper's colours, as Gboard draws them -----------------------------------

    private fun hex(c: Int) = "#%06X".format(c and 0xFFFFFF)

    @Test
    fun cleanMatchesGboardsMeasuredKeys() {
        for (dark in listOf(false, true)) {
            val p = KeyboardPalettes.fixedPalette(KeyboardThemeStyle.CLEAN, dark)
            assertEquals("#B0C6FF", hex(p.enterKey))
            assertEquals("#001945", hex(p.onEnterKey))
            assertEquals("#C0C6DC", hex(p.modeKey))
            assertEquals("#151B2C", hex(p.onModeKey))
            assertEquals("#FDD7FA", hex(p.padDeleteKey))
            assertEquals("#2A122C", hex(p.onPadDeleteKey))
            assertEquals(KeyboardPalettes.blendArgb(p.enterKey, p.onEnterKey, 0.12f), p.pressedEnterKey)
            assertEquals(KeyboardPalettes.blendArgb(p.modeKey, p.onModeKey, 0.12f), p.pressedModeKey)
            assertEquals(KeyboardPalettes.blendArgb(p.padDeleteKey, p.onPadDeleteKey, 0.12f), p.pressedPadDeleteKey)
        }
        val light = KeyboardPalettes.fixedPalette(KeyboardThemeStyle.CLEAN, dark = false)
        assertEquals(listOf("#EEEDF4", "#FFFFFF", "#DCE2F9", "#404659", "#1A1B20"), listOf(light.background, light.key, light.specialKey, light.onSpecialKey, light.ink).map(::hex))
        val dark = KeyboardPalettes.fixedPalette(KeyboardThemeStyle.CLEAN, dark = true)
        assertEquals(listOf("#1E1F25", "#33343A", "#44464F", "#E2E2E9", "#E2E2E9"), listOf(dark.background, dark.key, dark.specialKey, dark.onSpecialKey, dark.ink).map(::hex))
        assertEquals("#44464F", hex(dark.pressedKey))
        // Gboard's held Delete in the dark r04b recording reads #8C8D97-#8F9099 (video-derived).
        assertEquals("#8F9099", hex(dark.pressedSpecialKey))
        assertEquals(KeyboardPalettes.CLEAN_DARK_PRESSED_FUNCTION, dark.pressedSpecialKey)
        // Light keeps its mix: Gboard's light pressed Delete reads #BCC4D9 against Frog's #C0C8DA.
        assertEquals("#C5CEE8", hex(light.pressedSpecialKey))
        // Without Material You, Dynamic Color draws Clean.
        assertEquals(dark, KeyboardPalettes.fixedPalette(KeyboardThemeStyle.DYNAMIC, dark = true))
    }

    @Test
    fun otherThemesDrawTheThreeKeysAsFunctionKeys() {
        val others = KeyboardThemeStyle.entries.filter { it != KeyboardThemeStyle.CLEAN && it != KeyboardThemeStyle.DYNAMIC && !it.isMine }
        for (style in others) for (dark in listOf(false, true)) {
            val p = KeyboardPalettes.fixedPalette(style, dark)
            val name = "${style.id} dark=$dark"
            assertEquals(name, p.specialKey, p.modeKey)
            assertEquals(name, p.onSpecialKey, p.onModeKey)
            assertEquals(name, p.pressedSpecialKey, p.pressedModeKey)
            assertEquals(name, p.specialKey, p.padDeleteKey)
            assertEquals(name, p.onSpecialKey, p.onPadDeleteKey)
            assertEquals(name, p.pressedSpecialKey, p.pressedPadDeleteKey)
            assertEquals(name, p.pressedSpecialKey, p.pressedEnterKey)
        }
        val mine = KeyboardPalettes.customPalette(MyTheme(0xFFECEFF1.toInt(), 0xFFFFFFFF.toInt(), 0xFF1A73E8.toInt()))
        assertEquals(mine.specialKey, mine.modeKey)
        assertEquals(mine.specialKey, mine.padDeleteKey)
        assertEquals(mine.specialKey, mine.panelTonal)
    }

    @Test
    fun panelsKeepTheirTonalPairInMaterialYouDark() {
        // The panels' tonal fills stay accent2 700 / 100 while the dark function keys turned neutral.
        val dark = dynamic(dark = true)
        assertEquals(sys(android.R.color.system_accent2_700), dark.panelTonal)
        assertEquals(sys(android.R.color.system_accent2_100), dark.onPanelTonal)
        assertEquals(KeyboardPalettes.blendArgb(dark.panelTonal, dark.ink, 0.16f), dark.pressedPanelTonal)
        assertEquals(KeyboardPalettes.blendArgb(dark.panelTonal, dark.key, 0.30f), dark.popup)
        val light = dynamic(dark = false)
        assertEquals(light.specialKey, light.panelTonal)
        assertEquals(light.onSpecialKey, light.onPanelTonal)
        assertEquals(light.pressedSpecialKey, light.pressedPanelTonal)

        val cleanDark = KeyboardPalettes.fixedPalette(KeyboardThemeStyle.CLEAN, dark = true)
        assertEquals(
            listOf("#404659", "#DCE2F9", "#545B73"),
            listOf(cleanDark.panelTonal, cleanDark.onPanelTonal, cleanDark.pressedPanelTonal).map(::hex),
        )
        val cleanLight = KeyboardPalettes.fixedPalette(KeyboardThemeStyle.CLEAN, dark = false)
        assertEquals(cleanLight.specialKey, cleanLight.panelTonal)
        assertEquals(cleanLight.onSpecialKey, cleanLight.onPanelTonal)

        val others = KeyboardThemeStyle.entries.filter { it != KeyboardThemeStyle.CLEAN && it != KeyboardThemeStyle.DYNAMIC && !it.isMine }
        for (style in others) for (d in listOf(false, true)) {
            val p = KeyboardPalettes.fixedPalette(style, d)
            val name = "${style.id} dark=$d"
            assertEquals(name, p.specialKey, p.panelTonal)
            assertEquals(name, p.onSpecialKey, p.onPanelTonal)
            assertEquals(name, p.pressedSpecialKey, p.pressedPanelTonal)
        }
    }

    // Which keys take which fill ----------------------------------------------------------------------

    private fun role(type: KeyType, pad: Boolean = false, bottom: Boolean = false, last: Boolean = false) =
        KeyRole.of(type, pad, bottomRow = bottom, lastColumn = last)

    @Test
    fun bottomRowPageKeysAreModeKeys() {
        // ?123 on letters, ABC on both symbol pages.
        assertEquals(KeyRole.MODE, role(KeyType.TO_SYMBOLS, bottom = true))
        assertEquals(KeyRole.MODE, role(KeyType.TO_LETTERS, bottom = true))
        // The symbol pages' third-row =\< and ?123 stay function keys.
        assertEquals(KeyRole.FUNCTION, role(KeyType.TO_MORE_SYMBOLS))
        assertEquals(KeyRole.FUNCTION, role(KeyType.TO_SYMBOLS))
        // The 12/34 key beside them is a letter key.
        assertEquals(KeyRole.KEY, role(KeyType.TO_NUMBERS, bottom = true))
    }

    @Test
    fun onlyThePadsDeleteIsPadDelete() {
        assertEquals(KeyRole.PAD_DELETE, role(KeyType.DELETE, pad = true, last = true))
        assertEquals(KeyRole.FUNCTION, role(KeyType.DELETE))
        // The pads' other last-column keys (dash, space) are function keys, the rest letter keys.
        assertEquals(KeyRole.FUNCTION, role(KeyType.SPACE, pad = true, last = true))
        assertEquals(KeyRole.FUNCTION, role(KeyType.CHAR, pad = true, last = true))
        assertEquals(KeyRole.KEY, role(KeyType.CHAR, pad = true, bottom = true))
        // The phone pad's "* #" and a symbols-page numpad's ABC stay letter keys.
        assertEquals(KeyRole.KEY, role(KeyType.TO_MORE_SYMBOLS, pad = true, bottom = true))
        assertEquals(KeyRole.KEY, role(KeyType.TO_LETTERS, pad = true, bottom = true))
    }

    @Test
    fun enterIsEnterEverywhere() {
        assertEquals(KeyRole.ENTER, role(KeyType.ENTER, bottom = true))
        assertEquals(KeyRole.ENTER, role(KeyType.ENTER, pad = true, bottom = true, last = true))
    }

    @Test
    fun functionAndLetterKeysOnTheLetterPages() {
        assertEquals(KeyRole.FUNCTION, role(KeyType.SHIFT))
        assertEquals(KeyRole.FUNCTION, role(KeyType.DELETE))
        assertEquals(KeyRole.KEY, role(KeyType.CHAR))
        // The bottom row's comma and period are function keys; space, emoji and the globe are not.
        assertEquals(KeyRole.FUNCTION, role(KeyType.CHAR, bottom = true))
        assertEquals(KeyRole.KEY, role(KeyType.SPACE, bottom = true))
        assertEquals(KeyRole.KEY, role(KeyType.EMOJI, bottom = true))
        assertEquals(KeyRole.KEY, role(KeyType.LANGUAGE, bottom = true))
    }

    @Test
    fun everyLayoutColoursItsKeysLikeGboard() {
        fun roles(layout: KeyboardLayout) = layout.rows.mapIndexed { r, row ->
            row.mapIndexed { c, k -> KeyRole.of(k.type, layout.padStyle, r == layout.rows.lastIndex, c == row.lastIndex) }
        }
        val letters = roles(Layouts.letters(FieldKind.TEXT, false))
        assertEquals(listOf(KeyRole.MODE, KeyRole.FUNCTION, KeyRole.KEY, KeyRole.KEY, KeyRole.FUNCTION, KeyRole.ENTER), letters.last())
        assertEquals(KeyRole.FUNCTION, letters[2].first())
        assertEquals(KeyRole.FUNCTION, letters[2].last())
        val symbols = roles(Layouts.symbols(FieldKind.TEXT))
        assertEquals(KeyRole.FUNCTION, symbols[2].first())
        assertEquals(KeyRole.MODE, symbols.last().first())
        val more = roles(Layouts.moreSymbols(FieldKind.TEXT))
        assertEquals(KeyRole.FUNCTION, more[2].first())
        assertEquals(KeyRole.MODE, more.last().first())
        for (phone in listOf(false, true)) {
            val pad = roles(Layouts.numbers(phone))
            assertEquals(listOf(KeyRole.FUNCTION, KeyRole.FUNCTION, KeyRole.PAD_DELETE, KeyRole.ENTER), pad.map { it.last() })
            assertEquals(List(4) { KeyRole.KEY }, pad.map { it.first() })
        }
    }

    /** Black at [a] / 255 over [c], as Skia blends a solid row (rounded). */
    private fun shade(c: Int, a: Int): Int {
        fun ch(s: Int) = (((c shr s) and 0xFF) * (255 - a) + 127) / 255
        return (ch(16) shl 16) or (ch(8) shl 8) or ch(0)
    }

    /**
     * The shadow above the keyboard, row by row as Gboard's r04 captures show it over Clean's
     * background (top row first, ending on the row above the edge): above the strip, and above the
     * stand-alone number and phone pads, whose shorter shadow Frog drew a level too light.
     */
    @Test
    fun topShadowMatchesGboardsRowsOverTheBackground() {
        val light = KeyboardPalettes.fixedPalette(KeyboardThemeStyle.CLEAN, dark = false).background
        val dark = KeyboardPalettes.fixedPalette(KeyboardThemeStyle.CLEAN, dark = true).background
        val gboard = mapOf(
            false to (listOf(237, 237, 236, 236, 235, 234, 233, 231, 231, 230, 229) to listOf(30, 30, 30, 30, 30, 30, 29, 29, 29, 29, 29)),
            true to (listOf(237, 236, 235, 234, 233, 232, 231, 230, 229) to listOf(30, 30, 30, 30, 29, 29, 29, 29, 29)),
        )
        for ((pad, rows) in gboard) {
            val alphas = TopShadow.alphas(pad, scale = 1f)
            assertEquals("pad=$pad", rows.first, alphas.map { shade(light, it) shr 16 })
            assertEquals("pad=$pad", rows.second, alphas.map { shade(dark, it) shr 16 })
        }
        // Other densities keep the profile's length and strength in proportion.
        val big = TopShadow.alphas(pad = false, scale = 1.5f)
        assertEquals(17, big.size)
        assertEquals(10, big.last())
        assertEquals(1, big.first())
    }
}
