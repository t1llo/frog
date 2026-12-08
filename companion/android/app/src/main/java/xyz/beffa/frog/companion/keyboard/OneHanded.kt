package xyz.beffa.frog.companion.keyboard

import kotlin.math.roundToInt

/** Gboard's one-handed mode: which side the narrowed keyboard hugs, or [OFF] for full width. */
enum class OneHandedSide(val id: String) {
    OFF("off"),
    LEFT("left"),
    RIGHT("right");

    /** The side the keyboard moves to from the rail's switch-side button. */
    val other: OneHandedSide get() = when (this) {
        LEFT -> RIGHT
        RIGHT -> LEFT
        OFF -> OFF
    }

    companion object {
        fun byId(id: String?): OneHandedSide = entries.firstOrNull { it.id == id } ?: OFF
    }
}

/**
 * Gboard's one-handed keyboard, measured at 360 dp (1080 x 2412 px): the whole keyboard, bar
 * included, shrinks and hugs one side, with a column of three round controls (expand, switch side,
 * resize) on the other. Pure so it is tested on the JVM.
 *
 * Measured with the keyboard on the right: keys 81.5 px wide at a 93.6 px pitch spanning x 138-1061,
 * rows 105 px tall at a 131 px pitch from y 1751, the bar 143 px tall from y 1608 (the full keyboard:
 * 121 px rows at 151.3 px from y 1671, a 156 px bar from y 1515). The controls are 90 px circles
 * centred 66 px from the screen edge.
 */
object OneHandedGeometry {
    /**
     * The keyboard is laid out for a window this much narrower ([KeyboardTheme.widthDpOverride]):
     * 330 of 360 dp gives Gboard's 143 px bar and key gaps.
     */
    const val LAYOUT_WIDTH_FRACTION = 330f / 360f

    /** Its key rows shrink by this much more: 105 px rows at a 131 px pitch instead of 121 / 151.3. */
    const val ROW_SCALE = 0.944f

    /** Share of the window width the keyboard (bar, keys and panels) takes: 948 of 1080 px. */
    const val KEYS_FRACTION = 948f / 1080f

    /** Gap between the keyboard and its screen edge (6 px at 1080 px): Gboard's keys stop 18 px short of it. */
    const val EDGE_FRACTION = 6f / 1080f

    /**
     * The bar's round buttons and their side anchors shrink by this much more than the layout width
     * gives: Gboard's are 96 px (102 at full width), the grid centred 64.5 px inside the keyboard.
     * Exposed as [KeyboardTheme.stripControlScale] for the bar to apply.
     */
    const val STRIP_CONTROL_SCALE = 96f / 102f

    /** The controls: 90 px circles centred 66 px from the screen edge at 1080 px. */
    const val BUTTON_DIAMETER_REF = 90f
    const val BUTTON_INSET_REF = 66f

    /** Centres of expand, switch side and resize as shares of the key area below the bar (517 px). */
    private val BUTTON_Y_FRACTIONS = floatArrayOf(69f / 517f, 248f / 517f, 427f / 517f)

    /** [screenWidthDp] narrowed for the one-handed layout. */
    fun layoutWidthDp(screenWidthDp: Int): Float = screenWidthDp * LAYOUT_WIDTH_FRACTION

    /**
     * The key area's side padding one-handed, for a layout narrowed to [narrowedWidthDp]: Gboard keeps
     * the full keyboard's (6 px at 1080 px), which with [halfGap] puts its keys at a 93.6 px pitch,
     * 81.5 px wide, centred on the keyboard (x 138-1062 on the right). Worked out from the full
     * window width, so it is the full keyboard's [KeyboardMetrics.sidePad] even where the width clamp
     * (320-440 dp) applies to only one of the two widths.
     */
    fun sidePad(density: Float, narrowedWidthDp: Float): Float =
        KeyboardGeometry.SIDE_PAD_DP * density *
            (narrowedWidthDp / LAYOUT_WIDTH_FRACTION).coerceIn(KeyboardGeometry.MIN_WIDTH_DP, KeyboardGeometry.MAX_WIDTH_DP) /
            KeyboardGeometry.REF_WIDTH_DP

    /**
     * Centre of the bar's content row below its top, from the narrowed layout's
     * [KeyboardTheme.stripRowCenter]: one-handed, Gboard's row drops like its round buttons
     * ([STRIP_CONTROL_SCALE], 61.5 of 143 px) rather than like the layout width (60 px).
     */
    fun barRowCenter(stripRowCenter: Float, oneHanded: Boolean): Float =
        if (oneHanded) stripRowCenter * STRIP_CONTROL_SCALE / LAYOUT_WIDTH_FRACTION else stripRowCenter

    /** Half the gap between keys one-handed, from the narrowed layout's [narrowedPx]: it shrinks like the rows (6.05 px). */
    fun halfGap(narrowedPx: Float): Float = narrowedPx * ROW_SCALE

    data class Spans(val keysLeft: Int, val keysWidth: Int, val railLeft: Int, val railWidth: Int) {
        val keysRight: Int get() = keysLeft + keysWidth
        val railRight: Int get() = railLeft + railWidth
    }

