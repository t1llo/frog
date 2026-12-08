package xyz.beffa.frog.companion.keyboard

import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Geometry of the emoji panel, measured on Gboard's captures (1080 px wide, 360 dp at density 3) and
 * kept in plain Kotlin so it can be unit-tested. Horizontal positions are given in dp at Gboard's
 * 360 dp reference and scale with the screen width ([KeyboardMetrics.scale]); sizes stay in dp.
 */
object EmojiPanelLayout {

    // Height -----------------------------------------------------------------------------------------

    /**
     * Gboard's emoji panel reaches this far above the typing keyboard's top edge (372 px at 1080 px:
     * header at y 1143 against a keyboard top of 1515), so the grid shows about 5.5 rows, not 3.
     */
    const val EXTRA_HEIGHT_DP = 124f

    /** The grown panel (strip + keys + extra) never takes more than this share of the window. */
    const val MAX_WINDOW_FRACTION = 0.6f

    /**
     * Pixels the emoji panel adds on top of the strip and keys ([basePx]). It follows the key rows'
     * scale ([rowScale]: width, height preset, resize and the short-window cap), so a resized keyboard
     * keeps Gboard's proportion. Landscape and short windows get only what fits under
     * [MAX_WINDOW_FRACTION] of [windowPx] (none in landscape, where the keyboard is already capped).
     */
    fun extraHeight(density: Float, rowScale: Float, basePx: Int, windowPx: Float, landscape: Boolean): Int {
        if (landscape) return 0
        val want = (EXTRA_HEIGHT_DP * density * rowScale).roundToInt()
        if (windowPx <= 0f) return want
        // Float to Int saturates, so an unknown (huge) window leaves [want] as it is.
        val room = (windowPx * MAX_WINDOW_FRACTION).toInt() - basePx
        return want.coerceAtMost(room).coerceAtLeast(0)
    }

    // Header: ← Emoji [Search] tabs ------------------------------------------------------------------

    const val BACK_CX_DP = 80.5f / 3f
    /** Drawing x of the title ("Emoji" glyphs start 1.7 dp further right, at 167 px). */
    const val TITLE_X_DP = 54f
    const val PILL_LEFT_DP = 376f / 3f
    const val PILL_WIDTH_DP = 110f
    /** First category tab's centre (786.5 px); the fourth (1092.5 px) peeks past a 360 dp edge. */
    const val FIRST_TAB_CX_DP = 786.5f / 3f
    const val TAB_PITCH_DP = 34f
    /** Smallest gap between a long (translated or large-font) title and the Search pill. */
    const val MIN_TITLE_GAP_DP = 12f

    class Header(
        val backCx: Float,
        val titleX: Float,
        val pillLeft: Float,
        val pillRight: Float,
        val tabsLeft: Float,
        val tabPitch: Float,
    ) {
        fun tabCenter(i: Int) = tabsLeft + tabPitch * (i + 0.5f)
        fun widthFor(tabs: Int, endPad: Float) = tabsLeft + tabPitch * tabs + endPad
    }

    /** Header positions in px for a title [titleWidth] px wide; a wider title pushes pill and tabs right. */
    fun header(density: Float, scale: Float, titleWidth: Float): Header {
        val s = density * scale
        val titleX = TITLE_X_DP * s
        val pillLeft = max(PILL_LEFT_DP * s, titleX + titleWidth + MIN_TITLE_GAP_DP * density)
        val shift = pillLeft - PILL_LEFT_DP * s
        val pitch = TAB_PITCH_DP * s
        return Header(
            backCx = BACK_CX_DP * s,
            titleX = titleX,
            pillLeft = pillLeft,
            pillRight = pillLeft + PILL_WIDTH_DP * s,
            tabsLeft = FIRST_TAB_CX_DP * s + shift - pitch / 2f,
            tabPitch = pitch,
        )
    }

    // Bottom bar: ABC · search · emoji · :-) · delete --------------------------------------------------

    const val ABC_CX_DP = 74.5f / 3f
    /** Delete's centre from the right edge (1001.5 px). */
    const val DELETE_CX_FROM_RIGHT_DP = 78.5f / 3f
    /** Selected tab: Gboard's filled accent stadium, 115 x 108 px, fully rounded. */
    const val SELECTION_WIDTH_DP = 115f / 3f
    const val SELECTION_HEIGHT_DP = 36f

    const val BAR_ABC = 0
    const val BAR_SEARCH = 1
    const val BAR_EMOJI = 2
    const val BAR_EMOTICON = 3
    const val BAR_DELETE = 4
    const val BAR_ITEMS = 5

    /**
     * Centres of the bar's five items: ABC and delete where Gboard puts its first and last, the
     * three in between evenly spaced, so the bar reads balanced without Gboard's sticker and GIF tabs.
     */
    fun barCenters(width: Float, density: Float, scale: Float): FloatArray {
        val s = density * scale
        val first = ABC_CX_DP * s
        val last = width - DELETE_CX_FROM_RIGHT_DP * s
        val step = (last - first) / (BAR_ITEMS - 1)
        return FloatArray(BAR_ITEMS) { first + it * step }
    }

    /** Index of the bar item under [x]: each item owns the span up to halfway to its neighbours. */
    fun barItemAt(x: Float, centers: FloatArray): Int {
        for (i in 0 until centers.size - 1) if (x < (centers[i] + centers[i + 1]) / 2f) return i
        return centers.size - 1
    }

    // Opening tab --------------------------------------------------------------------------------------

    const val TAB_RECENT = 0
    const val TAB_SMILEYS = 1

    /** Where the panel opens: the header [tab] to highlight and the grid [section] to scroll to (-1: none). */
    class Opening(val tab: Int, val section: Int)

    /**
     * Gboard opens on Recently used when there is something in it, else on the first category
     * (Smileys). [sectionTabs] and [sectionSizes] describe the grid's sections in order; a section
     * with nothing in it is never opened on. An empty grid (catalog still loading) highlights Smileys.
     */
    fun opening(sectionTabs: IntArray, sectionSizes: IntArray): Opening {
        val n = minOf(sectionTabs.size, sectionSizes.size)
        for (i in 0 until n) if (sectionTabs[i] == TAB_RECENT && sectionSizes[i] > 0) return Opening(TAB_RECENT, i)
        for (i in 0 until n) if (sectionTabs[i] != TAB_RECENT && sectionSizes[i] > 0) return Opening(sectionTabs[i], i)
        return Opening(TAB_SMILEYS, -1)
    }
}
