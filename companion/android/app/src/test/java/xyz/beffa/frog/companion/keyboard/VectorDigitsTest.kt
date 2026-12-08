package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class VectorDigitsTest {
    /** Only 2, 6, 7 and 9, only on the symbols page and the pads, only for the bundled key font. */
    @Test
    fun vectorDigitsOnlyWhereTheyWereFitted() {
        assertEquals(KeyGlyphs.Glyph.DIGIT_6, VectorDigits.glyphFor("6", "symbols", pad = false, fittedFace = true))
        assertEquals(KeyGlyphs.Glyph.DIGIT_2, VectorDigits.glyphFor("2", "symbols", pad = false, fittedFace = true))
        assertEquals(KeyGlyphs.Glyph.PAD_DIGIT_7, VectorDigits.glyphFor("7", "numbers", pad = true, fittedFace = true))
        assertEquals(KeyGlyphs.Glyph.PAD_DIGIT_9, VectorDigits.glyphFor("9", "numbers", pad = true, fittedFace = true))
        for (d in listOf("0", "1", "3", "4", "5", "8")) assertNull(d, VectorDigits.glyphFor(d, "symbols", pad = false, fittedFace = true))
        // The letters page's number row and the second symbols page keep the font.
        assertNull(VectorDigits.glyphFor("6", "letters", pad = false, fittedFace = true))
        assertNull(VectorDigits.glyphFor("6", "more", pad = false, fittedFace = true))
        // Gboard's own face draws its own digits.
        for (d in listOf("2", "6", "7", "9")) {
            assertNull(VectorDigits.glyphFor(d, "symbols", pad = false, fittedFace = false))
            assertNull(VectorDigits.glyphFor(d, "numbers", pad = true, fittedFace = false))
        }
    }

    @Test
    fun everyVectorDigitHasAShapeAndAStroke() {
        for (g in KeyGlyphs.Glyph.entries) {
            val shape = VectorDigits.shapeOf(g)
            val isDigit = g.name.startsWith("DIGIT_") || g.name.startsWith("PAD_DIGIT_")
            assertEquals(g.name, isDigit, shape != null)
            if (isDigit) {
                assertTrue(g.name, VectorDigits.stroke(g) > 5f && VectorDigits.stroke(g) < 7.5f)
                assertTrue(g.name, KeyLabels.textGlyphWeight(g, dark = true) > 0f)
                assertEquals(g.name, 0f, KeyLabels.textGlyphWeight(g, dark = false), 0f)
            }
        }
        assertEquals(VectorDigits.PAD_6.stroke * VectorDigits.PAD_SCALE, VectorDigits.stroke(KeyGlyphs.Glyph.PAD_DIGIT_6), 1e-5f)
        assertNotNull(VectorDigits.shapeOf(KeyGlyphs.Glyph.PAD_DIGIT_2))
    }


    /**
     * The shapes' widths are Gboard's ink widths on the r04 captures within a pixel and a half (its
     * boxes take in a pixel of anti-aliasing): the rings of 6 and 9 (33 px on the symbols page, 43 on
     * the pads), the bars of 7 (30 / 39) and 2 (30 / 39), all centred on the key within 2 px.
     */
    @Test
    fun widthsAreGboards() {
        fun ringWidth(r: VectorDigits.Ring, s: Float) = (2f * r.rx + r.stroke) * s
        assertEquals(33f, ringWidth(VectorDigits.SYMBOLS_6, 1f), 1.5f)
        assertEquals(33f, ringWidth(VectorDigits.SYMBOLS_9, 1f), 1.5f)
        assertEquals(43f, ringWidth(VectorDigits.PAD_6, VectorDigits.PAD_SCALE), 1.5f)
        assertEquals(43f, ringWidth(VectorDigits.PAD_9, VectorDigits.PAD_SCALE), 1.5f)
        assertEquals(30f, VectorDigits.SYMBOLS_7.right - VectorDigits.SYMBOLS_7.left, 1.5f)
        assertEquals(39f, (VectorDigits.PAD_7.right - VectorDigits.PAD_7.left) * VectorDigits.PAD_SCALE, 1.5f)
        assertEquals(30f, VectorDigits.SYMBOLS_2.barRight - VectorDigits.SYMBOLS_2.barLeft, 1.5f)
        assertEquals(39f, (VectorDigits.PAD_2.barRight - VectorDigits.PAD_2.barLeft) * VectorDigits.PAD_SCALE, 1.5f)
        for (r in listOf(VectorDigits.SYMBOLS_6, VectorDigits.SYMBOLS_9, VectorDigits.PAD_6, VectorDigits.PAD_9)) {
            assertTrue(abs(r.cx) < 2f)
        }
        for (b in listOf(VectorDigits.SYMBOLS_7, VectorDigits.PAD_7)) assertTrue(abs((b.left + b.right) / 2f) < 2f)
    }

    /** The 6's stem leaves its ring on the left and rises, the 9's leaves on the right and falls: one design turned. */
    @Test
    fun sixAndNineAreOneDesignTurned() {
        for ((six, nine) in listOf(VectorDigits.SYMBOLS_6 to VectorDigits.SYMBOLS_9, VectorDigits.PAD_6 to VectorDigits.PAD_9)) {
            assertTrue(six.stemStartX() < six.cx && six.endY < six.cy - six.ry)
            assertTrue(nine.stemStartX() > nine.cx && nine.endY > nine.cy + nine.ry)
            assertEquals(six.rx, nine.rx, 0.2f)
            assertEquals(six.ry, nine.ry, 0.2f)
            assertEquals(-six.endX, nine.endX, 0.5f)
        }
    }
}
