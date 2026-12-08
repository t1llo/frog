package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Label fitting against Gboard's measured ink boxes (reference pixels at 1080 px, 3 px = 1 dp): the
 * fit maths, checked by laying glyph boxes out the way Android applies letter spacing.
 */
class LabelMetricsTest {

    /** A glyph's ink and advance at the reference size, relative to its origin (y down). */
    private class Glyph(val left: Float, val top: Float, val right: Float, val bottom: Float, val advance: Float)

    /** Ink box of [glyphs] drawn centred at x = 0 (Paint.Align.CENTER) on baseline y = 0, scaled by [k]. */
    private fun inkBox(glyphs: List<Glyph>, k: Float, spacingPx: Float, originX: Float, baseline: Float): FloatArray {
        // Android: every glyph's advance grows by the spacing, half of it before the glyph.
        val total = glyphs.sumOf { (it.advance * k + spacingPx).toDouble() }.toFloat()
        var x = originX - total / 2f
        var l = Float.MAX_VALUE
        var r = -Float.MAX_VALUE
        var t = Float.MAX_VALUE
        var b = -Float.MAX_VALUE
        for (g in glyphs) {
            val gx = x + spacingPx / 2f
            l = minOf(l, gx + g.left * k)
            r = maxOf(r, gx + g.right * k)
            t = minOf(t, baseline + g.top * k)
            b = maxOf(b, baseline + g.bottom * k)
            x += g.advance * k + spacingPx
        }
        return floatArrayOf(l, t, r, b)
    }

    /** "=\<" at 1000 px, roughly as a medium sans draws it: the backslash reaches below the baseline. */
    private val moreSymbols = listOf(
        Glyph(60f, -470f, 520f, -150f, 580f),
        Glyph(20f, -740f, 380f, 90f, 400f),
        Glyph(70f, -560f, 520f, -40f, 590f),
    )

    private fun boundsOf(glyphs: List<Glyph>): FloatArray = inkBox(glyphs, 1f, 0f, 0f, 0f).let { box ->
        // Bounds relative to the label's own origin (its left edge), as Paint.getTextBounds reports them.
        val advance = glyphs.sumOf { it.advance.toDouble() }.toFloat()
        floatArrayOf(box[0] + advance / 2f, box[1], box[2] + advance / 2f, box[3], advance)
    }

    @Test
    fun fitReachesTheTargetBoxCentredOnTheKey() {
        val b = boundsOf(moreSymbols)
        val fit = LabelFitter.fit(b[0], b[1], b[2], b[3], b[4], 1000f, glyphs = 3, targetWidth = 73f, targetHeight = 37f)
        val k = fit.textSize / 1000f
        val cx = 85.5f
        val cy = 2033.5f
        val box = inkBox(moreSymbols, k, fit.letterSpacing * fit.textSize, cx + fit.dx, cy + fit.baselineDy)
        assertEquals("width", 73f, box[2] - box[0], 1e-3f)
        assertEquals("height", 37f, box[3] - box[1], 1e-3f)
        assertEquals("ink centred horizontally", cx, (box[0] + box[2]) / 2f, 1e-3f)
        assertEquals("ink centred vertically", cy, (box[1] + box[3]) / 2f, 1e-3f)
    }

    @Test
    fun narrowerTargetTightensTheSpacing() {
        // ?123 is 86 px wide on the bottom row and 96 px on symbols page 2, at about the same height.
        val glyphs = listOf(
            Glyph(40f, -740f, 470f, 10f, 520f), Glyph(60f, -720f, 330f, 0f, 520f),
            Glyph(40f, -730f, 470f, 0f, 520f), Glyph(35f, -730f, 480f, 10f, 520f),
        )
        val b = boundsOf(glyphs)
        val bottom = KeyLabels.SYMBOLS_KEY
        val row3 = KeyLabels.SYMBOLS_KEY_ROW3
        val tight = LabelFitter.fit(b[0], b[1], b[2], b[3], b[4], 1000f, 4, bottom.width, bottom.height)
        val wide = LabelFitter.fit(b[0], b[1], b[2], b[3], b[4], 1000f, 4, row3.width - row3.stroke, row3.height - row3.stroke)
        assertEquals(bottom.width, inkWidth(glyphs, tight), 1e-3f)
        assertEquals(row3.width - row3.stroke, inkWidth(glyphs, wide), 1e-3f)
        assert(wide.letterSpacing > tight.letterSpacing)
    }

