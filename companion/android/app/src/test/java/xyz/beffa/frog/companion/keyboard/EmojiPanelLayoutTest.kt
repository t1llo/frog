package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Positions measured on Gboard's emoji panel captures (1080 x 2412 px, 360 dp at density 3). */
class EmojiPanelLayoutTest {
    private val eps = 1f

    @Test fun panelRisesGboardsHeightAboveTheKeyboard() {
        // 1080 px at density 2.625 (411 dp) and at density 3 (360 dp): Gboard's +372 px either way.
        val m411 = KeyboardMetrics(2.625f, 411f, 870f)
        assertEquals(372, EmojiPanelLayout.extraHeight(m411.density, m411.rowScale, 753, m411.maxBodyPx / m411.maxBodyFraction, m411.landscape))
        val m360 = KeyboardMetrics(3f, 360f, 780f)
        assertEquals(372, EmojiPanelLayout.extraHeight(m360.density, m360.rowScale, 753, m360.maxBodyPx / m360.maxBodyFraction, m360.landscape))
        // With 45 dp (135 px) rows under a 25 dp label, the 859 px grid shows about 5.5 rows of emoji.
        val gridPx = 753 + 372 - 132 - 132
        val rows = (gridPx - 75) / 135f
        assertTrue("rows $rows", rows in 5.3f..6f)
    }

    @Test fun extraHeightFollowsAResizedKeyboard() {
        val tall = KeyboardMetrics(2.625f, 411f, 870f, heightFactor = 1.2f)
        assertEquals(446, EmojiPanelLayout.extraHeight(tall.density, tall.rowScale, 800, Float.MAX_VALUE, false))
        val short = KeyboardMetrics(2.625f, 411f, 870f, heightFactor = 0.8f)
        assertEquals(297, EmojiPanelLayout.extraHeight(short.density, short.rowScale, 700, Float.MAX_VALUE, false))
    }

    @Test fun extraHeightStaysWithinTheWindow() {
        // A short window leaves only what fits under 60 % of it; landscape gets nothing.
        assertEquals(1200 * 6 / 10 - 600, EmojiPanelLayout.extraHeight(3f, 1f, 600, 1200f, false))
        assertEquals(0, EmojiPanelLayout.extraHeight(3f, 1f, 900, 1200f, false))
        assertEquals(0, EmojiPanelLayout.extraHeight(3f, 1f, 500, 1080f, true))
    }

    @Test fun headerMatchesGboardPositions() {
        val h = EmojiPanelLayout.header(3f, 1f, titleWidth = 150f)
        assertEquals(80.5f, h.backCx, eps)
        assertEquals(162f, h.titleX, eps)
        assertEquals(376f, h.pillLeft, eps)
        assertEquals(706f, h.pillRight, eps)
        assertEquals(786.5f, h.tabCenter(0), eps)
        assertEquals(888.5f, h.tabCenter(1), eps)
        assertEquals(990.5f, h.tabCenter(2), eps)
        // The fourth tab is cut by the screen edge, so the row visibly scrolls (icons are 46 px wide).
        val fourth = h.tabCenter(3)
        assertTrue(fourth - 23f < 1080f && fourth + 23f > 1080f)
    }

    @Test fun headerScalesWithWidthAndMakesRoomForALongTitle() {
        val wide = EmojiPanelLayout.header(2.625f, 411f / 360f, titleWidth = 150f)
        assertEquals(376f, wide.pillLeft, eps) // the same 1080 px screen at another density
        val long = EmojiPanelLayout.header(3f, 1f, titleWidth = 300f)
        assertEquals(162f + 300f + 36f, long.pillLeft, eps)
        // Pill and tabs move together.
        assertEquals(long.pillLeft + 330f, long.pillRight, eps)
        assertEquals(786.5f + (long.pillLeft - 376f), long.tabCenter(0), eps)
    }

