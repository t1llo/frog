package xyz.beffa.frog.companion.keyboard

/**
 * How [KeyOverlay] draws the long-press panel and key previews around them, measured on Gboard
 * 15.1 (r03 captures, 1080 px wide at 480 dpi: 3 px per dp). Lengths are dp at Gboard's 360 dp
 * reference width, scaled like key glyphs ([KeyboardMetrics.glyph]). The panel's shape and pop-in
 * are [MoreKeysStyle]'s.
 */
object OverlayStyle {
    /**
     * Whether the keyboard is dimmed behind an open long-press panel. Gboard 15.1 does not dim it
     * (only the pressed key's label fades), but the rating criteria (popups 8) still ask for "keyboard
     * dimmed behind it"; this turns off once that criterion is amended.
     */
    const val DIM_BEHIND = true

    /** The dim: the keyboard background at this alpha (0..255) over keys and strip. */
    const val SCRIM_ALPHA = 153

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
     * After a choice is typed the panel stays this long, so the suggestion strip updates while it is
     * still on screen, as on Gboard (its "e" panel went 44 ms after the frame that showed the lift).
     * The key under it is back at full strength at once. Nothing types or hit-tests meanwhile.
     */
    const val CLOSE_LINGER_MS = 40L

    /** No panel is closing. */
    const val NOT_CLOSING = -1L

    /** Whether a panel whose choice was typed at [closedAt] is still drawn at [now]. */
    fun isLingering(closedAt: Long, now: Long): Boolean =
        closedAt != NOT_CLOSING && now >= closedAt && now - closedAt < CLOSE_LINGER_MS

    /**
     * The colours of a panel cell [i] while [selected] is the selection, as roles of [KeyboardTheme]:
     * the selection circle is the Enter key's fill ([KeyboardTheme.enterKey], Gboard's #B0C6FF in both
     * themes) and the default cell draws its glyph in the Enter key's ink ([KeyboardTheme.onEnterKey],
     * #001945), selected or not, while some cell is selected; every other cell, the newly selected one
     * included, uses the panel ink ([KeyboardTheme.ink]). So after sliding from "3" to "é" the "3"
     * stays visible in navy on the light panel, and "é" is drawn in the panel ink on the circle.
     */
    fun cellInk(i: Int, selected: Int, ink: Int, selectionInk: Int): Int =
        if (MoreKeysStyle.usesAccentInk(i, selected)) selectionInk else ink

    /**
     * Preview glyphs of letter keys without long-press choices (no dots row) are centred by their ink,
     * this far below the bubble centre, so "g" and "h" fill the same band (Gboard: both 62 px tall at
     * rows 1689..1753 in a bubble centred at 1722.5). Keys with dots keep the shared baseline rule.
     */
    const val PREVIEW_INK_DY_DP = -0.5f

    /**
     * Baseline below the bubble centre that puts a glyph whose ink spans [inkTop]..[inkBottom] (font
     * bounds relative to its baseline, top negative) with its middle [dy] below the bubble centre.
     */
    fun inkCentredBaseline(inkTop: Float, inkBottom: Float, dy: Float): Float = dy - (inkTop + inkBottom) / 2f
}