    private fun inkWidth(glyphs: List<Glyph>, fit: LabelFit): Float {
        val box = inkBox(glyphs, fit.textSize / 1000f, fit.letterSpacing * fit.textSize, 0f, 0f)
        return box[2] - box[0]
    }

    @Test
    fun singleGlyphNeedsNoSpacing() {
        val fit = LabelFitter.fit(10f, -700f, 410f, 0f, 420f, 1000f, glyphs = 1, targetWidth = 30f, targetHeight = 35f)
        assertEquals(0f, fit.letterSpacing, 0f)
        assertEquals(50f, fit.textSize, 1e-3f)
        assertEquals(17.5f, fit.baselineDy, 1e-3f)
    }

    @Test
    fun blankLabelKeepsItsSize() {
        val fit = LabelFitter.fit(0f, 0f, 0f, 0f, 0f, 46f, glyphs = 1, targetWidth = 30f, targetHeight = 35f)
        assertEquals(46f, fit.textSize, 0f)
        assertEquals(0f, fit.letterSpacing, 0f)
    }

    @Test
    fun modifierBoxesAreGboards() {
        val more = KeyLabels.modifierBox(KeyType.TO_MORE_SYMBOLS, "=\\<", bottomRow = false)
        assertNotNull(more)
        assertEquals(73f, more!!.width, 0f)
        assertEquals(37f, more.height, 0f)
        // Gboard's bottom-row ?123 is 86 x 33 px on light and 90 x 34 on dark, on the same #C0C6DC key;
        // symbols page 2's is 96 px (asked 1 px wider: hinted at key size it draws up to 1 px narrower).
        val light = KeyLabels.modifierBox(KeyType.TO_SYMBOLS, "?123", bottomRow = true)!!
        assertEquals(86f, light.width, 0f)
        assertEquals(33f, light.height, 0f)
        val dark = KeyLabels.modifierBox(KeyType.TO_SYMBOLS, "?123", bottomRow = true, darkModeKey = true)!!
        assertEquals(90.5f, dark.width, 0f)
        assertEquals(34f, dark.height, 0f)
        assertEquals(97f, KeyLabels.modifierBox(KeyType.TO_SYMBOLS, "?123", bottomRow = false)!!.width, 0f)
        assertEquals(97f, KeyLabels.modifierBox(KeyType.TO_SYMBOLS, "?123", bottomRow = false, darkModeKey = true)!!.width, 0f)
        // ABC is 88 x 34 in both themes: asked half a pixel taller, its outline adding to the face.
        val abc = KeyLabels.modifierBox(KeyType.TO_LETTERS, "ABC", bottomRow = true)!!
        assertEquals(34.5f, abc.height, 0f)
        assertSame(abc, KeyLabels.modifierBox(KeyType.TO_LETTERS, "ABC", bottomRow = true, darkModeKey = true))
        // Labels Gboard has no measurement for keep the plain modifier size.
        assertNull(KeyLabels.modifierBox(KeyType.TO_LETTERS, "123", bottomRow = true))
        assertNull(KeyLabels.modifierBox(KeyType.TO_MORE_SYMBOLS, "*#", bottomRow = true))
    }

    @Test
    fun onlyGboardsDarkModeKeyTakesTheLargerQuestionLabel() {
        fun darkModeKey(style: KeyboardThemeStyle, dark: Boolean): Boolean {
            val p = KeyboardPalettes.fixedPalette(style, dark)
            return KeyLabels.darkModeKey(dark, p.modeKey, p.specialKey)
        }
        // Clean (and Dynamic Color, which reads the same roles from the wallpaper) on dark.
        assertTrue(darkModeKey(KeyboardThemeStyle.CLEAN, dark = true))
        assertFalse(darkModeKey(KeyboardThemeStyle.CLEAN, dark = false))
        // Every other dark theme draws ?123 on its function key, at the measured light size.
        val others = KeyboardThemeStyle.entries.filter { it != KeyboardThemeStyle.CLEAN && it != KeyboardThemeStyle.DYNAMIC && !it.isMine }
        for (style in others) for (dark in listOf(false, true)) assertFalse(style.id, darkModeKey(style, dark))
        val mine = KeyboardPalettes.customPalette(MyTheme(0xFF202124.toInt(), 0xFF3C4043.toInt(), 0xFF8AB4F8.toInt()))
        assertFalse(KeyLabels.darkModeKey(true, mine.modeKey, mine.specialKey))
    }

