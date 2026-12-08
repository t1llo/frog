package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

/**
 * Key rects against Gboard measured on a 1080 x 2412 px, 480 dpi (360 dp) screen. Expected values are
 * pixel edges relative to the key view (Gboard's first key row starts at y = 1671 on the capture),
 * right/bottom exclusive.
 */
class KeyboardGeometryTest {

    private val ref = KeyboardMetrics(density = 3f, widthDp = 360f, heightDp = 804f)

    private fun near(expected: Int, actual: Float, what: String) =
        assertTrue("$what: expected $expected ±1, was $actual", abs(expected - actual) <= 1f)

    private fun assertRow(expected: List<Pair<Int, Int>>, row: List<KeyBox>, what: String) {
        assertEquals("$what key count", expected.size, row.size)
        expected.forEachIndexed { i, (l, r) ->
            near(l, row[i].face.left, "$what key $i left")
            near(r, row[i].face.right, "$what key $i right")
        }
    }

    private val gboardRow1 = listOf(13 to 105, 119 to 211, 225 to 318, 332 to 425, 439 to 532, 546 to 639, 653 to 746, 760 to 853, 867 to 960, 974 to 1067)
    private val gboardRow2 = listOf(67 to 159, 173 to 265, 279 to 371, 385 to 478, 492 to 585, 599 to 692, 706 to 799, 813 to 906, 920 to 1013)
    private val gboardRow3 = listOf(13 to 159) + gboardRow2.subList(1, 8) + listOf(920 to 1067)
    private val gboardRow4 = listOf(13 to 159, 173 to 265, 279 to 371, 385 to 799, 813 to 906, 920 to 1067)
    private val gboardBands = listOf(0 to 121, 151 to 272, 302 to 424, 454 to 579)

    @Test
    fun stripMatchesGboard() {
        assertEquals(156f, ref.stripHeight, 0.5f)
        // Gboard's strip icons and suggestions are centred 65.5 px below the keyboard top, not at 78.
        assertEquals(65.5f, ref.stripRowCenter, 0.5f)
        assertEquals(65.5f, KeyboardMetrics(density = 2.625f, widthDp = 411f, heightDp = 914f).stripRowCenter, 1f)
    }

    @Test
    fun lettersMatchGboardAt360dp() {
        val grid = KeyboardGeometry.layout(Layouts.letters(FieldKind.TEXT, numberRow = false), 1080, ref)
        assertEquals(597, grid.height)
        assertRow(gboardRow1, grid.rows[0], "row1")
        assertRow(gboardRow2, grid.rows[1], "row2")
        assertRow(gboardRow3, grid.rows[2], "row3")
        assertRow(gboardRow4, grid.rows[3], "row4")
        gboardBands.forEachIndexed { r, (top, bottom) ->
            grid.rows[r].forEach {
                near(top, it.face.top, "row ${r + 1} top")
                near(bottom, it.face.bottom, "row ${r + 1} bottom")
            }
        }
        // Total keyboard above a 48 dp nav area: Gboard's top edge is at y = 1515 of 2412.
        assertEquals(1515f, 2412f - 144f - grid.height - ref.stripHeight, 1f)
    }

    private fun assertColumns(expected: List<Pair<Int, Int>>, row: List<KeyBox>, what: String) {
        assertEquals("$what key count", expected.size, row.size)
        assertEquals(what, expected, row.map { it.face.left.toInt() to it.face.right.toInt() })
        row.forEach { assertTrue(what, it.face.left % 1f == 0f && it.face.right % 1f == 0f) }
    }

