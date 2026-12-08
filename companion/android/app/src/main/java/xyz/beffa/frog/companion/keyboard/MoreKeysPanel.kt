/*
 * Portions of this file (the column placement in MoreKeysPanel.layout: the left/right column
 * split and its edge adjustment, the top-row offset, columnPos and optimizedColumns) are derived
 * from AOSP LatinIME, com.android.inputmethod.keyboard.MoreKeysKeyboard (MoreKeysKeyboardParams),
 * Copyright (C) 2011 The Android Open Source Project, licensed under the Apache License,
 * Version 2.0 (http://www.apache.org/licenses/LICENSE-2.0). Modified for Frog Keyboard: ported to
 * Kotlin, allocation-free, with Gboard's cell sizes and a fixed two-row grid for long sets.
 * See app/src/main/assets/licenses/aosp-latinime.txt.
 */
package xyz.beffa.frog.companion.keyboard

import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/** Sizes of the long-press panel in pixels; [forDensity] gives Gboard's dp values. */
class MoreKeysMetrics(
    /** Square cell for accent panels (Gboard: 40dp). */
    val cell: Float,
    /** Square cell for wide punctuation panels with more than [MoreKeysPanel.MAX_AUTO_COLUMNS] columns (Gboard: 34dp). */
    val wideCell: Float,
    /** Padding between the panel edge and its cells (Gboard: 10dp). */
    val padding: Float,
    /** Gap between the panel's bottom edge and the pressed key's top (Gboard: 17.5 px at 480 dpi). */
    val gapAboveKey: Float,
    /** How far the finger may stray past the panel (or below its home on the key) before nothing is selected (LatinIME's slide allowance). */
    val slideAllowance: Float,
    /** The selected cell keeps the selection until the finger is this far outside it, so jitter never flickers. */
    val hysteresis: Float,
) {
    companion object {
        fun forDensity(density: Float) = MoreKeysMetrics(
            cell = 40f * density,
            wideCell = 34f * density,
            padding = 10f * density,
            gapAboveKey = 35f / 6f * density,
            slideAllowance = 40f * density,
            hysteresis = 4f * density,
        )
    }
}

/**
 * Layout and slide selection of the long-press panel, arranged the way Gboard (and AOSP LatinIME's
 * more-keys keyboard) does it: item 0 (the digit hint or the first accent) sits in the bottom row
 * directly above the finger, the next items alternate right then left of it, and further items wrap
 * into rows above. The panel only shifts sideways as far as the screen edge needs, so for "e" the
 * bottom row reads è 3 é and the top row ē ê ë.
 *
 * All coordinates are keyboard-view pixels. The arrays are allocated once; [layout] and [track]
 * allocate nothing, so opening and dragging stay cheap on the UI thread.
 */
class MoreKeysPanel(private val capacity: Int = MAX_ITEMS) {
    var count = 0
        private set
    var columns = 0
        private set
    var rows = 0
        private set
    var cellWidth = 0f
        private set
    var cellHeight = 0f
        private set
    var left = 0f
        private set
    var top = 0f
        private set
    var right = 0f
        private set
    var bottom = 0f
        private set

    /** The highlighted item, or -1 when the finger has slid too far away (lifting then types nothing). */
    var selected = 0
        private set

    private val cellX = FloatArray(capacity)
    private val cellY = FloatArray(capacity)
    /** Top of the top row and bottom of the bottom row: the finger's y is clamped into this band. */
    private var cellsTop = 0f
    private var cellsBottom = 0f
    /** Lowest y the finger may reach before the slide allowance starts counting: below its home on the key. */
    private var homeBottom = 0f
    private var allowance = 0f
    private var hysteresis = 0f

    fun cellLeft(i: Int) = cellX[i]
    fun cellTop(i: Int) = cellY[i]
    fun cellRight(i: Int) = cellX[i] + cellWidth
    fun cellBottom(i: Int) = cellY[i] + cellHeight
    fun cellCenterX(i: Int) = cellX[i] + cellWidth / 2f
    fun cellCenterY(i: Int) = cellY[i] + cellHeight / 2f