    @Test
    fun moreSymbolsLabelIsAsLargeAsGboards() {
        // keys_look 8: '=\<' within 10% of Gboard's 73 x 37 px (it was 62 x 33 at the plain modifier size).
        val box = KeyLabels.MORE_SYMBOLS_KEY
        val plain = KeyLabels.SYMBOLS_KEY
        assert(box.height / plain.height > 1.08f)
        // Its '=' and '<' sit 2 px higher and 1 px further right than a centred box (the '\' tops
        // out level with them): best unaligned IoU at this offset, 0.61 -> 0.77 on r04.
        assertEquals(1f, box.dx, 0f)
        assertEquals(-2f, box.dy, 0f)
    }

    @Test
    fun strokedBoxIsReachedWithItsOutline() {
        // An outline [stroke] wide adds half of it on every side, so the fill aims at the box less one
        // stroke; the offsets move the ink centre and everything scales with the view's unit.
        val unit = 2.5f
        val box = LabelBox(96f, 34f, stroke = 0.75f, dx = -0.5f, dy = -0.5f)
        val glyphs = listOf(
            Glyph(40f, -740f, 470f, 10f, 520f), Glyph(60f, -720f, 330f, 0f, 520f),
            Glyph(40f, -730f, 470f, 0f, 520f), Glyph(35f, -730f, 480f, 10f, 520f),
        )
        val b = boundsOf(glyphs)
        val fit = LabelFitter.fit(b[0], b[1], b[2], b[3], b[4], 1000f, 4, box, unit)
        assertEquals(0.75f * unit, fit.stroke, 1e-4f)
        val ink = inkBox(glyphs, fit.textSize / 1000f, fit.letterSpacing * fit.textSize, fit.dx, fit.baselineDy)
        assertEquals("width with the outline", 96f * unit, ink[2] - ink[0] + fit.stroke, 1e-3f)
        assertEquals("height with the outline", 34f * unit, ink[3] - ink[1] + fit.stroke, 1e-3f)
        assertEquals("x offset", -0.5f * unit, (ink[0] + ink[2]) / 2f, 1e-3f)
        assertEquals("y offset", -0.5f * unit, (ink[1] + ink[3]) / 2f, 1e-3f)
    }

    @Test
    fun fittedLabelsMatchGboardsBoxes() {
        // Gboard's ink boxes (px at 1080 px): 12 / 34 lines and the phone pad's "* #".
        assertEquals(50f, KeyLabels.NUM_KEY_TOP.width, 0f)
        assertEquals(29f, KeyLabels.NUM_KEY_TOP.height, 0f)
        assertEquals(51f, KeyLabels.NUM_KEY_BOTTOM.width, 0f)
        assertEquals(30f, KeyLabels.NUM_KEY_BOTTOM.height, 0f)
        // The lines' centres are 39.5 px apart, the pair centred on the key.
        assertEquals(39.5f, KeyLabels.NUM_KEY_BOTTOM.dy - KeyLabels.NUM_KEY_TOP.dy, 0f)
        // "* #" is asked 77 x 42 px for Gboard's 75 x 41: its hinted glyphs draw 76 x 40-42.
        assertEquals(77f, KeyLabels.PAD_SYMBOLS_KEY.width, 0f)
        assertEquals(42f, KeyLabels.PAD_SYMBOLS_KEY.height, 0f)
    }

    @Test
    fun spacingIsCorrectedAtTheDrawnSize() {
        // "=\<" at its fitted size measured 2 px narrower than the scaled 1000 px bounds predict
        // (Robolectric's native renderer, as on the device): the spacing makes up the 2 px over 2 gaps.
        val box = KeyLabels.MORE_SYMBOLS_KEY
        val fit = LabelFit(textSize = 51.46f, letterSpacing = -0.02f, dx = 1f, baselineDy = 18f)
        val target = box.width + LabelFitter.EDGE_FRINGE
        val fixed = LabelFitter.respace(fit, measuredWidth = target - 2f, box = box, unit = 1f, glyphs = 3)
        assertEquals(-0.02f + 2f / 2f / 51.46f, fixed.letterSpacing, 1e-6f)
        // Only the spacing changes.
        assertEquals(fit.textSize, fixed.textSize, 0f)
        assertEquals(fit.dx, fixed.dx, 0f)
        assertEquals(fit.baselineDy, fixed.baselineDy, 0f)
        // Measured at the box (plus its fringe) already: nothing to correct.
        assertEquals(fit.letterSpacing, LabelFitter.respace(fit, target, box, 1f, 3).letterSpacing, 1e-7f)
    }

