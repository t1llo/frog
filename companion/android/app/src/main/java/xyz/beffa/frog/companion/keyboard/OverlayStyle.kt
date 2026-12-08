package xyz.beffa.frog.companion.keyboard

/**
 * How [KeyOverlay] draws the long-press panel and key previews around them, measured on Gboard
 * 15.1 (r03 captures, 1080 px wide at 480 dpi: 3 px per dp). Lengths are dp at Gboard's 360 dp
 * reference width, scaled like key glyphs ([KeyboardMetrics.glyph]). The panel's shape and pop-in
 * are [MoreKeysStyle]'s.
 */
object OverlayStyle {
    /**
     * Whether the keyboard is dimmed behind an open long-press panel: no. Gboard 15.1 leaves the keys
     * and the strip as they are (accent_e, accent_period, rec_accent_cursor in both themes); only the
     * pressed key's label fades ([PreviewTiming.labelAlpha]) and the panel casts its own shadow.
     */
    const val DIM_BEHIND = false

    /**
     * The panel's shadow, two layers like a Material elevation shadow: a tight key shadow just under
     * the edge and a soft ambient one well below it. Blur radius and drop in dp, alpha 0..255 of black,
     * fitted together over every pixel around Gboard's accent and punctuation panels in both themes
     * (light: 188 right under the bottom edge on the 238 strip, 221 at +18 px, back by +33 px; 210 just
     * beside the sides; dark: 25 under the edge on 30).
     */
    const val SHADOW_KEY_RADIUS_DP = 1.83f
    const val SHADOW_KEY_DY_DP = 0.7f
    const val SHADOW_KEY_ALPHA = 24
    const val SHADOW_AMBIENT_RADIUS_DP = 5.2f
    const val SHADOW_AMBIENT_DY_DP = 5.3f
    const val SHADOW_AMBIENT_ALPHA = 39

    /**
     * How far the shadow reaches beyond the panel on each side, in dp: the ambient layer's drop plus
     * three blur sigmas (the area a pop-in layer must cover).
     */
    fun shadowExtentDp(): Float = SHADOW_AMBIENT_DY_DP + 3f * blurSigma(SHADOW_AMBIENT_RADIUS_DP)

    /** The Gaussian sigma Android blurs a shadow layer of [radius] with (Skia's radius-to-sigma rule). */
    fun blurSigma(radius: Float): Float = if (radius > 0f) 0.57735f * radius + 0.5f else 0f

    /**
     * Panel glyphs sit this much higher than their cap-centred baseline (Gboard's accent glyphs end
     * 2 px and its punctuation 1 px above where the cap-centred rule puts them).
     */
    const val CHOICE_GLYPH_DY_DP = -0.5f

    /**
     * After a text choice is typed the panel stays this long, so the suggestion strip updates while it
     * is still on screen, as on Gboard (its "e" panel went 44 ms after the frame that showed the lift).
     * A shortcut choice (emoji, one-handed, settings) closes it at once.
     * The key under it is back at full strength at once. Nothing types or hit-tests meanwhile.
     */
    const val CLOSE_LINGER_MS = 40L

    /** No panel is closing. */
    const val NOT_CLOSING = -1L

    /** Whether a panel whose choice was typed at [closedAt] is still drawn at [now]. */
    fun isLingering(closedAt: Long, now: Long): Boolean =
        closedAt != NOT_CLOSING && now >= closedAt && now - closedAt < CLOSE_LINGER_MS

    /**
     * The glyph colour of panel cell [i] while [selected] is the selection, from [ink] (the panel ink)
     * and the theme's resolved [inks]. Gboard's roles of [KeyboardTheme]: the selection circle is the
     * Enter key's fill ([KeyboardTheme.enterKey], #B0C6FF in both themes) and the default cell draws its
     * glyph in the Enter key's ink ([KeyboardTheme.onEnterKey], #001945), on the circle and still once
     * the finger moves on; every other cell, the newly selected one included, uses the panel ink
     * ([KeyboardTheme.ink]). So after sliding from "3" to "é" the "3" stays visible in navy on the light
     * panel, and "é" is drawn in the panel ink on the circle. With nothing selected all cells use [ink].
     */
    fun cellInk(i: Int, selected: Int, ink: Int, inks: ChoiceInks): Int = when {
        !MoreKeysStyle.usesAccentInk(i, selected) -> if (i == selected) inks.selected else ink
        i == selected -> inks.onCircle
        else -> inks.leftBehind
    }

    /**
     * Below this WCAG contrast a panel glyph falls back to the other ink ([choiceInks]). 3:1 is WCAG's
     * floor for large text, which the enlarged panel glyphs are.
     */
    const val MIN_CHOICE_CONTRAST = 3f

    /**
     * A theme's selection inks: [onCircle] for the default cell on the circle, [leftBehind] for it once
     * another cell is selected (enlarged, without the circle, on the panel) and [selected] for any other
     * selected cell (on the circle).
     */
    class ChoiceInks(val onCircle: Int, val leftBehind: Int, val selected: Int)

