package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ClipChipStateTest {
    private val t0 = 1_000_000L

    private val min = 60_000L

    @Test fun phoneCopyIsOfferedForFiveMinutes() {
        val s = ClipChipState()
        s.onLocalCopy("hello", historyOn = true, now = t0)
        // Gboard still offered its copy 110 s later (the dark run's "sentence" scene).
        assertEquals(Strip.Chip("hello", Strip.ChipKind.CLIP), s.chip(t0 + 110_000, password = false))
        assertEquals(Strip.Chip("hello", Strip.ChipKind.CLIP), s.chip(t0 + 4 * min + 59_000, password = false))
        assertNull(s.chip(t0 + 5 * min + 1_000, password = false))
        assertNull(s.recent)
    }

    @Test fun macClipWaitsFiveMinutesToo() {
        val s = ClipChipState()
        s.onMacClip("from mac", at = t0)
        assertEquals(Strip.ChipKind.MAC, s.chip(t0 + 4 * min + 59_000, password = false)?.kind)
        assertNull(s.chip(t0 + 5 * min + 1_000, password = false))
    }

    @Test fun expiryCountdownIsTheRemainingLifetime() {
        val s = ClipChipState()
        s.onLocalCopy("x", historyOn = true, now = t0)
        assertEquals(5 * min - 10_000L, s.msUntilExpiry(t0 + 10_000))
        assertEquals(50L, s.msUntilExpiry(t0 + 5 * min - 10))
        assertNull(s.msUntilExpiry(t0 + 5 * min))
    }

    @Test fun typingGlidesAndNewFieldsKeepTheOffer() {
        val s = ClipChipState()
        s.onLocalCopy("Call Anna back", historyOn = true, now = t0)
        // rest_text, then "i think its fine. " typed in a new field: Gboard offers the copy again.
        s.onNewField()
        assertEquals("Call Anna back", s.chip(t0 + 1_000, password = false)?.text)
        repeat(18) { s.onInput() }
        s.onNewField()
        s.onInput()
        assertEquals(Strip.Chip("Call Anna back", Strip.ChipKind.CLIP), s.chip(t0 + 110_000, password = false))
        // Masked in a password field, never the text.
        assertEquals(true, s.chip(t0 + 110_000, password = true)?.masked)
    }

    @Test fun aPasteEndsTheOfferAfterItsUndo() {
        val s = ClipChipState()
        s.onLocalCopy("Call Anna back", historyOn = true, now = t0)
        assertEquals(ClipChipState.Tap.Paste("Call Anna back"), s.tap(t0 + 1_000))
        assertEquals(Strip.ChipKind.UNDO, s.chip(t0 + 1_000 + 7_999, password = false)?.kind)
        // The Undo lasts 8 s, and the clip is not offered again after it.
        assertNull(s.chip(t0 + 1_000 + 8_000, password = false))
        assertNull(s.recent)
    }

    @Test fun typingOrANewFieldEndsAPastesUndo() {
        val s = ClipChipState()
        s.onLocalCopy("x", historyOn = true, now = t0)
        s.tap(t0)
        s.onInput()
        assertNull(s.chip(t0 + 1, password = false))
        s.onLocalCopy("y", historyOn = true, now = t0 + 2)
        s.tap(t0 + 2)
        s.onNewField()
        assertNull(s.chip(t0 + 3, password = false))
    }

    @Test fun linksGetTheLinkGlyph() {
        assertEquals(Strip.ChipKind.LINK, ClipChipState.kindOf(ClipChipState.Recent("  https://frog.example", t0)))
        assertEquals(Strip.ChipKind.LINK, ClipChipState.kindOf(ClipChipState.Recent("www.example.org", t0)))
        assertEquals(Strip.ChipKind.CLIP, ClipChipState.kindOf(ClipChipState.Recent("see https://x", t0)))
    }

    @Test fun passwordFieldsMaskTheClipButNotUndo() {
        val s = ClipChipState()
        s.onLocalCopy("s3cret", historyOn = true, now = t0)
        assertEquals(true, s.chip(t0, password = true)?.masked)
        assertEquals(false, s.chip(t0, password = false)?.masked)
        s.tap(t0)
        assertEquals(Strip.Chip("s3cret", Strip.ChipKind.UNDO, masked = false), s.chip(t0, password = true))
    }

    @Test fun pasteTurnsIntoAnEightSecondUndoChipThenUndoClears() {
        val s = ClipChipState()
        s.onMacClip("hi", at = t0)
        assertEquals(ClipChipState.Tap.Paste("hi"), s.tap(t0 + 1_000))
        assertEquals(Strip.ChipKind.UNDO, s.chip(t0 + 8_999, password = false)?.kind)
        assertEquals(ClipChipState.Tap.Undo("hi"), s.tap(t0 + 8_999))
        assertNull(s.recent)
        assertNull(s.tap(t0 + 9_000))
    }

    @Test fun undoChipExpiresAfterEightSeconds() {
        val s = ClipChipState()
        s.onLocalCopy("x", historyOn = true, now = t0)
        s.tap(t0 + 30_000)
        assertNull(s.chip(t0 + 38_000, password = false))
        assertNull(s.tap(t0 + 38_000))
    }

    @Test fun undoOnlyRemovesThePasteWhileItSitsBeforeTheCursor() {
        assertEquals(5, ClipChipState.undoLength("hello", "hello"))
        assertEquals(0, ClipChipState.undoLength("hello", "hellO"))
        assertEquals(0, ClipChipState.undoLength("hello", "llo"))
        assertEquals(0, ClipChipState.undoLength("hello", null))
    }

    @Test fun localCopyWithHistoryOffKeepsAMacClipAndUndo() {
        val s = ClipChipState()
        s.onMacClip("mac", at = t0)
        s.onLocalCopy("phone", historyOn = false, now = t0 + 1)
        assertEquals(Strip.ChipKind.MAC, s.chip(t0 + 1, password = false)?.kind)
        s.onLocalCopy(null, historyOn = true, now = t0 + 2)
        s.onLocalCopy("  ", historyOn = true, now = t0 + 3)
        assertEquals("mac", s.recent?.text)

        s.tap(t0 + 4)
        s.onLocalCopy("phone", historyOn = false, now = t0 + 5)
        assertEquals(true, s.recent?.undo)
    }

    @Test fun anyNewLocalCopyReplacesTheOlderPhoneClip() {
        val s = ClipChipState()
        s.onLocalCopy("old", historyOn = true, now = t0)
        s.onLocalCopy("new", historyOn = true, now = t0 + 1)
        assertEquals("new", s.recent?.text)
        // A cleared clipboard or a copy made with history off no longer offers the stale phone clip.
        s.onLocalCopy("", historyOn = true, now = t0 + 2)
        assertNull(s.recent)
        s.onLocalCopy("a", historyOn = true, now = t0 + 3)
        s.onLocalCopy("b", historyOn = false, now = t0 + 4)
        assertNull(s.recent)
        // A new phone copy replaces a Mac clip, as the newest clip from either side wins.
        s.onMacClip("mac", at = t0 + 5)
        s.onLocalCopy("c", historyOn = true, now = t0 + 6)
        assertEquals("c", s.recent?.text)
    }

    @Test fun deletingTheClipEndsTheOffer() {
        val s = ClipChipState()
        s.onLocalCopy("x", historyOn = true, now = t0)
        s.onDeleted(null)
        s.onDeleted("y")
        assertEquals("x", s.recent?.text)
        s.onDeleted("x")
        assertNull(s.recent)
        s.onMacClip("m", at = t0)
        s.onDeleted("m")
        assertNull(s.chip(t0, password = false))
    }

    @Test fun previewIsCapped() {
        val s = ClipChipState()
        s.onLocalCopy("a".repeat(500), historyOn = true, now = t0)
        assertEquals(ClipChipState.PREVIEW_CHARS, s.chip(t0, password = false)?.text?.length)
    }

    @Test fun maskedClipIsOneDotPerCharacterAndNeverTheText() {
        val s = ClipChipState()
        s.onLocalCopy("Call Anna back", historyOn = true, now = t0)
        val chip = s.chip(t0, password = true)!!
        // Gboard draws 14 dots for "Call Anna back".
        assertEquals("•".repeat(14), chip.text)
        assertEquals(Strip.ChipKind.CLIP, chip.kind)
        s.onLocalCopy("x".repeat(300), historyOn = true, now = t0)
        assertEquals(ClipChipState.MAX_MASK, s.chip(t0, password = true)!!.text.length)
    }

    @Test fun tapPastesThenUndoTakesItBack() {
        val s = ClipChipState()
        s.onLocalCopy("Call Anna", historyOn = true, now = t0)
        assertEquals(ClipChipState.Tap.Paste("Call Anna"), s.tap(t0 + 10))
        assertEquals(Strip.ChipKind.UNDO, s.chip(t0 + 20, password = false)?.kind)
        assertEquals(ClipChipState.Tap.Undo("Call Anna"), s.tap(t0 + 30))
        assertNull(s.chip(t0 + 40, password = false))
    }

    // Undo after deleting ------------------------------------------------------------------------------

    private val settle = DeleteUndo.SETTLE_MS

    /** Backspace over the word being typed, one character per press, last press clearing the word. */
    private fun ClipChipState.backspaceWord(word: String, start: Long, gap: Long = 80L): Long {
        var at = start
        for (i in word.length - 1 downTo 0) {
            deleteUndo.record(word.substring(i, i + 1), at, wordGone = i == 0)
            at += gap
        }
        return at - gap
    }

    @Test fun deletingAWholeWordOffersUndoThatPutsItBack() {
        val s = ClipChipState()
        val last = s.backspaceWord("helo", t0)
        // Gboard shows the toolbar first and the Undo chip once the deleting paused.
        assertNull(s.chip(last + settle - 1, password = false))
        assertEquals(1L, s.msUntilChange(last + settle - 1))
        assertEquals(Strip.Chip("helo", Strip.ChipKind.UNDO), s.chip(last + settle, password = false))
        assertEquals(ClipChipState.Tap.Restore("helo"), s.tap(last + settle))
        assertNull(s.chip(last + settle + 1, password = false))
        assertNull(s.tap(last + settle + 2))
    }

    @Test fun oneDeleteOffersNothing() {
        val s = ClipChipState()
        s.deleteUndo.record("o", t0)
        assertNull(s.chip(t0 + 10 * settle, password = false))
        assertNull(s.msUntilChange(t0))
        // A one-letter word gone entirely is still a single character.
        val t = ClipChipState()
        t.deleteUndo.record("a", t0, wordGone = true)
        assertNull(t.chip(t0 + 10 * settle, password = false))
    }

    @Test fun partOfAWordOffersNothing() {
        val s = ClipChipState()
        s.deleteUndo.record("o", t0)
        s.deleteUndo.record("l", t0 + 50)
        assertNull(s.chip(t0 + 50 + settle, password = false))
        // Reaching the word's start turns it into a whole word.
        s.deleteUndo.record("e", t0 + 100)
        s.deleteUndo.record("h", t0 + 150, wordGone = true)
        assertEquals("helo", s.chip(t0 + 150 + settle, password = false)?.text)
    }

    @Test fun swipingOverTwoWordsOffersBoth() {
        val s = ClipChipState()
        // The press that started the swipe deleted "!" first; the swipe then took two words before it.
        s.deleteUndo.record("!", t0)
        s.deleteUndo.swiped("hello world", t0 + 200)
        assertEquals(Strip.Chip("hello world!", Strip.ChipKind.UNDO), s.chip(t0 + 200 + settle, password = false))
        assertEquals(ClipChipState.Tap.Restore("hello world!"), s.tap(t0 + 200 + settle))
    }

    @Test fun aPressPutBackByTheSwipeIsForgotten() {
        val s = ClipChipState()
        s.deleteUndo.record("o", t0)
        s.deleteUndo.record("l", t0 + 10, wordGone = true)
        s.deleteUndo.unrecordLast("l")
        assertNull(s.chip(t0 + 10 + settle, password = false))
        // Only the latest delete can be taken back, and only with its own text.
        s.deleteUndo.unrecordLast("x")
        s.deleteUndo.swiped("hel", t0 + 20)
        assertEquals("helo", s.chip(t0 + 20 + settle, password = false)?.text)
    }

    @Test fun typingEndsTheRun() {
        val s = ClipChipState()
        val last = s.backspaceWord("helo", t0)
        s.onInput()
        assertNull(s.chip(last + settle, password = false))
        val t = ClipChipState()
        val end = t.backspaceWord("helo", t0)
        t.endDeleteRun()
        assertNull(t.chip(end + settle, password = false))
        assertTrue(!t.deleteUndo.active)
    }

    @Test fun aDeletesUndoSupersedesTheOffer() {
        val s = ClipChipState()
        s.onLocalCopy("link", historyOn = true, now = t0)
        val last = s.backspaceWord("helo", t0 + 1_000)
        // Before the Undo shows, the clip is still on offer.
        assertEquals(Strip.ChipKind.CLIP, s.chip(last + settle - 1, password = false)?.kind)
        assertEquals(Strip.ChipKind.UNDO, s.chip(last + settle, password = false)?.kind)
        // The strip showed it in the chip's slot.
        s.onUndoShown()
        assertEquals(ClipChipState.Tap.Restore("helo"), s.tap(last + settle))
        // Gboard: once an Undo chip took the slot, the clip is not offered again (also not in a new field).
        s.onNewField()
        assertNull(s.chip(last + settle + 1, password = false))
    }

    @Test fun anUndoHiddenBehindSuggestionsKeepsTheOffer() {
        val s = ClipChipState()
        s.onLocalCopy("Call Anna back", historyOn = true, now = t0)
        val last = s.backspaceWord("helo", t0 + 1_000)
        // The Undo is ready, but the strip shows words (deleting back into a resumed word): never shown.
        assertEquals(Strip.ChipKind.UNDO, s.chip(last + settle, password = false)?.kind)
        s.onInput()
        assertEquals(Strip.Chip("Call Anna back", Strip.ChipKind.CLIP), s.chip(last + settle + 1, password = false))
    }

    @Test fun turningHistoryOffEndsThePhoneOfferButKeepsAMacClip() {
        val s = ClipChipState()
        s.onLocalCopy("Call Anna back", historyOn = true, now = t0)
        s.onHistoryOff()
        assertNull(s.chip(t0 + 1, password = false))
        s.onMacClip("from mac", at = t0 + 2)
        s.onHistoryOff()
        assertEquals(Strip.ChipKind.MAC, s.chip(t0 + 3, password = false)?.kind)
        // A paste's Undo stays too: it is about the text just typed, not the history.
        s.tap(t0 + 4)
        s.onHistoryOff()
        assertEquals(Strip.ChipKind.UNDO, s.chip(t0 + 5, password = false)?.kind)
    }

    @Test fun aNewRunStartsAfterTheOldOneEnded() {
        val s = ClipChipState()
        s.backspaceWord("one", t0)
        s.endDeleteRun()
        val last = s.backspaceWord("two", t0 + 5_000)
        assertEquals("two", s.chip(last + settle, password = false)?.text)
    }

    // The cursor where the deletes left it ---------------------------------------------------------------

    /** "I said helo|" (cursor 11): "helo" backspaced away, which leaves the cursor at 7. */
    private fun ClipChipState.deleteHeloAt11(start: Long): Long {
        var at = start
        var cursor = 11
        for (i in 3 downTo 0) {
            deleteUndo.record("helo".substring(i, i + 1), at, wordGone = i == 0, cursorBefore = cursor)
            cursor--
            at += 80L
        }
        return at - 80L
    }

    @Test fun theRunKnowsWhereItLeftTheCursor() {
        val s = ClipChipState()
        val last = s.deleteHeloAt11(t0)
        assertEquals(7, s.deleteUndo.cursor)
        assertEquals(Strip.Chip("helo", Strip.ChipKind.UNDO), s.chip(last + settle, password = false, selStart = 7, selEnd = 7))
        assertEquals(ClipChipState.Tap.Restore("helo"), s.tap(last + settle, selStart = 7, selEnd = 7))
    }

    @Test fun laterReadingsOfTheCursorDoNotShiftTheRun() {
        val s = ClipChipState()
        // A stale cursor (the echo of an earlier delete) on a later delete is ignored: the run counts.
        s.deleteUndo.record("o", t0, cursorBefore = 11)
        s.deleteUndo.record("l", t0 + 50, cursorBefore = 11)
        assertEquals(9, s.deleteUndo.cursor)
    }

    @Test fun aCursorMovedAwayAfterTheRunDropsTheUndo() {
        val s = ClipChipState()
        val last = s.deleteHeloAt11(t0)
        assertTrue(!s.deleteUndo.onSelection(7, 7, last + settle))
        // A tap earlier in the text, after the deleting settled: the Undo goes and nothing is put back.
        assertTrue(s.deleteUndo.onSelection(2, 2, last + settle + 1_000))
        assertTrue(!s.deleteUndo.active)
        assertNull(s.chip(last + settle + 1_001, password = false, selStart = 2, selEnd = 2))
        assertNull(s.tap(last + settle + 1_002, selStart = 2, selEnd = 2))
    }

    @Test fun theAppClearingTheFieldDropsTheUndo() {
        val s = ClipChipState()
        val last = s.deleteHeloAt11(t0)
        assertTrue(s.deleteUndo.onSelection(0, 0, last + settle + 300))
        assertNull(s.chip(last + settle + 301, password = false, selStart = 0, selEnd = 0))
    }

    @Test fun lateEchoesOfTheDeletesKeepTheRun() {
        val s = ClipChipState()
        val last = s.deleteHeloAt11(t0)
        // The editor reports the cursor after the second delete while the deleting goes on.
        assertTrue(!s.deleteUndo.onSelection(9, 9, last + 20))
        assertTrue(s.deleteUndo.active)
        assertEquals("helo", s.chip(last + settle, password = false, selStart = 7, selEnd = 7)?.text)
    }

    @Test fun aCursorMovedWhileDeletingIsCaughtWhenTheChipWouldShow() {
        val s = ClipChipState()
        val last = s.deleteHeloAt11(t0)
        // Moved within the settle time (not acted on then); the chip's own check drops the Undo.
        assertTrue(!s.deleteUndo.onSelection(3, 3, last + 100))
        assertNull(s.chip(last + settle, password = false, selStart = 3, selEnd = 3))
        assertTrue(!s.deleteUndo.active)
    }

    @Test fun aTapOverASelectionPutsNothingBack() {
        val s = ClipChipState()
        val last = s.deleteHeloAt11(t0)
        assertNull(s.tap(last + settle, selStart = 2, selEnd = 7))
        assertTrue(!s.deleteUndo.active)
        assertNull(s.chip(last + settle + 1, password = false, selStart = 7, selEnd = 7))
    }

    @Test fun aMovedCursorBringsBackTheClipNotTheUndo() {
        val s = ClipChipState()
        s.onLocalCopy("link", historyOn = true, now = t0)
        val last = s.deleteHeloAt11(t0 + 1_000)
        assertEquals(Strip.Chip("link", Strip.ChipKind.CLIP), s.chip(last + settle, password = false, selStart = 4, selEnd = 4))
    }

    @Test fun aSwipeCountsFromTheCursorThePressPutBack() {
        val s = ClipChipState()
        // "hello world!|" (cursor 12): the press took "!", the swipe kept it and took "world!" instead.
        s.deleteUndo.record("!", t0, cursorBefore = 12)
        assertEquals(11, s.deleteUndo.cursor)
        s.deleteUndo.unrecordLast("!")
        assertEquals(12, s.deleteUndo.cursor)
        s.deleteUndo.swiped("world!", t0 + 300, cursorBefore = 12)
        assertEquals(6, s.deleteUndo.cursor)
        assertEquals(ClipChipState.Tap.Restore("world!"), s.tap(t0 + 300 + settle, selStart = 6, selEnd = 6))
    }

    @Test fun aPasteEndsTheRun() {
        val s = ClipChipState()
        s.onLocalCopy("Call Anna", historyOn = true, now = t0)
        s.deleteUndo.record("o", t0 + 10, cursorBefore = 5)
        assertEquals(ClipChipState.Tap.Paste("Call Anna"), s.tap(t0 + 20, selStart = 4, selEnd = 4))
        assertTrue(!s.deleteUndo.active)
    }

    @Test fun wordStarts() {
        assertTrue(DeleteUndo.crossesWordStart("o w"))
        assertTrue(DeleteUndo.crossesWordStart(" world"))
        assertTrue(!DeleteUndo.crossesWordStart("orld"))
        assertTrue(!DeleteUndo.crossesWordStart("o "))
        // "there" deleted from "hi there": a space precedes it.
        assertTrue(DeleteUndo.reachesWordStart("hi there", 5, atFieldStart = false))
        assertTrue(!DeleteUndo.reachesWordStart("hi there", 4, atFieldStart = false))
        // At the start of what is known, the field start decides.
        assertTrue(DeleteUndo.reachesWordStart("hi", 2, atFieldStart = true))
        assertTrue(!DeleteUndo.reachesWordStart("hi", 2, atFieldStart = false))
        // A deleted space is no word.
        assertTrue(!DeleteUndo.reachesWordStart("hi ", 1, atFieldStart = false))
    }
}
