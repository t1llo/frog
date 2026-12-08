package xyz.beffa.frog.companion.ui

import xyz.beffa.frog.companion.keyboard.KeyboardPalettes
import xyz.beffa.frog.companion.keyboard.KeyboardThemeStyle
import xyz.beffa.frog.companion.keyboard.MyTheme

/**
 * What the Theme page shows: the cards in order, the colours of each card's thumbnail, and the card
 * geometry. Plain Kotlin, so the order, the stored ids and every colour are unit-tested.
 *
 * A card stores its [KeyboardThemeStyle.id] in `KeyboardPrefs.themeStyle`; the keyboard picks the new
 * theme up on its next start ([xyz.beffa.frog.companion.keyboard.FrogKeyboardService] compares its
 * appearance key).
 */
object ThemeCatalog {
    enum class Section(val title: String) { MINE("My themes"), DEFAULT("Default"), COLORS("Colors") }

    /**
     * A thumbnail's colours: the keyboard background, a key, the enter key and the space bar ([bar],
     * the key colour unless the card says otherwise).
     */
    data class Swatch(val background: Int, val key: Int, val enter: Int, val bar: Int = key)

    data class Card(
        val style: KeyboardThemeStyle,
        val section: Section,
        /** Shown under Default cards; Colors and My themes cards have none, like Gboard's. */
        val label: String?,
        val light: Swatch,
        val dark: Swatch,
    ) {
        /** The value stored in the theme preference. */
        val id: String get() = style.id

        /** System Auto's thumbnail is split down the middle: light on the left, dark on the right. */
        val split: Boolean get() = style == KeyboardThemeStyle.SYSTEM

        /**
         * The thumbnail on a light or dark page; themes with one look ignore [darkPage], and a [split]
         * card's left half is [light] on both pages (its right half is [dark]).
         */
        fun swatch(darkPage: Boolean): Swatch = if (!split && (style.fixedDark ?: darkPage)) dark else light
    }

    /** Default section order; Dynamic Color only exists with Material You (Android 12+). */
    private val defaults = listOf(
        KeyboardThemeStyle.DYNAMIC,
        KeyboardThemeStyle.SYSTEM,
        KeyboardThemeStyle.LIGHT,
        KeyboardThemeStyle.DARK,
    )

    /**
     * Gboard's first six colours (blue-grey light and dark, white and grey with blue, red, green),
     * then Frog's own styles and its other solid colours.
     */
    private val colors = listOf(
        KeyboardThemeStyle.SLATE,
        KeyboardThemeStyle.SLATE_DARK,
        KeyboardThemeStyle.CLOUD,
        KeyboardThemeStyle.STEEL,
        KeyboardThemeStyle.RED,
        KeyboardThemeStyle.GREEN,
        KeyboardThemeStyle.FROG,
        KeyboardThemeStyle.CLEAN,
        KeyboardThemeStyle.AMOLED,
        KeyboardThemeStyle.SAGE,
        KeyboardThemeStyle.MIST,
        KeyboardThemeStyle.GRAPHITE,
        KeyboardThemeStyle.PAPER,
        KeyboardThemeStyle.CHARCOAL,
        KeyboardThemeStyle.CRIMSON,
        KeyboardThemeStyle.FOREST,
        KeyboardThemeStyle.OCEAN,
        KeyboardThemeStyle.VIOLET,
    )

    fun swatchOf(style: KeyboardThemeStyle, dark: Boolean): Swatch = swatchOf(style, KeyboardPalettes.fixedPalette(style, dark), dark)

    /**
     * [style]'s thumbnail in the colours of [p], its [dark] or light palette. Gboard's Dynamic Color
     * card draws its space bar in the ?123 key's tone on the light card (accent2 200) and in the key
     * colour on the dark one; its enter dot is the Enter key's accent1 200 in both.
     */
    internal fun swatchOf(style: KeyboardThemeStyle, p: KeyboardPalettes.Palette, dark: Boolean): Swatch = Swatch(
        background = p.background,
        key = p.key,
        enter = p.enterKey,
        bar = if (style == KeyboardThemeStyle.DYNAMIC && !dark) p.modeKey else p.key,
    )

    /** A "My themes" thumbnail: exactly the colours the keyboard draws. */
    fun swatchOf(theme: MyTheme): Swatch {
        val p = KeyboardPalettes.customPalette(theme)
        return Swatch(background = p.background, key = p.key, enter = p.enterKey)
    }