    @Test
    fun respacingScalesWithTheUnitAndLeavesRoomForTheOutline() {
        val box = LabelBox(51f, 30f, stroke = 1f)
        val unit = 2f
        val fit = LabelFit(textSize = 100f, letterSpacing = 0.05f, dx = 0f, baselineDy = 0f, stroke = box.stroke * unit)
        // The fill aims at the box less one outline width (the outline adds half of it each side).
        val target = box.width * unit - fit.stroke + LabelFitter.EDGE_FRINGE
        val fixed = LabelFitter.respace(fit, measuredWidth = target + 4f, box = box, unit = unit, glyphs = 2)
        assertEquals(0.05f - 4f / 100f, fixed.letterSpacing, 1e-6f)
        assertEquals(fit.stroke, fixed.stroke, 0f)
    }

    @Test
    fun singleGlyphOrUnmeasuredLabelsAreNotRespaced() {
        val fit = LabelFit(40f, 0.01f, 0f, 0f)
        val box = LabelBox(30f, 30f)
        assertEquals(0.01f, LabelFitter.respace(fit, 20f, box, 1f, glyphs = 1).letterSpacing, 0f)
        assertEquals(0.01f, LabelFitter.respace(fit, 0f, box, 1f, glyphs = 3).letterSpacing, 0f)
        assertEquals(0.01f, LabelFitter.respace(LabelFit(0f, 0.01f, 0f, 0f), 20f, box, 1f, glyphs = 3).letterSpacing, 0f)
    }

    @Test
    fun textStandInGlyphsAreHeavierOnDark() {
        // Gboard draws , ✓ π ∆ _ and the pads' comma and dash as text, which renders heavier light on dark than a path does.
        val standIns = listOf(
            KeyGlyphs.Glyph.COMMA, KeyGlyphs.Glyph.CHECK, KeyGlyphs.Glyph.PI, KeyGlyphs.Glyph.DELTA,
            KeyGlyphs.Glyph.PAD_COMMA, KeyGlyphs.Glyph.UNDERSCORE, KeyGlyphs.Glyph.PAD_DASH,
        )
        for (g in standIns) {
            val light = KeyLabels.textGlyphWeight(g, dark = false)
            val dark = KeyLabels.textGlyphWeight(g, dark = true)
            assert(dark > light) { "$g: dark $dark, light $light" }
            // Under a pixel: the glyph's box grows by at most half a pixel each side.
            assert(dark < 1f) { "$g: $dark" }
        }
        // Icons Gboard draws as vectors too keep their weight in both themes, and so does the period.
        for (g in listOf(KeyGlyphs.Glyph.DELETE, KeyGlyphs.Glyph.SHIFT, KeyGlyphs.Glyph.ENTER, KeyGlyphs.Glyph.PERIOD)) {
            assertEquals(0f, KeyLabels.textGlyphWeight(g, dark = true), 0f)
            assertEquals(0f, KeyLabels.textGlyphWeight(g, dark = false), 0f)
        }
    }

    @Test
    fun cornerHintOneSitsFurthestIn() {
        // Gboard's "1" ends 2.75 px short of the other hints' flush-right ink, its "2" and "5" a little.
        assertEquals(-2.75f, KeyLabels.hintDx("1"), 0f)
        for (h in listOf("2", "3", "4", "5", "6", "7", "8", "9", "0", "é")) {
            val dx = KeyLabels.hintDx(h)
            assert(dx > KeyLabels.hintDx("1") && dx <= 0f) { "$h: $dx" }
        }
        assertEquals(0f, KeyLabels.hintDx("0"), 0f)
    }

    @Test
    fun copyrightIsAsTallAsTheRegisteredSign() {
        // Gboard draws both 34 px tall on r04's symbols page 2; with the key font's copyright.alt the
        // © matched its box exactly at ®'s height (it overshot a pixel at 1.03x).
        assertEquals(1f, KeyLabels.COPYRIGHT_GROW, 0f)
    }

