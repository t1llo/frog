package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ClipChipStateTest {
    private val t0 = 1_000_000L

    @Test fun phoneCopyIsOfferedForAMinute() {
        val s = ClipChipState()
        s.onLocalCopy("hello", historyOn = true, now = t0)
        assertEquals(Strip.Chip("hello", Strip.ChipKind.CLIP), s.chip(t0 + 59_999, password = false))
        assertNull(s.chip(t0 + 60_000, password = false))
        assertNull(s.recent)
    }

    @Test fun macClipWaitsThreeMinutes() {
        val s = ClipChipState()
        s.onMacClip("from mac", at = t0)
        assertEquals(Strip.ChipKind.MAC, s.chip(t0 + 179_999, password = false)?.kind)
        assertNull(s.chip(t0 + 180_000, password = false))
    }

    @Test fun expiryCountdownIsTheRemainingLifetime() {
        val s = ClipChipState()
        s.onLocalCopy("x", historyOn = true, now = t0)
        assertEquals(50_000L, s.msUntilExpiry(t0 + 10_000))
        assertEquals(50L, s.msUntilExpiry(t0 + 59_990))
        assertNull(s.msUntilExpiry(t0 + 60_000))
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

    @Test fun openingTheClipboardDropsTheOfferButNotUndo() {
        val s = ClipChipState()
        s.onLocalCopy("x", historyOn = true, now = t0)
        s.dropOffer()
        assertNull(s.recent)
        s.onLocalCopy("y", historyOn = true, now = t0)
        s.tap(t0)
        s.dropOffer()
        assertEquals(true, s.recent?.undo)
    }

    @Test fun deletingTheClipOrTypingClearsTheChip() {
        val s = ClipChipState()
        s.onLocalCopy("x", historyOn = true, now = t0)
        s.onDeleted(null)
        s.onDeleted("y")
        assertEquals("x", s.recent?.text)
        s.onDeleted("x")
        assertNull(s.recent)
        s.onMacClip("m", at = t0)
        s.clear()
        assertNull(s.recent)
    }

    @Test fun previewIsCapped() {
        val s = ClipChipState()
        s.onLocalCopy("a".repeat(500), historyOn = true, now = t0)
        assertEquals(ClipChipState.PREVIEW_CHARS, s.chip(t0, password = false)?.text?.length)
    }
}
