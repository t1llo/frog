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
        // Panel edges as measured: x 61..481, bottom 19.5 px above the key, top at 1352.5.
        assertEquals(61f, panel.left, 0.01f)
        assertEquals(481f, panel.right, 0.01f)
        assertEquals(1652.5f, panel.bottom, 0.01f)
        assertEquals(1352.5f, panel.top, 0.01f)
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
        // Half a row up plus hysteresis reaches the top row.
        assertEquals(5, panel.track(271f - 120f, fingerY - 75f))
        // Far below the panel: nothing.
        assertEquals(-1, panel.track(271f, fingerY + 300f))
    }
}