    @Test
    fun emailAtIsLargerThanTheOtherBottomSymbols() {
        assertEquals(KeyLabels.BOTTOM_SYMBOL_SCALE, KeyLabels.bottomSymbolScale("/"), 0f)
        assertEquals(KeyLabels.BOTTOM_SYMBOL_SCALE, KeyLabels.bottomSymbolScale("<"), 0f)
        assert(KeyLabels.bottomSymbolScale("@") > KeyLabels.BOTTOM_SYMBOL_SCALE)
    }

    @Test
    fun inkIsCentredNotTheAdvance() {
        // A "k"-like glyph: stem at the left, 20 units of right bearing; its ink must move left.
        assertEquals(-25f, KeyLabels.inkCentreDx(left = 70f, right = 500f, advance = 520f), 1e-4f)
        // A symmetric glyph stays where its advance puts it.
        assertEquals(0f, KeyLabels.inkCentreDx(left = 40f, right = 480f, advance = 520f), 1e-4f)
        val k = Glyph(70f, -760f, 500f, 0f, 520f)
        val dx = KeyLabels.inkCentreDx(k.left, k.right, k.advance) * 0.05f
        val ink = inkBox(listOf(k), 0.05f, 0f, dx, 0f)
        assertEquals(0f, (ink[0] + ink[2]) / 2f, 1e-4f)
    }

    /**
     * Rendered against r04's rest_text and shift (both themes), every letter's ink centre lands within
     * a pixel of Gboard's once these shifts are added: r and k were 1.4-1.7 px left, G 2.6, C 1.7.
     */
    @Test
    fun lettersShiftToGboardsInkCentres() {
        assertEquals(1.5f, KeyLabels.letterGlyphDx("r"), 0f)
        assertEquals(1.5f, KeyLabels.letterGlyphDx("k"), 0f)
        assertEquals(2.5f, KeyLabels.letterGlyphDx("G"), 0f)
        assertEquals(-1.25f, KeyLabels.letterGlyphDx("j"), 0f)
        // Symmetric glyphs and everything unmeasured stay ink-centred.
        for (s in listOf("o", "w", "m", "O", "@", "1", "")) assertEquals(s, 0f, KeyLabels.letterGlyphDx(s), 0f)
        // Never more than Gboard's largest measured offset.
        for (c in ('a'..'z') + ('A'..'Z')) assert(kotlin.math.abs(KeyLabels.letterGlyphDx(c.toString())) <= 2.5f)
    }

    /**
     * Symbols-page and pad glyphs move whole pixels onto Gboard's ink (r04 symbols, symbols2,
     * rest_number and rest_phone, both themes): "#" 0.84 -> 0.90 unaligned IoU, "®" 0.59 -> 0.79,
     * pad "3" 0.76 -> 0.89. Labels draw at whole pixels, so anything smaller would be lost.
     */
    @Test
    fun symbolsAndPadDigitsShiftToGboardsInk() {
        assertEquals(-1f, KeyLabels.symbolsGlyphDx("8"), 0f)
        assertEquals(1f, KeyLabels.symbolsGlyphDx("#"), 0f)
        assertEquals(0f, KeyLabels.symbolsGlyphDx("1"), 0f)
        assertEquals(-1f, KeyLabels.padGlyphDx("3"), 0f)
        assertEquals(0f, KeyLabels.padGlyphDx("9"), 0f)
        // Pads don't take the letters' and symbols' table, nor the symbols' theirs.
        assertEquals(0f, KeyLabels.padGlyphDx("k"), 0f)
        assertEquals(1f, KeyLabels.glyphDy("("), 0f)
        assertEquals(2f, KeyLabels.glyphDy("®"), 0f)
        assertEquals(-1f, KeyLabels.glyphDy("\""), 0f)
        assertEquals(KeyLabels.CENT_DY, KeyLabels.glyphDy("¢"), 0f)
        for (s in listOf("a", "A", "1", "?", "")) assertEquals(s, 0f, KeyLabels.glyphDy(s), 0f)
        for (s in "1234567890@#\$_&-+()/*\"':;!?~`|•√π÷×§∆£¢€¥^°={}\\%©®™✓[]".map { it.toString() }) {
            assert(kotlin.math.abs(KeyLabels.symbolsGlyphDx(s)) <= 1f && kotlin.math.abs(KeyLabels.glyphDy(s)) <= 2f) { s }
        }
    }

