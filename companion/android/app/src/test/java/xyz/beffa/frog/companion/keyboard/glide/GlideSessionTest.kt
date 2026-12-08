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

    @Test fun whileGlidingTheStripShowsOneGuessInTheMiddle() {
        val live = GlideRules.liveSlots("hello")
        assertEquals(listOf("", "hello", ""), live.words)
        assertEquals(-1, live.autoIndex)
        assertTrue(live.emoji.isEmpty())
    }

    @Test fun afterTheLiftTheWordSitsBetweenItsAlternatives() {
        val slots = GlideRules.afterGlideSlots("hello", listOf("hello", "hell", "help", "held"), emptyList())
        assertEquals(listOf("hell", "hello", "help"), slots.words)
        assertEquals(-1, slots.autoIndex)
        assertTrue(slots.emoji.isEmpty())
        // The word picked from the strip may sit anywhere in the list; it is never offered twice.
        assertEquals(listOf("hello", "hell", "held"), GlideRules.afterGlideSlots("hell", listOf("hello", "hell", "held"), emptyList()).words)
        assertEquals(listOf("", "hi", ""), GlideRules.afterGlideSlots("hi", listOf("hi"), emptyList()).words)
    }

    @Test fun afterTheLiftEmojiTakeTheRightAndTheWordMakesRoom() {
        // Gboard after glided "world": "would | works | 🌎 🌍".
        val slots = GlideRules.afterGlideSlots("world", listOf("world", "would", "works", "words"), listOf("🌎", "🌍", "🌏"))
        assertEquals(listOf("would", "works", ""), slots.words)
        assertEquals(listOf("🌎", "🌍"), slots.emoji)
        assertEquals(-1, slots.autoIndex)
        // With one alternative the word takes the second word slot: never a blank between words and emoji.
        val one = GlideRules.afterGlideSlots("world", listOf("world", "would"), listOf("🌎", "🌍"))
        assertEquals(listOf("would", "world", ""), one.words)
        assertEquals(listOf("🌎", "🌍"), one.emoji)
        // With only the word itself it shows alone and centred, as while gliding: no blank word slot.
        val alone = GlideRules.afterGlideSlots("pizza", listOf("pizza"), listOf("🍕"))
        assertEquals(listOf("", "pizza", ""), alone.words)
        assertTrue(alone.emoji.isEmpty())
    }

    @Test fun noWordSlotIsEverBlankBesideAFilledOne() {
        val pool = listOf("would", "works", "words")
        for (n in 0..pool.size) for (e in 0..3) {
            val alternatives = listOf("world") + pool.take(n)
            val emoji = listOf("🌎", "🌍", "🌏").take(e)
            val slots = GlideRules.afterGlideSlots("world", alternatives, emoji)
            val label = "$n alternatives, $e emoji -> ${slots.words} ${slots.emoji}"
            assertEquals(label, 3, slots.words.size)
            val alone = slots.words == listOf("", "world", "") && slots.emoji.isEmpty()
            val wordSlots = if (slots.emoji.isEmpty()) slots.words else slots.words.take(2)
            assertTrue(label, alone || wordSlots.none { it.isEmpty() })
            if (slots.emoji.isNotEmpty()) assertEquals(label, "", slots.words[2])
            assertTrue(label, slots.words.count { it == "world" } <= 1)
            // Whatever can fill the strip does: two alternatives always show, one shows beside emoji.
            if (n >= 2) assertTrue(label, slots.words.containsAll(pool.take(2)))
            if (n == 1 && e > 0) assertEquals(label, listOf("would", "world", ""), slots.words)
        }
    }

    @Test fun withTwoAlternativesNoWordSlotIsEverBlank() {
        // Whatever the decoder lists (the word in any case, acronyms, repeats), two usable alternatives
        // fill every word slot, with emoji or without.
        val lists = listOf(
            listOf("hello", "help", "hey"),
            listOf("help", "hello", "HELO", "hey"),
            listOf("hello", "Hello", "help", "help", "hey"),
            listOf("world", "would", "works", "words"),
            listOf("would", "world's", "world"),
        )
        for (alternatives in lists) {
            val word = alternatives.first { it.equals("hello", true) || it.equals("world", true) }
            for (emoji in listOf(emptyList(), listOf("🌎"), listOf("🌎", "🌍", "🌏"))) {
                val slots = GlideRules.afterGlideSlots(word, alternatives, emoji)
                val wordSlots = if (slots.emoji.isEmpty()) slots.words else slots.words.take(2)
                assertTrue("$alternatives $emoji -> ${slots.words}", wordSlots.none { it.isEmpty() })
                assertTrue(slots.words.count { it.equals(word, ignoreCase = true) } <= 1)
            }
        }
    }

    @Test fun theLiveGuessPassesOverRareNamesHalfAPathFits() {
        fun c(word: String, score: Float, prior: Float) = GestureDecoder.Candidate(word, score, prior)
        // Halfway through w-o-r-l-d: "Weldon" (a rare name) fits a little better than "work".
        assertEquals("work", GlideRules.liveGuess(listOf(c("Weldon", -16.5f, -10.7f), c("work", -17.7f, -5f))))
        assertEquals("why", GlideRules.liveGuess(listOf(c("Wei", -10.8f, -9.5f), c("WWII", -10.8f, -9.5f), c("why", -12f, -5f))))
        // A name that clearly fits better is shown, as is a common one (God, London) or a brand.
        assertEquals("Weldon", GlideRules.liveGuess(listOf(c("Weldon", -6f, -10.7f), c("work", -12f, -5f))))
        assertEquals("London", GlideRules.liveGuess(listOf(c("London", -6f, -5.2f), c("loud", -6.5f, -6f))))
        assertEquals("good", GlideRules.liveGuess(listOf(c("good", -3f, -3f), c("God", -4f, -4.7f))))
        // Nothing but rare names: keep what is shown.
        assertNull(GlideRules.liveGuess(listOf(c("Wei", -10.8f, -9.5f), c("Wii", -11f, -9.9f))))
        assertNull(GlideRules.liveGuess(emptyList()))
    }

    @Test fun acronymsAndCaseTwinsAreNotOfferedForAWordInSmallLetters() {
        val slots = GlideRules.afterGlideSlots("hello", listOf("hello", "HELO", "Hello", "hell", "HTTP", "help"), emptyList())
        assertEquals(listOf("hell", "hello", "help"), slots.words)
        // With caps lock everything is in capitals and stays.
        assertEquals(listOf("HELL", "HELLO", "HELP"), GlideRules.afterGlideSlots("HELLO", listOf("HELLO", "HELL", "HELP"), emptyList()).words)
        // A name stays: it is not an acronym.
        assertEquals(listOf("Paris", "parts", "pairs"), GlideRules.afterGlideSlots("parts", listOf("parts", "Paris", "pairs"), emptyList()).words)
    }

    @Test fun likelierNextWordsGetALargerBonus() {
        val context = GlideRules.contextOf(listOf("you", "the", "it"))!!
        assertEquals(GlideRules.CONTEXT_BONUS, context.bonus("you"), 1e-6f)
        assertEquals(GlideRules.CONTEXT_BONUS * GlideRules.CONTEXT_DECAY, context.bonus("The"), 1e-6f)
        assertTrue(context.bonus("you") > context.bonus("the"))
        assertTrue(context.bonus("the") > context.bonus("it"))
        assertTrue(context.bonus("it") > 0f)
        assertEquals(0f, context.bonus("hello"), 0f)
        assertNull(GlideRules.contextOf(emptyList()))
    }

    @Test fun glideThenLetterGetsTheSpaceAndEndsTheSession() {
        val s = GlideSession()
        s.glided("hello", listOf("hello", "hell"))
        assertTrue(s.active)
        assertTrue(s.beforeTyping("w"))
        assertFalse(s.active)
        // Nothing pending any more.
        assertFalse(s.beforeTyping("o"))
    }

    @Test fun glideThenPunctuationSwallowsTheSpace() {
        val s = GlideSession()
        s.glided("hello", emptyList())
        assertFalse(s.beforeTyping("-"))
        assertFalse(s.active)
    }

    @Test fun theSpaceStaysPendingThroughPunctuationUsuallyFollowedByOne() {
        // "hello" glided, "," tapped, "w" tapped: "hello, w" as on Gboard and LatinIME.
        val s = GlideSession()
        s.glided("hello", listOf("hello", "hell"))
        assertFalse(s.beforeTyping(","))
        assertTrue(s.active)
        assertNull(s.word)
        assertTrue(s.alternatives.isEmpty())
        assertEquals("hello,", s.tail)
        assertTrue(s.beforeTyping("w"))
        assertFalse(s.active)

        // Several in a row ("?!") keep it too; the tail follows the text.
        s.glided("what", emptyList())
        assertFalse(s.beforeTyping("?"))
        assertFalse(s.beforeTyping("!"))
        assertEquals("what?!", s.tail)
        assertTrue(s.beforeTyping("("))
    }

    @Test fun spaceOrBackspaceAfterThePunctuationDropsThePendingSpace() {
        val s = GlideSession()
        s.glided("hello", emptyList())
        s.beforeTyping(".")
        assertFalse(s.beforeTyping(""))
        assertFalse(s.active)

        s.glided("hello", emptyList())
        s.beforeTyping(".")
        // Backspace takes the "." as a character, not the word, and ends the session.
        assertFalse(s.deletesWholeWord(repeat = 0))
        assertFalse(s.active)
    }

    @Test fun pickingAfterPunctuationDoesNotReviveTheWord() {
        val s = GlideSession()
        s.glided("hello", listOf("hello", "help"))
        s.beforeTyping(",")
        s.replaced("help")
        assertNull(s.word)
        assertEquals("hello,", s.tail)
    }

    @Test fun spaceOrEnterJustEndsTheSession() {
        val s = GlideSession()
        s.glided("hello", emptyList())
        assertFalse(s.beforeTyping(""))
        assertFalse(s.active)
    }

    @Test fun firstBackspaceTakesTheWholeWordThenCharacters() {
        val s = GlideSession()
        s.glided("hello", emptyList())
        assertTrue(s.deletesWholeWord(repeat = 0))
        assertFalse(s.active)
        assertFalse(s.deletesWholeWord(repeat = 0))
    }

    @Test fun holdingBackspaceRightAfterAGlideDeletesNormally() {
        val s = GlideSession()
        s.glided("hello", emptyList())
        assertFalse(s.deletesWholeWord(repeat = 3))
        assertFalse(s.active)
    }

    @Test fun pickingAnAlternativeKeepsItGlided() {
        val s = GlideSession()
        s.glided("hello", listOf("hello", "help"))
        s.replaced("help")
        assertEquals("help", s.word)
        assertEquals(listOf("hello", "help"), s.alternatives)
        assertTrue(s.beforeTyping("t"))
    }

    @Test fun clearForgetsEverything() {
        val s = GlideSession()
        s.glided("hello", listOf("hello"))
        s.clear()
        assertNull(s.word)
        assertTrue(s.alternatives.isEmpty())
        s.replaced("x")
        assertNull(s.word)
    }

    /** A text field as the service sees it: the text, the cursor at its end, and no composing span ever. */
    private class FakeEditor(var text: String) : GlideEditor {
        override fun textBeforeCursor(n: Int): CharSequence = text.takeLast(n)
        override fun commit(text: String) {
            this.text += text
        }
        override fun deleteBeforeCursor(n: Int) {
            text = text.dropLast(n)
        }
    }

    @Test fun theGlidedWordIsTypedAsFinishedText() {
        // GlideEditor has no composing call at all: the word goes in as plain text, no underline.
        val e = FakeEditor("Say ")
        val s = GlideSession()
        s.commit(e, "hello", listOf("hello", "hell", "help"))
        assertEquals("Say hello", e.text)
        assertEquals("hello", s.word)
        assertEquals(listOf("hello", "hell", "help"), s.alternatives)
        assertTrue(s.active)
    }

    @Test fun aStripPickReplacesTheGlidedWord() {
        val e = FakeEditor("Say ")
        val s = GlideSession()
        s.commit(e, "hello", listOf("hello", "hell", "help"))
        assertTrue(s.pick(e, "help"))
        assertEquals("Say help", e.text)
        assertEquals("help", s.word)
        // And again: the pick replaced the word, so the next pick replaces that.
        assertTrue(s.pick(e, "hell"))
        assertEquals("Say hell", e.text)
        // The pending space still comes before the next letter.
        assertTrue(s.beforeTyping("t"))
    }

    @Test fun aPickAfterTheTextChangedLeavesItAlone() {
        val e = FakeEditor("")
        val s = GlideSession()
        s.commit(e, "hello", listOf("hello", "help"))
        e.text = "hello world"
        assertFalse(s.pick(e, "help"))
        assertEquals("hello world", e.text)
        assertFalse(s.active)
    }

    @Test fun oneBackspaceDeletesTheWholeGlidedWord() {
        val e = FakeEditor("I said ")
        val s = GlideSession()
        s.commit(e, "hello", listOf("hello"))
        assertTrue(s.deleteWord(e, repeat = 0))
        assertEquals("I said ", e.text)
        assertFalse(s.active)
        // The next backspace is an ordinary one.
        assertFalse(s.deleteWord(e, repeat = 0))
        assertEquals("I said ", e.text)
    }

    @Test fun backspaceTakesAPickedWordWholeToo() {
        val e = FakeEditor("")
        val s = GlideSession()
        s.commit(e, "hello", listOf("hello", "help"))
        s.pick(e, "help")
        assertTrue(s.deleteWord(e, repeat = 0))
        assertEquals("", e.text)
    }

    @Test fun backspaceLeavesTextThatIsNoLongerTheGlidedWord() {
        val e = FakeEditor("")
        val s = GlideSession()
        s.commit(e, "hello", listOf("hello"))
        e.text = "hello!"
        assertFalse(s.deleteWord(e, repeat = 0))
        assertEquals("hello!", e.text)
        assertFalse(s.active)

        // Held backspace deletes characters as usual.
        s.commit(e, "world", listOf("world"))
        assertFalse(s.deleteWord(e, repeat = 2))
        assertEquals("hello!world", e.text)
    }

    @Test fun anEmojiPickedAfterAGlideTakesThePendingSpace() {
        // Glide "world", tap 🌎 in the strip: "world 🌎", as Gboard types it and as "pizza 🍕" goes in.
        val e = FakeEditor("Hello ")
        val s = GlideSession()
        s.commit(e, "world", listOf("world", "would", "works"))
        assertTrue(s.beforeEmoji())
        assertFalse(s.active)
        assertNull(s.word)
        // The strip goes back to normal: nothing glided is left to offer.
        assertTrue(s.alternatives.isEmpty())
        // After punctuation the space is still owed: "world, 🌎".
        s.commit(e, "world", listOf("world"))
        assertFalse(s.beforeTyping(","))
        assertTrue(s.beforeEmoji())
        // Without a glide nothing is owed.
        assertFalse(s.beforeEmoji())
    }

    @Test fun movingTheCursorAwayEndsTheGlide() {
        // "the cat sat by the" with "the" glided last: the editor reports the cursor at 18.
        val e = FakeEditor("the cat sat by ")
        val s = GlideSession()
        s.commit(e, "the", listOf("the", "they"))
        assertFalse(s.selectionChanged(18, 18))
        assertTrue(s.active)
        // A repeated report of the same place changes nothing.
        assertFalse(s.selectionChanged(18, 18))
        // A tap right after the first "the": the session ends, so backspace or a pick can't touch it.
        assertTrue(s.selectionChanged(3, 3))
        assertFalse(s.active)
        assertFalse(s.deleteWord(FakeEditor("the"), repeat = 0))
        assertFalse(s.pick(FakeEditor("the"), "they"))
        // Nothing active, nothing to report.
        assertFalse(s.selectionChanged(9, 9))
    }

    @Test fun selectingTextEndsTheGlide() {
        val s = GlideSession()
        s.commit(FakeEditor(""), "hello", listOf("hello"))
        assertFalse(s.selectionChanged(5, 5))
        assertTrue(s.selectionChanged(0, 5))
        assertFalse(s.active)
        // Even when the selection is the first report after the glide.
        s.commit(FakeEditor(""), "hello", listOf("hello"))
        assertTrue(s.selectionChanged(0, 5))
    }

    @Test fun theSessionFollowsItsOwnEdits() {
        val e = FakeEditor("")
        val s = GlideSession()
        s.commit(e, "hello", listOf("hello", "help", "hellp"))
        assertFalse(s.selectionChanged(5, 5))
        // A pick of another length moves the cursor: the next report is where it now belongs.
        s.pick(e, "help")
        assertFalse(s.selectionChanged(4, 4))
        assertTrue(s.active)
        // One of the same length may go unreported; the cursor is where it was.
        s.pick(e, "hell")
        assertFalse(s.selectionChanged(4, 4))
        // Punctuation that keeps the space pending moves the cursor one on.
        assertFalse(s.beforeTyping(","))
        assertFalse(s.selectionChanged(5, 5))
        assertTrue(s.active)
        // A move anywhere else ends it.
        assertTrue(s.selectionChanged(2, 2))
        assertFalse(s.active)
    }

    @Test fun shiftKeepsBrandSpellings() {
        assertEquals("iPhone", GlideRules.applyShift("iPhone", ShiftState.ON, Locale.ENGLISH))
        assertEquals("eBay", GlideRules.applyShift("eBay", ShiftState.ON, Locale.ENGLISH))
        assertEquals("McDonald's", GlideRules.applyShift("McDonald's", ShiftState.ON, Locale.ENGLISH))
        // Caps lock still writes everything in capitals.
        assertEquals("IPHONE", GlideRules.applyShift("iPhone", ShiftState.LOCKED, Locale.ENGLISH))
    }
}
