package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale

class TextRulesTest {
    @Test fun wordBeforeStopsAtSpacesAndPunctuation() {
        assertEquals("wor", TextRules.wordBefore("hello wor"))
        assertEquals("", TextRules.wordBefore("hello "))
        assertEquals("don't", TextRules.wordBefore("I don't"))
        assertEquals("b", TextRules.wordBefore("a,b"))
        assertEquals("", TextRules.wordBefore(""))
    }

    @Test fun matchCaseFollowsTheTypedWord() {
        assertEquals("The", TextRules.matchCase("the", "Teh", Locale.ENGLISH))
        assertEquals("THE", TextRules.matchCase("the", "TEH", Locale.ENGLISH))
        assertEquals("the", TextRules.matchCase("the", "teh", Locale.ENGLISH))
    }

    @Test fun doubleSpaceAfterAWordOnly() {
        assertTrue(TextRules.doubleSpaceMakesPeriod("hello "))
        assertFalse(TextRules.doubleSpaceMakesPeriod("hello. "))
        assertFalse(TextRules.doubleSpaceMakesPeriod(" "))
        assertFalse(TextRules.doubleSpaceMakesPeriod("hello"))
    }

    @Test fun typingContextReadsTheWordsBefore() {
        assertEquals(TypingContext("are", "how", firstOfSentence = 2), TextRules.typingContext("how are "))
        assertEquals(TypingContext("are", "How", firstOfSentence = 2), TextRules.typingContext("Hi! How are "))
        assertEquals(TypingContext("don't", "I", firstOfSentence = 2), TextRules.typingContext("I don't "))
        assertEquals(TypingContext("you", null), TextRules.typingContext("Thank (you "))
        // Up to three words, for 4-gram predictions; firstOfSentence says which one starts the sentence.
        assertEquals(TypingContext("that", "think", third = "I", firstOfSentence = 3), TextRules.typingContext("I think that "))
        assertEquals(TypingContext("you", "are", third = "what", firstOfSentence = 0), TextRules.typingContext("so what are you "))
        assertEquals(TypingContext("you", "are", third = "what", firstOfSentence = 0), TextRules.typingContext("Ok. so what are you "))
        // Sentence starts: field start, new line, end punctuation.
        assertEquals(TypingContext.START, TextRules.typingContext(""))
        assertEquals(TypingContext.START, TextRules.typingContext("   "))
        assertEquals(TypingContext.START, TextRules.typingContext("Done.\n"))
        assertEquals(TypingContext.START, TextRules.typingContext("Really? "))
        // A new line ends the context, as does a comma; numbers and glued tokens are not words.
        assertEquals(TypingContext("hi", null, firstOfSentence = 1), TextRules.typingContext("bye\nhi "))
        assertEquals(TypingContext.NONE, TextRules.typingContext("well, "))
        assertEquals(TypingContext.NONE, TextRules.typingContext("at 5 "))
        assertEquals(TypingContext.NONE, TextRules.typingContext("me@mail "))
        assertEquals(TypingContext("see", null), TextRules.typingContext("3 see "))
    }

    @Test fun gluedWordsInhibitAutocorrect() {
        assertTrue(TextRules.inhibitsAutocorrect("me@"))
        assertTrue(TextRules.inhibitsAutocorrect("www.example."))
        assertTrue(TextRules.inhibitsAutocorrect("https://"))
        assertTrue(TextRules.inhibitsAutocorrect("#"))
        assertFalse(TextRules.inhibitsAutocorrect(""))
        assertFalse(TextRules.inhibitsAutocorrect("hello "))
        assertFalse(TextRules.inhibitsAutocorrect("say \""))
        assertFalse(TextRules.inhibitsAutocorrect("("))
    }

