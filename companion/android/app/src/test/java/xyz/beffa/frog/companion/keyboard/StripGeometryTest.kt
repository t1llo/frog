package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

/**
 * The strip's layout against Gboard's captures: a 1080 x 2412 px phone at 3 px per dp (360 dp wide),
 * the strip's top at y = 1515 px, its content row centred 65.5 px below that.
 */
class StripGeometryTest {
    private val stripTop = 1515f
    private val g = StripGeometry(
        width = 1080f,
        height = 156f,
        density = 3f,
        widthScale = 360f / 411f,
        rowCenter = 65.5f,
        keySidePad = 6f,
    )

    private fun near(expected: Float, actual: Float, tolerance: Float = 4f) =
        assertTrue("expected $expected±$tolerance, was $actual", abs(expected - actual) <= tolerance)

    @Test fun numberRowDigitsSitOverTheTopRowKeys() {
        for (i in 0 until 10) {
            val x = 58f + 107f * i
            assertEquals("tap at $x", "1234567890"[i], g.digitAt(x))
            assertEquals(i, g.digitSlotAt(x))
        }
        // Gboard's digit centres (rest_password): 57, 163.5, 271 … 1020.
        val gboard = floatArrayOf(57f, 163.5f, 271f, 377.5f, 484.5f, 592f, 698.5f, 805.5f, 913f, 1020f)
        for (i in gboard.indices) near(gboard[i], g.digitCenterX(i))
        // Taps beyond the outer keys still type the outer digits.
        assertEquals('1', g.digitAt(0f))
        assertEquals('0', g.digitAt(1080f))
    }

    @Test fun chipMatchesGboardsMeasuredBox() {
        // Gboard's chip for a long clip: x 345..733, y 1533..1628 (389 x 96 px).
        val w = g.chipWidth(1000f)!!
        near(389f, w, 2f)
        val left = g.chipLeft(w)
        near(345f, left, 2f)
        assertEquals(1533f, stripTop + g.chipTop)
        assertEquals(96f, g.chipBottom - g.chipTop)
        assertEquals(24f, g.chipRadius)
        assertFalse(g.chipFits(1000f))
    }

    @Test fun chipTextStartsAndEndsWhereGboardsDoes() {
        val left = 345f
        val right = 734f
        // First glyph ink at 431 px, about 2 px of it side bearing.
        near(86f, g.chipTextX(left) - left)
        // A long clip's ellipsis ends 50 px before the chip's edge.
        near(right - 50f, g.chipTextLimit(right, fits = false), 1f)
        // A label that fits keeps 12 dp after it: Gboard's "Undo" chip is 225 px for 100 px of text.
        near(225f, g.chipWidth(105f)!!, 2f)
        assertTrue(g.chipFits(105f))
        assertEquals(right - 36f, g.chipTextLimit(right, fits = true))
    }

    @Test fun chipGlyphBox() {
        // Gboard's board ink spans x 364..409: centred 41.5 px in, about 45 px square.
        near(386.5f, g.chipIconCenterX(345f), 1f)
        assertEquals(54f, g.chipIconBox)
        // The board outline covers 20 of the glyph's 24 units.
        near(45f, g.chipIconBox * 20f / 24f, 1f)
    }

    @Test fun chipTextIsSmallerThanTheOldLabel() {
        assertEquals(13.6f, StripGeometry.CHIP_TEXT_SP)
        // "Call Anna": 183 px of ink in Gboard against 202 px at Frog's old 15 sp.
        near(183f, 202f * StripGeometry.CHIP_TEXT_SP / 15f, 1f)
    }

    @Test fun hitTestFindsChipAndMacButton() {
        val y = 1579f - stripTop
        val w = g.chipWidth(300f)!!
        val left = g.chipLeft(w)
        val right = left + w
        assertEquals(StripHit.CHIP, g.hit(540f, y, StripMode.CHIP, sides = true, chipLeft = left, chipRight = right))
        assertEquals(StripHit.CHIP, g.hit(540f, y, StripMode.UNDO, sides = true, chipLeft = left, chipRight = right))
        assertEquals(StripHit.MAC, g.hit(1010f, y, StripMode.CHIP, sides = true, chipLeft = left, chipRight = right))
        assertEquals(StripHit.MENU, g.hit(60f, y, StripMode.TOOLBAR, sides = true))
        // Beside the chip is no tap target: the Mac panel opens only from the Mac button.
        assertEquals(StripHit.NONE, g.hit(right + 40f, y, StripMode.CHIP, sides = true, chipLeft = left, chipRight = right))
        // A password field has no side buttons: the whole row is digits.
        assertEquals(StripHit.DIGIT, g.hit(1010f, y, StripMode.NUMBER_ROW, sides = false))
        assertEquals(StripHit.DIGIT, g.hit(30f, y, StripMode.NUMBER_ROW, sides = false))
        assertEquals(StripHit.SUGGESTIONS, g.hit(540f, y, StripMode.SUGGESTIONS, sides = true))
        assertEquals(StripHit.TOOLS, g.hit(540f, y, StripMode.TOOLBAR, sides = true))
        assertEquals(StripHit.NONE, g.hit(540f, y, StripMode.AUTOFILL, sides = true))
        assertEquals(StripHit.NONE, g.hit(540f, 400f, StripMode.CHIP, sides = true, chipLeft = left, chipRight = right))
    }

    @Test fun noChipWhenTheStripIsTooNarrow() {
        val narrow = StripGeometry(400f, 156f, 3f, 360f / 411f, 65.5f, 6f)
        assertNull(narrow.chipWidth(10f))
    }

    @Test fun emojiSuggestionsAreDrawnLarger() {
        assertEquals(48f, StripGeometry.emojiTextSize(43f), 0.001f)
        assertEquals(48f / 43f, StripGeometry.EMOJI_SCALE, 0.0001f)
    }

    @Test fun clipboardSwitchAndPointer() {
        // Gboard's switch circle is centred at x 861; the pointer's tip is at y 1647..1649.
        near(861f, g.clipToggleX, 1f)
        near(1648f, stripTop + g.clipPointerTipY, 2f)
        near(69f, g.leftAnchorX, 1f)
        near(1010.5f, g.rightAnchorX, 1f)
    }
}
