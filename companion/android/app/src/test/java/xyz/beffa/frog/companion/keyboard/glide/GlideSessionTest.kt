package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.keyboard.ShiftState
import java.util.Locale

class GlideSessionTest {
    @Test fun leadingSpaceOnlyAfterAWordOrClosingPunctuation() {
        assertTrue(GlideRules.needsLeadingSpace("hello"))
        assertTrue(GlideRules.needsLeadingSpace("hello,"))
        assertTrue(GlideRules.needsLeadingSpace("Done."))
        assertTrue(GlideRules.needsLeadingSpace("(yes)"))
        assertTrue(GlideRules.needsLeadingSpace("50%"))
        assertTrue(GlideRules.needsLeadingSpace("say \"hi\""))
        assertFalse(GlideRules.needsLeadingSpace(""))
        assertFalse(GlideRules.needsLeadingSpace("hello "))
        assertFalse(GlideRules.needsLeadingSpace("line\n"))
        assertFalse(GlideRules.needsLeadingSpace("("))
        assertFalse(GlideRules.needsLeadingSpace("a ("))
        assertFalse(GlideRules.needsLeadingSpace("say \""))
        assertFalse(GlideRules.needsLeadingSpace("\""))
        assertFalse(GlideRules.needsLeadingSpace("well-"))
        assertFalse(GlideRules.needsLeadingSpace("me@"))
        assertFalse(GlideRules.needsLeadingSpace("#"))
        assertFalse(GlideRules.needsLeadingSpace("a/"))
    }

    @Test fun phantomSpaceGoesBeforeLettersNotAttachingPunctuation() {
        assertTrue(GlideRules.takesPhantomSpace("w"))
        assertTrue(GlideRules.takesPhantomSpace("W"))
        assertTrue(GlideRules.takesPhantomSpace("5"))
        assertTrue(GlideRules.takesPhantomSpace("("))
        for (p in listOf(".", ",", "!", "?", ";", ":", ")", "'", "-", "@")) assertFalse(p, GlideRules.takesPhantomSpace(p))
        assertFalse(GlideRules.takesPhantomSpace(""))
    }

    @Test fun shiftShapesTheGlidedWord() {
        assertEquals("Hello", GlideRules.applyShift("hello", ShiftState.ON, Locale.ENGLISH))
        assertEquals("HELLO", GlideRules.applyShift("hello", ShiftState.LOCKED, Locale.ENGLISH))
        assertEquals("hello", GlideRules.applyShift("hello", ShiftState.OFF, Locale.ENGLISH))
        assertEquals("Haus", GlideRules.applyShift("Haus", ShiftState.OFF, Locale.GERMAN))
        assertEquals("I'm", GlideRules.applyShift("I'm", ShiftState.ON, Locale.ENGLISH))
        assertEquals("ÜBER", GlideRules.applyShift("über", ShiftState.LOCKED, Locale.GERMAN))
    }

    @Test fun stripPutsTheBestGuessInTheMiddle() {
        assertEquals(listOf("hell", "hello", "help"), GlideRules.stripSlots(listOf("hello", "hell", "help", "held")))
        assertEquals(listOf("", "hi", ""), GlideRules.stripSlots(listOf("hi")))
        assertEquals(emptyList<String>(), GlideRules.stripSlots(emptyList()))
    }

    @Test fun glideThenLetterGetsTheSpaceAndEndsTheSession() {
        val s = GlideSession()
        s.glided("hello", listOf("hello", "hell"), composing = true)
        assertTrue(s.active)
        assertTrue(s.beforeTyping("w"))
        assertFalse(s.active)
        // Nothing pending any more.
        assertFalse(s.beforeTyping("o"))
    }

    @Test fun glideThenPunctuationSwallowsTheSpace() {
        val s = GlideSession()
        s.glided("hello", emptyList(), composing = true)
        assertFalse(s.beforeTyping("-"))
        assertFalse(s.active)
    }

    @Test fun theSpaceStaysPendingThroughPunctuationUsuallyFollowedByOne() {
        // "hello" glided, "," tapped, "w" tapped: "hello, w" as on Gboard and LatinIME.
        val s = GlideSession()
        s.glided("hello", listOf("hello", "hell"), composing = true)
        assertFalse(s.beforeTyping(","))
        assertTrue(s.active)
        assertNull(s.word)
        assertFalse(s.composing)
        assertTrue(s.alternatives.isEmpty())
        assertEquals("hello,", s.tail)
        assertTrue(s.beforeTyping("w"))
        assertFalse(s.active)

        // Several in a row ("?!") keep it too; the tail follows the text.
        s.glided("what", emptyList(), composing = true)
        assertFalse(s.beforeTyping("?"))
        assertFalse(s.beforeTyping("!"))
        assertEquals("what?!", s.tail)
        assertTrue(s.beforeTyping("("))
    }

    @Test fun spaceOrBackspaceAfterThePunctuationDropsThePendingSpace() {
        val s = GlideSession()
        s.glided("hello", emptyList(), composing = true)
        s.beforeTyping(".")
        assertFalse(s.beforeTyping(""))
        assertFalse(s.active)

        s.glided("hello", emptyList(), composing = true)
        s.beforeTyping(".")
        // Backspace takes the "." as a character, not the word, and ends the session.
        assertFalse(s.deletesWholeWord(repeat = 0))
        assertFalse(s.active)
    }

    @Test fun pickingAfterPunctuationDoesNotReviveTheWord() {
        val s = GlideSession()
        s.glided("hello", listOf("hello", "help"), composing = true)
        s.beforeTyping(",")
        s.replaced("help")
        assertNull(s.word)
        assertEquals("hello,", s.tail)
    }

    @Test fun spaceOrEnterJustEndsTheSession() {
        val s = GlideSession()
        s.glided("hello", emptyList(), composing = true)
        assertFalse(s.beforeTyping(""))
        assertFalse(s.active)
    }

    @Test fun firstBackspaceTakesTheWholeWordThenCharacters() {
        val s = GlideSession()
        s.glided("hello", emptyList(), composing = true)
        assertTrue(s.deletesWholeWord(repeat = 0))
        assertFalse(s.active)
        assertFalse(s.deletesWholeWord(repeat = 0))
    }

    @Test fun holdingBackspaceRightAfterAGlideDeletesNormally() {
        val s = GlideSession()
        s.glided("hello", emptyList(), composing = true)
        assertFalse(s.deletesWholeWord(repeat = 3))
        assertFalse(s.active)
    }

    @Test fun pickingAnAlternativeKeepsItGlided() {
        val s = GlideSession()
        s.glided("hello", listOf("hello", "help"), composing = true)
        s.replaced("help")
        assertEquals("help", s.word)
        assertTrue(s.composing)
        assertEquals(listOf("hello", "help"), s.alternatives)
        assertTrue(s.beforeTyping("t"))
    }

    @Test fun clearForgetsEverything() {
        val s = GlideSession()
        s.glided("hello", listOf("hello"), composing = false)
        s.clear()
        assertNull(s.word)
        assertFalse(s.composing)
        assertTrue(s.alternatives.isEmpty())
        s.replaced("x")
        assertNull(s.word)
    }
}
