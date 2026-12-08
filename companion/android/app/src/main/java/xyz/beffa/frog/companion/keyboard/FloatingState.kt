package xyz.beffa.frog.companion.keyboard

import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Gboard's floating keyboard: the whole keyboard (bar, keys and panels) detached from the bottom
 * edge as a card that can be dragged anywhere on screen by its handle and narrowed from Resize.
 * Pure (no Android types) so placement, dragging, docking and persistence are tested on the JVM.
 *
 * Positions are px in the input window, which spans the screen while floating. [x] is the card's
 * left edge and [y] its bottom edge, both [UNSET] until the card is first placed: it then sits
 * centred a little above where the docked keyboard was. Anchoring the bottom keeps the handle under
 * the finger when a panel makes the card taller; it grows upward, as the docked keyboard does.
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
     * centred with its bottom [defaultLift] px above [usableBottom]. [x] and [y] stay as they are, so
     * a card pushed down by a taller panel goes back up when the panel closes.
     */
    fun place(rootWidth: Int, usableBottom: Int, cardWidth: Int, cardHeight: Int, defaultLift: Int) {
        val left = if (x.isNaN()) (rootWidth - cardWidth) / 2f else x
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

    /** Sets the width to [fraction] of a [rootWidth] px window, keeping the card's centre in place. */
    fun resize(fraction: Float, rootWidth: Int) {
        val before = cardWidth(rootWidth)
        widthFraction = fraction
        if (!x.isNaN()) x += (before - cardWidth(rootWidth)) / 2f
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

        /** Gboard's floating keyboard starts at about four fifths of the screen width. */
        const val DEFAULT_WIDTH = 0.8f
        const val MIN_WIDTH = 0.6f
        const val MAX_WIDTH = 1f

        /** Dropping the card with its bottom this close to the bottom edge docks the keyboard. */
        const val DOCK_THRESHOLD_DP = 24f
        /** A new card floats this share of the window height above the bottom edge. */
        const val DEFAULT_LIFT_FRACTION = 0.12f

        /** The card's look: rounded on all four corners, with a handle band under the keys. */
        const val CORNER_DP = 18f
        const val HANDLE_BAND_DP = 24f
        const val HANDLE_WIDTH_DP = 40f
        const val HANDLE_HEIGHT_DP = 4f
        const val ELEVATION_DP = 6f

        fun clampWidth(fraction: Float): Float = if (fraction.isNaN()) DEFAULT_WIDTH else fraction.coerceIn(MIN_WIDTH, MAX_WIDTH)

        /**
         * Width fraction after dragging one side edge [outwardPx] away from the card's centre in a
         * [rootWidth] px window; the other edge mirrors it, so the width changes by twice the drag.
         */
        fun widthForDrag(startFraction: Float, outwardPx: Float, rootWidth: Int): Float =
            if (rootWidth <= 0) clampWidth(startFraction) else clampWidth(startFraction + 2f * outwardPx / rootWidth)

        /** How far above the usable bottom a never-placed card sits: clear of the docking zone. */
        fun defaultLift(rootHeight: Int, dockThresholdPx: Int): Int =
            max((rootHeight * DEFAULT_LIFT_FRACTION).roundToInt(), dockThresholdPx * 3)

        private fun clampLeft(left: Float, rootWidth: Int, cardWidth: Int): Float =
            left.coerceIn(0f, max(0, rootWidth - cardWidth).toFloat())

        /** The top stays on screen first; within that, the bottom stays above [usableBottom]. */
        private fun clampBottom(bottom: Float, usableBottom: Int, cardHeight: Int): Float =
            bottom.coerceIn(cardHeight.toFloat(), max(usableBottom, cardHeight).toFloat())
    }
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
