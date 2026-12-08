package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.keyboard.SelectionReport.BELATED
import xyz.beffa.frog.companion.keyboard.SelectionReport.CURRENT
import xyz.beffa.frog.companion.keyboard.SelectionReport.FOREIGN

class BeforeCursorMirrorTest {
    /** A report of a collapsed cursor with no composing region. */
    private fun BeforeCursorMirror.reported(cursor: Int) = onSelection(cursor, cursor, -1, -1)

    @Test fun knowsTheTextOnlyWhereItWasRead() {
        val m = BeforeCursorMirror()
        m.remember("hi 👍🏽", requested = 64, cursor = 7)
        assertEquals("hi 👍🏽", m.at(7, 7).toString())
        assertNull(m.at(6, 6))
        assertNull(m.at(5, 7))
    }

    @Test fun followsItsOwnDeletes() {
        val m = BeforeCursorMirror()
        m.remember("hi 👍🏽", requested = 64, cursor = 7)
        val before = m.at(7, 7)!!
        val n = Graphemes.lastLength(before)
        assertEquals(4, n)
        m.deleted(n)
        assertEquals("hi ", m.at(3, 3).toString())
        assertEquals(3, m.expectedStart)
    }

    @Test fun aDeleteAfterAFreshReadKeepsWhatIsLeft() {
        val m = BeforeCursorMirror()
        m.restart(12, 12)
        m.deleted("see you then", 4, requested = 64)
        assertEquals("see you ", m.at(8, 8).toString())
        // A read of all the chars asked for may have stopped short of the field start: too short to trust.
        m.restart(500, 500)
        m.deleted("x".repeat(64), 40, requested = 64)
        assertNull(m.at(460, 460))
    }

    @Test fun aShortTailOfALongerFieldIsNotTrusted() {
        val m = BeforeCursorMirror()
        val read = "x".repeat(64)
        m.remember(read, requested = 64, cursor = 500)
        m.deleted(40)
        assertNull("24 chars of a longer field could cut an emoji sequence", m.at(460, 460))
    }

    @Test fun followsTypingAndCommitsBeforeTheEditorReportsThem() {
        val m = BeforeCursorMirror()
        m.remember("I said hi to them. How are ", requested = 64, cursor = 27)
        // "y", "yo", "you" composed: the text before the word stays known, the cursor moves on.
        for (n in 1..3) m.composing(n)
        assertEquals("I said hi to them. How are ", m.known().toString())
        assertNull("the cursor is after the composing word", m.at(27, 27))
        assertEquals(30, m.expectedStart)
        // Space commits "you ": known at once, for the next word's context.
        m.committed("you ")
        assertEquals("I said hi to them. How are you ", m.known().toString())
        // The editor reports each edit late, in order: all are the keyboard's own.
        assertEquals(BELATED, m.onSelection(28, 28, 27, 28))
        assertEquals(BELATED, m.onSelection(29, 29, 27, 29))
        assertEquals(BELATED, m.onSelection(30, 30, 27, 30))
        assertEquals(CURRENT, m.reported(31))
        assertEquals("I said hi to them. How are you ", m.at(31, 31).toString())
    }

    @Test fun anyOtherSelectionDropsTheTextButKeepsFollowingTheCursor() {
        val m = BeforeCursorMirror()
        m.remember("I said hi to them. How are ", requested = 64, cursor = 27)
        m.committed("you ")
        assertEquals("a tap elsewhere", FOREIGN, m.reported(5))
        assertNull(m.known())
        // The text is unknown now, the cursor is not: the keyboard's next edits are still its own.
        m.committed("x")
        m.composing(2)
        assertNull(m.known())
        assertEquals(8, m.expectedStart)
        assertEquals(FOREIGN, m.reported(34))
        assertEquals(BELATED, run { m.committed("a"); m.composing(1); m.reported(35) })
    }

    @Test fun anEditItDoesNotFollowLosesTheCursorUntilTheNextReport() {
        val m = BeforeCursorMirror()
        m.restart(10, 10)
        m.clear()
        assertFalse(m.tracking)
        m.composing(1)
        assertEquals("whatever the editor reports next", FOREIGN, m.onSelection(42, 42, 41, 42))
        assertTrue(m.tracking)
        // The report's composing region is the word being composed: the next letter follows it.
        m.composing(2)
        assertEquals(CURRENT, m.onSelection(43, 43, 41, 43))
    }

    @Test fun punctuationAfterAPickedWordFindsItsSpace() {
        val m = BeforeCursorMirror()
        m.remember("x".repeat(40) + " see", requested = 64, cursor = 44)
        m.recomposed(3)
        assertEquals("x".repeat(40) + " ", m.known().toString())
        m.committed("see ")
        assertTrue(m.known()!!.endsWith(" see "))
        // "," takes the place of the space: "see, ".
        m.committed(", ", deletedBefore = 1)
        assertTrue(m.known()!!.endsWith(" see, "))
        assertEquals(BELATED, m.reported(45))
        assertEquals(CURRENT, m.reported(46))
        assertEquals("x".repeat(40) + " see, ", m.at(46, 46).toString())
    }