    /**
     * Resolves [ChoiceInks] for a theme whose panel fill is [panel], panel ink [ink], selection circle
     * [circle] and circle ink [circleInk] (its Enter key's, which every palette keeps legible on it).
     * With [gboardScheme] (Clean and Dynamic Color: Gboard's own colour roles) Gboard's pairing is kept
     * exactly, also where Gboard's own dark panel leaves the navy "3" and the light "é" on the circle
     * faint (r03 rec_accent_cursor dark). Other palettes keep those roles only where they stay
     * legible, so a white Enter ink never goes white-on-white on a white panel (Default, Paper, Mist,
     * Cloud, My themes with a dark accent): the default cell left behind takes [circleInk] only when it
     * reads on [panel], and a selected cell keeps [ink] only when it reads on [circle]; otherwise each
     * takes whichever of the two inks reads better there.
     */
    fun choiceInks(panel: Int, ink: Int, circle: Int, circleInk: Int, gboardScheme: Boolean): ChoiceInks {
        if (gboardScheme) return ChoiceInks(onCircle = circleInk, leftBehind = circleInk, selected = ink)
        val leftBehind = if (contrast(circleInk, panel) >= MIN_CHOICE_CONTRAST) circleInk else legibleOn(panel, ink, circleInk)
        val selected = if (contrast(ink, circle) >= MIN_CHOICE_CONTRAST) ink else legibleOn(circle, circleInk, ink)
        return ChoiceInks(onCircle = circleInk, leftBehind = leftBehind, selected = selected)
    }

    /** Of [a] and [b], the one that reads better on [bg] ([a] on a tie). */
    private fun legibleOn(bg: Int, a: Int, b: Int): Int = if (contrast(a, bg) >= contrast(b, bg)) a else b

    /** WCAG 2 contrast ratio (1..21) of two opaque colours. */
    fun contrast(a: Int, b: Int): Float {
        val la = relativeLuminance(a)
        val lb = relativeLuminance(b)
        return ((maxOf(la, lb) + 0.05) / (minOf(la, lb) + 0.05)).toFloat()
    }

    /** WCAG 2 relative luminance of an opaque sRGB colour. */
    fun relativeLuminance(color: Int): Double {
        fun lin(c: Int): Double {
            val s = c / 255.0
            return if (s <= 0.04045) s / 12.92 else Math.pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin((color shr 16) and 0xFF) + 0.7152 * lin((color shr 8) and 0xFF) + 0.0722 * lin(color and 0xFF)
    }

    /**
     * The key preview bubble, fitted to Gboard's "q" (edge) and "g" (centre) bubbles (preview_q,
     * preview_g, r04, both themes): a [PREVIEW_DIAMETER_DP] circle centred [PREVIEW_RISE_DP] above
     * its key's centre (159.4 px at 1080 px wide: Gboard's top edge sat 0.8 px and its bottom edge
     * 0.3 px lower than Frog's at 160 px), moved sideways only to stay on screen ([previewCentreX]).
     * Its glyph is centred by its ink, as Gboard centres every key glyph ([previewGlyphDx]), with three
     * [PREVIEW_DOT_STEP_DP]-spaced dots [PREVIEW_DOT_DY_DP] below the centre when the key has
     * long-press choices.
     */
    const val PREVIEW_DIAMETER_DP = 54f
    const val PREVIEW_RISE_DP = 159.4f / 3f
    const val PREVIEW_DOT_STEP_DP = 11.5f / 3f
    const val PREVIEW_DOT_DY_DP = 59.25f / 3f

    /** The bubble's centre x for a key centred at [keyCenterX] in an overlay [width] wide: over the key, kept on screen. */
    fun previewCentreX(keyCenterX: Float, diameter: Float, width: Float): Float =
        keyCenterX.coerceIn(diameter / 2f, maxOf(diameter / 2f, width - diameter / 2f))

    /**
     * How far right of the bubble centre a one-glyph preview is drawn (centre-aligned) so its ink, not
     * its advance, is centred there: the key label's own ink offset [labelInkDx] (at the key's text
     * size) times the preview's [scale] of that size. Gboard's "r" sits 2.35 px left and its "q" 0.8 px
     * right of an advance-centred Frog glyph (rec_typing, preview_q, r04); this moves them 2.1 and 1.1.
     */
    fun previewGlyphDx(labelInkDx: Float, scale: Float): Float = labelInkDx * scale

    /**
     * Preview glyphs of lower-case letters with a descender and no long-press choices (no dots row: "g"
     * and "j" on QWERTY) are centred by their ink, this far below the bubble centre, so "g" fills the
     * band "h" does (Gboard preview_g, r03: both 62 px tall at rows 1689..1753 in a bubble centred at
     * 1722.5) instead of dropping 16 px under the shared baseline. Every other letter keeps the shared
     * baseline ("h" already matches Gboard on it); x-height letters are not ink-centred, as no capture
     * shows Gboard lifting them.
     */
    const val PREVIEW_INK_DY_DP = -0.5f

    /**
     * Ink reaching this fraction of the text size below the baseline is a descender (x-height letters
     * overshoot it by a pixel or two at most).
     */
    const val DESCENDER_MIN = 0.1f

    /**
     * Baseline below the bubble centre that puts a glyph whose ink spans [inkTop]..[inkBottom] (font
     * bounds relative to its baseline, top negative) with its middle [dy] below the bubble centre.
     */
    fun inkCentredBaseline(inkTop: Float, inkBottom: Float, dy: Float): Float = dy - (inkTop + inkBottom) / 2f

    /**
     * The baseline of a preview glyph that may be ink-centred: [baseline] (the shared rule), unless its
     * ink reaches below the baseline by [DESCENDER_MIN] of [textSize], then [inkCentredBaseline].
     */
    fun previewBaseline(baseline: Float, inkTop: Float, inkBottom: Float, textSize: Float, dy: Float): Float =
        if (inkBottom >= DESCENDER_MIN * textSize) inkCentredBaseline(inkTop, inkBottom, dy) else baseline
}
