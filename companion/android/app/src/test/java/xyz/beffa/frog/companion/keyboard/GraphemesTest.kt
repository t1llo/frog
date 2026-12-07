package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Test

class GraphemesTest {
    /** What is left after one backspace. */
    private fun backspace(text: String): String = text.substring(0, text.length - Graphemes.lastLength(text))

    @Test fun plainTextLosesOneCharacter() {
        assertEquals("hell", backspace("hello"))
        assertEquals("", backspace("a"))
        assertEquals(0, Graphemes.lastLength(""))
        assertEquals("ab", backspace("ab "))
    }

    @Test fun skinToneEmojiGoesAsOne() {
        assertEquals("hi ", backspace("hi 👍🏽"))
        assertEquals("", backspace("🧑🏿"))
    }

    @Test fun presentationSelectorGoesWithItsEmoji() {
        assertEquals("I ", backspace("I ❤️"))
        assertEquals("", backspace("☺️"))
    }

    @Test fun flagsPairRegionalIndicators() {
        assertEquals("go ", backspace("go 🇨🇭"))
        assertEquals("🇩🇪", backspace("🇩🇪🇨🇭"))
        // An odd run ends in a lone indicator, which goes by itself.
        assertEquals("🇩🇪", backspace("🇩🇪🇨"))
    }

    @Test fun keycapGoesAsOne() {
        assertEquals("x", backspace("x1️⃣"))
        assertEquals("", backspace("#️⃣"))
        assertEquals("", backspace("*️⃣"))
    }

    @Test fun zwjSequencesGoAsOne() {
        assertEquals("", backspace("👨‍👩‍👧‍👦"))
        assertEquals("a", backspace("a🏳️‍🌈"))
        assertEquals("👍", backspace("👍👩‍💻"))
        assertEquals("", backspace("🧑🏻‍❤️‍💋‍🧑🏼"))
        assertEquals("", backspace("🙋🏽‍♀️"))
        assertEquals("", backspace("🐦‍🔥"))
        assertEquals("", backspace("🏃🏾‍♂️‍➡️"))
    }

    @Test fun tagSequenceFlagGoesAsOne() {
        assertEquals("x", backspace("x🏴󠁧󠁢󠁳󠁣󠁴󠁿"))
    }

    @Test fun combiningMarksAndIndicSignsGoOneAtATime() {
        // Like Android's text fields: fix an accent or a vowel sign without retyping the letter.
        assertEquals("e", backspace("é"))
        assertEquals("क", backspace("कि"))
    }

    @Test fun crLfGoesAsOne() {
        assertEquals("a", backspace("a\r\n"))
        assertEquals("a", backspace("a\n"))
    }

    @Test fun strayModifiersAfterTextGoAlone() {
        assertEquals("a", backspace("a🏽"))
        assertEquals("a", backspace("a️"))
    }

    @Test fun readCutInsideASurrogatePairIsSafe() {
        // getTextBeforeCursor can start in the middle of an emoji.
        val cut = "👍🏽".substring(1) // low surrogate of 👍, then 🏽
        assertEquals(2, Graphemes.lastLength(cut))
        assertEquals(1, Graphemes.lastLength("\uDC4D"))
    }
}