    /**
     * Lays out [itemCount] items above a key whose face is centred at [keyCenterX] with its top at
     * [keyTop], inside a board [boardWidth] wide whose highest drawable y is [minTop].
     */
    fun layout(itemCount: Int, keyCenterX: Float, keyTop: Float, boardWidth: Float, minTop: Float, metrics: MoreKeysMetrics) {
        val n = itemCount.coerceIn(0, capacity)
        count = n
        selected = if (n > 0) 0 else -1
        allowance = metrics.slideAllowance
        hysteresis = metrics.hysteresis
        if (n == 0) {
            columns = 0
            rows = 0
            left = keyCenterX
            right = keyCenterX
            top = keyTop
            bottom = keyTop
            cellsTop = keyTop
            cellsBottom = keyTop
            homeBottom = keyTop
            return
        }

        // Accent panels pick the fewest rows with a balanced top row; long punctuation sets use a
        // fixed 2-row grid (Gboard's period key: 16 items in 8 columns).
        val wide = n > MAX_AUTO_COLUMNS * 2
        val maxColumns = if (wide) min(MAX_FIXED_COLUMNS, (n + 1) / 2) else MAX_AUTO_COLUMNS
        val cols = if (wide) min(n, maxColumns) else optimizedColumns(n, maxColumns)
        val rowCount = (n + cols - 1) / cols
        columns = cols
        rows = rowCount
        val cell = if (cols > MAX_AUTO_COLUMNS) metrics.wideCell else metrics.cell
        cellWidth = cell
        cellHeight = cell

        // Columns left and right of the default one, kept inside the board.
        val numLeft = (cols - 1) / 2
        val numRight = cols - numLeft
        val maxLeft = floor(keyCenterX / cell).toInt().coerceAtLeast(0)
        val maxRight = floor((boardWidth - keyCenterX) / cell).toInt().coerceAtLeast(0)
        var leftKeys: Int
        var rightKeys: Int
        when {
            numLeft > maxLeft -> {
                leftKeys = maxLeft
                rightKeys = cols - leftKeys
            }
            numRight > maxRight + 1 -> {
                rightKeys = maxRight + 1
                leftKeys = cols - rightKeys
            }
            else -> {
                leftKeys = numLeft
                rightKeys = numRight
            }
        }
        // Keep a column of margin from the edge when the panel would touch it.
        if (maxLeft == leftKeys && leftKeys > 0) {
            leftKeys--
            rightKeys++
        }
        if (maxRight == rightKeys - 1 && rightKeys > 1) {
            leftKeys++
            rightKeys--
        }

        val topKeys = if (n % cols == 0) cols else n % cols
        val topRowShift = if (rowCount == 1 || topKeys % 2 == 1 || topKeys == cols || leftKeys == 0 || rightKeys == 1) 0f else -0.5f

        val pad = metrics.padding
        val panelWidth = cols * cell + pad * 2f
        val panelHeight = rowCount * cell + pad * 2f
        var cellsLeft = keyCenterX - cell / 2f - leftKeys * cell
        val panelLeft = (cellsLeft - pad).coerceIn(0f, max(0f, boardWidth - panelWidth))
        cellsLeft = panelLeft + pad
        var panelBottom = keyTop - metrics.gapAboveKey
        var panelTop = panelBottom - panelHeight
        if (panelTop < minTop) {
            panelTop = minTop
            panelBottom = minTop + panelHeight
        }
        left = panelLeft
        right = panelLeft + panelWidth
        top = panelTop
        bottom = panelBottom

        for (i in 0 until n) {
            val row = i / cols
            val pos = columnPos(i % cols, leftKeys, rightKeys)
            val shift = if (row == rowCount - 1) topRowShift else 0f
            cellX[i] = cellsLeft + (leftKeys + pos + shift) * cell
            cellY[i] = panelBottom - pad - (row + 1) * cell
        }
        cellsBottom = panelBottom - pad
        cellsTop = cellsBottom - rowCount * cell
        homeBottom = cellsBottom
    }