    private fun card(style: KeyboardThemeStyle, section: Section) = Card(
        style = style,
        section = section,
        label = if (section == Section.DEFAULT) style.label else null,
        light = swatchOf(style, dark = false),
        dark = swatchOf(style, dark = true),
    )

    /** Every built-in card in page order (My themes come from [myCards]). */
    fun cards(dynamicAvailable: Boolean): List<Card> =
        defaults.filter { dynamicAvailable || it != KeyboardThemeStyle.DYNAMIC }.map { card(it, Section.DEFAULT) } +
            colors.map { card(it, Section.COLORS) }

    fun cards(section: Section, dynamicAvailable: Boolean): List<Card> = cards(dynamicAvailable).filter { it.section == section }

    /** The saved "My themes" (slot and colours, oldest first) as cards; each keeps one look. */
    fun myCards(saved: List<Pair<KeyboardThemeStyle, MyTheme>>): List<Card> = saved.map { (slot, theme) ->
        val swatch = swatchOf(theme)
        Card(style = slot, section = Section.MINE, label = null, light = swatch, dark = swatch)
    }

    /**
     * The card that shows the check for the stored theme. Without Material You, Dynamic Color draws
     * Clean's colours ([KeyboardPalettes.fixedPalette]), so Clean is the one ticked.
     */
    fun selectedId(stored: KeyboardThemeStyle, dynamicAvailable: Boolean): String =
        if (stored == KeyboardThemeStyle.DYNAMIC && !dynamicAvailable) KeyboardThemeStyle.CLEAN.id else stored.id

    /** The style a tapped card stores. */
    fun styleFor(id: String): KeyboardThemeStyle = KeyboardThemeStyle.byId(id)

    /**
     * What the stored theme becomes when "My themes" slot [deleted] is removed: Dynamic Color when
     * that slot was in use, otherwise unchanged.
     */
    fun afterDelete(stored: KeyboardThemeStyle, deleted: KeyboardThemeStyle): KeyboardThemeStyle =
        if (stored == deleted) KeyboardThemeStyle.DYNAMIC else stored
}

/**
 * The "+" card's colour editor: rows of swatches for the background, the keys and the accent (the
 * enter key), and a live card. Frog's own picks; the first ones repeat the Colors section's presets.
 */
object MyThemeOptions {
    val backgrounds: List<Int> = argb(
        0xFFECEFF1, 0xFFF8F9FA, 0xFFFCE4EC, 0xFFFFF8E1, 0xFFE8F5E9, 0xFFE3F2FD,
        0xFF263238, 0xFF363B40, 0xFF000000, 0xFFC62828, 0xFF2E6B43, 0xFF1C4F8A,
    )
    val keys: List<Int> = argb(
        0xFFFFFFFF, 0xFFF1F3F4, 0xFFE1E2E2, 0xFFC9CED1, 0xFFFFE0B2, 0xFFD7CCC8,
        0xFF3B464C, 0xFF4A4F54, 0xFF1D1E22, 0xFFD23E3E, 0xFF3F8257, 0xFF2F66A6,
    )
    val accents: List<Int> = argb(
        0xFF1A73E8, 0xFF8AB4F8, 0xFF4DB6AC, 0xFF80CBC4, 0xFF43A047, 0xFFC8E6C9,
        0xFFE53935, 0xFFFFCDD2, 0xFFF9AB00, 0xFF9C27B0, 0xFFE4D9FF, 0xFF4E8250,
    )

    /** The editor's starting colours: the first preset of each row. */
    val start = MyTheme(backgrounds[0], keys[0], accents[0])

    /**
     * The key colours offered with [background]: light keys on a light board, dark keys on a dark
     * one. A custom palette takes its one ink from the background ([MyTheme.dark]) for the bar and
     * the key labels alike, so a key on the other side of that line would carry unreadable letters.
     */
    fun keysFor(background: Int): List<Int> {
        val dark = MyTheme(background, background, background).dark
        return keys.filter { (KeyboardPalettes.luminance(it) < 0.5f) == dark }
    }

    /** [theme] with its key colour swapped for the first one [keysFor] offers, when it does not fit. */
    fun fit(theme: MyTheme): MyTheme {
        val offered = keysFor(theme.background)
        return if (theme.key in offered || offered.isEmpty()) theme else theme.copy(key = offered.first())
    }

    private fun argb(vararg v: Long): List<Int> = v.map { it.toInt() }
}

/**
 * The Theme page's measurements, from Gboard's page in the 1080 x 2412 px, 480 dpi capture (3 px per
 * dp): cards 296 x 222 px from x = 72 with 24 px gutters, a 9 px ring, 55 px corners. The thumbnail's
 * marks are fractions of the card so they hold on any width.
 */