    @Test fun stripPutsTypedLeftBestCentreAndNextRight() {
        // helo -> [helo | **hello** | help], as on Gboard: a pending correction gets no emoji.
        val helo = TextRules.arrangeStrip("helo", listOf("hello", "help", "hell"), "hello", "🤗")
        assertEquals(TextRules.StripSlots(listOf("helo", "hello", "help"), 1), helo)
        // A word still being typed: no bold, the best other word in the centre, the next on the right.
        val th = TextRules.arrangeStrip("th", listOf("the", "thanks", "that"), null)
        assertEquals(TextRules.StripSlots(listOf("th", "the", "thanks")), th)
        // Nothing to offer: the typed word sits alone in the centre.
        assertEquals(TextRules.StripSlots(listOf("", "xq", "")), TextRules.arrangeStrip("xq", emptyList(), null))
        assertEquals(TextRules.StripSlots.EMPTY, TextRules.arrangeStrip("", listOf("a"), null, "🍕"))
    }

    @Test fun aWordTypedRightGetsItsEmojiInTheCentre() {
        // Gboard 15: [pizza | 🍕 | Pizza], plain, when the predictor says the capital leads clearly.
        val pizza = TextRules.arrangeStrip("pizza", listOf("Pizza", "pizzas"), null, "🍕", besideEmoji = "Pizza")
        assertEquals(TextRules.StripSlots(listOf("pizza", "", "Pizza"), -1, "🍕"), pizza)
        // Otherwise the typed word in another case is skipped: [cat | 😺 | catch], [world | 🌍 | worlds].
        assertEquals(listOf("cat", "", "catch"), TextRules.arrangeStrip("cat", listOf("Cat", "catch"), null, "😺").words)
        // The typed word is never offered again on the right.
        assertEquals(listOf("world", "", "worlds"), TextRules.arrangeStrip("world", listOf("world", "worlds"), null, "🌍").words)
        assertEquals(listOf("world", "", "worlds"), TextRules.arrangeStrip("world", listOf("worlds"), null, "🌍", "world").words)
        // The capital alone is still better than an empty slot.
        assertEquals(listOf("cat", "", "Cat"), TextRules.arrangeStrip("cat", listOf("Cat"), null, "😺").words)
        // With no other word the right slot stays empty beside the emoji.
        assertEquals(TextRules.StripSlots(listOf("cat", "", ""), -1, "😺"), TextRules.arrangeStrip("cat", emptyList(), null, "😺"))
    }

    @Test fun predictionsPutTheBestInTheCentreAndNeverAnEmoji() {
        assertEquals(listOf("things", "you", "the"), TextRules.arrangePredictions(listOf("you", "things", "the")).words)
        assertEquals(listOf("", "you", ""), TextRules.arrangePredictions(listOf("you")).words)
        assertEquals(TextRules.StripSlots.EMPTY, TextRules.arrangePredictions(emptyList()))
        // "hello " -> my | I | how: the centre is always a word, so a tap there types one.
        val hello = TextRules.arrangePredictions(listOf("I", "my", "how", "are"))
        assertEquals(TextRules.StripSlots(listOf("my", "I", "how")), hello)
        assertNull(hello.emoji)
    }

    @Test fun noStripEverHasMoreThanThreeSlots() {
        val words = listOf(emptyList(), listOf("hello"), listOf("Hello", "help"), listOf("Hello", "help", "hell", "held", "he'll"))
        val strips = ArrayList<TextRules.StripSlots>()
        for (suggestions in words) for (auto in listOf(null, "hello")) for (emoji in listOf(null, "🤗")) {
            for (typed in listOf("", "hello", "helo")) {
                strips.add(TextRules.arrangeStrip(typed, suggestions, auto, emoji))
                strips.add(TextRules.arrangeStrip(typed, suggestions, auto, emoji, "Hello"))
            }
        }
        for (predictions in words) strips.add(TextRules.arrangePredictions(predictions))
        for (slots in strips) {
            assertTrue("$slots", slots.words.size == 3 || slots == TextRules.StripSlots.EMPTY)
            // The emoji fills the centre slot, never a fourth one, and never beside a bold correction.
            if (slots.emoji != null) {
                assertEquals("$slots", "", slots.words[1])
                assertEquals("$slots", -1, slots.autoIndex)
            }
            val filled = slots.words.count { it.isNotEmpty() } + (if (slots.emoji != null) 1 else 0)
            assertTrue("$slots", filled <= 3)
        }
    }