    /**
     * Every docked key face lands on Gboard's own pixel columns (r04 captures, 1080 px, dark theme,
     * right edges exclusive), on every page and field: cells are whole pixels shared out
     * LinearLayout-style, so row 1 is 106, 106, then 107 px cells, not floor(13 + 106.8 i).
     */
    @Test
    fun dockedFacesFallOnGboardsPixelColumnsExactly() {
        val passwordBottom = listOf(13 to 159, 173 to 265, 279 to 799, 813 to 906, 920 to 1067)
        val pad = listOf(13 to 266, 280 to 533, 547 to 800, 814 to 1067)
        for (field in listOf(FieldKind.TEXT, FieldKind.EMAIL, FieldKind.URL)) {
            val rows = KeyboardGeometry.layout(Layouts.letters(field, numberRow = false), 1080, ref).rows
            assertColumns(gboardRow1, rows[0], "$field row1")
            assertColumns(gboardRow2, rows[1], "$field row2")
            assertColumns(gboardRow3, rows[2], "$field row3")
            assertColumns(gboardRow4, rows[3], "$field bottom")
        }
        val password = KeyboardGeometry.layout(Layouts.letters(FieldKind.PASSWORD, numberRow = false), 1080, ref).rows
        assertColumns(passwordBottom, password[3], "password bottom")
        for (page in listOf(Layouts.symbols(FieldKind.TEXT), Layouts.moreSymbols(FieldKind.TEXT))) {
            val rows = KeyboardGeometry.layout(page, 1080, ref).rows
            assertColumns(gboardRow1, rows[0], "${page.name} row1")
            assertColumns(gboardRow1, rows[1], "${page.name} row2")
            assertColumns(gboardRow3, rows[2], "${page.name} row3")
            assertColumns(gboardRow4, rows[3], "${page.name} bottom")
        }
        for (phone in listOf(false, true)) {
            KeyboardGeometry.layout(Layouts.numbers(phone), 1080, ref).rows.forEach { assertColumns(pad, it, "pad phone=$phone") }
        }
    }

    @Test
    fun cellsShareLeftoverPixelsToTheRight() {
        val edges = KeyboardGeometry.cellEdges(List(10) { Key.char("a") }, 6f, 1074f)
        assertEquals(listOf(6, 112, 218, 325, 432, 539, 646, 753, 860, 967, 1074), edges.map { it.toInt() })
        // An indented row's span rounds inwards to whole pixels: 59.4..1020.6 becomes 60..1020.
        val nine = KeyboardGeometry.cellEdges(List(9) { Key.char("a") }, 59.4f, 1020.6f)
        assertEquals(listOf(60, 166, 272, 378, 485, 592, 699, 806, 913, 1020), nine.map { it.toInt() })
        // Unequal widths: the space bar's 4 units take their share of what is left (427.2 -> 428 px).
        val bottom = Layouts.letters(FieldKind.TEXT, numberRow = false).rows[3]
        assertEquals(listOf(6, 166, 272, 378, 806, 913, 1074), KeyboardGeometry.cellEdges(bottom, 6f, 1074f).map { it.toInt() })
    }

    @Test
    fun sameKeyboardPixelsOnA411dpPixel() {
        val pixel = KeyboardMetrics(density = 2.625f, widthDp = 411f, heightDp = 914f)
        val grid = KeyboardGeometry.layout(Layouts.letters(FieldKind.TEXT, numberRow = false), 1080, pixel)
        assertEquals(597f, grid.height.toFloat(), 1f)
        assertEquals(156f, pixel.stripHeight, 1f)
        assertRow(gboardRow1, grid.rows[0], "row1")
        assertRow(gboardRow4, grid.rows[3], "row4")
    }

    @Test
    fun hitAreasTileTheViewWithoutGaps() {
        val grid = KeyboardGeometry.layout(Layouts.letters(FieldKind.TEXT, numberRow = false), 1080, ref)
        grid.rows.forEachIndexed { r, row ->
            assertEquals(0f, row.first().hit.left, 0f)
            assertEquals(1080f, row.last().hit.right, 0f)
            row.zipWithNext().forEach { (a, b) -> assertEquals(a.hit.right, b.hit.left, 0f) }
            if (r > 0) assertEquals(grid.rows[r - 1][0].hit.bottom, row[0].hit.top, 0f)
            row.forEach { assertTrue(it.hit.left <= it.face.left && it.hit.right >= it.face.right) }
        }
        assertEquals(0f, grid.rows.first()[0].hit.top, 0f)
        assertEquals(grid.height.toFloat(), grid.rows.last()[0].hit.bottom, 0f)
    }

    @Test
    fun numpadMatchesGboard() {
        val grid = KeyboardGeometry.layout(Layouts.numbers(phone = false), 1080, ref)
        assertEquals(621, grid.height)
        val cols = listOf(13 to 266, 280 to 533, 547 to 800, 814 to 1067)
        val bands = listOf(24 to 155, 173 to 304, 322 to 453, 471 to 603)
        grid.rows.forEachIndexed { r, row ->
            assertRow(cols, row, "numpad row $r")
            row.forEach {
                near(bands[r].first, it.face.top, "numpad row $r top")
                near(bands[r].second, it.face.bottom, "numpad row $r bottom")
            }
        }
        assertEquals(grid.height, KeyboardGeometry.layout(Layouts.numbers(phone = true), 1080, ref).height)
    }

