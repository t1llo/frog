package xyz.beffa.frog.companion.keyboard

import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Gboard's floating keyboard: the whole keyboard (bar, keys and panels) detached from the bottom
 * edge as a card that can be dragged anywhere on screen by its handle and narrowed from Resize.
 * Pure (no Android types) so placement, dragging, docking and persistence are tested on the JVM.
 *
 * Positions are px in the input window, which spans the screen while floating. [x] is the card's
 * left edge and [y] its bottom edge, both [UNSET] until the card is first placed: it then sits flush
 * with the right edge, [DEFAULT_LIFT_DP] above the navigation bar, as Gboard's does. Anchoring the
 * bottom keeps the handle under the finger when a panel makes the card taller; it grows upward, as
 * the docked keyboard does.
 */
class FloatingState(
    var enabled: Boolean = false,
    var x: Float = UNSET,
    var y: Float = UNSET,
    widthFraction: Float = DEFAULT_WIDTH,
) {
    /** Card width as a fraction of the window width, [MIN_WIDTH]..[MAX_WIDTH]. */
    var widthFraction: Float = clampWidth(widthFraction)
        set(value) { field = clampWidth(value) }

    /** The card's left edge where [place] put it, px. */
    var placedLeft = 0
        private set

    /** The card's top edge where [place] put it, px. */
    var placedTop = 0
        private set

    /** Card width in a window [rootWidth] px wide. */
    fun cardWidth(rootWidth: Int): Int = (rootWidth * widthFraction).roundToInt().coerceIn(0, max(0, rootWidth))

    /**
     * Places a [cardWidth] x [cardHeight] card in a window [rootWidth] px wide whose usable area ends
     * at [usableBottom] (above the navigation bar), fully on screen. A card that was never placed is
     * flush with the right edge, its bottom [defaultLift] px above [usableBottom]. [x] and [y] stay as
     * they are, so a card pushed down by a taller panel goes back up when the panel closes.
     */
    fun place(rootWidth: Int, usableBottom: Int, cardWidth: Int, cardHeight: Int, defaultLift: Int) {
        val left = if (x.isNaN()) (rootWidth - cardWidth).toFloat() else x
        val bottom = if (y.isNaN()) (usableBottom - defaultLift).toFloat() else y
        placedLeft = clampLeft(left, rootWidth, cardWidth).roundToInt()
        placedTop = clampBottom(bottom, usableBottom, cardHeight).roundToInt() - cardHeight
    }

    /** Moves the card's left edge to [left] and its bottom edge to [bottom], kept fully on screen. */
    fun moveTo(left: Float, bottom: Float, rootWidth: Int, usableBottom: Int, cardWidth: Int, cardHeight: Int) {
        x = clampLeft(left, rootWidth, cardWidth)
        y = clampBottom(bottom, usableBottom, cardHeight)
    }

    /**
     * Gboard docks a floating keyboard that is dropped against the bottom edge: true when the card's
     * bottom is within [thresholdPx] of [usableBottom].
     */
    fun shouldDock(usableBottom: Int, thresholdPx: Int): Boolean =
        enabled && !y.isNaN() && usableBottom - y <= thresholdPx

    /**
     * Sets the width to [fraction] of a [rootWidth] px window, keeping the card's centre in place; a
     * card never placed stays flush with the right edge.
     */
    fun resize(fraction: Float, rootWidth: Int) {
        val before = cardWidth(rootWidth)
        widthFraction = fraction
        if (!x.isNaN()) x += (before - cardWidth(rootWidth)) / 2f
    }

    /**
     * Back to a new card (Resize's Reset): Gboard's width, flush with the right edge at the default lift
     * the next time [place] runs, wherever it had been dragged.
     */
    fun resetPlacement() {
        x = UNSET
        y = UNSET
        widthFraction = DEFAULT_WIDTH
    }

    /** Position and width for one orientation, as "x,y,width" (x and y empty while unset). */
    fun encodePlacement(): String = "${num(x)},${num(y)},$widthFraction"

    /** Restores what [encodePlacement] wrote; anything unreadable falls back to the defaults. */
    fun decodePlacement(raw: String?) {
        val parts = raw?.split(',').orEmpty()
        x = parts.getOrNull(0)?.toFloatOrNull()?.takeIf { it.isFinite() } ?: UNSET
        y = parts.getOrNull(1)?.toFloatOrNull()?.takeIf { it.isFinite() } ?: UNSET
        widthFraction = parts.getOrNull(2)?.toFloatOrNull()?.takeIf { it.isFinite() } ?: DEFAULT_WIDTH
    }

    private fun num(v: Float) = if (v.isNaN()) "" else v.toString()

    companion object {
        val UNSET = Float.NaN

        /** Gboard's floating card is 743 of 1080 px wide ([FloatingGeometry.WIDTH_FRACTION]). */
        const val DEFAULT_WIDTH = FloatingGeometry.WIDTH_FRACTION
        const val MIN_WIDTH = 0.6f
        const val MAX_WIDTH = 1f

        /** Dropping the card with its bottom this close to the bottom edge docks the keyboard. */
        const val DOCK_THRESHOLD_DP = 24f
        /**
         * A new card's bottom sits this far above the usable bottom: Gboard's card ends at y 2148 of
         * 2412 px, 120 px over the 144 px navigation band, clear of the docking zone.
         */
        const val DEFAULT_LIFT_DP = 40f

        /**
         * The card's look: rounded on all four corners (Gboard's fit a 60 px radius at 1080 px), on a
         * shadow reaching about 15 px out to the side and 28 px below the card, which is what Android
         * draws for about 3 dp of elevation there (6 dp drew 33 and 54 px).
         */
        const val CORNER_DP = 20f
        const val ELEVATION_DP = 3f

        fun clampWidth(fraction: Float): Float = if (fraction.isNaN()) DEFAULT_WIDTH else fraction.coerceIn(MIN_WIDTH, MAX_WIDTH)

        /**
         * Width fraction after dragging one side edge [outwardPx] away from the card's centre in a
         * [rootWidth] px window; the other edge mirrors it, so the width changes by twice the drag.
         */
        fun widthForDrag(startFraction: Float, outwardPx: Float, rootWidth: Int): Float =
            if (rootWidth <= 0) clampWidth(startFraction) else clampWidth(startFraction + 2f * outwardPx / rootWidth)

        /** How far above the usable bottom a never-placed card sits, px at [density]: clear of the docking zone. */
        fun defaultLift(density: Float): Int = (max(DEFAULT_LIFT_DP, DOCK_THRESHOLD_DP + 1f) * density).roundToInt()

        private fun clampLeft(left: Float, rootWidth: Int, cardWidth: Int): Float =
            left.coerceIn(0f, max(0, rootWidth - cardWidth).toFloat())

        /** The top stays on screen first; within that, the bottom stays above [usableBottom]. */
        private fun clampBottom(bottom: Float, usableBottom: Int, cardHeight: Int): Float =
            bottom.coerceIn(cardHeight.toFloat(), max(usableBottom, cardHeight).toFloat())
    }
}

