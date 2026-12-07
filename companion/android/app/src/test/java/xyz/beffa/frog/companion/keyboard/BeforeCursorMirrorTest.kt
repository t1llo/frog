package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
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

    @Test fun aNullReadClears() {
        val m = BeforeCursorMirror()
        m.remember("abc", 64, 3)
        m.remember(null, 64, 3)
        assertNull(m.at(3, 3))
    }
}