object ThemeCardSpec {
    const val COLUMNS = 3
    /** Page side padding; the titles and cards start here (x = 72 px). */
    const val PAGE_PADDING_DP = 24f
    /** Between two cards, across and down (24 px). */
    const val GUTTER_DP = 8f
    /** Card height over width (4:3). */
    const val ASPECT = 0.75f
    const val RING_DP = 3f
    const val CORNER_DP = 55f / 3f
    /** The selected ring is the accent at this opacity over the page. */
    const val SELECTED_RING_ALPHA = 0.8f

    /** The space bar: a key-coloured bar centred low in the card. Fractions of the card's width and height. */
    const val PILL_LEFT = 0.304f
    const val PILL_RIGHT = 0.696f
    const val PILL_TOP = 0.730f
    const val PILL_BOTTOM = 0.838f
    const val PILL_CORNER_DP = 1.5f

    /** The enter key: an accent stadium to the right of the space bar. */
    const val ENTER_LEFT = 0.791f
    const val ENTER_RIGHT = 0.916f
    const val ENTER_TOP = 0.716f
    const val ENTER_BOTTOM = 0.851f

    /** The selected card's check badge: an accent circle centred in the card. Fraction of the card's width. */
    const val BADGE_DIAMETER = 0.324f

    /** The "+" card: an accent ring around the page colour, with a 32 dp plus of 4 dp bars (96 / 12 px). */
    const val PLUS_DP = 32f
    const val PLUS_BAR_DP = 4f

    /** The back arrow: a 24 dp icon (48 px of ink) centred 83.5 px from the left edge. */
    const val BACK_ICON_DP = 24f
    const val BACK_CENTER_DP = 83.5f / 3f

    // Vertical rhythm, in dp. A text's position is its baseline.
    /** The bar holding the back arrow, under the status bar. */
    const val TOP_BAR_DP = 64f
    /** From the bar's bottom to the page title's baseline (y = 540 px). */
    const val TITLE_BASELINE_DP = 216.2f / 3f
    /** From the title's baseline to the first section title's baseline ("My themes", y = 699). */
    const val FIRST_SECTION_BASELINE_DP = 53f
    /** From a section title's baseline to its first row of cards (68 px; "My themes" is 69). */
    const val SECTION_TO_CARDS_DP = 68f / 3f
    /** From the last "My themes" card's bottom to the Default title's baseline (990 -> 1138 px). */
    const val MINE_TO_DEFAULT_BASELINE_DP = 148f / 3f
    /** From a card's bottom to its label's baseline (37 px). */
    const val LABEL_BASELINE_DP = 37f / 3f
    /** From a label's baseline to the next row of cards (37 px). */
    const val LABEL_TO_NEXT_ROW_DP = 37f / 3f
    /** From the last Default label's baseline to the Colors title's baseline (1761 -> 1921.5 px). */
    const val NEXT_SECTION_BASELINE_DP = 160.5f / 3f
    /** The Colors section's collapse button: a 72 px circle on the title's row. */
    const val CHEVRON_BUTTON_DP = 24f
    /** From the screen's right edge to the collapse button's right edge (x = 971 px). */
    const val CHEVRON_END_DP = 36f
    /** The button's centre above the Colors title's baseline (y = 1905.5 px). */
    const val CHEVRON_ABOVE_BASELINE_DP = 15.5f / 3f
    /** The chevron's ink: 40 x 23 px with 2 dp strokes. */
    const val CHEVRON_HALF_WIDTH_DP = 17f / 3f
    const val CHEVRON_HALF_HEIGHT_DP = 8.5f / 3f
    const val CHEVRON_STROKE_DP = 2f

    /** Text sizes: the title's caps are 61 px, a section title's 'D' 34 px with its 'f', a label's 27. */
    const val TITLE_SP = 28f
    const val SECTION_SP = 15f
    const val LABEL_SP = 12f

    /** Card width in dp on a screen [screenWidthDp] wide. */
    fun cardWidthDp(screenWidthDp: Float): Float =
        (screenWidthDp - 2 * PAGE_PADDING_DP - (COLUMNS - 1) * GUTTER_DP) / COLUMNS

    fun cardHeightDp(screenWidthDp: Float): Float = cardWidthDp(screenWidthDp) * ASPECT

    /** The left edge of the card in [column], in dp from the screen's left edge. */
    fun cardLeftDp(screenWidthDp: Float, column: Int): Float =
        PAGE_PADDING_DP + column * (cardWidthDp(screenWidthDp) + GUTTER_DP)
}