    @Test fun tabRowOnlyScrollsForATabOutOfView() {
        // Gboard at 1080 px: Recent, Smileys and People show whole unscrolled, so selecting People
        // (as when its skin-tone popup opens) leaves the search pill in view; Animals peeks past the edge.
        val h = EmojiPanelLayout.header(3f, 1f, titleWidth = 150f)
        val r = EmojiPanelLayout.TAB_RADIUS_DP * 3f
        for (tab in 0..2) assertTrue("tab $tab", EmojiPanelLayout.tabInView(h.tabCenter(tab), r, 0f, 1080f))
        assertFalse(EmojiPanelLayout.tabInView(h.tabCenter(3), r, 0f, 1080f))
        // Scrolled far right (Flags), going back to Smileys needs a scroll again.
        assertFalse(EmojiPanelLayout.tabInView(h.tabCenter(1), r, 900f, 1080f))
    }

    @Test fun bottomBarIsBalancedBetweenGboardsEdgeItems() {
        val c = EmojiPanelLayout.barCenters(1080f, 3f, 1f)
        assertEquals(5, c.size)
        assertEquals(74.5f, c[EmojiPanelLayout.BAR_ABC], eps)
        assertEquals(1001.5f, c[EmojiPanelLayout.BAR_DELETE], eps)
        assertEquals(306.25f, c[EmojiPanelLayout.BAR_SEARCH], eps)
        assertEquals(538f, c[EmojiPanelLayout.BAR_EMOJI], eps)
        assertEquals(769.75f, c[EmojiPanelLayout.BAR_EMOTICON], eps)
        // Gboard's selected tab: 115 x 108 px, fully rounded.
        assertEquals(115f, EmojiPanelLayout.SELECTION_WIDTH_DP * 3f, eps)
        assertEquals(108f, EmojiPanelLayout.SELECTION_HEIGHT_DP * 3f, eps)
    }

    @Test fun bottomBarHitsSplitHalfwayBetweenItems() {
        val c = EmojiPanelLayout.barCenters(1080f, 3f, 1f)
        assertEquals(EmojiPanelLayout.BAR_ABC, EmojiPanelLayout.barItemAt(0f, c))
        assertEquals(EmojiPanelLayout.BAR_ABC, EmojiPanelLayout.barItemAt(190f, c))
        assertEquals(EmojiPanelLayout.BAR_SEARCH, EmojiPanelLayout.barItemAt(191f, c))
        assertEquals(EmojiPanelLayout.BAR_EMOJI, EmojiPanelLayout.barItemAt(538f, c))
        assertEquals(EmojiPanelLayout.BAR_EMOTICON, EmojiPanelLayout.barItemAt(880f, c))
        assertEquals(EmojiPanelLayout.BAR_DELETE, EmojiPanelLayout.barItemAt(1079f, c))
    }

    @Test fun opensOnRecentsWhenThereAreAny() {
        // Recently used (tab 0) first, then the nine categories (tabs 1..9).
        val o = EmojiPanelLayout.opening(intArrayOf(0, 1, 2, 3), intArrayOf(5, 120, 300, 90))
        assertEquals(EmojiPanelLayout.TAB_RECENT, o.tab)
        assertEquals(0, o.section)
    }

    @Test fun opensOnSmileysWithoutRecents() {
        // The panel leaves the Recently used section out when it is empty...
        val absent = EmojiPanelLayout.opening(intArrayOf(1, 2, 3), intArrayOf(120, 300, 90))
        assertEquals(EmojiPanelLayout.TAB_SMILEYS, absent.tab)
        assertEquals(0, absent.section)
        // ...and an empty one is skipped as well.
        val empty = EmojiPanelLayout.opening(intArrayOf(0, 1, 2), intArrayOf(0, 120, 300))
        assertEquals(EmojiPanelLayout.TAB_SMILEYS, empty.tab)
        assertEquals(1, empty.section)
    }

    @Test fun opensOnRecentsWhereverTheSectionSits() {
        val o = EmojiPanelLayout.opening(intArrayOf(1, 0, 2), intArrayOf(120, 4, 300))
        assertEquals(EmojiPanelLayout.TAB_RECENT, o.tab)
        assertEquals(1, o.section)
    }

    @Test fun emptyGridHighlightsSmileysAndScrollsNowhere() {
        val o = EmojiPanelLayout.opening(IntArray(0), IntArray(0))
        assertEquals(EmojiPanelLayout.TAB_SMILEYS, o.tab)
        assertEquals(-1, o.section)
    }