    @Test fun sentenceStartWithNothingTypedShowsTheToolbar() {
        // Gboard shows its toolbar, not predictions, at a field start and after a sentence ends.
        for (before in listOf("", "   ", "Done. ", "Really? ", "Wow! ", "Done.\n", "ok\n")) {
            assertTrue("'$before'", TextRules.showsToolbarAt(TextRules.typingContext(before)))
        }
        for (before in listOf("how are ", "Hi! How ", "I ", "well, ", "at 5 ")) {
            assertFalse("'$before'", TextRules.showsToolbarAt(TextRules.typingContext(before)))
        }
    }

    @Test fun layoutsAddUpToTheirUnitsAcrossAllKeyLayouts() {
        for (keyLayout in KeyLayout.entries) {
            val expectedUnits = maxOf(keyLayout.row1.length, keyLayout.row2.length).toFloat()
            // Phone fields get the 4-column phone pad instead (see KeyboardGeometryTest).
            for (field in FieldKind.entries.filter { it != FieldKind.PHONE }) {
                for (showLang in listOf(false, true)) {
                    for (numberRow in listOf(false, true)) {
                        val layout = Layouts.letters(field, numberRow, keyLayout, listOf(SuggestionLanguage.EN), showLang)
                        assertEquals("${keyLayout.id} units", expectedUnits, layout.units, 0.001f)
                        layout.rows.forEachIndexed { i, row ->
                            assertEquals(
                                "${keyLayout.id} $field num=$numberRow langKey=$showLang row $i",
                                expectedUnits,
                                row.sumOf { it.width.toDouble() }.toFloat() + 2 * layout.indent[i],
                                0.001f,
                            )
                        }
                    }
                    for (sym in listOf(Layouts.symbols(field, showLang), Layouts.moreSymbols(field, showLang))) {
                        sym.rows.forEachIndexed { i, row ->
                            assertEquals(
                                "${sym.name} $field langKey=$showLang row $i",
                                10f,
                                row.sumOf { it.width.toDouble() }.toFloat() + 2 * sym.indent[i],
                                0.001f,
                            )
                        }
                    }
                }
            }
        }
        // Long-press "e": its digit first, then Gboard's accents in the order MoreKeysPanel lays out as "ē ê ë" over "è 3 é".
        assertEquals(listOf("3", "é", "è", "ê", "ë", "ē"), Layouts.letters(FieldKind.TEXT, false).rows[0][2].popup)
        assertEquals(emptyList<String>(), Layouts.letters(FieldKind.TEXT, true).rows[1][1].popup)
        // German QWERTZ + DE suggestions has z on row 0, y on row 2, and ä first on long-press a.
        val de = Layouts.letters(FieldKind.TEXT, false, KeyLayout.QWERTZ, listOf(SuggestionLanguage.DE), showLanguageKey = true)
        assertEquals("z", de.rows[0][5].text)
        assertEquals("y", de.rows[2][1].text)
        assertEquals("ä", de.rows[1][0].popup.first())
        assertTrue(de.rows[3].any { it.type == KeyType.LANGUAGE })
        // Decoupled: QWERTZ + ÄÖÜ paired with English suggestions keeps dedicated ü, ö, ä keys.
        val enUmlaut = Layouts.letters(FieldKind.TEXT, false, KeyLayout.QWERTZ_UMLAUT, listOf(SuggestionLanguage.EN), showLanguageKey = false)
        assertEquals("ü", enUmlaut.rows[0].last().text)
        assertEquals("ä", enUmlaut.rows[1].last().text)
        // French AZERTY has a, z on row 0 and m on row 1.
        val fr = Layouts.letters(FieldKind.TEXT, false, KeyLayout.AZERTY, listOf(SuggestionLanguage.FR), showLanguageKey = true)
        assertEquals("a", fr.rows[0][0].text)
        assertEquals("z", fr.rows[0][1].text)
        assertEquals("m", fr.rows[1].last().text)
        // Spanish has dedicated ñ on row 1.
        val es = Layouts.letters(FieldKind.TEXT, false, KeyLayout.QWERTY_ES, listOf(SuggestionLanguage.ES), showLanguageKey = true)
        assertEquals("ñ", es.rows[1].last().text)
    }