/**
 * A key area laid out unlike the docked keyboard's, as on Gboard's floating card ([FloatingGeometry]):
 * [sidePad] and [halfGap] in px, the gap between rows [rowGapFactor] times the docked one at the same
 * row scale, and a bottom row as tall as the others unless [bottomRowExtra].
 */
class KeyAreaSpec(val sidePad: Float, val halfGap: Float, val rowGapFactor: Float, val bottomRowExtra: Boolean)

/**
 * Gboard's floating card, measured at 1080 x 2412 px, 480 dpi (panel_floating): reference px at 1080 px
 * ([unit] turns them into px on any screen, like the docked keyboard's 360 dp reference).
 *
 * The card is 743 px wide, flush right, from y 1446 to 2148. Its bar's row is centred 74.5 px below the
 * top, with 80 px round buttons centred 66.5 / 67.5 px in from the sides; key rows start 141 px below
 * the top, 88 px tall at a 110.67 px pitch (none taller at the bottom); keys are 60 px wide at a 71.44
 * px pitch, the outer ones 20 px in from the card's sides. Under the keys a band holds the hide chevron
 * (36 x 22 px, centred 101.5 px from the left and 73.5 px above the bottom) and the 216 x 12 px drag
 * handle (centred, 72.5 px above the bottom). Labels are smaller than docked: letters 0.71, ?123 0.75,
 * icons 0.60; Frog draws them all at one scale, [LABEL_SCALE].
 */
