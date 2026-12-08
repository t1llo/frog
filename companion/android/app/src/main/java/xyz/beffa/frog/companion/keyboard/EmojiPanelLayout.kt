package xyz.beffa.frog.companion.keyboard

import kotlin.math.floor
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
    /** A tab's circle (pressed or selected). */
    const val TAB_RADIUS_DP = 17f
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

    /**
     * Whether a tab circle centred at [cx] with [radius] shows whole in a header scrolled to [scrollX]
     * and [width] wide. Gboard leaves the row where it is while the selected tab does.
     */
    fun tabInView(cx: Float, radius: Float, scrollX: Float, width: Float): Boolean =
        cx - radius >= scrollX && cx + radius <= scrollX + width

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

    // Grid ---------------------------------------------------------------------------------------------

    /** Header 44 dp, then the grid, then the bar: 134 px at 1080, so the grid ends at y 2133 like Gboard's. */
    const val BAR_HEIGHT_DP = 134f / 3f
    /** A section's label band: 77 px, so labels and rows land where Gboard's do (rows 45 dp below it). */
    const val SECTION_HEIGHT_DP = 77f / 3f
    /**
     * Gboard's rows are a whole 135 px apart at density 3, not 135.67: on emoji__gboard the plain faces'
     * ink tops sit at y 1373, 1508, 1643, 1778, 1913 and 2048 (21 px under each row's top). The odd row
     * that looks 1-3 px off (rolling on the floor, the tongue faces, melting face, hearts) is that
     * glyph's own drawing in Gboard's bundled emoji font, not the row.
     */
    const val ROW_HEIGHT_DP = 45f
    /**
     * Section label: cap tops 25 px below the section top. "SMILEYS AND EMOTIONS" spans x 37-529
     * (493 px) on Gboard; at 0.102 em of tracking Frog's ran 38-540 (503 px). 20 letters put 19
     * tracking steps between the first and last glyph, so 10 px less is 10 / 19 / 36 px = 0.0146 em
     * less; the start moves left by 1 px, half of it from the smaller half-step before the first glyph.
     */
    const val LABEL_X_DP = 36.17f / 3f
    const val LABEL_BASELINE_DP = 17.17f
    const val LABEL_TRACKING_EM = 0.0874f
    /** Emoji sit 1 px lower than their row's centre by font metrics, as Gboard's do (21 px under a 135 px row's top). */
    const val EMOJI_DROP_DP = 1f / 3f

    /** Top of row [row] of a section whose label band starts at [sectionTop] (px). */
    fun rowTop(sectionTop: Float, row: Int, density: Float): Float =
        sectionTop + (SECTION_HEIGHT_DP + row * ROW_HEIGHT_DP) * density

    /**
     * The corner mark of an emoji with skin tones or genders: a right triangle with 12.5 px legs at
     * density 3, its right edge 56.4 px right of the cell's centre and its bottom 66.25 px under the
     * row's centre (1.25 px above the row's bottom), in Material's outline tone. Measured on
     * skin_tone__gboard: edges at x 129.75 / 246.75 / 362.75 for the first three columns and y 1485.75
     * for the row from 1352, in both themes.
     */
    const val MARK_SIZE_DP = 12.5f / 3f
    const val MARK_RIGHT_DP = 56.42f / 3f
    const val MARK_BOTTOM_DP = 66.25f / 3f

    /** The mark's right edge for a cell centred at [cx], and its bottom for a row centred at [cy] (px). */
    fun markRight(cx: Float, density: Float) = cx + MARK_RIGHT_DP * density
    fun markBottom(cy: Float, density: Float) = cy + MARK_BOTTOM_DP * density

    // Skin tone and gender popup ---------------------------------------------------------------------------

    /**
     * Gboard's popup over a long-pressed emoji: 14 dp of padding round cells the size of a grid cell (116 x
     * 135 px), 2 dp from the screen edges, its bottom on the cell's top. At 1080 px a cell in the top row
     * gives (6, 863)-(786, 1352): 489 px tall, rising 280 px above the panel into the 288 px headroom band.
     */
    const val POPUP_PAD_DP = 14f
    const val POPUP_MARGIN_DP = 2f
    const val POPUP_RADIUS_DP = 36f
    /** The pressed cell (in the grid and the popup): a rounded rect the size of the cell. */
    const val PRESSED_RADIUS_DP = 11.5f
    /** The pressed cell's tone: Gboard's state layer, a quarter of the ink over the surface. */
    const val PRESSED_INK = 0.25f

    /** Popup cells are a whole number of pixels wide: 116 px at 1080 for the grid's 116.7 px cells. */
    fun popupCellWidth(gridCellW: Float): Float = floor(gridCellW)

    /** Where the popup goes and how big its cells are; [scale] < 1 when it had to shrink to fit. */
    class PopupBox(
        val left: Float,
        val top: Float,
        val right: Float,
        val bottom: Float,
        val cellW: Float,
        val cellH: Float,
        val pad: Float,
        val scale: Float,
    ) {
        /** Centre of cell ([row], [col]) for a row of [rowSize] cells in a popup [cols] wide (short rows are centred). */
        fun cellCenterX(col: Int, rowSize: Int, cols: Int) = left + pad + (cols - rowSize) * cellW / 2f + (col + 0.5f) * cellW
        fun cellCenterY(row: Int) = top + pad + (row + 0.5f) * cellH
    }

    /**
     * The popup for a cell centred at [anchorCx] whose top is [anchorTop]: [rows] x [cols] cells of
     * [cellW] x [cellH] with [pad] round them, above the cell and centred on it, kept [margin] inside
     * [width] and within [minTop]..[maxBottom] (the window). Nothing is preselected, so it covers the
     * cell only when there is no room above it; one too big for the window shrinks.
     */
    fun variantPopup(
        anchorCx: Float,
        anchorTop: Float,
        rows: Int,
        cols: Int,
        cellW: Float,
        cellH: Float,
        pad: Float,
        margin: Float,
        width: Float,
        minTop: Float,
        maxBottom: Float,
    ): PopupBox {
        val r = rows.coerceAtLeast(1)
        val c = cols.coerceAtLeast(1)
        val fitW = (width - 2f * margin - 2f * pad) / (c * cellW)
        val fitH = (maxBottom - minTop - 2f * pad) / (r * cellH)
        val scale = minOf(1f, fitW, fitH).coerceAtLeast(0.1f)
        val cw = cellW * scale
        val ch = cellH * scale
        val w = c * cw + 2f * pad
        val h = r * ch + 2f * pad
        val left = (anchorCx - w / 2f).coerceIn(margin, max(margin, width - margin - w))
        val top = (anchorTop - h).coerceIn(minTop, max(minTop, maxBottom - h))
        return PopupBox(left, top, left + w, top + h, cw, ch, pad, scale)
    }

    // Scroll thumb ------------------------------------------------------------------------------------

    /**
     * Gboard's thumb is on screen 1.2 s after the panel opens (emoji__gboard, every round) but gone
     * from skin_tone__gboard, taken 2 s after a tab jump: it shows on opening, then fades like any
     * Android scroll bar. Frog holds it this long after opening, then lets the platform fade it.
     * Tab jumps do not wake it; a scroll by the finger does, with the platform's own delay.
     */
    const val OPEN_THUMB_MS = 1700L

    /** How long to keep the thumb up when the platform asks for [requested] ms, [sinceOpen] ms after opening. */
    fun thumbDelay(requested: Int, sinceOpen: Long): Int {
        val hold = OPEN_THUMB_MS - sinceOpen
        return if (sinceOpen >= 0 && hold > requested) hold.toInt() else requested
    }

    /**
     * Decides which of the grid scroll view's thumb wake-ups to honour. A tab jump wakes the thumb
     * twice: `scrollTo` does at once, and the zero-velocity fling that stops a running one does on the
     * next frame, when `ScrollView.computeScroll` sees the scroller still running. So a jump stays
     * quiet from [jumpStarted] until the first [scrollComputed] after [jumpEnded] (or a touch, which
     * aborts that fling before it is computed). Opening ([opened]) always shows the thumb and holds it
     * for [OPEN_THUMB_MS]; any other wake-up (the finger) gets the platform's delay.
     */
    class ThumbGate {
        private var openedAt = -1L
        private var quiet = false
        private var settling = false

        /** The panel opened at [now]: show the thumb (even mid-jump) for this many ms. */
        fun opened(now: Long): Int {
            openedAt = now
            return OPEN_THUMB_MS.toInt()
        }

        fun jumpStarted() {
            quiet = true
            settling = false
        }

        /** The jump's own calls are done; its fling still wakes the thumb on the next computeScroll. */
        fun jumpEnded() {
            if (quiet) settling = true
        }

        /** After `ScrollView.computeScroll`: the jump's fling has been computed and has finished. */
        fun scrollComputed() {
            if (settling) {
                settling = false
                quiet = false
            }
        }

        /** A finger went down on the grid: it aborts any pending fling, so stop swallowing wake-ups. */
        fun touched() {
            settling = false
            quiet = false
        }

        /** The delay to show the thumb for a platform wake-up asking [requested] ms, or -1 to ignore it. */
        fun delayFor(requested: Int, now: Long): Int =
            if (quiet) -1 else thumbDelay(requested, if (openedAt < 0) -1L else now - openedAt)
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

/**
 * Gboard's emoji search, measured on its captures (1080 px wide, density 3, the window from y 912):
 * above the letters and the suggestion strip, a header (← in a 34 dp circle and "Search emoji") and a
 * card 8 dp in from the sides holding two rows of results that scroll sideways, a divider and the
 * search field. Everything is in dp from the top of the search area, which ends at the keyboard's top.
 */
object EmojiSearchLayout {
    /** Header 54 dp + card 143 dp + 4 dp to the keyboard (y 912 to 1515 at 1080 px). */
    const val HEIGHT_DP = 201f
    const val HEADER_DP = 54f
    const val BACK_CX_DP = 25f
    const val BACK_RADIUS_DP = 17f
    /** "Search emoji": its S from x 158, its baseline 101.5 px below the top. */
    const val TITLE_X_DP = 52f
    const val TITLE_BASELINE_DP = 101.5f / 3f

    const val CARD_MARGIN_DP = 8f
    const val CARD_TOP_DP = HEADER_DP
    const val CARD_RADIUS_DP = 16f
    const val RESULT_ROWS = 2
    const val RESULT_ROW_DP = 53f
    /**
     * Result columns: 137 px apart from the card's left edge (7.5 of them show, hinting at the scroll).
     * Measured on both captures: ink centres at x 92.5, 229, 366.5, 503, 640.5, 776 and 914.5, so
     * (914.5 - 92.5) / 6 = 137.0, not 137.5.
     */
    const val RESULT_PITCH_DP = 137f / 3f
    const val RESULTS_DP = RESULT_ROWS * RESULT_ROW_DP
    const val DIVIDER_DP = 1f
    const val FIELD_DP = 36f
    const val CARD_HEIGHT_DP = RESULTS_DP + DIVIDER_DP + FIELD_DP

    /** Field row, from the card's left edge: the magnifier's centre, the query's text origin; the clear button from the right. */
    const val MAGNIFIER_CX_DP = 62f / 3f
    const val QUERY_X_DP = 40f
    /** The query's baseline below the field's centre. */
    const val QUERY_BASELINE_DP = 17f / 3f
    const val CARET_WIDTH_DP = 2f

    /**
     * The caret's left edge for a query whose text starts at [textX] and advances [advance] px: right
     * where the text ends, on a whole pixel. Gboard's 'cat' starts at x 145 and its caret covers x 210-215
     * (both themes); a 1 dp gap after the advance put Frog's at 213-218.
     */
    fun caretX(textX: Float, advance: Float): Float = floor(textX + advance)
    const val CARET_HEIGHT_DP = 70f / 3f
    const val CLEAR_CX_FROM_RIGHT_DP = 19f
    const val CLEAR_RADIUS_DP = 23f / 3f

    /** Room between the card and the keyboard's top. */
    const val BOTTOM_GAP_DP = HEIGHT_DP - HEADER_DP - CARD_HEIGHT_DP
    /** Without the header, the card's top below the search area's top. */
    const val COMPACT_TOP_DP = 4f

    /**
     * How much of the search fits above the keyboard: all of it, the card alone (the back arrow then
     * takes the magnifier's place in the field), or the card with one row of results. A landscape
     * phone or a floating keyboard high on the screen has less room than the 201 dp of [FULL].
     */
    enum class Fit(val header: Boolean, val rows: Int) {
        FULL(true, RESULT_ROWS),
        CARD(false, RESULT_ROWS),
        ROW(false, 1),
    }

    fun heightDp(fit: Fit): Float =
        if (fit.header) HEIGHT_DP else COMPACT_TOP_DP + cardHeightDp(fit.rows) + BOTTOM_GAP_DP

    /** The fullest search that fits in [roomPx] above the keyboard; [Fit.ROW] when nothing does. */
    fun fit(roomPx: Int, density: Float): Fit =
        Fit.entries.firstOrNull { Math.round(heightDp(it) * density) <= roomPx } ?: Fit.ROW

    fun resultsDp(rows: Int) = rows * RESULT_ROW_DP
    fun cardHeightDp(rows: Int) = resultsDp(rows) + DIVIDER_DP + FIELD_DP

    fun cardLeft(density: Float) = CARD_MARGIN_DP * density
    fun cardRight(width: Float, density: Float) = width - CARD_MARGIN_DP * density
    fun cardTop(density: Float, fit: Fit = Fit.FULL) = (if (fit.header) CARD_TOP_DP else COMPACT_TOP_DP) * density
    fun cardBottom(density: Float, fit: Fit = Fit.FULL) = cardTop(density, fit) + cardHeightDp(fit.rows) * density
    fun dividerTop(density: Float, fit: Fit = Fit.FULL) = cardTop(density, fit) + resultsDp(fit.rows) * density
    fun fieldCenterY(density: Float, fit: Fit = Fit.FULL) =
        cardTop(density, fit) + (resultsDp(fit.rows) + DIVIDER_DP + FIELD_DP / 2f) * density

    /** Results fill columns top to bottom, like a sideways grid of [rows]: result [index] is in this column... */
    fun resultColumn(index: Int, rows: Int = RESULT_ROWS) = index / rows

    /** ...and this row. */
    fun resultRow(index: Int, rows: Int = RESULT_ROWS) = index % rows

    fun columns(count: Int, rows: Int = RESULT_ROWS) = (count + rows - 1) / rows

    /** Centre of result [index] in the results strip (x from the card's left edge, y from the card's top). */
    fun resultCenterX(index: Int, density: Float, rows: Int = RESULT_ROWS) =
        (resultColumn(index, rows) + 0.5f) * RESULT_PITCH_DP * density
    fun resultCenterY(index: Int, density: Float, rows: Int = RESULT_ROWS) =
        (resultRow(index, rows) + 0.5f) * RESULT_ROW_DP * density

    /** Width of the scrolling strip for [count] results. */
    fun contentWidth(count: Int, density: Float, rows: Int = RESULT_ROWS) = columns(count, rows) * RESULT_PITCH_DP * density

    /** Result columns a strip [stripWidth] px wide shows, a partly shown one included (8 at 360 dp). */
    fun visibleColumns(stripWidth: Int, density: Float): Int =
        max(1, kotlin.math.ceil(stripWidth / (RESULT_PITCH_DP * density) - 0.01f).toInt())

    /** The result under ([x], [y]) in the strip's coordinates, or -1. */
    fun resultAt(x: Float, y: Float, count: Int, density: Float, rows: Int = RESULT_ROWS): Int {
        if (x < 0f || y < 0f || y >= resultsDp(rows) * density) return -1
        val col = (x / (RESULT_PITCH_DP * density)).toInt()
        val row = (y / (RESULT_ROW_DP * density)).toInt().coerceAtMost(rows - 1)
        val i = col * rows + row
        return if (i < count) i else -1
    }
}
