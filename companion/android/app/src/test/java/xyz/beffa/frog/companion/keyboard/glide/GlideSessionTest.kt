package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.keyboard.ShiftState
import xyz.beffa.frog.companion.keyboard.TextRules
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
        assertNull(live.emoji)
    }

    @Test fun afterTheLiftTheWordSitsBetweenItsAlternatives() {
        val slots = GlideRules.afterGlideSlots("hello", listOf("hello", "hell", "help", "held"), null)
        assertEquals(listOf("hell", "hello", "help"), slots.words)
        assertEquals(-1, slots.autoIndex)
        assertNull(slots.emoji)
        // The word picked from the strip may sit anywhere in the list; it is never offered twice.
        assertEquals(listOf("hello", "hell", "held"), GlideRules.afterGlideSlots("hell", listOf("hello", "hell", "held"), null).words)
        assertEquals(listOf("", "hi", ""), GlideRules.afterGlideSlots("hi", listOf("hi"), null).words)
    }

    @Test fun afterTheLiftTheEmojiSitsBetweenTheAlternatives() {
        // Gboard 15 after a glided "hello": "helo | 🤗 | help"; after "world": "would | 🌍 | wield".
        val hello = GlideRules.afterGlideSlots("hello", listOf("hello", "helo", "help", "hell"), "🤗")
        assertEquals(TextRules.StripSlots(listOf("helo", "", "help"), -1, "🤗"), hello)
        val world = GlideRules.afterGlideSlots("world", listOf("world", "would", "wield"), "🌍")
        assertEquals(TextRules.StripSlots(listOf("would", "", "wield"), -1, "🌍"), world)
        // With fewer alternatives the emoji keeps the centre (Gboard shows a lone globe after "world").
        assertEquals(listOf("would", "", ""), GlideRules.afterGlideSlots("world", listOf("world", "would"), "🌍").words)
        val alone = GlideRules.afterGlideSlots("pizza", listOf("pizza"), "🍕")
        assertEquals(TextRules.StripSlots(listOf("", "", ""), -1, "🍕"), alone)
    }

    @Test fun neverMoreThanThreeSlotsNorTheWordBesideItsEmoji() {
        val pool = listOf("would", "works", "words")
        for (n in 0..pool.size) for (emoji in listOf(null, "🌍")) {
            val alternatives = listOf("world") + pool.take(n)
            val slots = GlideRules.afterGlideSlots("world", alternatives, emoji)
            val label = "$n alternatives, $emoji -> ${slots.words} ${slots.emoji}"
            assertEquals(label, 3, slots.words.size)
            assertEquals(label, -1, slots.autoIndex)
            if (emoji != null) {
                // The emoji is the centre: the word is never shown beside it.
                assertEquals(label, emoji, slots.emoji)
                assertEquals(label, "", slots.words[1])
                assertTrue(label, "world" !in slots.words)
            } else {
                assertTrue(label, slots.words.count { it == "world" } == 1)
                // A word slot is never blank beside a filled one: two alternatives or the word alone.
                assertTrue(label, slots.words == listOf("", "world", "") || slots.words.none { it.isEmpty() })
            }
            // Whatever can fill the strip does: two alternatives always show.
            if (n >= 2) assertTrue(label, slots.words.containsAll(pool.take(2)))
        }
    }

    @Test fun withTwoAlternativesNoWordSlotIsEverBlank() {
        // Whatever the decoder lists (the word in any case, acronyms, repeats), two usable alternatives
        // fill both side slots, with the emoji or the word between them.
        val lists = listOf(
            listOf("hello", "help", "hey"),
            listOf("help", "hello", "HELO", "hey"),
            listOf("hello", "Hello", "help", "help", "hey"),
            listOf("world", "would", "works", "words"),
            listOf("would", "world's", "world"),
        )
        for (alternatives in lists) {
            val word = alternatives.first { it.equals("hello", true) || it.equals("world", true) }
            for (emoji in listOf(null, "🌍")) {
                val slots = GlideRules.afterGlideSlots(word, alternatives, emoji)
                assertTrue("$alternatives $emoji -> ${slots.words}", slots.words[0].isNotEmpty() && slots.words[2].isNotEmpty())
                assertTrue(slots.words.count { it.equals(word, ignoreCase = true) } <= 1)
            }
        }
    }

    @Test fun theLiveGuessIsTheCommonWordAHalfDrawnPathHeadsFor() {
        // As the decoder scores them: the fit, plus its weighted prior.
        fun c(word: String, fit: Float, prior: Float) = GestureDecoder.Candidate(word, fit + GestureDecoder.Params().priorWeight * prior, prior, fit)
        // Halfway through w-o-r-l-d a rare word fits best; the common one close behind is shown.
        assertEquals("who", GlideRules.liveGuess(listOf(c("wiki", -1.4f, -7.9f), c("who", -6.9f, -2.8f))))
        assertEquals("why", GlideRules.liveGuess(listOf(c("Wei", -1.5f, -9.5f), c("WWII", -1.5f, -9.5f), c("why", -4f, -3.2f))))
        // A common word a little behind a rare one leads, the better scoring of two...
        assertEquals("weekly", GlideRules.liveGuess(listOf(c("weepy", -0.2f, -10.1f), c("wept", -1.2f, -8f), c("weekly", -4f, -6f))))
        assertEquals("would", GlideRules.liveGuess(listOf(c("world", -2f, -4.2f), c("would", -2.6f, -2.8f))))
        // ...and the plain word, not its apostrophe twin.
        assertEquals("hell", GlideRules.liveGuess(listOf(c("he'll", -1f, -5.6f), c("hell", -1f, -6.3f), c("heel", -1.6f, -7.2f))))
        // A rare word (or name) the whole path fits, far ahead of any common one, is shown, as is a common name.
        assertEquals("whorl", GlideRules.liveGuess(listOf(c("whorl", -0.8f, -8.7f), c("work", -14f, -3.4f))))
        assertEquals("Weldon", GlideRules.liveGuess(listOf(c("Weldon", -0.9f, -10.7f))))
        assertEquals("London", GlideRules.liveGuess(listOf(c("London", -1.5f, -5.2f), c("loud", -1.8f, -6f))))
        // A rare word half the path happens to fit, or a common one it doesn't resemble: keep what is shown.
        assertNull(GlideRules.liveGuess(listOf(c("hajj", -6.2f, -9f), c("Hedi", -5.3f, -12.1f))))
        assertNull(GlideRules.liveGuess(listOf(c("harsh", -12.7f, -7f))))
        assertNull(GlideRules.liveGuess(emptyList()))
        // A rare word the path fits as a finished glide does, no common word within LIVE_RARE_LEAD of it...
        assertEquals("penguin", GlideRules.liveGuess(listOf(c("penguin", -2.8f, -9.3f), c("pension", -9f, -7.2f))))
        // ...but not with a common one close behind (then the steady path decides, GlideLiveGuess)...
        assertEquals("glove", GlideRules.liveGuess(listOf(c("glide", -2.5f, -9.5f), c("glove", -7f, -7.2f))))
        // ...a long rare word that fits less closely but leads every word by far...
        assertEquals("psychoanalyst", GlideRules.liveGuess(listOf(c("psychoanalyst", -5.2f, -8.4f), c("percussionist", -38f, -7.8f))))
        // ...and never an acronym of a rare word.
        assertNull(GlideRules.liveGuess(listOf(c("HF", -2f, -10.9f))))
        // Learned words and a second language's common words are common whatever their prior.
        val learned = GestureDecoder.Candidate("zorbly", -2.6f + GestureDecoder.Params().priorWeight * -7.6f, -7.6f, -2.6f, common = true)
        assertEquals("zorbly", GlideRules.liveGuess(listOf(learned, c("zone", -7.9f, -7.3f))))
    }

    @Test fun aWordThePathKeepsMeaningIsShownWhateverItsFrequency() {
        fun c(word: String, fit: Float, prior: Float) = GestureDecoder.Candidate(word, fit + GestureDecoder.Params().priorWeight * prior, prior, fit)
        val live = GlideLiveGuess()
        // Into the last key of g-l-i-d-e: the common word close behind first, then glide, still best.
        assertEquals("glove", live.next(listOf(c("glide", -2.6f, -9.5f), c("glove", -7f, -7.2f))))
        assertEquals("glide", live.next(listOf(c("glide", -2.4f, -9.5f), c("glove", -7.5f, -7.2f))))
        // A new glide starts from nothing.
        live.reset()
        assertEquals("glove", live.next(listOf(c("glide", -2.4f, -9.5f), c("glove", -7.5f, -7.2f))))
        // Half of w-o-r-l-d fits wiki, then less as the finger moves on: it never shows.
        live.reset()
        assertEquals("who", live.next(listOf(c("wiki", -1.43f, -7.86f), c("who", -6.95f, -2.76f))))
        assertNull(live.next(listOf(c("wiki", -3.03f, -7.86f), c("weird", -9f, -7f))))
        // Steady, a long word fitting less closely shows when it leads by far; not when it fits poorly.
        live.reset()
        live.next(listOf(c("biogeochemistry", -7.6f, -10f), c("biophysicist", -31f, -9.7f)))
        assertEquals("biogeochemistry", live.next(listOf(c("biogeochemistry", -7.4f, -10f), c("biophysicist", -31.5f, -9.7f))))
        live.reset()
        live.next(listOf(c("whorl", -4.5f, -8.7f), c("worth", -7f, -5.51f)))
        assertEquals("worth", live.next(listOf(c("whorl", -4.4f, -8.7f), c("worth", -7f, -5.51f))))
        // Never a rare acronym; an apostrophe form gives way to its plain twin.
        live.reset()
        live.next(listOf(c("HF", -3f, -10.9f)))
        assertNull(live.next(listOf(c("HF", -3f, -10.9f))))
        live.reset()
        live.next(listOf(c("he'll", -0.75f, -5.6f), c("hell", -0.75f, -6.3f)))
        assertEquals("hell", live.next(listOf(c("he'll", -0.75f, -5.6f), c("hell", -0.75f, -6.3f))))
        assertNull(live.next(emptyList()))
        // The first word of a glide is any common one near its start, as on Gboard; after it, the usual floor.
        live.reset()
        assertEquals("hug", live.next(listOf(c("HGH", -6.7f, -12.1f), c("hug", -14.1f, -7f))))
        assertNull(live.next(listOf(c("HF", -3.1f, -10.9f), c("hut", -10f, -7.2f))))
    }

    @Test fun anApostropheFormGivesWayToItsPlainTwin() {
        fun c(word: String) = GestureDecoder.Candidate(word, -5f, -5f, -1f)
        assertTrue(GlideRules.hasPlainTwin("he'll", listOf(c("he'll"), c("hell"))))
        assertTrue(GlideRules.hasPlainTwin("world's", listOf(c("Worlds"), c("world's"))))
        assertTrue(GlideRules.hasPlainTwin("we’re", listOf(c("were"))))
        assertFalse(GlideRules.hasPlainTwin("hell", listOf(c("he'll"), c("hell"))))
        assertFalse(GlideRules.hasPlainTwin("world's", listOf(c("world"), c("works"))))
    }

    @Test fun inflectionsOfAGlidedWord() {
        val world = GlideRules.inflections("world")
        assertTrue(world.toString(), "worlds" in world && "world" !in world)
        val works = GlideRules.inflections("works")
        assertTrue(works.toString(), listOf("work", "worked", "working").all { it in works } && "works" !in works)
        assertTrue("making" in GlideRules.inflections("make") && "made" !in GlideRules.inflections("make"))
        assertTrue("try" in GlideRules.inflections("tries") && "tried" in GlideRules.inflections("tries"))
        assertTrue("boxes" in GlideRules.inflections("box"))
        // Names with an apostrophe, short words and anything but letters: none.
        assertTrue(GlideRules.inflections("he'll").isEmpty() && GlideRules.inflections("hi").isEmpty())
    }

    @Test fun acronymsAndCaseTwinsAreNotOfferedForAWordInSmallLetters() {
        val slots = GlideRules.afterGlideSlots("hello", listOf("hello", "HELO", "Hello", "hell", "HTTP", "help"), null)
        assertEquals(listOf("hell", "hello", "help"), slots.words)
        // With caps lock everything is in capitals and stays.
        assertEquals(listOf("HELL", "HELLO", "HELP"), GlideRules.afterGlideSlots("HELLO", listOf("HELLO", "HELL", "HELP"), null).words)
        // A name stays: it is not an acronym.
        assertEquals(listOf("Paris", "parts", "pairs"), GlideRules.afterGlideSlots("parts", listOf("parts", "Paris", "pairs"), null).words)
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