object FloatingGeometry {
    const val WIDTH_FRACTION = 743f / 1080f

    /** Card edge to the bar and the key area (bar and keys share it, so panels line up with both). */
    const val INSET_REF = 13f

    /** The key area's own side padding and half the gap between keys: q from x 357, p to 1059. */
    const val SIDE_PAD_REF = 1.28f
    const val HALF_GAP_REF = 5.72f

    /** Key faces and the row pitch. */
    const val KEY_FACE_REF = 88.15f
    const val ROW_PITCH_REF = 332f / 3f

    /** Key corners: 9 px (18 docked). */
    const val KEY_RADIUS_REF = 9f

    /** The bar: from the card top to the first key row, and to the centre of its row. */
    const val BAR_HEIGHT_REF = 141f
    const val BAR_ROW_CENTER_REF = 74.5f

    /** The bar's round buttons: 80 px circles instead of 102 ([KeyboardTheme.stripControlScale]). */
    const val BAR_CONTROL_SCALE = 80f / 102f

    /** One scale for every key label and glyph against the docked keyboard's. */
    const val LABEL_SCALE = 0.7f

    /** From the keys' bottom padding to the card bottom: the band with the chevron and the handle. */
    const val BAND_REF = 128f
    const val HANDLE_WIDTH_REF = 216f
    const val HANDLE_HEIGHT_REF = 12f
    const val HANDLE_ABOVE_BOTTOM_REF = 72.5f
    const val CHEVRON_X_REF = 101.5f
    const val CHEVRON_ABOVE_BOTTOM_REF = 73.5f

    /**
     * The handle's colour: the keys' ink this far over the card (#A6A5AA on #EEEDF4 light, #8F8F92 on
     * #1E1F25 dark).
     */
    const val HANDLE_INK_LIGHT = 0.345f
    const val HANDLE_INK_DARK = 0.575f

    /** Reference px (Gboard's 1080 px at 360 dp) to px on a screen [screenWidthDp] wide. */
    fun unit(density: Float, screenWidthDp: Float): Float =
        density / 3f * screenWidthDp.coerceIn(KeyboardGeometry.MIN_WIDTH_DP, KeyboardGeometry.MAX_WIDTH_DP) / KeyboardGeometry.REF_WIDTH_DP

    /**
     * The card's key metrics on a [screenWidthDp] x [screenHeightDp] screen. Everything is drawn at
     * [LABEL_SCALE] of its docked size (a smaller density; the height is scaled back so the window cap
     * stays in px), the rows reach 88 px faces at a 110.67 px pitch, [heightFactor] (preset and Resize)
     * on top, and the keys take the card's side padding and gaps.
     */
    fun metrics(density: Float, screenWidthDp: Float, screenHeightDp: Float, heightFactor: Float = 1f): KeyboardMetrics {
        val u = unit(density, screenWidthDp)
        val d = density * LABEL_SCALE
        // Row px per dp at a row factor of 1, before the preset and Resize.
        val rowDp = d * screenWidthDp.coerceIn(KeyboardGeometry.MIN_WIDTH_DP, KeyboardGeometry.MAX_WIDTH_DP) / KeyboardGeometry.REF_WIDTH_DP
        val rowFactor = KEY_FACE_REF * u / (KeyboardGeometry.KEY_FACE_DP * rowDp)
        val gapFactor = (ROW_PITCH_REF - KEY_FACE_REF) * u / (KeyboardGeometry.KEY_GAP_DP * rowDp * rowFactor)
        return KeyboardMetrics(
            density = d,
            widthDp = screenWidthDp,
            heightDp = screenHeightDp / LABEL_SCALE,
            heightFactor = heightFactor * rowFactor,
            keyArea = KeyAreaSpec(SIDE_PAD_REF * u, HALF_GAP_REF * u, gapFactor, bottomRowExtra = false),
            // The scaled height only moves the window cap; landscape is the real screen's.
            landscape = screenWidthDp > screenHeightDp,
        )
    }