    @Test
    fun symbolsKeepTheLettersHeightWithTheNumberRowOn() {
        val letters = Layouts.letters(FieldKind.TEXT, numberRow = true)
        val reference = KeyboardGeometry.rowWeights(letters)
        val lettersHeight = KeyboardGeometry.layout(letters, 1080, ref, reference).height
        for (page in listOf(Layouts.symbols(FieldKind.TEXT), Layouts.moreSymbols(FieldKind.TEXT), Layouts.numbers(false, allowReturnToLetters = true))) {
            val grid = KeyboardGeometry.layout(page, 1080, ref, reference)
            assertEquals(page.name, lettersHeight, grid.height)
            // The stretched rows end where the letters' bottom row ends.
            assertEquals(page.name, 579f + 0.8f * 151.33f, grid.rows.last()[0].face.bottom, 1.5f)
        }
        // Number row is shorter than a letter row, so the keyboard grows by less than one row.
        assertTrue(lettersHeight - 597 < 151)
        assertTrue(lettersHeight - 597 > 100)
    }

    @Test
    fun symbolsShownBeforeLettersStillUseTheLettersHeight() {
        // A rebuilt view can open straight on symbols; the reference comes from the field's letters page.
        val letters = Layouts.letters(FieldKind.TEXT, numberRow = true)
        val lettersHeight = KeyboardGeometry.layout(letters, 1080, ref, KeyboardGeometry.referenceWeights(letters, letters)).height
        val symbols = Layouts.symbols(FieldKind.TEXT)
        val grid = KeyboardGeometry.layout(symbols, 1080, ref, KeyboardGeometry.referenceWeights(symbols, letters))
        assertEquals(lettersHeight, grid.height)
        // Stand-alone pads keep their own geometry whatever the letters page is.
        val pad = Layouts.numbers(phone = false)
        assertEquals(null, KeyboardGeometry.referenceWeights(pad, letters))
        assertEquals(621, KeyboardGeometry.layout(pad, 1080, ref, KeyboardGeometry.referenceWeights(pad, letters)).height)
    }

    @Test
    fun elevenColumnRowsKeepFacesOnScreen() {
        val grid = KeyboardGeometry.layout(Layouts.letters(FieldKind.TEXT, false, KeyLayout.QWERTZ_UMLAUT), 1080, ref)
        assertEquals(11, grid.rows[0].size)
        assertEquals(11f, grid.rows[0].first().face.left, 0f)
        assertEquals(1068f, grid.rows[0].last().face.right, 0f)
        grid.rows[0].zipWithNext().forEach { (a, b) -> assertTrue(b.face.left - a.face.right in 9f..12f) }
    }

    @Test
    fun landscapeAndShortWindowsAreCapped() {
        val land = KeyboardMetrics(density = 2.625f, widthDp = 800f, heightDp = 360f)
        val grid = KeyboardGeometry.layout(Layouts.letters(FieldKind.TEXT, numberRow = false), 2100, land)
        val bodyDp = (land.stripHeight + grid.height) / land.density
        assertTrue("landscape body $bodyDp dp", bodyDp <= 0.55f * 360f + 0.5f)
        assertTrue(land.capFactor < 1f)

        val split = KeyboardMetrics(density = 3f, widthDp = 360f, heightDp = 400f)
        val splitGrid = KeyboardGeometry.layout(Layouts.letters(FieldKind.TEXT, numberRow = false), 1080, split)
        assertTrue((split.stripHeight + splitGrid.height) / split.density <= 200.5f)

        // The number row must not push the keyboard past the cap, and symbols keep the letters height.
        val withNumbers = Layouts.letters(FieldKind.TEXT, numberRow = true)
        val refWeights = KeyboardGeometry.rowWeights(withNumbers)
        val numGrid = KeyboardGeometry.layout(withNumbers, 2100, land, refWeights)
        val numBodyDp = (land.stripHeight + numGrid.height) / land.density
        assertTrue("landscape body with number row $numBodyDp dp", numBodyDp <= 0.55f * 360f + 0.5f)
        assertEquals(numGrid.height, KeyboardGeometry.layout(Layouts.symbols(FieldKind.TEXT), 2100, land, refWeights).height)
        assertTrue(numGrid.rows.last()[0].face.bottom <= numGrid.height)

        // A normal portrait phone is untouched by the cap, number row or not.
        assertEquals(1f, ref.capFactor, 0f)
        val portrait = KeyboardGeometry.layout(withNumbers, 1080, ref, refWeights)
        assertEquals(597f + 0.8f * 151.33f, portrait.height.toFloat(), 1f)
    }