    /**
     * Splits [totalWidth] px into the keyboard, the control column and the thin gap at the
     * keyboard's screen edge. The column is never narrower than [minRailPx] (so its buttons stay
     * tappable) and the keyboard never narrower than half the width.
     */
    fun compute(
        totalWidth: Int,
        side: OneHandedSide,
        minRailPx: Int = 0,
        fraction: Float = KEYS_FRACTION,
        edgeFraction: Float = EDGE_FRACTION,
    ): Spans {
        val total = totalWidth.coerceAtLeast(0)
        if (side == OneHandedSide.OFF || total == 0) return Spans(0, total, total, 0)
        val edge = (total * edgeFraction.coerceIn(0f, 0.1f)).roundToInt()
        val wantedKeys = (total * fraction.coerceIn(0.5f, 1f)).roundToInt()
        val rail = (total - edge - wantedKeys).coerceAtLeast(minRailPx.coerceAtLeast(0)).coerceAtMost((total - edge) / 2)
        val keys = total - edge - rail
        return if (side == OneHandedSide.LEFT) {
            Spans(keysLeft = edge, keysWidth = keys, railLeft = edge + keys, railWidth = rail)
        } else {
            Spans(keysLeft = rail, keysWidth = keys, railLeft = 0, railWidth = rail)
        }
    }

    /** Where a touch at [x] in the gap at the keyboard's screen edge belongs: just inside the keyboard; NaN elsewhere. */
    fun edgeTouchX(x: Float, spans: Spans, side: OneHandedSide): Float = when (side) {
        OneHandedSide.RIGHT -> if (x >= spans.keysRight) spans.keysRight - 0.5f else Float.NaN
        OneHandedSide.LEFT -> if (x < spans.keysLeft) spans.keysLeft + 0.5f else Float.NaN
        OneHandedSide.OFF -> Float.NaN
    }

    /** [x], or just inside the keyboard when it falls in the gap at the keyboard's screen edge. */
    fun clampIntoKeyboard(x: Float, spans: Spans, side: OneHandedSide): Float =
        edgeTouchX(x, spans, side).let { if (it.isNaN()) x else it }

    /**
     * Top of the key area, given its view's top [viewTop] and top margin [topMargin] inside the
     * keyboard column: a panel lifting itself over the bar with a negative margin does not move it.
     */
    fun keyAreaTop(viewTop: Int, topMargin: Int): Float = (viewTop - topMargin).coerceAtLeast(0).toFloat()

    /** Centre x of the controls inside a rail [railWidth] px wide, [unit] px per reference px. */
    fun buttonCenterX(railWidth: Int, side: OneHandedSide, unit: Float): Float {
        // Kept whole inside a narrow column (the frame never makes it narrower than a circle).
        val inset = (BUTTON_INSET_REF * unit).coerceAtMost(railWidth - BUTTON_DIAMETER_REF * unit / 2f)
        // The column is on the left when the keyboard is on the right, and the other way round.
        return if (side == OneHandedSide.LEFT) railWidth - inset else inset
    }

    /** Centre y of control [i] (0 expand, 1 switch side, 2 resize) for a key area from [keysTop] to [keysBottom]. */
    fun buttonCenterY(i: Int, keysTop: Float, keysBottom: Float): Float =
        keysTop + (keysBottom - keysTop) * BUTTON_Y_FRACTIONS[i]

    /** The control a touch at [y] picks: the nearest centre, within half the spacing; -1 for none. */
    fun buttonAt(y: Float, keysTop: Float, keysBottom: Float): Int {
        val half = (keysBottom - keysTop) * (BUTTON_Y_FRACTIONS[1] - BUTTON_Y_FRACTIONS[0]) / 2f
        var best = -1
        var bestD = half
        for (i in BUTTON_Y_FRACTIONS.indices) {
            val d = kotlin.math.abs(y - buttonCenterY(i, keysTop, keysBottom))
            if (d < bestD) {
                best = i
                bestD = d
            }
        }
        return best
    }

    /**
     * Reference px (Gboard's 1080 px at 360 dp) to px for the control column, which keeps the
     * full keyboard's scale: by the screen width, within the keyboard's 320..440 dp range.
     */
    fun referenceUnit(density: Float, screenWidthDp: Int): Float =
        density / 3f * screenWidthDp.toFloat().coerceIn(KeyboardGeometry.MIN_WIDTH_DP, KeyboardGeometry.MAX_WIDTH_DP) /
            KeyboardGeometry.REF_WIDTH_DP
}

/** Gboard's Resize mode: dragging the top handle scales the key rows' height, persisted. */
object KeyboardResize {
    const val MIN_SCALE = 0.8f
    const val MAX_SCALE = 1.3f
    const val DEFAULT_SCALE = 1f
    /** Within this distance of the default the drag snaps to it, so "back to normal" is easy. */
    const val SNAP = 0.03f

    fun clamp(scale: Float): Float = if (scale.isNaN()) DEFAULT_SCALE else scale.coerceIn(MIN_SCALE, MAX_SCALE)

    /**
     * The scale after dragging the top handle up by [dragUpPx] (negative = down), starting from a key
     * area [startHeightPx] tall at [startScale].
     */
    fun scaleForDrag(startScale: Float, startHeightPx: Int, dragUpPx: Float): Float {
        if (startHeightPx <= 0) return clamp(startScale)
        val scaled = clamp(startScale * (startHeightPx + dragUpPx) / startHeightPx)
        return if (kotlin.math.abs(scaled - DEFAULT_SCALE) < SNAP) DEFAULT_SCALE else scaled
    }

    /** Height in px of a key area that is [heightAtScale1] tall at scale 1, shown at [scale]. */
    fun heightFor(heightAtScale1: Int, scale: Float): Int = (heightAtScale1 * clamp(scale)).roundToInt()
}
