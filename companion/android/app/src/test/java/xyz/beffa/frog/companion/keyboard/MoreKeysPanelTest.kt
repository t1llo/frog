package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The long-press panel against Gboard measured on a 1080 px wide, 480 dpi screen (3 px per dp):
 * accent_e and accent_period captures.
 */
class MoreKeysPanelTest {
    private val metrics = MoreKeysMetrics.forDensity(3f)
    private val panel = MoreKeysPanel()

    /** Items ordered left to right within row [row] (0 = bottom). */
    private fun row(items: List<String>, row: Int): String =
        items.indices
            .filter { it / panel.columns == row }
            .sortedBy { panel.cellLeft(it) }
            .joinToString(" ") { items[it] }

    @Test fun letterEMatchesGboard() {
        // e's face is centred at x = 271 with its top at y = 1672.
        val items = "3 é è ê ë ē".split(' ')
        panel.layout(items.size, keyCenterX = 271f, keyTop = 1672f, boardWidth = 1080f, minTop = -10_000f, metrics = metrics)
        assertEquals(3, panel.columns)
        assertEquals(2, panel.rows)
        assertEquals("è 3 é", row(items, 0))
        assertEquals("ē ê ë", row(items, 1))
        // The digit sits right above the finger; cells are 40 dp (120 px).
        assertEquals(271f, panel.cellCenterX(0), 0.01f)
        assertEquals(120f, panel.cellWidth, 0.01f)
        // Panel edges: x 61..481, bottom 17.5 px above the key (r02: Frog ended 2 px above Gboard at 19.5).
        assertEquals(61f, panel.left, 0.01f)
        assertEquals(481f, panel.right, 0.01f)
        assertEquals(1654.5f, panel.bottom, 0.01f)
        assertEquals(1354.5f, panel.top, 0.01f)
    }

    @Test fun periodMatchesGboard() {
        val items = ", ? ! # ) ( / ; ' @ : - \" + % &".split(' ')
        assertEquals(16, items.size)
        panel.layout(items.size, keyCenterX = 859f, keyTop = 2125f, boardWidth = 1080f, minTop = -10_000f, metrics = metrics)
        assertEquals(8, panel.columns)
        assertEquals(2, panel.rows)
        assertEquals("; / ( ) # ! , ?", row(items, 0))
        assertEquals("& % + \" - : ' @", row(items, 1))
        // Comma is the default, centred over the period key; 34 dp (102 px) cells; panel from x 166.
        assertEquals(859f, panel.cellCenterX(0), 0.01f)
        assertEquals(102f, panel.cellWidth, 0.01f)
        assertEquals(166f, panel.left, 0.01f)
        assertEquals(961f, panel.cellCenterX(1), 0.01f)
    }

    @Test fun leftEdgeKeyGrowsRight() {
        // "a" at the left edge: the default stays above the finger and everything else goes right.
        val items = "à á â ä æ ã å ā".split(' ')
        panel.layout(items.size, keyCenterX = 113f, keyTop = 1822f, boardWidth = 1080f, minTop = -10_000f, metrics = metrics)
        assertEquals(4, panel.columns)
        assertEquals(113f, panel.cellCenterX(0), 0.01f)
        for (i in 1 until items.size) assertEquals(true, panel.cellLeft(i) >= panel.cellLeft(0) - 0.01f)
    }

    @Test fun rightEdgeKeyStaysOnScreen() {
        val items = "9 ò ó ô ö õ ø œ ō".split(' ')
        panel.layout(items.size, keyCenterX = 1020f, keyTop = 1672f, boardWidth = 1080f, minTop = -10_000f, metrics = metrics)
        assertEquals(5, panel.columns)
        assertEquals(true, panel.right <= 1080f)
        assertEquals(true, panel.left >= 0f)
        // The default is the rightmost cell of the bottom row.
        for (i in 1 until panel.columns) assertEquals(true, panel.cellLeft(i) < panel.cellLeft(0))
    }

    @Test fun singleItemSitsAboveTheKeyClampedToTheEdge() {
        panel.layout(1, keyCenterX = 300f, keyTop = 1672f, boardWidth = 1080f, minTop = -10_000f, metrics = metrics)
        assertEquals(1, panel.columns)
        assertEquals(300f, panel.cellCenterX(0), 0.01f)
        // q at the very left: the panel stays on screen.
        panel.layout(1, keyCenterX = 59f, keyTop = 1672f, boardWidth = 1080f, minTop = -10_000f, metrics = metrics)
        assertEquals(0f, panel.left, 0.01f)
        assertEquals(90f, panel.cellCenterX(0), 0.01f)
    }

    @Test fun panelIsPushedDownBelowTheOverlayTop() {
        panel.layout(6, keyCenterX = 271f, keyTop = 100f, boardWidth = 1080f, minTop = -50f, metrics = metrics)
        assertEquals(-50f, panel.top, 0.01f)
        assertEquals(250f, panel.bottom, 0.01f)
    }

    @Test fun trackingStartsOnTheDefaultAndFollowsTheFinger() {
        val items = "3 é è ê ë ē".split(' ')
        panel.layout(items.size, keyCenterX = 271f, keyTop = 1672f, boardWidth = 1080f, minTop = -10_000f, metrics = metrics)
        val fingerY = 1732f
        panel.beginTracking(260f, fingerY)
        assertEquals(0, panel.track(262f, fingerY + 3f))
        // Within the 4 dp hysteresis of the selected cell: still the default.
        assertEquals(0, panel.track(271f + 60f + 10f, fingerY))
        assertEquals(1, panel.track(271f + 60f + 13f, fingerY))
        assertEquals(2, panel.track(271f - 120f, fingerY))
        // Still below the panel: the bottom row, however far up the finger moved from the key.
        assertEquals(2, panel.track(271f - 120f, fingerY - 75f))
        // On the top row's cells: the top row (é's row starts 4 dp of hysteresis above the border).
        val border = panel.cellTop(2)
        assertEquals(2, panel.track(271f - 120f, border - 11f))
        assertEquals(5, panel.track(271f - 120f, border - 13f))
        // Far below the panel: nothing.
        assertEquals(-1, panel.track(271f, fingerY + 300f))
    }

