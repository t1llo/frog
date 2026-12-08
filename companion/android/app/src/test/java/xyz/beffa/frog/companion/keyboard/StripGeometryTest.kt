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
        near(389f, w, 0.5f)
        val left = g.chipLeft(w)
        assertEquals(345f, left)
        assertEquals(733f, left + Math.round(w) - 1f)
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
        // A long clip's label may run to 32 px before the chip's edge: room for "Call Anna b…" (261 px
        // advance at 14.9 sp with its letter spacing, its ink ending at 683 like Gboard's) but not for
        // "Call Anna ba…" (285 px), with 8 px to spare either way for a device's rounding.
        val avail = g.chipTextLimit(right, fits = false) - g.chipTextX(left)
        assertTrue("room $avail", avail >= 260.7f + 8f && avail < 285.3f - 8f)
        // A label that fits keeps 12 dp after it: Gboard's "Undo" chip is 225 px for 106 px of text.
        near(225f, g.chipWidth(106f)!!, 2f)
        assertTrue(g.chipFits(106f))
        assertEquals(right - 36f, g.chipTextLimit(right, fits = true))
        // "Call Anna back" (294 px) does not fit and gets the widest chip.
        assertFalse(g.chipFits(294f))
    }

    @Test fun chipGlyphBox() {
        // The glyph's 54 px box is centred 41.5 px into the chip and on its middle (y 1581).
        near(386.5f, g.chipIconCenterX(345f), 0.01f)
        assertEquals(54f, g.chipIconBox)
        val chipCenterY = stripTop + (g.chipTop + g.chipBottom) / 2f
        assertEquals(1581f, chipCenterY)
        // Every part of Frog's clipboard within 1 px of Gboard's (clip_strip, 3x): its x and y in px.
        val c = ClipBoardShape
        val x0 = g.chipIconCenterX(345f) - g.chipIconBox / 2f
        val y0 = chipCenterY - g.chipIconBox / 2f
        val s = g.chipIconBox / 54f
        fun x(px: Float) = x0 + px * s
        fun y(px: Float) = y0 + px * s
        val half = c.STROKE / 2f
        // The board's outline: x 365.75..408.25, y 1561..1606, a 4.5 px line.
        near(365.75f, x(c.BOARD_LEFT - half), 1f)
        near(408.25f, x(c.BOARD_RIGHT + half), 1f)
        near(1561f, y(c.BOARD_TOP - half), 1f)
        near(1606f, y(c.BOARD_BOTTOM + half), 1f)
        near(4.5f, c.STROKE * s, 0.5f)
        near(6f, (c.BOARD_RADIUS + half) * s, 1f)
        // The clip: a dome x 380..394 up to y 1556 over a bar x 377..397 down to y 1571, a 4.9 px hole.
        near(380f, x(c.CLIP_X - c.DOME_RADIUS), 1f)
        near(394f, x(c.CLIP_X + c.DOME_RADIUS), 1f)
        near(1556f, y(c.DOME_Y - c.DOME_RADIUS), 1f)
        near(377f, x(c.BAR_LEFT), 1f)
        near(397f, x(c.BAR_RIGHT), 1f)
        near(1571f, y(c.BAR_BOTTOM), 1f)
        near(4.9f, 2f * c.HOLE_RADIUS * s, 0.5f)
        near(1563.5f, y(c.HOLE_Y), 1f)
        // The board's top edge stops clear of the hole on both sides, under the bar.
        assertTrue(c.TOP_GAP_LEFT + half <= c.CLIP_X - c.HOLE_RADIUS && c.TOP_GAP_LEFT - half >= c.BAR_LEFT)
        assertTrue(c.TOP_GAP_RIGHT - half >= c.CLIP_X + c.HOLE_RADIUS && c.TOP_GAP_RIGHT + half <= c.BAR_RIGHT)
        // Three 4.25 px lines from x 377, 20, 20 and 14 px long, 8 px apart from y 1576.75.
        near(377f, x(c.LINE_LEFT), 1f)
        near(397f, x(c.LINE_RIGHT), 1f)
        near(391f, x(c.SHORT_LINE_RIGHT), 1f)
        near(1576.75f, y(c.LINE_TOP), 1f)
        near(1592.75f, y(c.LINE_TOP + 2 * c.LINE_PITCH), 1f)
        near(4.25f, c.LINE_HEIGHT * s, 0.5f)
        // One-handed the box scales with the chip (Gboard's 96 / 102 controls).
        assertEquals(54f * OneHandedGeometry.STRIP_CONTROL_SCALE, oneHanded.chipIconBox, 0.01f)
    }

    // The chip one-handed and floating -----------------------------------------------------------------------

    /** One-handed: a 948 px keyboard, the full keyboard's 6 px key side pad (93.6 px key columns). */
    private val oneHanded = StripGeometry(948f, 143f, 3f, 330f / 411f, 61.5f, 6f, controlScale = OneHandedGeometry.STRIP_CONTROL_SCALE)

    /** Floating: a 743 px keyboard with 14.3 px key side pads (71.4 px key columns), controls at 80 / 102. */
    private val floating = StripGeometry(743f, 120f, 3f, 250f / 411f, 51f, 14.3f, controlScale = 80f / 102f)

    // Advances of the labels in Frog Strip Sans Chip with the chip's letter spacing: "Call Anna b…" at the
    // docked 44.7 px; "Call Anna …" at the one-handed size; "Call Ann…" and "Call Anna…" floating.
    private val callAnnaB = 261.1f
    private val callAnnaSpace = 220.5f
    private val callAnn = 156.5f
    private val callAnnaDot = 175.5f

    @Test fun oneHandedChipScalesWithTheControls() {
        // Gboard one-handed: a 342 x 89 px chip whose label reads "Call Anna …".
        val w = oneHanded.chipWidth(1000f)!!
        near(343f, Math.round(w).toFloat(), 2f)
        near(89f, oneHanded.chipBottom - oneHanded.chipTop, 1f)
        near(24f * OneHandedGeometry.STRIP_CONTROL_SCALE, oneHanded.chipRadius, 0.01f)
        val left = oneHanded.chipLeft(w)
        val text = oneHanded.chipTextSize(44.7f) / 44.7f
        val avail = oneHanded.chipTextLimit(left + Math.round(w), fits = false) - oneHanded.chipTextX(left)
        assertTrue("room $avail", avail >= callAnnaSpace + 3f && avail < callAnnaB * text - 3f)
    }

    @Test fun floatingChipScalesWithTheControls() {
        // Gboard floating: a 261 x 75 px chip whose label reads "Call Ann…".
        val w = floating.chipWidth(1000f)!!
        near(261f, Math.round(w).toFloat(), 3f)
        near(75f, floating.chipBottom - floating.chipTop, 1f)
        val left = floating.chipLeft(w)
        val avail = floating.chipTextLimit(left + Math.round(w), fits = false) - floating.chipTextX(left)
        assertTrue("room $avail", avail >= callAnn + 3f && avail < callAnnaDot - 3f)
    }

    @Test fun dockedChipIsUnchanged() {
        val w = g.chipWidth(1000f)!!
        assertEquals(389, Math.round(w))
        assertEquals(345f, g.chipLeft(w))
        assertEquals(44.7f, g.chipTextSize(44.7f), 0f)
    }

    // The masked chip ----------------------------------------------------------------------------------------

    @Test fun maskedChipIsGboardsDots() {
        // rest_password: 14 dots for "Call Anna back", 10.3 px across on an 18 px pitch, a 372 px chip at x 354.
        val label = g.maskLabelWidth(14)
        val w = g.chipWidth(label)!!
        near(372f, w, 2f)
        assertTrue(g.chipFits(label))
        val left = g.chipLeft(w)
        assertEquals(354f, left)
        near(18f, g.maskDotPitch, 0.3f)
        near(10.33f, 2f * g.maskDotRadius, 0.2f)
        val textX = g.chipTextX(left)
        // Dot centres 447, 465 … 681, a little below the chip's middle.
        near(447f, g.maskDotCenterX(textX, 0), 0.5f)
        near(681f, g.maskDotCenterX(textX, 13), 0.5f)
        near(1582.4f, g.maskDotCenterY(1581f), 0.3f)
        // All of them fit before the chip's end padding; a narrow chip draws as many as fit.
        val limit = g.chipTextLimit(left + Math.round(w), fits = true)
        assertEquals(14, g.maskDotsThatFit(14, limit - textX))
        assertEquals(3, g.maskDotsThatFit(14, 60f))
        assertEquals(0, g.maskDotsThatFit(14, -5f))
    }

    @Test fun scaledMaskedChipDrawsEveryDotDespiteItsRoundedWidth() {
        // One-handed, 8 dots: the chip's width is 248.47 px, drawn 248 px wide, which leaves 0.47 px
        // less label room than 8 pitches; the rounding must not cost the last dot.
        for (n in 1..ClipChipState.MAX_MASK) {
            val label = oneHanded.maskLabelWidth(n)
            if (!oneHanded.chipFits(label)) {
                assertTrue("8 dots fit", n > 8)
                break
            }
            val w = oneHanded.chipWidth(label)!!
            val left = oneHanded.chipLeft(w)
            val avail = oneHanded.chipTextLimit(left + Math.round(w), fits = true) - oneHanded.chipTextX(left)
            assertEquals("$n dots", n, oneHanded.maskDotsThatFit(n, avail))
        }
        // Still never one more than the room holds.
        assertEquals(3, oneHanded.maskDotsThatFit(14, 3.9f * oneHanded.maskDotPitch))
    }

    // Suggestion slots ---------------------------------------------------------------------------------------

    @Test fun suggestionSlotsAndDividersMatchGboards() {
        // typing_partial / typo_helo: slots 129.5..943.4 px, 260 | 293 | 260 wide; dividers from the
        // slot's left edge, left pixels 390 and 683, 1 dp wide.
        near(129.5f, g.slotEdge(0), 0.5f)
        near(943.4f, g.slotEdge(3), 0.5f)
        near(260f, g.slotEdge(1) - g.slotEdge(0), 1f)
        near(293f, g.slotEdge(2) - g.slotEdge(1), 1f)
        near(260f, g.slotEdge(3) - g.slotEdge(2), 1f)
        assertEquals(390f, g.dividerLeft(1))
        assertEquals(683f, g.dividerLeft(2))
        assertEquals(393f, g.dividerRight(1))
        assertEquals(686f, g.dividerRight(2))
        // The slots' centres, where the words are centred: Gboard's word centres within a pixel.
        near(259.8f, (g.slotEdge(0) + g.slotEdge(1)) / 2f, 1f)
        near(536.5f, (g.slotEdge(1) + g.slotEdge(2)) / 2f, 1f)
        near(813.2f, (g.slotEdge(2) + g.slotEdge(3)) / 2f, 1f)
    }

    @Test fun chipTextMatchesGboardsCapHeight() {
        // Gboard's "Call" is 69 x 34 px; the key face makes it 34 px tall at 44.7 px (14.9 sp at 3x),
        // where r2's 13.6 sp drew 61 x 31.
        assertEquals(14.9f, StripGeometry.CHIP_TEXT_SP)
        near(34f, 31f * StripGeometry.CHIP_TEXT_SP / 13.6f, 0.5f)
        near(69f, 61f * StripGeometry.CHIP_TEXT_SP / 13.6f + 3 * StripGeometry.CHIP_LETTER_SPACING * 44.7f, 2f)
    }

    @Test fun suggestionWordsMatchGboardAndEmojiStay48px() {
        val s = 360f / 411f
        // r2 drew "helo" 85 x 37 px at 18.6 dp where Gboard draws 98 x 43: x1.16.
        near(43f, 37f * StripGeometry.SUGGESTION_TEXT_DP / 18.6f, 0.5f)
        near(98f, 85f * StripGeometry.SUGGESTION_TEXT_DP / 18.6f, 1.5f)
        near(56.8f, StripGeometry.suggestionTextSize(3f, s), 0.1f)
        // Emoji keep the size that drew Gboard's 48 px glyphs: 48/43 of the old 18.6 dp words.
        assertEquals(3f * 18.6f * s * 48f / 43f, StripGeometry.emojiTextSize(3f, s), 0.01f)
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


    @Test fun clipboardSwitchAndPointer() {
        // Gboard's switch circle is centred at x 861; the pointer's tip is at y 1647..1649.
        near(861f, g.clipToggleX, 1f)
        near(1648f, stripTop + g.clipPointerTipY, 2f)
        near(69f, g.leftAnchorX, 1f)
        near(1010.5f, g.rightAnchorX, 1f)
    }

    @Test fun menuDiscMatchesGboards() {
        // Gboard's ⊞ disc: 102 px at x 18-119, y 1530-1631 (centre 69, 1581), in every bar state.
        assertEquals(51f, g.menuDiscRadius, 0.01f)
        // Centred on the bar's left anchor, within a pixel of Gboard's.
        near(69f, g.menuDiscCenterX, 1f)
        near(1581f, stripTop + g.rowCenter, 1f)
        assertEquals(g.leftAnchorX, g.menuDiscCenterX, 0f)
        // One-handed it follows the bar's control scale: Gboard's 95-96 px disc centred 64.5 px in.
        val s = OneHandedGeometry.STRIP_CONTROL_SCALE
        val oh = StripGeometry(948f, 143f, 3f, 330f / 411f, 60f, 6f, controlScale = s)
        near(48f, oh.menuDiscRadius, 0.5f)
        assertEquals(51f * s, oh.menuDiscRadius, 0.01f)
        near(64.5f, oh.menuDiscCenterX, 0.5f)
    }
}