    @Test fun keepsOnlyTheEndOfALongText() {
        val m = BeforeCursorMirror()
        m.remember("", requested = 64, cursor = 0)
        repeat(100) { m.committed("word ") }
        val known = m.known()!!
        assertTrue(known.length <= 256)
        assertTrue(known.endsWith("word word "))
        assertEquals(CURRENT, m.reported(500))
    }

    @Test fun aNullReadClears() {
        val m = BeforeCursorMirror()
        m.remember("abc", 64, 3)
        m.remember(null, 64, 3)
        assertNull(m.at(3, 3))
        assertTrue("a failed read says nothing about the cursor", m.tracking)
    }

    /**
     * Undoing "teh" -> "the " puts back "teh " of the same length, so the editor's report alone looks like
     * nothing changed. The mirror follows the swap: the Delete after it and the word recomposed from it
     * see "teh", not "the" (which a recompose would have written over the undone word).
     */
    @Test fun followsAnUndoneCorrectionThroughDeleteAndRecompose() {
        val m = BeforeCursorMirror()
        m.remember("I said ", requested = 64, cursor = 7)
        for (n in 1..3) m.composing(n)
        m.committed("the ")
        m.replaced("the ", "teh ")
        // The swap left the cursor where the commit put it: one report stands for both.
        assertEquals(CURRENT, m.reported(11))
        val before = m.at(11, 11)!!
        assertEquals("I said teh ", before.toString())
        m.deleted(1)
        assertEquals(CURRENT, m.reported(10))
        val word = TextRules.wordBefore(m.at(10, 10)!!)
        assertEquals("teh", word)
        m.recomposed(word.length)
        assertEquals("I said ", m.known().toString())
    }

    @Test fun followsTheDoubleSpaceRevert() {
        val m = BeforeCursorMirror()
        m.remember("ok", requested = 64, cursor = 2)
        m.committed(" ")
        m.committed(". ", deletedBefore = 1)
        m.replaced(". ", "  ")
        assertEquals("ok  ", m.at(4, 4).toString())
        assertEquals(BELATED, m.reported(3))
        assertEquals(CURRENT, m.reported(4))
    }

    @Test fun aReplacementOfTextItDoesNotHoldDropsIt() {
        val m = BeforeCursorMirror()
        m.remember("I said the ", requested = 64, cursor = 11)
        m.replaced("then ", "than ")
        assertNull(m.known())
        // Same length: the cursor is still followed.
        assertEquals(CURRENT, m.reported(11))
        // Nor while a word is being composed after it.
        m.restart(7, 7)
        m.remember("I said ", requested = 64, cursor = 7)
        m.composing(2)
        m.replaced(" ", "")
        assertNull(m.known())
    }

    @Test fun followsDeletesInsideTheComposingWord() {
        val m = BeforeCursorMirror()
        m.remember("so ", requested = 64, cursor = 3)
        for (n in 1..4) m.composing(n)
        assertEquals(CURRENT, m.onSelection(7, 7, 3, 7))
        // Delete taps shorten the word; their reports stay the keyboard's own.
        m.composing(3)
        assertEquals(CURRENT, m.onSelection(6, 6, 3, 6))
        m.composing(0)
        assertEquals(CURRENT, m.reported(3))
        assertEquals("so ", m.at(3, 3).toString())
    }

    @Test fun followsAGlidedWordAndItsSpace() {
        val m = BeforeCursorMirror()
        m.remember("see", requested = 64, cursor = 3)
        // A glide after "see": the space, then the glided word composing, then finished before the next word.
        m.committed(" ")
        m.composing(3)
        assertNotEquals(FOREIGN, m.onSelection(7, 7, 4, 7))
        m.committed("you")
        m.committed(" ")
        assertEquals("see you ", m.at(8, 8).toString())
        // A glided word committed outright (no suggestions) goes whole on the first Delete.
        m.committed("there")
        m.replaced("there", "")
        assertEquals("see you ", m.at(8, 8).toString())
    }

    /** Its word's context read once fills the mirror: the keys after it need no read of their own. */
    @Test fun theWordsContextReadFillsIt() {
        val m = BeforeCursorMirror()
        m.restart(14, 14)
        for (n in 1..3) m.composing(n)
        m.readBeforeComposing("hello how are yo", "you", 64)
        assertNull("a read that does not end in the word is not kept", m.known())
        m.readBeforeComposing("hello how are you", "you", 64)
        assertEquals("hello how are ", m.known().toString())
        m.committed("you ")
        assertEquals("hello how are you ", m.at(18, 18).toString())
    }

    /** A word finished without the mirror being told (a panel opening): it no longer counts it as composing. */
    @Test fun aWordFinishedBehindItsBackIsNotCountedTwice() {
        val m = BeforeCursorMirror()
        m.remember("so ", requested = 64, cursor = 3)
        for (n in 1..3) m.composing(n)
        assertEquals(CURRENT, m.onSelection(6, 6, 3, 6))
        // The keyboard finished "hey" itself and now starts a new word right after it.
        m.notComposing()
        assertNull("the finished word is text the mirror does not hold", m.known())
        m.composing(1)
        assertEquals("the finish's own report is late, not a move", BELATED, m.reported(6))
        assertEquals(CURRENT, m.onSelection(7, 7, 6, 7))
    }

