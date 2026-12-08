package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The editor reports each edit in onUpdateSelection, in order but late while typing is fast. Typing
 * "I love pizza" at scripted speed, the report for "love " (cursor 7, no composing region) came after "p"
 * was composing; read as a tap elsewhere it ended the word, leaving "p" committed and "izza" composing,
 * so the strip offered "izza | pizza | Zia" and no pizza emoji. These replays feed the keyboard's real
 * mirror and selection rules a [FakeEditor] that holds its reports back.
 */
class SelectionRaceTest {
    private fun assertWholeWord(rig: TypingRig, text: String, word: String) {
        assertEquals(text, rig.editor.text.toString())
        assertEquals(word, rig.composing.toString())
        assertEquals("the editor composes the whole word", word, rig.editor.composingText)
        assertEquals(text.length - word.length, rig.editor.compStart)
        assertEquals(text.length, rig.editor.selStart)
    }

    /** (a) The editor's late report for "love " arrives after "p" started the next word. */
    @Test fun aLateReportOfTheLastCommitKeepsTheNextWordWhole() {
        val rig = TypingRig()
        rig.type("I love p")
        // The editor coalesced everything before; its last two reports come only now.
        while (rig.editor.reports.size > 2) rig.editor.reports.removeFirst()
        assertArrayEquals(intArrayOf(6, 6, 7, 7, -1, -1), rig.editor.reports[0])
        assertArrayEquals(intArrayOf(7, 7, 8, 8, 7, 8), rig.editor.reports[1])
        rig.deliver()
        assertEquals(SelectionReport.BELATED, rig.classified.last())
        assertEquals("the cursor is where the keyboard's edits lead", 8, rig.selStart)
        assertEquals("p", rig.composing.toString())
        rig.deliver()
        assertEquals(SelectionReport.CURRENT, rig.classified.last())
        for (c in "izza") {
            rig.letter(c)
            rig.deliverAll()
        }
        assertWholeWord(rig, "I love pizza", "pizza")
        assertEquals("the word's context is the words before it", "love", rig.nextWordAfter("pizza"))
    }

    /** (a) again with every report one key late, and with all of them after the last key. */
    @Test fun reportsOneKeyLateOrAllAtTheEndKeepTheWordWhole() {
        val late = TypingRig()
        for (c in "I love pizza") {
            late.type(c.toString())
            if (late.editor.reports.size > 1) late.deliver(late.editor.reports.size - 1)
        }
        assertWholeWord(late, "I love pizza", "pizza")
        late.deliverAll()
        assertWholeWord(late, "I love pizza", "pizza")

        val last = TypingRig()
        last.type("I love pizza")
        last.deliverAll()
        assertWholeWord(last, "I love pizza", "pizza")
        assertFalse(SelectionReport.FOREIGN in last.classified)
        assertEquals(SelectionReport.CURRENT, last.classified.last())
    }

    /** (b) A real tap elsewhere is no edit of the keyboard's: it still ends the word being typed. */
    @Test fun aTapElsewhereStillEndsTheWord() {
        val rig = TypingRig()
        rig.type("I love p")
        rig.deliverAll()
        rig.onUpdateSelection(8, 8, 3, 3, -1, -1)
        assertEquals(SelectionReport.FOREIGN, rig.classified.last())
        assertEquals("", rig.composing.toString())
        assertEquals("", rig.editor.composingText)
        assertEquals("I love p", rig.editor.text.toString())

        // The same with a tap the editor reports itself (TextView keeps the composing region where it was).
        val tapped = TypingRig()
        tapped.type("I love p")
        tapped.editor.tap(3)
        tapped.deliverAll()
        assertEquals(SelectionReport.FOREIGN, tapped.classified.last())
        assertEquals("", tapped.composing.toString())
        assertEquals("", tapped.editor.composingText)
    }

    /** (b) A tap while the editor still owes reports: the reports before it stay the keyboard's own. */
    @Test fun aTapBehindLateReportsEndsTheWordOnlyWhenItsReportComes() {
        val rig = TypingRig()
        rig.type("I love p")
        rig.editor.tap(2)
        rig.deliver(rig.editor.reports.size - 1)
        assertEquals("p", rig.composing.toString())
        rig.deliver()
        assertEquals(SelectionReport.FOREIGN, rig.classified.last())
        assertEquals("", rig.composing.toString())
    }

    /** (c) As (a), with the mirror's text unknown all along: the cursor alone tells the reports apart. */
    @Test fun theRaceIsHandledWithoutKnowingTheText() {
        val rig = TypingRig(mirrorKeepsReads = false)
        rig.type("I love p")
        assertNull(rig.mirror.known())
        while (rig.editor.reports.size > 2) rig.editor.reports.removeFirst()
        rig.deliverAll()
        assertEquals(listOf(SelectionReport.BELATED, SelectionReport.CURRENT), rig.classified)
        for (c in "izza") {
            rig.letter(c)
            rig.deliverAll()
        }
        assertNull(rig.mirror.known())
        assertWholeWord(rig, "I love pizza", "pizza")
    }

