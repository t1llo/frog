package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BeforeCursorMirrorTest {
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
        m.deleted(before, n, cursor = 7, complete = true)
        assertEquals("hi ", m.at(3, 3).toString())
    }

    @Test fun aShortTailOfALongerFieldIsNotTrusted() {
        val m = BeforeCursorMirror()
        val read = "x".repeat(64)
        m.remember(read, requested = 64, cursor = 500)
        val before = m.at(500, 500)!!
        m.deleted(before, 40, cursor = 500, complete = false)
        assertNull("24 chars of a longer field could cut an emoji sequence", m.at(460, 460))
    }

    @Test fun followsTypingAndCommitsBeforeTheEditorReportsThem() {
        val m = BeforeCursorMirror()
        m.remember("I said hi to them. How are ", requested = 64, cursor = 27)
        // "y", "yo", "you" composed: the text before the word stays known, the cursor moves on.
        for (n in 1..3) m.composing(n)
        assertEquals("I said hi to them. How are ", m.known().toString())
        assertNull("the cursor is after the composing word", m.at(27, 27))
        // Space commits "you ": known at once, for the next word's context.
        m.committed("you ")
        assertEquals("I said hi to them. How are you ", m.known().toString())
        // The editor reports each edit late, in order: all are the keyboard's own.
        for (cursor in listOf(28, 29, 30, 31)) assertTrue(m.onSelection(cursor, cursor))
        assertEquals("I said hi to them. How are you ", m.at(31, 31).toString())
    }

    @Test fun anyOtherSelectionDropsIt() {
        val m = BeforeCursorMirror()
        m.remember("I said hi to them. How are ", requested = 64, cursor = 27)
        m.committed("you ")
        assertFalse("a tap elsewhere", m.onSelection(5, 5))
        assertNull(m.known())
        // Knowing nothing, it follows nothing.
        m.committed("x")
        m.composing(2)
        assertNull(m.known())
        assertFalse(m.onSelection(34, 34))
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
        assertTrue(m.onSelection(45, 45))
        assertTrue(m.onSelection(46, 46))
        assertEquals("x".repeat(40) + " see, ", m.at(46, 46).toString())
    }

    @Test fun keepsOnlyTheEndOfALongText() {
        val m = BeforeCursorMirror()
        m.remember("", requested = 64, cursor = 0)
        repeat(100) { m.committed("word ") }
        val known = m.known()!!
        assertTrue(known.length <= 256)
        assertTrue(known.endsWith("word word "))
        assertTrue(m.onSelection(500, 500))
    }

    @Test fun aNullReadClears() {
        val m = BeforeCursorMirror()
        m.remember("abc", 64, 3)
        m.remember(null, 64, 3)
        assertNull(m.at(3, 3))
    }
}