    /**
     * Each table applies only where it was measured: letters on the letters page, symbols on the two
     * symbols pages (the letters page's number row keeps its digits ink-centred), digits on the pads.
     */
    @Test
    fun glyphShiftsApplyOnlyOnTheirOwnPage() {
        assertEquals(1.5f, KeyLabels.glyphShiftDx("k", "letters", pad = false, fittedFace = true), 0f)
        assertEquals(-1f, KeyLabels.glyphShiftDx("8", "symbols", pad = false, fittedFace = true), 0f)
        assertEquals(1f, KeyLabels.glyphShiftDx("®", "more", pad = false, fittedFace = true), 0f)
        assertEquals(-1f, KeyLabels.glyphShiftDx("3", "numbers", pad = true, fittedFace = true), 0f)
        for (d in "1234567890".map { it.toString() }) {
            assertEquals(d, 0f, KeyLabels.glyphShiftDx(d, "letters", pad = false, fittedFace = true), 0f)
        }
        assertEquals(1f, KeyLabels.glyphShiftDy("(", "symbols", fittedFace = true), 0f)
        assertEquals(0f, KeyLabels.glyphShiftDy("(", "letters", fittedFace = true), 0f)
        assertEquals(KeyLabels.CENT_DY, KeyLabels.glyphShiftDy("¢", "more", fittedFace = true), 0f)
        assertTrue(KeyLabels.vectorSemicolon(pad = false, fittedFace = true))
        assertFalse(KeyLabels.vectorSemicolon(pad = true, fittedFace = true))
    }

    /**
     * The bundled face's © (Flex's copyright.alt, scaled) sits above cap height, so the key and its
     * preview both place it by [KeyLabels.copyrightBaseline]: its ink is ®'s height with its top on
     * ®'s, at the key's size and at the preview's alike (key_label_regular at 1000 px: ® -750..-271.5,
     * © -905.5..-148.5, cap 716). The plain cap rule would draw it 1.6x too tall in the bubble.
     */
    @Test
    fun copyrightPreviewIsTheKeysRaisedGlyphScaledUp() {
        val regTop = -750f
        val regBottom = -271.5f
        val copyTop = -905.5f
        val copyBottom = -148.5f
        val cap = 716f
        // As KeyboardView.computeTextMetrics.
        val scale = (regBottom - regTop) / (copyBottom - copyTop) * KeyLabels.COPYRIGHT_GROW
        val rise = (regTop - copyTop * scale) / 1000f
        for (letterSize in listOf(60f, 60f * 1.167f, 100f)) {
            val letterCap = cap / 1000f * letterSize
            val baseline = KeyLabels.copyrightBaseline(letterCap, letterSize, rise)
            val size = letterSize * scale
            val inkTop = baseline + copyTop / 1000f * size
            val inkBottom = baseline + copyBottom / 1000f * size
            val regInkTop = letterCap / 2f + regTop / 1000f * letterSize
            val regInkBottom = letterCap / 2f + regBottom / 1000f * letterSize
            assertEquals(regInkTop, inkTop, 1e-3f)
            assertEquals(regInkBottom - regInkTop, inkBottom - inkTop, 1e-3f)
        }
    }

    /**
     * With the device's own Google Sans Text (Pixel firmware, Gboard's face) the keys draw Gboard's
     * glyphs as they are: no shift, and ';' goes through drawText, not the fitted vector.
     */
    @Test
    fun gboardsOwnFaceTakesNoGlyphCorrections() {
        val labels = (('a'..'z') + ('A'..'Z')).map { it.toString() } +
            "1234567890@#\$_&-+()/*\"':;!?~`|•√π÷×§∆£¢€¥^°={}\\%©®™✓[]".map { it.toString() }
        for (page in listOf("letters", "symbols", "more", "numbers")) for (s in labels) {
            assertEquals("$page $s", 0f, KeyLabels.glyphShiftDx(s, page, pad = page == "numbers", fittedFace = false), 0f)
            assertEquals("$page $s", 0f, KeyLabels.glyphShiftDy(s, page, fittedFace = false), 0f)
        }
        assertFalse(KeyLabels.vectorSemicolon(pad = false, fittedFace = false))
    }
}