    @Test fun gridLandsOnGboardsRowsAndBar() {
        // Header 1143-1275, first label's caps from y 1300, its emoji row 1352-1487, the bar from 2134.
        val sectionTop = 1275f
        assertEquals(77f, EmojiPanelLayout.SECTION_HEIGHT_DP * 3f, 0.01f)
        assertEquals(1352f, sectionTop + EmojiPanelLayout.SECTION_HEIGHT_DP * 3f, eps)
        assertEquals(134f, EmojiPanelLayout.BAR_HEIGHT_DP * 3f, 0.01f)
        // The dark capture with one recent emoji: the next label 212 px lower, rows 135 px apart.
        val second = sectionTop + (EmojiPanelLayout.SECTION_HEIGHT_DP + EmojiPanelLayout.ROW_HEIGHT_DP) * 3f
        assertEquals(1487f, second, eps)
        // Its first row's 93 px emoji are centred in 1564-1699: glyph tops at 1585, as Gboard's.
        assertEquals(1585f, second + EmojiPanelLayout.SECTION_HEIGHT_DP * 3f + (135f - 93f) / 2f, eps)
    }

    @Test fun rowsKeepGboardsWholePixelPitch() {
        // emoji__gboard (both themes): the plain faces' ink tops, 21 px under each 135 px row's top.
        val sectionTop = 1275f
        val inkTops = listOf(1373f, 1508f, 1643f, 1778f, 1913f, 2048f)
        inkTops.forEachIndexed { row, y -> assertEquals(y, EmojiPanelLayout.rowTop(sectionTop, row, 3f) + 21f, 0.5f) }
    }

    @Test fun sectionLabelTracksToGboardsWidth() {
        // "SMILEYS AND EMOTIONS" at 12 sp (36 px): Frog's ink ran x 38-540 at 0.102 em, Gboard's 37-529.
        val steps = "SMILEYS AND EMOTIONS".length - 1
        val textPx = 36f
        val oldWidth = 540f - 38f + 1f
        val width = oldWidth - steps * (0.102f - EmojiPanelLayout.LABEL_TRACKING_EM) * textPx
        assertEquals(529f - 37f + 1f, width, 1f)
        // The first glyph starts half a tracking step after the drawing x; it was at 38 with x 12.3 dp.
        val oldStart = 12.3f * 3f + 0.102f * textPx / 2f
        val start = EmojiPanelLayout.LABEL_X_DP * 3f + EmojiPanelLayout.LABEL_TRACKING_EM * textPx / 2f
        assertEquals(37f, 38f + (start - oldStart), 0.5f)
    }

    @Test fun skinToneMarkSitsInGboardsCorner() {
        // skin_tone__gboard: marks 12.5 px a side, right edges 129.75 / 246.75 / 362.75 for the first three
        // columns, bottoms 1485.75 for the row from 1352 (and every 135 px below it).
        assertEquals(12.5f, EmojiPanelLayout.MARK_SIZE_DP * 3f, 0.01f)
        val cellW = (1080f - 2 * 15f) / 9f
        listOf(129.75f, 246.75f, 362.75f).forEachIndexed { col, right ->
            assertEquals(right, EmojiPanelLayout.markRight(15f + (col + 0.5f) * cellW, 3f), 0.7f)
        }
        for (row in 0 until 5) {
            val cy = EmojiPanelLayout.rowTop(1275f, row, 3f) + 67.5f
            assertEquals(1485.75f + row * 135f, EmojiPanelLayout.markBottom(cy, 3f), 0.5f)
        }
    }

    @Test fun scrollThumbShowsOnOpeningThenFadesLikeThePlatforms() {
        // Opening holds it past Gboard's 1.2 s capture; a scroll later gets the platform's own delay.
        assertEquals(EmojiPanelLayout.OPEN_THUMB_MS.toInt(), EmojiPanelLayout.thumbDelay(1200, 0L))
        assertTrue(EmojiPanelLayout.thumbDelay(300, 1200L) + 1200L >= 1500L)
        assertTrue(EmojiPanelLayout.OPEN_THUMB_MS + 250L < 2000L)
        assertEquals(300, EmojiPanelLayout.thumbDelay(300, 5000L))
        assertEquals(300, EmojiPanelLayout.thumbDelay(300, -1L))
    }

