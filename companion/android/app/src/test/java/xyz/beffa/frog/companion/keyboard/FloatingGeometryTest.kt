package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

/**
 * The floating card's keys against Gboard's (panel_floating, 1080 x 2412 px at 480 dpi, 360 dp): the
 * card spans x 337..1080 from y 1446, its key area 13 px in from the sides and 141 px below the top.
 * Expected values are screen px, right and bottom exclusive.
 */
class FloatingGeometryTest {

    private val density = 3f
    private val unit = FloatingGeometry.unit(density, 360f)
    private val m = FloatingGeometry.metrics(density, 360f, 804f)
    private val cardLeft = 1080 - FloatingState(enabled = true).cardWidth(1080)
    private val keysLeft = cardLeft + FloatingGeometry.inset(unit)
    private val keysTop = 1446 + FloatingGeometry.BAR_HEIGHT_REF * unit

    private fun near(expected: Int, actual: Float, what: String) =
        assertTrue("$what: expected $expected ±1, was $actual", abs(expected - actual) <= 1f)

    private fun assertRow(expected: List<Pair<Int, Int>>, row: List<KeyBox>, what: String) {
        assertEquals("$what key count", expected.size, row.size)
        expected.forEachIndexed { i, (l, r) ->
            near(l, keysLeft + row[i].face.left, "$what key $i left")
            near(r, keysLeft + row[i].face.right, "$what key $i right")
        }
    }

    private val gboardRow1 = listOf(
        357 to 417, 429 to 488, 500 to 560, 571 to 631, 643 to 703,
        714 to 774, 786 to 845, 857 to 917, 928 to 988, 1000 to 1060,
    )
    private val gboardRow2 = listOf(
        393 to 452, 464 to 524, 535 to 595, 607 to 667, 678 to 738,
        750 to 809, 821 to 881, 892 to 952, 964 to 1024,
    )
    private val gboardRow3 = listOf(357 to 453) + gboardRow2.subList(1, 8) + listOf(964 to 1060)
    private val gboardRow4 = listOf(357 to 453, 464 to 524, 535 to 595, 607 to 881, 893 to 953, 964 to 1060)
    private val gboardBands = listOf(1587 to 1675, 1697 to 1785, 1808 to 1896, 1919 to 2007)

    @Test
    fun cardSitsWhereGboardsDoes() {
        assertEquals(1f, unit, 1e-6f)
        assertEquals(337, cardLeft)
        assertEquals(350, keysLeft)
        assertEquals(717, FloatingGeometry.contentWidth(743, unit))
    }

    @Test
    fun lettersMatchGboardsFloatingKeys() {
        val grid = KeyboardGeometry.layout(Layouts.letters(FieldKind.TEXT, numberRow = false), 717, m)
        assertRow(gboardRow1, grid.rows[0], "row1")
        assertRow(gboardRow2, grid.rows[1], "row2")
        assertRow(gboardRow3, grid.rows[2], "row3")
        assertRow(gboardRow4, grid.rows[3], "row4")
        gboardBands.forEachIndexed { r, (top, bottom) ->
            grid.rows[r].forEach {
                near(top, keysTop + it.face.top, "row ${r + 1} top")
                near(bottom, keysTop + it.face.bottom, "row ${r + 1} bottom")
            }
        }
        // The card: bar, key rows and the band with the handle, y 1446..2148.
        assertEquals(433, grid.height)
        assertEquals(2148f, keysTop + grid.height + FloatingGeometry.band(unit), 1f)
    }

    @Test
    fun barAndKeysTakeGboardsFloatingSizes() {
        // Gboard's floating keys: 88 px faces at a 110.67 px pitch, 9 px corners, 80 px bar buttons.
        assertEquals(88.15f, m.keyRows.face, 0.05f)
        assertEquals(332f / 3f, m.keyRows.face + m.keyRows.gap, 0.05f)
        assertEquals(9f, FloatingGeometry.keyRadius(unit, 1f), 0f)
        assertEquals(80f, 102f * FloatingGeometry.BAR_CONTROL_SCALE, 1e-4f)
    }

    @Test
    fun labelsShrinkWithTheKeys() {
        // Gboard's floating letters are 0.71 of the docked ones, its keys 88 / 121 = 0.73 as tall.
        val docked = KeyboardMetrics(density = 3f, widthDp = 360f, heightDp = 804f)
        val ratio = m.glyph(20f) / docked.glyph(20f)
        assertEquals(FloatingGeometry.LABEL_SCALE, ratio, 1e-4f)
        val keyRatio = m.keyRows.face / docked.keyRows.face
        assertTrue("labels $ratio vs keys $keyRatio", abs(ratio - keyRatio) < 0.05f)
    }

    @Test
    fun resizeScalesTheFloatingRows() {
        val taller = FloatingGeometry.metrics(density, 360f, 804f, heightFactor = 1.2f)
        assertEquals(m.keyRows.face * 1.2f, taller.keyRows.face, 0.05f)
        // The card's key area keeps its width and gaps.
        assertEquals(m.sidePad, taller.sidePad, 0f)
        assertEquals(m.halfGap, taller.halfGap, 0f)
    }

    @Test
    fun theCardScalesWithTheScreen() {
        // A 411 dp phone at 2.625 px/dp: the same card in its reference px.
        val u = FloatingGeometry.unit(2.625f, 411f)
        assertEquals(2.625f / 3f * 411f / 360f, u, 1e-5f)
        val wide = FloatingGeometry.metrics(2.625f, 411f, 914f)
        assertEquals(FloatingGeometry.KEY_FACE_REF * u, wide.keyRows.face, 0.05f)
        assertEquals(FloatingGeometry.SIDE_PAD_REF * u, wide.sidePad, 1e-4f)
    }

    @Test
    fun orientationIsTheRealScreensNotTheScaledHeights() {
        assertTrue(!m.landscape)
        assertEquals(KeyboardGeometry.MAX_BODY_FRACTION_PORTRAIT, m.maxBodyFraction, 0f)
        // A near-square landscape tablet: 1024 x 768 dp is landscape though 768 / 0.7 is over 1024.
        val tablet = FloatingGeometry.metrics(2f, 1024f, 768f)
        assertTrue(tablet.landscape)
        assertEquals(KeyboardGeometry.MAX_BODY_FRACTION_LANDSCAPE, tablet.maxBodyFraction, 0f)
        assertTrue(!FloatingGeometry.metrics(2f, 768f, 1024f).landscape)
    }
}