    @Test
    fun heightPresetScalesRowsButNotTheStrip() {
        val tall = KeyboardMetrics(3f, 360f, 804f, KeyboardGeometry.presetFactor(KeyboardHeight.TALL))
        assertEquals(ref.stripHeight, tall.stripHeight, 0f)
        val h = KeyboardGeometry.layout(Layouts.letters(FieldKind.TEXT, false), 1080, tall).height
        assertTrue(h > 597 * 1.1f)
    }

    @Test
    fun passwordFieldsHideDigitHintsButKeepThemOnLongPress() {
        val row = Layouts.letters(FieldKind.PASSWORD, numberRow = false).rows[0]
        assertTrue(row.all { it.hint == null })
        assertEquals("1", row[0].popup.first())
        assertEquals("1", Layouts.letters(FieldKind.TEXT, numberRow = false).rows[0][0].hint)
    }

    @Test
    fun secondSymbolsPageMatchesGboard() {
        val page = Layouts.moreSymbols(FieldKind.TEXT)
        assertEquals("§", page.rows[0][8].text)
        assertEquals(listOf("£", "¢", "€", "¥"), page.rows[1].take(4).map { it.text })
        val chars = page.rows[3].filter { it.type == KeyType.CHAR }.map { it.text }
        assertEquals(listOf("<", ">"), chars)
    }

    @Test
    fun phonePadHasLettersAndPlusOnZero() {
        val pad = Layouts.numbers(phone = true)
        assertTrue(pad.standalonePad && pad.padStyle)
        assertEquals("ABC", pad.rows[0][1].sub)
        assertEquals(listOf("+"), pad.rows[3][1].popup)
        assertEquals(KeyType.TO_MORE_SYMBOLS, pad.rows[3][0].type)
        assertEquals("phone_symbols", Layouts.moreSymbols(FieldKind.PHONE).name)
        assertEquals("numbers", Layouts.letters(FieldKind.PHONE, numberRow = false).name)
    }

    /**
     * Phone pad label anchors against Gboard's ink centres at 1080 px: digits 22.5 px left of the face
     * centre ("1" too, "0" 26 px), letter groups and the "+" about 63 px right of it.
     */
    @Test
    fun phonePadLabelsSitWhereGboardsDo() {
        val pad = Layouts.numbers(phone = true)
        val grid = KeyboardGeometry.layout(pad, 1080, ref)
        val unit = ref.glyph(1f / 3f)
        assertEquals(1f, unit, 1e-4f)
        // Gboard, measured: (row, col) to (digit ink centre x, caption ink centre x or null).
        val gboard = mapOf(
            (0 to 0) to (117f to null),
            (0 to 1) to (384f to 469.8f),
            (0 to 2) to (651f to 736.8f),
            (1 to 0) to (117f to 202.8f),
            (2 to 2) to (651f to 736.8f),
            (3 to 1) to (380.5f to 469.5f),
        )
        for ((at, expected) in gboard) {
            val (r, c) = at
            val key = pad.rows[r][c]
            val cx = grid.rows[r][c].face.centerX
            val digitX = KeyLabels.padDigitX(cx, key.text, unit)
            assertTrue("digit ${key.text}: expected ${expected.first} ±2, was $digitX", abs(expected.first - digitX) <= 2f)
            val caption = expected.second
            if (caption == null) {
                assertEquals("\"1\" has no letters", "", key.sub)
            } else {
                val captionX = KeyLabels.padCaptionX(cx, unit)
                assertTrue("caption ${key.sub}: expected $caption ±2, was $captionX", abs(caption - captionX) <= 2f)
            }
        }
    }
}