    /** (d) A burst of fast keys (more than 16) with no report until the end, then all or only some of them. */
    @Test fun aBurstOfFastKeysKeepsWorking() {
        val sentence = "the quick brown fox jumps over the lazy dog again and again"
        for (keepsReads in listOf(true, false)) {
            val all = TypingRig(mirrorKeepsReads = keepsReads)
            all.type(sentence)
            assertTrue(all.editor.reports.size > 50)
            all.deliverAll()
            assertWholeWord(all, sentence, "again")
            assertFalse(SelectionReport.FOREIGN in all.classified)

            val some = TypingRig(mirrorKeepsReads = keepsReads)
            some.type(sentence)
            var i = 0
            while (some.editor.reports.isNotEmpty()) {
                if (i++ % 3 == 0) some.deliver() else some.editor.reports.removeFirst()
            }
            assertWholeWord(some, sentence, "again")
            assertFalse(SelectionReport.FOREIGN in some.classified)
        }
    }

    /** Deletes and retyping inside the word (the same cursor positions again) stay the keyboard's own. */
    @Test fun deletesAndRetypingInsideTheWordStayOwn() {
        val rig = TypingRig()
        rig.type("so piz")
        rig.delete()
        rig.delete()
        rig.type("izza")
        rig.deliverAll()
        assertWholeWord(rig, "so pizza", "pizza")
        assertFalse(SelectionReport.FOREIGN in rig.classified)
    }

    /** A Delete tapped before the editor reported the commit deletes at the right place, without a read. */
    @Test fun aDeleteBeforeTheReportsDeletesWhereTheEditsLeftTheCursor() {
        val rig = TypingRig()
        rig.type("hi there ")
        rig.delete()
        assertEquals(8, rig.mirror.expectedStart)
        assertEquals("hi there", rig.editor.text.toString())
        assertEquals("hi there", rig.mirror.known().toString())
        rig.deliverAll()
        assertFalse(SelectionReport.FOREIGN in rig.classified)
    }

    /**
     * An editor that merges its reports (Compose, WebView) shows only the last of "piz", two Deletes and
     * "i": its cursor is where "pi" first put it, so older edits stay queued. A tap between "p" and "i"
     * then has the cursor of "p", but not its composing region: someone else's move, which ends the word.
     */
    @Test fun aTapInsideTheWordAfterMergedReportsEndsIt() {
        val rig = TypingRig()
        rig.type("so piz")
        rig.delete()
        rig.delete()
        rig.type("i")
        rig.deliverLatestOnly()
        assertEquals("pi", rig.composing.toString())
        rig.editor.tap(4)
        rig.deliverAll()
        assertEquals(SelectionReport.FOREIGN, rig.classified.last())
        assertEquals("", rig.composing.toString())
        assertEquals("", rig.editor.composingText)
        assertEquals(4, rig.selStart)
        assertEquals("so pi", rig.editor.text.toString())
    }

    /**
     * The same where the editor reports no composing region (it finishes the word itself on a tap), and
     * after a Delete and a retyped space with nothing composing: once typing has settled, only the latest
     * edit's cursor is the keyboard's own.
     */
    @Test fun aTapAfterTypingSettlesEndsTheWordWithoutARegion() {
        val rig = TypingRig()
        rig.type("so piz")
        rig.delete()
        rig.delete()
        rig.type("i")
        rig.deliverLatestOnly()
        rig.idle(ExpectedSelections.SETTLE_MS)
        rig.onUpdateSelection(5, 5, 4, 4, -1, -1)
        assertEquals(SelectionReport.FOREIGN, rig.classified.last())
        assertEquals("", rig.composing.toString())
        assertEquals(4, rig.selStart)

        val spaced = TypingRig()
        spaced.type("hi ")
        spaced.delete()
        spaced.type(" ")
        spaced.deliverLatestOnly()
        assertEquals(SelectionReport.BELATED, spaced.classified.last())
        spaced.idle(ExpectedSelections.SETTLE_MS)
        spaced.editor.tap(2)
        spaced.deliverAll()
        assertEquals("a tap where the Delete had left the cursor", SelectionReport.FOREIGN, spaced.classified.last())
        assertEquals(2, spaced.selStart)
    }

    /** A merged report that arrives after typing settled is still the keyboard's own. */
    @Test fun aLateMergedReportAfterTypingSettledIsOwn() {
        val rig = TypingRig()
        rig.type("I love piz")
        rig.idle(5000)
        rig.deliverLatestOnly()
        assertEquals(listOf(SelectionReport.CURRENT), rig.classified)
        rig.type("za")
        rig.deliverAll()
        assertWholeWord(rig, "I love pizza", "pizza")
    }

    /** The service's onUpdateSelection is the one the rig copies: classify first, belated returns early. */
    @Test fun theServiceHandlesReportsAsTheRigDoes() {
        val src = File("src/main/java/xyz/beffa/frog/companion/keyboard/FrogKeyboardService.kt").readText()
        val body = src.substringAfter("override fun onUpdateSelection(").substringBefore("\n    // endregion")
        val classify = body.indexOf("beforeCursor.onSelection(newSelStart, newSelEnd, candidatesStart, candidatesEnd)")
        val belated = body.indexOf("if (report == SelectionReport.BELATED) {")
        val ends = body.indexOf("report.endsComposing(composing.isNotEmpty(), newSelStart, newSelEnd, candidatesStart, candidatesEnd)")
        assertTrue("classifies the report", classify >= 0)
        assertTrue("returns early on a belated report before anything else", belated > classify && body.indexOf("return", belated) in belated until ends)
        assertTrue("only endsComposing finishes the word", ends > belated)
        assertEquals("finishes the word in one place", 1, Regex("""finishComposingText\(\)""").findAll(body).count())
    }

    private fun TypingRig.nextWordAfter(word: String): String? {
        assertEquals(word, composing.toString())
        type(" ")
        return lastCommittedWord?.beforePrevious
    }
}