    @Test fun tabJumpNeverWakesTheThumbEvenOnItsFlingFrame() {
        val gate = EmojiPanelLayout.ThumbGate()
        gate.jumpStarted()
        assertEquals("scrollTo's wake-up", -1, gate.delayFor(300, 10_000L))
        gate.jumpEnded()
        // ScrollView.computeScroll calls awakenScrollBars() before the override's scrollComputed() runs.
        assertEquals("the zero-velocity fling's first computeScroll", -1, gate.delayFor(300, 10_016L))
        gate.scrollComputed()
        // After that frame the jump is over: a finger scroll gets the platform's delay again.
        assertEquals(300, gate.delayFor(300, 10_200L))
    }

    @Test fun openingShowsTheThumbEvenRightAfterItsOwnJump() {
        val gate = EmojiPanelLayout.ThumbGate()
        // open() rebuilds (a jump to the opening section), then shows the thumb.
        gate.jumpStarted()
        gate.jumpEnded()
        assertEquals(EmojiPanelLayout.OPEN_THUMB_MS.toInt(), gate.opened(5_000L))
        assertEquals(-1, gate.delayFor(300, 5_016L))
        gate.scrollComputed()
        // A drag soon after opening keeps the opening hold; later ones get the platform's delay.
        assertEquals((EmojiPanelLayout.OPEN_THUMB_MS - 500L).toInt(), gate.delayFor(300, 5_500L))
        assertEquals(300, gate.delayFor(300, 9_000L))
    }

    @Test fun aTouchEndsAJumpsQuietWhenItsFlingWasNeverComputed() {
        val gate = EmojiPanelLayout.ThumbGate()
        gate.jumpStarted()
        gate.jumpEnded()
        // The finger's ACTION_DOWN aborts the fling before any frame computed it.
        gate.touched()
        assertEquals(300, gate.delayFor(300, 1_000L))
        // A computeScroll with no jump pending changes nothing.
        gate.scrollComputed()
        assertEquals(300, gate.delayFor(300, 1_100L))
    }

    /** The People tab's first cell, long-pressed at (71, 1413) in the captures: Gboard's popup. */
    private fun topRowPopup(anchorTop: Float = 1352f, rows: Int = 3, cols: Int = 6): EmojiPanelLayout.PopupBox {
        val density = 3f
        val gridCellW = (1080f - 2f * 5f * density) / 9f
        val frameTop = 1143f - KeyboardGeometry.OVERLAY_HEADROOM_DP * density
        return EmojiPanelLayout.variantPopup(
            anchorCx = 5f * density + gridCellW / 2f,
            anchorTop = anchorTop,
            rows = rows,
            cols = cols,
            cellW = EmojiPanelLayout.popupCellWidth(gridCellW),
            cellH = EmojiPanelLayout.ROW_HEIGHT_DP * density,
            pad = EmojiPanelLayout.POPUP_PAD_DP * density,
            margin = EmojiPanelLayout.POPUP_MARGIN_DP * density,
            width = 1080f,
            minTop = frameTop + EmojiPanelLayout.POPUP_MARGIN_DP * density,
            maxBottom = 2412f,
        )
    }

    @Test fun skinTonePopupSitsAboveTheCellLikeGboards() {
        val p = topRowPopup()
        assertEquals(6f, p.left, eps)
        assertEquals(863f, p.top, eps)
        assertEquals(786f, p.right, eps)
        assertEquals(1352f, p.bottom, eps)
        assertEquals(1f, p.scale, 0f)
        // 3 x 6 cells: centres 116 px apart from x 106, 135 px apart from y 972.5.
        assertEquals(106f, p.cellCenterX(0, 6, 6), eps)
        assertEquals(686f, p.cellCenterX(5, 6, 6), eps)
        assertEquals(972.5f, p.cellCenterY(0), eps)
        assertEquals(1242.5f, p.cellCenterY(2), eps)
    }

