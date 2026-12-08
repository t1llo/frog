package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Gboard's emoji search measured on its captures (query "cat", 1080 x 2412 px at density 3): the
 * window starts at y 912 and the keyboard (strip and letters) at y 1515, where it sits when typing.
 */
class EmojiSearchLayoutTest {
    private val d = 3f
    private val top = 912f
    private val eps = 1f

    @Test fun caretSitsRightAfterTheQueryLikeGboards() {
        // emoji_search__gboard: 'cat' from x 145 (text origin 144 = card 24 + 40 dp), caret x 210-215.
        val textX = EmojiSearchLayout.cardLeft(d) + EmojiSearchLayout.QUERY_X_DP * d
        assertEquals(144f, textX, 0.01f)
        // Frog's "cat" advances 66.x px at 16 sp (its caret sat at 213 with a 3 px gap).
        for (advance in listOf(66.0f, 66.3f, 66.9f)) assertEquals(210f, EmojiSearchLayout.caretX(textX, advance), 0.01f)
        assertEquals(144f, EmojiSearchLayout.caretX(textX, 0f), 0.01f)
    }

    @Test fun searchAreaEndsAtTheKeyboardsTop() {
        assertEquals(603f, EmojiSearchLayout.HEIGHT_DP * d, eps)
        assertEquals(1515f, top + EmojiSearchLayout.HEIGHT_DP * d, eps)
    }

    @Test fun headerHasTheBackCircleAndTitle() {
        // The back circle spans x 24-125, y 942-1043.
        assertEquals(75f, EmojiSearchLayout.BACK_CX_DP * d, eps)
        assertEquals(993f, top + EmojiSearchLayout.HEADER_DP * d / 2f, eps)
        assertEquals(102f, 2f * EmojiSearchLayout.BACK_RADIUS_DP * d, eps)
        // "Search emoji": S from x 158 (2 px of side bearing), its caps 969-1013.
        assertEquals(156f, EmojiSearchLayout.TITLE_X_DP * d, eps)
        assertEquals(1013.5f, top + EmojiSearchLayout.TITLE_BASELINE_DP * d, eps)
    }

    @Test fun cardHoldsResultsDividerAndField() {
        assertEquals(24f, EmojiSearchLayout.cardLeft(d), eps)
        assertEquals(1056f, EmojiSearchLayout.cardRight(1080f, d), eps)
        assertEquals(1074f, top + EmojiSearchLayout.cardTop(d), eps)
        assertEquals(1503f, top + EmojiSearchLayout.cardBottom(d), eps)
        assertEquals(48f, EmojiSearchLayout.CARD_RADIUS_DP * d, eps)
        // Divider at y 1392-1394, the field row below it centred on 1449.
        assertEquals(1392f, top + EmojiSearchLayout.dividerTop(d), eps)
        assertEquals(3f, EmojiSearchLayout.DIVIDER_DP * d, eps)
        assertEquals(1449f, top + EmojiSearchLayout.fieldCenterY(d), eps)
        // Magnifier centred at x 86, the query from x 146, the clear button's 46 px circle at x 999.
        assertEquals(86f, 24f + EmojiSearchLayout.MAGNIFIER_CX_DP * d, eps)
        assertEquals(144f, 24f + EmojiSearchLayout.QUERY_X_DP * d, eps)
        assertEquals(999f, 1056f - EmojiSearchLayout.CLEAR_CX_FROM_RIGHT_DP * d, eps)
        assertEquals(46f, 2f * EmojiSearchLayout.CLEAR_RADIUS_DP * d, eps)
        // The caret: 2 dp wide, 70 px tall; the query's baseline 17 px under the field's centre.
        assertEquals(6f, EmojiSearchLayout.CARET_WIDTH_DP * d, eps)
        assertEquals(70f, EmojiSearchLayout.CARET_HEIGHT_DP * d, eps)
        assertEquals(1466f, top + EmojiSearchLayout.fieldCenterY(d) + EmojiSearchLayout.QUERY_BASELINE_DP * d, eps)
    }