    /** Width of the key area (and the bar) in a card [cardWidth] px wide. */
    fun contentWidth(cardWidth: Int, unit: Float): Int = (cardWidth - 2 * inset(unit)).coerceAtLeast(0)

    /** The bar's and keys' inset from the card's sides, px. */
    fun inset(unit: Float): Int = (INSET_REF * unit).roundToInt()

    /** The band under the keys, px. */
    fun band(unit: Float): Int = (BAND_REF * unit).roundToInt()

    /** The handle's ink share over the card's background. */
    fun handleInk(dark: Boolean): Float = if (dark) HANDLE_INK_DARK else HANDLE_INK_LIGHT

    /** Key corner radius for rows at [rowFactor] of their natural height (Resize, preset). */
    fun keyRadius(unit: Float, rowFactor: Float): Float = KEY_RADIUS_REF * unit * min(1f, rowFactor)
}

/**
 * One-handed and floating exclude each other, as in Gboard: turning either on turns the other off.
 */
data class KeyboardMode(val floating: Boolean, val oneHanded: OneHandedSide) {
    fun withFloating(on: Boolean): KeyboardMode = KeyboardMode(on, if (on) OneHandedSide.OFF else oneHanded)

    fun withOneHanded(side: OneHandedSide): KeyboardMode = KeyboardMode(floating && side == OneHandedSide.OFF, side)
}

/**
 * The insets the service reports while floating. The app keeps its whole window (content and
 * visible insets at the window's bottom, so it is neither resized nor panned) and only the card,
 * plus any popup reaching outside it, takes touches; everything else goes to the app. Filled in
 * place on every layout pass, so it allocates nothing.
 */
class FloatingInsets(private val maxBoxes: Int = 4) {
    var contentTop = 0
        private set
    var visibleTop = 0
        private set

    /** Number of touchable boxes; read them with [left], [top], [right] and [bottom]. */
    var count = 0
        private set

    private val boxes = IntArray(maxBoxes * 4)

    /** Starts over for a window whose bottom edge is at [windowBottom] px. */
    fun reset(windowBottom: Int) {
        contentTop = windowBottom
        visibleTop = windowBottom
        count = 0
    }

    /** Makes a box touchable; empty boxes and boxes inside one already added are skipped. */
    fun addTouchable(left: Int, top: Int, right: Int, bottom: Int) {
        if (right <= left || bottom <= top || count == maxBoxes) return
        for (i in 0 until count) {
            if (left >= left(i) && top >= top(i) && right <= right(i) && bottom <= bottom(i)) return
        }
        val o = count * 4
        boxes[o] = left
        boxes[o + 1] = top
        boxes[o + 2] = right
        boxes[o + 3] = bottom
        count++
    }

    fun left(i: Int) = boxes[i * 4]
    fun top(i: Int) = boxes[i * 4 + 1]
    fun right(i: Int) = boxes[i * 4 + 2]
    fun bottom(i: Int) = boxes[i * 4 + 3]
}

/**
 * How the IME window paints the navigation bar. Docked, the bar continues the keyboard (its
 * background, icons for its theme). Floating, the window spans the screen and its bar sits over
 * the app, so it is transparent, as Gboard leaves the app's own bar showing; the icons then follow
 * the system's dark mode, which the app below most likely follows too.
 */
data class NavBarLook(val color: Int, val lightIcons: Boolean) {
    companion object {
        const val TRANSPARENT = 0

        fun of(floating: Boolean, keyboardBackground: Int, keyboardDark: Boolean, systemDark: Boolean): NavBarLook =
            if (floating) NavBarLook(TRANSPARENT, !systemDark) else NavBarLook(keyboardBackground, !keyboardDark)
    }
}
