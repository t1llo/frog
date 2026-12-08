package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The US English long-press letters. */
class LayoutsTest {

    private val english = Layouts.letters(FieldKind.TEXT, numberRow = false)

    private fun letterKey(layout: KeyboardLayout, s: String): Key =
        layout.rows.flatten().first { it.type == KeyType.CHAR && it.text == s }

    @Test fun englishMoreKeysAreAospEnglish() {
        val expected = mapOf(
            "a" to listOf("à", "á", "â", "ä", "æ", "ã", "å", "ā"),
            "c" to listOf("ç"),
            "e" to listOf("3", "é", "è", "ê", "ë", "ē"),
            "i" to listOf("8", "î", "ï", "í", "ī", "ì"),
            "n" to listOf("ñ"),
            "o" to listOf("9", "ô", "ö", "ò", "ó", "œ", "ø", "ō", "õ"),
            "s" to listOf("ß"),
            "u" to listOf("7", "û", "ü", "ù", "ú", "ū"),
            "y" to listOf("6", "ÿ", "ý"),
        )
        for ((letter, popup) in expected) assertEquals("popup of $letter", popup, letterKey(english, letter).popup)
    }

    @Test fun lettersWithoutChoicesShowNoDotsOrHint() {
        for (s in "ghjklzxvbmdf".map(Char::toString)) {
            val key = letterKey(english, s)
            assertTrue("$s has no long-press choices", key.popup.isEmpty())
            assertNull("$s has no corner hint", key.hint)
        }
        // The top row's other letters have only their digit.
        for (s in "qwrtp".map(Char::toString)) assertEquals(1, letterKey(english, s).popup.size)
    }
}