    @Test fun skinTonePopupFitsTheHeadroomBand() {
        // The window reaches 288 px above the panel's top (1143); the popup rises 280 px of it.
        val headroom = KeyboardGeometry.OVERLAY_HEADROOM_DP * 3f
        assertEquals(288f, headroom, eps)
        val p = topRowPopup()
        assertTrue(1143f - p.top <= headroom)
        assertEquals(280f, 1143f - p.top, eps)
    }

    @Test fun lowerRowPopupStillGoesAboveTheCell() {
        val p = topRowPopup(anchorTop = 1352f + 2 * 135f)
        assertEquals(1622f, p.bottom, eps)
        assertEquals(1133f, p.top, eps)
        // A single row of tones (waving hand) is one cell row tall, still above the cell.
        val one = topRowPopup(anchorTop = 1622f, rows = 1)
        assertEquals(1622f, one.bottom, eps)
        assertEquals(1622f - 135f - 84f, one.top, eps)
    }

    @Test fun popupNeverPreselectsAVariant() {
        // It opens above the finger, not under it, and a finger held still selects nothing.
        val p = topRowPopup()
        val fingerY = 1413f
        assertTrue(fingerY > p.bottom)
        val gesture = VariantPopupGesture(slop = 24f)
        gesture.start(71f, fingerY)
        assertTrue(!gesture.move(73f, fingerY - 5f))
        assertEquals(VariantPopupGesture.Release.STAY_OPEN, gesture.release(73f, fingerY - 5f, -1))
    }

    @Test fun popupKeepsInsideTheScreenAndShrinksWhenTooTall() {
        // A cell at the right edge: the popup stops 2 dp from it.
        val right = EmojiPanelLayout.variantPopup(1006f, 1352f, 3, 6, 116f, 135f, 42f, 6f, 1080f, 861f, 2412f)
        assertEquals(1074f, right.right, eps)
        // Six rows (people facing a direction) cannot fit above a top-row cell: they cover it, inside the window.
        val tall = topRowPopup(rows = 6)
        assertEquals(861f, tall.top, eps)
        assertTrue(tall.bottom > 1352f && tall.bottom <= 2412f)
        // Taller than the whole window: the cells shrink to fit.
        val huge = EmojiPanelLayout.variantPopup(540f, 900f, 6, 6, 116f, 135f, 42f, 6f, 1080f, 100f, 700f)
        assertTrue(huge.scale < 1f)
        assertEquals(100f, huge.top, eps)
        assertEquals(700f, huge.bottom, eps)
    }

    @Test fun everyVariantPopupKeepsFullSizeInASmallHost() {
        // A 430 dp host at 360 dp: every cell's popup, the three-form wrestlers and bunny ears
        // included, fits without shrinking its emoji.
        val density = 3f
        val gridCellW = (1080f - 2f * 5f * density) / 9f
        val catalog = EmojiCatalog.parse(java.io.File("src/main/assets/emoji/emoji.txt").readText())
        for (cat in catalog.categories) for (cell in cat.cells) {
            if (!cell.hasVariants) continue
            val shape = VariantLayout.shape(cell.variants)
            val p = EmojiPanelLayout.variantPopup(
                540f, 2412f - 100f * density, shape.rows, shape.cols,
                EmojiPanelLayout.popupCellWidth(gridCellW), EmojiPanelLayout.ROW_HEIGHT_DP * density,
                EmojiPanelLayout.POPUP_PAD_DP * density, EmojiPanelLayout.POPUP_MARGIN_DP * density,
                1080f, 2412f - 430f * density, 2412f,
            )
            assertEquals(cell.emoji, 1f, p.scale, 0f)
        }
    }

    @Test fun heldCellIsTheWholeGridCell() {
        // skin_tone__gboard: the long-pressed cell's state layer spans x 15-130 and y 1352-1486, the
        // whole 116.7 x 135 px cell (rows at y 1380 and 1440 run from x 15 to 130), its top on the
        // popup's bottom edge. The rounded corners make it look narrower near its top and bottom.
        val cellW = (1080f - 2 * 15f) / 9f
        assertEquals(116f, EmojiPanelLayout.popupCellWidth(cellW), eps)
        assertEquals(130f - 15f + 1f, cellW, eps)
        assertEquals(1486f - 1352f + 1f, EmojiPanelLayout.ROW_HEIGHT_DP * 3f, eps)
    }
}