    @Test fun defaultLayoutsAndSuggestionLanguagesMatchSystemLocale() {
        assertEquals(KeyLayout.QWERTY, KeyLayout.defaultFor(Locale.US))
        assertEquals(KeyLayout.QWERTZ, KeyLayout.defaultFor(Locale.GERMANY))
        assertEquals(KeyLayout.QWERTZ, KeyLayout.defaultFor(Locale.forLanguageTag("de-CH")))
        assertEquals(KeyLayout.AZERTY, KeyLayout.defaultFor(Locale.FRANCE))
        assertEquals(KeyLayout.QWERTY_ES, KeyLayout.defaultFor(Locale.forLanguageTag("es-ES")))

        assertEquals(listOf(SuggestionLanguage.EN), SuggestionLanguage.defaultsFor(Locale.US))
        assertEquals(listOf(SuggestionLanguage.DE, SuggestionLanguage.EN), SuggestionLanguage.defaultsFor(Locale.GERMANY))
        assertEquals(listOf(SuggestionLanguage.FR, SuggestionLanguage.EN), SuggestionLanguage.defaultsFor(Locale.FRANCE))
        assertEquals("", SuggestionLanguage.spaceLabel(listOf(SuggestionLanguage.EN)))
        assertEquals("EN · DE", SuggestionLanguage.spaceLabel(listOf(SuggestionLanguage.EN, SuggestionLanguage.DE)))
    }
}

class ClipRulesTest {
    @Test fun oneTimeCodesPassPasswordsDont() {
        assertTrue(ClipRules.isOneTimeCode("123456"))
        assertTrue(ClipRules.isOneTimeCode(" 123 456 "))
        assertTrue(ClipRules.isOneTimeCode("1234-5678"))
        assertFalse(ClipRules.isOneTimeCode("hunter2"))
        assertFalse(ClipRules.isOneTimeCode("12"))
        assertFalse(ClipRules.isOneTimeCode("4111 1111 1111 1111"))
    }

    @Test fun localClipHistoryDeduplicatesPinsAndPreservesPinnedOnClear() {
        val h = LocalClipHistory(maxUnpinned = 3)
        val first = h.record("hello", 100L)!!
        h.record("world", 200L)
        h.togglePin(first.id)
        // Re-copying a pinned clip bumps timestamp and keeps pinned state.
        h.record("hello", 300L)
        assertTrue(h.all().first { it.text == "hello" }.pinned)
        assertEquals(2, h.all().size)

        // Adding more than maxUnpinned evicts old unpinned clips, never pinned ones.
        h.record("c1", 400L)
        h.record("c2", 500L)
        h.record("c3", 600L)
        assertTrue(h.all().any { it.text == "hello" && it.pinned })
        assertFalse(h.all().any { it.text == "world" })

        // Round-trip encode/decode preserves pinned state and ordering.
        val decoded = LocalClipHistory.decode(h.encode(), maxUnpinned = 3)
        assertEquals(h.all().map { it.text to it.pinned }, decoded.all().map { it.text to it.pinned })

        // Clearing unpinned leaves only pinned clips.
        decoded.clearUnpinned()
        assertEquals(listOf("hello"), decoded.all().map { it.text })
    }
}