    /**
     * Starts slide tracking with the default item selected and the finger at ([x], [y]), usually on
     * the pressed key below the panel. Only [y] matters, for how far down the finger may stray.
     */
    fun beginTracking(x: Float, y: Float) {
        if (count == 0) return
        selected = 0
        // Everything between the rows and half a cell below the finger's home counts as inside, so a
        // finger resting on the key, or sliding a little below it, keeps its choice.
        homeBottom = max(cellsBottom, y + cellHeight / 2f)
    }

    /**
     * Follows the finger at ([x], [y]) by where it really is, as LatinIME's MoreKeysDetector does: y
     * is clamped into the rows, so a finger still below the panel (on the key) picks from the bottom
     * row and one above it from the top row, and the cell nearest to the finger wins. The selection
     * holds until the finger is [MoreKeysMetrics.hysteresis] outside its cell. Returns the selection,
     * -1 once the finger is more than the slide allowance beside, above, or below its home.
     */
    fun track(x: Float, y: Float): Int {
        if (count == 0) return -1
        val cy = y.coerceIn(cellsTop, cellsBottom)
        var best = selected
        var bestDist = if (best >= 0) edgeDistanceSq(best, x, cy) else Float.MAX_VALUE
        if (bestDist > hysteresis * hysteresis) {
            best = -1
            bestDist = Float.MAX_VALUE
            for (i in 0 until count) {
                val d = edgeDistanceSq(i, x, cy)
                if (d < bestDist) {
                    bestDist = d
                    best = i
                }
            }
        }
        // Too far away: beside the chosen cell (bestDist, measured inside the rows), above the rows,
        // or below the finger's home.
        val outside = when {
            y < cellsTop -> cellsTop - y
            y > homeBottom -> y - homeBottom
            else -> 0f
        }
        // Like LatinIME, the allowance above the panel is a little longer than at its sides and bottom.
        val limit = if (y < cellsTop) allowance * allowance * 2f else allowance * allowance
        selected = if (bestDist + outside * outside <= limit) best else -1
        return selected
    }

    private fun edgeDistanceSq(i: Int, x: Float, y: Float): Float {
        val dx = max(0f, max(cellX[i] - x, x - (cellX[i] + cellWidth)))
        val dy = max(0f, max(cellY[i] - y, y - (cellY[i] + cellHeight)))
        return dx * dx + dy * dy
    }

    private fun optimizedColumns(n: Int, maxColumns: Int): Int {
        val rowCount = (n + maxColumns - 1) / maxColumns
        var cols = min(n, maxColumns)
        while (cols > 1 && topRowEmptySlots(n, cols) >= rowCount) cols--
        return cols
    }

    private fun topRowEmptySlots(n: Int, cols: Int): Int {
        val rest = n % cols
        return if (rest == 0) 0 else cols - rest
    }

    /** Column of the [col]th item of a row relative to the default column: 0, +1, -1, +2, -2, … within the free sides. */
    private fun columnPos(col: Int, leftKeys: Int, rightKeys: Int): Int {
        if (col == 0) return 0
        var pos = 0
        var right = 1
        var left = 0
        var i = 0
        while (i < col) {
            val before = i
            if (right < rightKeys) {
                pos = right
                right++
                i++
            }
            if (i >= col) break
            if (left < leftKeys) {
                left++
                pos = -left
                i++
            }
            if (i == before) break // No room left on either side; cannot happen for col < columns.
        }
        return pos
    }

    companion object {
        const val MAX_ITEMS = 32
        const val MAX_AUTO_COLUMNS = 5
        const val MAX_FIXED_COLUMNS = 8
    }
}
