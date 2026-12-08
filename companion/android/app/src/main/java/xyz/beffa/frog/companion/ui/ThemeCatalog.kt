package xyz.beffa.frog.companion.ui

import xyz.beffa.frog.companion.keyboard.KeyboardPalettes
import xyz.beffa.frog.companion.keyboard.KeyboardThemeStyle

/**
 * What the Theme page shows: the cards in order, the colours of each card's thumbnail, and the card
 * geometry. Plain Kotlin, so the order, the stored ids and every colour are unit-tested.
 *
 * A card stores its [KeyboardThemeStyle.id] in `KeyboardPrefs.themeStyle`; the keyboard picks the new
 * theme up on its next start ([xyz.beffa.frog.companion.keyboard.FrogKeyboardService] compares its
 * appearance key).
 */
object ThemeCatalog {
    enum class Section(val title: String) { DEFAULT("Default"), COLORS("Colors") }

    /** A thumbnail's three colours: the keyboard background, a key (the space bar) and the enter key. */
    data class Swatch(val background: Int, val key: Int, val enter: Int)

    data class Card(
        val style: KeyboardThemeStyle,
        val section: Section,
        /** Shown under Default cards; Colors cards have none, like Gboard's. */
        val label: String?,
        val light: Swatch,
        val dark: Swatch,
    ) {
        /** The value stored in the theme preference. */
        val id: String get() = style.id

        /** System Auto's thumbnail is split down the middle: light on the left, dark on the right. */
        val split: Boolean get() = style == KeyboardThemeStyle.SYSTEM

        /** The thumbnail on a light or dark page; themes with one look ignore [darkPage]. */
        fun swatch(darkPage: Boolean): Swatch = if (style.fixedDark ?: darkPage) dark else light
    }

    /** Default section order; Dynamic Color only exists with Material You (Android 12+). */
    private val defaults = listOf(
        KeyboardThemeStyle.DYNAMIC,
        KeyboardThemeStyle.SYSTEM,
        KeyboardThemeStyle.LIGHT,
        KeyboardThemeStyle.DARK,
    )

    /** Frog's own styles first, then the solid colours. */
    private val colors = listOf(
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

    fun swatchOf(style: KeyboardThemeStyle, dark: Boolean): Swatch {
        val p = KeyboardPalettes.fixedPalette(style, dark)
        return Swatch(background = p.background, key = p.key, enter = p.enterKey)
    }

    private fun card(style: KeyboardThemeStyle, section: Section) = Card(
        style = style,
        section = section,
        label = if (section == Section.DEFAULT) style.label else null,
        light = swatchOf(style, dark = false),
        dark = swatchOf(style, dark = true),
    )

    /** Every card in page order. */
    fun cards(dynamicAvailable: Boolean): List<Card> =
        defaults.filter { dynamicAvailable || it != KeyboardThemeStyle.DYNAMIC }.map { card(it, Section.DEFAULT) } +
            colors.map { card(it, Section.COLORS) }

    fun cards(section: Section, dynamicAvailable: Boolean): List<Card> = cards(dynamicAvailable).filter { it.section == section }

    /**
     * The card that shows the check for the stored theme. Without Material You, Dynamic Color draws
     * Clean's colours ([KeyboardPalettes.fixedPalette]), so Clean is the one ticked.
     */
    fun selectedId(stored: KeyboardThemeStyle, dynamicAvailable: Boolean): String =
        if (stored == KeyboardThemeStyle.DYNAMIC && !dynamicAvailable) KeyboardThemeStyle.CLEAN.id else stored.id

    /** The style a tapped card stores. */
    fun styleFor(id: String): KeyboardThemeStyle = KeyboardThemeStyle.byId(id)
}

/**
 * The Theme page's measurements, from Gboard's page on a 1080 px, 420 dpi phone (density 2.625):
 * cards 296 x 222 px from x = 72 with 24 px gutters, a 9 px ring, 55 px corners. The thumbnail's
 * marks are fractions of the card so they hold on any width.
 */
object ThemeCardSpec {
    const val COLUMNS = 3
    /** Page side padding; the titles and cards start here. */
    const val PAGE_PADDING_DP = 27.5f
    /** Between two cards, across and down. */
    const val GUTTER_DP = 9.25f
    /** Card height over width (4:3). */
    const val ASPECT = 0.75f
    const val RING_DP = 3.5f
    const val CORNER_DP = 21f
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

    // Vertical rhythm, in dp. A text's position is its baseline.
    /** The bar holding the back arrow, under the status bar. */
    const val TOP_BAR_DP = 64f
    /** From the bar's bottom to the page title's baseline. */
    const val TITLE_BASELINE_DP = 87.4f
    /** From the title's baseline to the first section title's baseline. */
    const val FIRST_SECTION_BASELINE_DP = 60.2f
    /** From a section title's baseline to its first row of cards. */
    const val SECTION_TO_CARDS_DP = 26.3f
    /** From a card's bottom to its label's baseline. */
    const val LABEL_BASELINE_DP = 13.7f
    /** From a label's baseline to the next row of cards. */
    const val LABEL_TO_NEXT_ROW_DP = 14.5f
    /** From the last Default label's baseline to the Colors title's baseline. */
    const val NEXT_SECTION_BASELINE_DP = 61.3f
    /** The Colors section's collapse button. */
    const val CHEVRON_BUTTON_DP = 27.5f
    /** From the screen's right edge to the collapse button's right edge. */
    const val CHEVRON_END_DP = 41.25f

    const val TITLE_SP = 32f
    const val SECTION_SP = 17f
    const val LABEL_SP = 14f

    /** Card width in dp on a screen [screenWidthDp] wide. */
    fun cardWidthDp(screenWidthDp: Float): Float =
        (screenWidthDp - 2 * PAGE_PADDING_DP - (COLUMNS - 1) * GUTTER_DP) / COLUMNS

    fun cardHeightDp(screenWidthDp: Float): Float = cardWidthDp(screenWidthDp) * ASPECT

    /** The left edge of the card in [column], in dp from the screen's left edge. */
    fun cardLeftDp(screenWidthDp: Float, column: Int): Float =
        PAGE_PADDING_DP + column * (cardWidthDp(screenWidthDp) + GUTTER_DP)
}