    @Test fun resultsFillTwoRowsColumnByColumn() {
        val cardLeft = EmojiSearchLayout.cardLeft(d)
        val cardTop = top + EmojiSearchLayout.cardTop(d)
        // Gboard's first column is centred on x 92.5, the next ones 137 px apart; rows on y 1153.5 and 1312.5.
        assertEquals(92.5f, cardLeft + EmojiSearchLayout.resultCenterX(0, d), eps)
        assertEquals(92.5f, cardLeft + EmojiSearchLayout.resultCenterX(1, d), eps)
        assertEquals(229.5f, cardLeft + EmojiSearchLayout.resultCenterX(2, d), eps)
        assertEquals(914.5f, cardLeft + EmojiSearchLayout.resultCenterX(12, d), eps)
        assertEquals(1153.5f, cardTop + EmojiSearchLayout.resultCenterY(0, d), eps)
        assertEquals(1312.5f, cardTop + EmojiSearchLayout.resultCenterY(1, d), eps)
        assertEquals(1153.5f, cardTop + EmojiSearchLayout.resultCenterY(2, d), eps)
        assertEquals(0, EmojiSearchLayout.resultColumn(1))
        assertEquals(1, EmojiSearchLayout.resultRow(1))
        assertEquals(8, EmojiSearchLayout.columns(16))
        assertEquals(8, EmojiSearchLayout.columns(15))
        // Seven and a half columns show in the 1032 px card, so the strip visibly scrolls.
        val shown = (EmojiSearchLayout.cardRight(1080f, d) - cardLeft) / (EmojiSearchLayout.RESULT_PITCH_DP * d)
        assertTrue("columns shown $shown", shown in 7.2f..7.8f)
        assertEquals(8 * 137f, EmojiSearchLayout.contentWidth(16, d), eps)
    }

    @Test fun resultColumnsAre137PxApartAsMeasured() {
        // Ink centres on both captures: 92.5, 229, 366.5, 503, 640.5, 776, 914.5 (137.0 apart, not 137.5).
        val cardLeft = EmojiSearchLayout.cardLeft(d)
        val measured = floatArrayOf(92.5f, 229f, 366.5f, 503f, 640.5f, 776f, 914.5f)
        for (col in measured.indices) {
            assertEquals("column $col", measured[col], cardLeft + EmojiSearchLayout.resultCenterX(col * 2, d), 1.5f)
        }
        // The eighth column is cut by the card's right edge (x 1055), hinting at the scroll.
        val eighth = cardLeft + EmojiSearchLayout.resultCenterX(14, d)
        assertEquals(1051.5f, eighth, eps)
        assertTrue(eighth < EmojiSearchLayout.cardRight(1080f, d))
    }

    @Test fun theFullSearchFitsAboveAPortraitKeyboard() {
        // Portrait: 603 px of room from y 912 to the keyboard at 1515.
        assertEquals(EmojiSearchLayout.Fit.FULL, EmojiSearchLayout.fit(603, d))
        assertEquals(EmojiSearchLayout.Fit.FULL, EmojiSearchLayout.fit(Int.MAX_VALUE, d))
        assertEquals(603f, EmojiSearchLayout.heightDp(EmojiSearchLayout.Fit.FULL) * d, eps)
        assertEquals(1074f, top + EmojiSearchLayout.cardTop(d, EmojiSearchLayout.Fit.FULL), eps)
    }

    @Test fun aShortWindowDropsTheHeaderThenARow() {
        val card = EmojiSearchLayout.Fit.CARD
        val row = EmojiSearchLayout.Fit.ROW
        // One pixel short of the full search: the card alone, 12 + 429 + 12 px.
        assertEquals(card, EmojiSearchLayout.fit(602, d))
        assertEquals(453f, EmojiSearchLayout.heightDp(card) * d, eps)
        assertEquals(card, EmojiSearchLayout.fit(453, d))
        assertEquals(12f, EmojiSearchLayout.cardTop(d, card), eps)
        assertEquals(441f, EmojiSearchLayout.cardBottom(d, card), eps)
        assertEquals(12f + 318f, EmojiSearchLayout.dividerTop(d, card), eps)
        // Less room still (a landscape phone): one row of results.
        assertEquals(row, EmojiSearchLayout.fit(452, d))
        assertEquals(294f, EmojiSearchLayout.heightDp(row) * d, eps)
        assertEquals(12f + 159f, EmojiSearchLayout.dividerTop(d, row), eps)
        assertEquals(12f + 159f + 3f + 54f, EmojiSearchLayout.fieldCenterY(d, row), eps)
        assertEquals(282f, EmojiSearchLayout.cardBottom(d, row), eps)
        // Nothing fits: the smallest, which the frame then keeps off the keyboard as best it can.
        assertEquals(row, EmojiSearchLayout.fit(100, d))
        assertEquals(row, EmojiSearchLayout.fit(0, d))
        // Every fit ends 4 dp above the keyboard.
        for (f in EmojiSearchLayout.Fit.entries) {
            assertEquals(
                EmojiSearchLayout.heightDp(f) * d - EmojiSearchLayout.BOTTOM_GAP_DP * d,
                EmojiSearchLayout.cardBottom(d, f),
                eps,
            )
        }
    }

