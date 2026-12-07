package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ErrorModelTest {
    private fun ErrorModel.sub(typed: Char, intended: Char) = substitution(indexOf(typed), indexOf(intended))
    private fun ErrorModel.near(a: Char, b: Char) = isNeighbour(indexOf(a), indexOf(b))

    @Test fun neighboursFollowTheKeyLayout() {
        val qwerty = ErrorModel(KeyLayout.QWERTY)
        assertTrue(qwerty.near('q', 'w'))
        assertTrue(qwerty.near('g', 'h'))
        assertTrue(qwerty.near('o', 'l'))
        assertFalse(qwerty.near('q', 'p'))
        assertFalse(qwerty.near('a', 'm'))
        val azerty = ErrorModel(KeyLayout.AZERTY)
        assertTrue(azerty.near('a', 'z'))
        assertFalse(azerty.near('q', 'w'))
        val qwertz = ErrorModel(KeyLayout.QWERTZ)
        assertTrue(qwertz.near('z', 'u'))
        assertFalse(qwertz.near('y', 'u'))
    }

    @Test fun slipsCostMoreWithDistance() {
        val m = ErrorModel(KeyLayout.QWERTY)
        assertEquals(0f, m.sub('e', 'e'))
        assertEquals(ErrorModel.NEAR, m.sub('w', 'e'), 0.001f)
        assertTrue(m.sub('w', 'e') < m.sub('q', 'e'))
        assertEquals(ErrorModel.FAR, m.sub('q', 'm'), 0.001f)
        // Vowels are swapped by spelling, not only by thumbs.
        assertTrue(m.sub('a', 'e') <= ErrorModel.VOWEL_SWAP)
    }

    @Test fun accentsApostrophesAndDoubleLettersAreCheap() {
        val m = ErrorModel(KeyLayout.QWERTZ, "äöüßé".toList())
        assertEquals(ErrorModel.ACCENT_DROPPED, m.sub('u', 'ü'), 0.001f)
        assertEquals(ErrorModel.ACCENT_DROPPED, m.sub('e', 'é'), 0.001f)
        assertEquals(ErrorModel.APOSTROPHE_DROPPED, m.omission(m.indexOf('\''), m.indexOf('n')), 0.001f)
        assertEquals(ErrorModel.DOUBLE_DROPPED, m.omission(m.indexOf('l'), m.indexOf('l')), 0.001f)
        assertTrue(ErrorModel.DOUBLE_DROPPED < ErrorModel.OMISSION)
        // "ue" for "ü", "ss" for "ß".
        val ue = m.indexOf('ü')
        assertEquals(m.indexOf('u'), m.digraphFirst(ue))
        assertEquals(m.indexOf('e'), m.digraphSecond(ue))
        assertEquals(m.indexOf('s'), m.digraphSecond(m.indexOf('ß')))
        assertEquals('s', ErrorModel.baseOf('ß'))
        assertEquals('a', ErrorModel.baseOf('à'))
    }

    @Test fun extraLettersCostByKind() {
        val m = ErrorModel(KeyLayout.QWERTY)
        val typed = "helllo".map { m.indexOf(it) }.toIntArray()
        assertEquals(ErrorModel.DOUBLE_TYPED, m.insertion(typed, typed.size, 3), 0.001f)
        val stray = "heqllo".map { m.indexOf(it) }.toIntArray()
        assertEquals(ErrorModel.INSERTION, m.insertion(stray, stray.size, 2), 0.001f)
        val first = "xhello".map { m.indexOf(it) }.toIntArray()
        assertTrue(m.insertion(first, first.size, 0) > ErrorModel.INSERTION)
    }
}