    @Test fun aCutSelectionLeavesTheCursorAtItsStart() {
        val m = BeforeCursorMirror()
        m.restart(0, 0)
        assertEquals(FOREIGN, m.onSelection(4, 9, -1, -1))
        m.selectionDeleted()
        assertEquals(4, m.expectedStart)
        assertEquals(4, m.expectedEnd)
        assertEquals(CURRENT, m.reported(4))
    }

    @Test fun aSelectionItSetsIsItsOwn() {
        val m = BeforeCursorMirror()
        m.remember("one two three", requested = 64, cursor = 13)
        m.selected(4, 13)
        assertNull(m.known())
        assertEquals(CURRENT, m.onSelection(4, 13, -1, -1))
        m.selectionDeleted()
        assertEquals(CURRENT, m.reported(4))
    }

    /** The queue holds 64 unreported edits; a report of one pushed out of it reads as someone else's. */
    @Test fun theQueueIsBounded() {
        val e = ExpectedSelections()
        e.reset(0, 0)
        repeat(70) { e.committed(1) }
        assertEquals(64, e.pending)
        assertEquals(BELATED, e.onSelection(10, 10, -1, -1))
        assertEquals(60, e.pending)
        assertEquals(CURRENT, e.onSelection(70, 70, -1, -1))
        assertEquals(0, e.pending)
        repeat(70) { e.committed(1) }
        assertEquals(FOREIGN, e.onSelection(72, 72, -1, -1))
        assertEquals("starts over from the report", 72, e.start)
    }

    /**
     * A report with a composing region matches an own edit only with that edit's region: a tap inside the
     * word being typed reports a cursor an earlier edit had, but before the region's end.
     */
    @Test fun aReportedRegionMustBeTheEditsOwn() {
        val e = ExpectedSelections { 0L }
        e.reset(3, 3)
        for (n in listOf(1, 2, 3, 2, 1, 2)) e.composing(n) // "piz", two deletes, "i": 4 5 6 5 4 5
        // An editor that merges its reports shows only the last one, which reads as the second edit's.
        assertEquals(BELATED, e.onSelection(5, 5, 3, 5))
        assertEquals(4, e.pending)
        assertEquals("a tap between \"p\" and \"i\"", FOREIGN, e.onSelection(4, 4, 3, 5))

        val late = ExpectedSelections { 0L }
        late.reset(3, 3)
        for (n in listOf(1, 2, 3)) late.composing(n)
        assertEquals("a tap at the cursor of \"p\", inside \"piz\"", FOREIGN, late.onSelection(4, 4, 3, 6))

        val noRegion = ExpectedSelections { 0L }
        noRegion.reset(3, 3)
        for (n in listOf(1, 2)) noRegion.composing(n)
        assertEquals("a report without a region goes by the cursor", BELATED, noRegion.onSelection(4, 4, -1, -1))
        assertEquals(CURRENT, noRegion.onSelection(5, 5, 3, 5))
        assertEquals("the region it already has", CURRENT, noRegion.onSelection(5, 5, 3, 5))
        assertEquals(FOREIGN, noRegion.onSelection(5, 5, 2, 5))
    }

    /**
     * Once the keyboard has made no edit for a while the editor has caught up: entries an editor that
     * merges its reports never confirmed no longer let a tap at their position pass for an own edit.
     */
    @Test fun afterTheEditsSettleOnlyTheLatestIsOwn() {
        var now = 0L
        val e = ExpectedSelections { now }
        e.reset(2, 2)
        e.committed(1) // " ": 3
        e.committed(0, deletedBefore = 1) // Delete: 2
        e.committed(1) // " " again: 3
        assertEquals("the merged report matched the first space", BELATED, e.onSelection(3, 3, -1, -1))
        assertEquals(2, e.pending)
        now += ExpectedSelections.SETTLE_MS
        assertEquals("a tap where the Delete left the cursor", FOREIGN, e.onSelection(2, 2, -1, -1))
        assertEquals(2, e.start)

        e.committed(1)
        e.committed(0, deletedBefore = 1)
        e.committed(1)
        now += 5000
        assertEquals("a report of the latest edit, however late", CURRENT, e.onSelection(3, 3, -1, -1))
        assertEquals(0, e.pending)
    }

    @Test fun nextWordContextOnlyAfterASpace() {
        assertEquals("you", BeforeCursorMirror.nextWordContext("hello how are you ")?.previous)
        assertTrue(BeforeCursorMirror.nextWordContext("Hi. ")!!.sentenceStart)
        assertTrue(BeforeCursorMirror.nextWordContext("")!!.sentenceStart)
        assertNull(BeforeCursorMirror.nextWordContext("me@"))
        assertNull(BeforeCursorMirror.nextWordContext("you"))
    }
}