    @Test fun oneRowOfResultsFillsColumnsOneByOne() {
        assertEquals(3, EmojiSearchLayout.resultColumn(3, rows = 1))
        assertEquals(0, EmojiSearchLayout.resultRow(3, rows = 1))
        assertEquals(16, EmojiSearchLayout.columns(16, rows = 1))
        assertEquals(16 * 137f, EmojiSearchLayout.contentWidth(16, d, rows = 1), eps)
        assertEquals(79.5f, EmojiSearchLayout.resultCenterY(5, d, rows = 1), eps)
        assertEquals(2, EmojiSearchLayout.resultAt(2 * 137f + 10f, 100f, 16, d, rows = 1))
        // Below the single row is the divider, not a result.
        assertEquals(-1, EmojiSearchLayout.resultAt(10f, 160f, 16, d, rows = 1))
    }

    @Test fun resultHitsFollowTheColumns() {
        assertEquals(0, EmojiSearchLayout.resultAt(60f, 50f, 16, d))
        assertEquals(1, EmojiSearchLayout.resultAt(60f, 200f, 16, d))
        assertEquals(2, EmojiSearchLayout.resultAt(140f, 50f, 16, d))
        assertEquals(15, EmojiSearchLayout.resultAt(7 * 137f + 10f, 300f, 16, d))
        // Past the last result, above or below the rows: nothing.
        assertEquals(-1, EmojiSearchLayout.resultAt(140f, 200f, 3, d))
        assertEquals(-1, EmojiSearchLayout.resultAt(60f, 318f, 16, d))
        assertEquals(-1, EmojiSearchLayout.resultAt(-1f, 10f, 16, d))
    }

    @Test fun searchLettersHaveNoEmojiKey() {
        val letters = Layouts.letters(FieldKind.TEXT, numberRow = false)
        assertTrue(letters.rows.last().any { it.type == KeyType.EMOJI })
        val search = Layouts.emojiSearch(letters)
        val bottom = search.rows.last()
        assertFalse(bottom.any { it.type == KeyType.EMOJI || it.type == KeyType.LANGUAGE })
        // ?123 , space . enter: the space bar takes the emoji key's room, so the row keeps its width.
        assertEquals(
            listOf(KeyType.TO_SYMBOLS, KeyType.CHAR, KeyType.SPACE, KeyType.CHAR, KeyType.ENTER),
            bottom.map { it.type },
        )
        val before = letters.rows.last().sumOf { it.width.toDouble() }
        assertEquals(before, bottom.sumOf { it.width.toDouble() }, 1e-4)
        val space = { l: KeyboardLayout -> l.rows.last().first { it.type == KeyType.SPACE }.width }
        assertEquals(space(letters) + 1f, space(search), 1e-4f)
        // Same letters, same name (Shift and the symbol pages treat it as the letters page).
        assertEquals("letters", search.name)
        assertEquals(letters.rows.dropLast(1), search.rows.dropLast(1))
        assertEquals(letters.units, search.units, 1e-4f)
    }

    @Test fun searchLettersDropTheGlobeAndTheCommasEmojiShortcut() {
        val letters = Layouts.letters(FieldKind.TEXT, numberRow = true, showLanguageKey = true)
        val emojiShortcut = Choice.shortcut(ShortcutKind.EMOJI)
        assertTrue(letters.rows.last().any { emojiShortcut in it.more })
        val search = Layouts.emojiSearch(letters)
        val bottom = search.rows.last()
        assertFalse(bottom.any { it.type == KeyType.LANGUAGE })
        assertFalse(bottom.any { emojiShortcut in it.more })
        // The comma keeps its other shortcuts.
        val comma = bottom.first { it.text == "," }
        assertTrue(comma.more.contains(Choice.shortcut(ShortcutKind.SETTINGS)))
        assertTrue(search.hasNumberRow)
    }
}