    // region absolute tracking with Frog's real key geometry

    /** A 1080 px wide screen: the 480 dpi capture (3 px per dp, 360 dp) or a 2.625 density phone (411 dp). */
    private class Screen(val density: Float, widthDp: Float, heightDp: Float) {
        val letters = Layouts.letters(FieldKind.TEXT, numberRow = false)
        val grid = KeyboardGeometry.layout(letters, 1080, KeyboardMetrics(density, widthDp, heightDp))
        val metrics = MoreKeysMetrics.forDensity(density)
    }

    private val capture = Screen(3f, 360f, 804f)
    private val phone = Screen(2.625f, 411f, 914f)
    /** The key area's top on the capture (KeyboardGeometryTest: first key row at y = 1671). */
    private val keysTop = 1671f

    /** Long-presses [text] in [row] with the finger on its face centre; returns the items and the finger. */
    private fun openOn(row: Int, text: String, screen: Screen = capture): Pair<List<String>, Pair<Float, Float>> {
        val col = screen.letters.rows[row].indexOfFirst { it.text == text }
        val face = screen.grid.rows[row][col].face
        val items = screen.letters.rows[row][col].popup
        panel.layout(items.size, face.centerX, keysTop + face.top, 1080f, minTop = -10_000f, metrics = screen.metrics)
        val finger = face.centerX to keysTop + face.centerY
        panel.beginTracking(finger.first, finger.second)
        return items to finger
    }

    /** The rec_accent_cursor slide: e held at the capture script's (272, 1726), moved to (x+100, y-150). */
    @Test fun slidingOntoTheVisibleBottomRowCellSelectsIt() {
        val (items, _) = openOn(0, "e")
        assertEquals("è 3 é", row(items, 0))
        assertEquals("ē ê ë", row(items, 1))
        val x = 272f
        val y = 1726f
        assertEquals("é", items[panel.track(x + 100f, y - 150f)])
        // Lifting there types it: the selection stays put without further moves.
        assertEquals("é", items[panel.selected])
    }

    @Test fun absoluteTrackingFromTheEKey() {
        for (screen in listOf(capture, phone)) {
            fun slideTo(dx: Float, dy: Float): String {
                val (items, finger) = openOn(0, "e", screen)
                val i = panel.track(finger.first + dx, finger.second + dy)
                return if (i < 0) "-" else items[i]
            }
            val at = "density ${screen.density}"
            assertEquals(at, "é", slideTo(100f, -150f))
            assertEquals(at, "3", slideTo(0f, -150f))
            assertEquals(at, "ë", slideTo(100f, -290f))
            // Below the panel (still on the keys): the bottom row, by x.
            assertEquals(at, "è", slideTo(-100f, 30f))
            assertEquals(at, "3", slideTo(0f, 0f))
            // Above the panel: the top row.
            assertEquals(at, "ê", slideTo(0f, -420f))
            // Far away: nothing.
            assertEquals(at, "-", slideTo(0f, 400f))
            assertEquals(at, "-", slideTo(500f, -150f))
            assertEquals(at, "-", slideTo(0f, -800f))
        }
    }

    @Test fun slidingAroundThePeriodPanelSelectsEachVisibleCell() {
        for (screen in listOf(capture, phone)) {
            val (items, finger) = openOn(3, ".", screen)
            assertEquals(true, panel.columns > MoreKeysPanel.MAX_AUTO_COLUMNS)
            assertEquals(0, panel.track(finger.first, finger.second))
            // Visit every cell centre in a zig-zag (bottom row left to right, then the top row back).
            val order = (0 until panel.count).sortedWith(
                compareBy({ it / panel.columns }, { if (it / panel.columns == 0) panel.cellLeft(it) else -panel.cellLeft(it) }),
            )
            for (i in order) {
                assertEquals("cell ${items[i]}", i, panel.track(panel.cellCenterX(i), panel.cellCenterY(i)))
            }
            // And straight from the key to each cell, in one jump.
            for (i in 0 until panel.count) {
                openOn(3, ".", screen)
                assertEquals("jump to ${items[i]}", i, panel.track(panel.cellCenterX(i), panel.cellCenterY(i)))
            }
        }
    }

    @Test fun slidingToEveryAccentCellSelectsIt() {
        for (screen in listOf(capture, phone)) {
            for ((row, keys) in listOf(0 to "euio", 1 to "as", 2 to "cn")) {
                for (c in keys) {
                    val (items, _) = openOn(row, c.toString(), screen)
                    for (i in items.indices) {
                        assertEquals("$c: ${items[i]}", i, panel.track(panel.cellCenterX(i), panel.cellCenterY(i)))
                    }
                }
            }
        }
    }

    @Test fun panelPushedOverTheKeyStillTracksAbsolutely() {
        // A panel that cannot rise above the overlay sits over the key: the finger is already on a row.
        val items = "3 é è ê ë ē".split(' ')
        panel.layout(items.size, keyCenterX = 271f, keyTop = 100f, boardWidth = 1080f, minTop = -50f, metrics = metrics)
        panel.beginTracking(271f, 160f)
        assertEquals(0, panel.track(271f, 160f))
        assertEquals(3, panel.track(271f, panel.cellCenterY(3)))
        assertEquals(1, panel.track(panel.cellCenterX(1), panel.cellCenterY(1)))
    }

    // endregion
}
