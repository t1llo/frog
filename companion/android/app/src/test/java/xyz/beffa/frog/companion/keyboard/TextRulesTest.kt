package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale

class TextRulesTest {
    private fun check(word: String, inDict: Boolean = false, typo: Boolean = true, recommended: Boolean = true, vararg s: String) =
        TextRules.Check(word, inDict, typo, recommended, s.toList())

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

    @Test fun autocorrectsOnlyConfidentTypos() {
        assertEquals("the", TextRules.autocorrection("teh", check("teh", s = arrayOf("the")), 0))
        assertEquals("The", TextRules.autocorrection("Teh", check("Teh", s = arrayOf("the")), 0))
        // In the dictionary, not recommended, learned, stale or a number: leave it.
        assertNull(TextRules.autocorrection("teh", check("teh", inDict = true, s = arrayOf("the")), 0))
        assertNull(TextRules.autocorrection("teh", check("teh", recommended = false, s = arrayOf("the")), 0))
        assertNull(TextRules.autocorrection("teh", check("teh", s = arrayOf("the")), 2))
        assertNull(TextRules.autocorrection("teh", check("te", s = arrayOf("the")), 0))
        assertNull(TextRules.autocorrection("4u", check("4u", s = arrayOf("you")), 0))
        assertNull(TextRules.autocorrection("teh", null, 0))
    }

    @Test fun stripKeepsTypedWordFirst() {
        assertEquals(listOf("teh", "the", "tea"), TextRules.stripSuggestions("teh", check("teh", s = arrayOf("the", "tea")), emptyList()))
        assertEquals(listOf("fr", "frog", ""), TextRules.stripSuggestions("fr", null, listOf("frog")))
        assertEquals(emptyList<String>(), TextRules.stripSuggestions("", null, listOf("frog")))
    }

    @Test fun learnedWordsCompleteAndRoundTrip() {
        val words = LearnedWords()
        repeat(3) { words.learn("Frogger") }
        repeat(2) { words.learn("frog") }
        words.learn("from") // once: not offered yet
        assertEquals(listOf("frogger", "frog"), words.completions("fr"))
        assertEquals(listOf("frogger"), words.completions("frog"))
        val back = LearnedWords.decode(words.encode())
        assertEquals(3, back.count("frogger"))
        assertEquals(1, back.count("FROM"))
    }

    @Test fun learnedWordsStayBounded() {
        val words = LearnedWords(max = 100)
        repeat(150) { words.learn("word${'a' + it % 26}${'a' + it / 26}") }
        assertTrue(words.encode().lines().size <= 100)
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

class WordPredictorTest {
    private val predictor = WordPredictor(
        mapOf(
            "en" to WordPredictor.LanguageDict(
                listOf("the", "to", "this", "that", "tomorrow", "today", "thanks", "hello", "help", "world", "work"),
            ),
            "de" to WordPredictor.LanguageDict(
                listOf("und", "für", "über", "danke", "dann", "Zürich", "Haus", "heute", "morgen"),
            ),
        ),
    )

    @Test fun predictsPrefixCompletionsByFrequencyWithoutTruncating() {
        val res = predictor.suggest("tom", listOf("en"), Locale.US)
        assertEquals("tomorrow", res.suggestions.first())
        assertFalse(res.suggestions.contains("to"))
        assertNull(res.autoCorrection)
    }

    @Test fun correctsSingleTranspositionTypos() {
        val res = predictor.suggest("teh", listOf("en"), Locale.US)
        assertEquals("the", res.autoCorrection)
        assertTrue(res.suggestions.contains("the"))

        val cap = predictor.suggest("Teh", listOf("en"), Locale.US)
        assertEquals("The", cap.autoCorrection)
    }

    @Test fun restoresGermanUmlauts() {
        val fuer = predictor.suggest("fuer", listOf("de"), Locale.GERMANY)
        assertEquals("für", fuer.autoCorrection)
        val uber = predictor.suggest("uber", listOf("de"), Locale.GERMANY)
        assertEquals("über", uber.autoCorrection)
        val zurich = predictor.suggest("zuerich", listOf("de"), Locale.GERMANY)
        assertEquals("Zürich", zurich.autoCorrection)
    }

    @Test fun predictsAcrossMultipleLanguages() {
        val enRes = predictor.suggest("tom", listOf("en", "de"), Locale.US)
        assertTrue(enRes.suggestions.contains("tomorrow"))
        val deRes = predictor.suggest("dan", listOf("en", "de"), Locale.US)
        assertTrue(deRes.suggestions.contains("danke"))
    }

    @Test fun predictsNextWordsFromBigrams() {
        assertEquals(listOf("are", "to", "much"), predictor.nextWords("how", listOf("en")))
        assertEquals(listOf("bin", "habe", "kann"), predictor.nextWords("ich", listOf("de", "en")))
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

    @Test fun emojiSearchFindsEnglishGermanAndUnicodeNames() {
        assertTrue(EmojiData.search("frog").contains("🐸"))
        assertTrue(EmojiData.search("frosch").contains("🐸"))
        assertTrue(EmojiData.search("herz").contains("❤️"))
        assertTrue(EmojiData.search("party").contains("🥳"))
        assertTrue(EmojiData.search("watermelon").contains("🍉"))
        assertTrue(EmojiData.search("   ").isEmpty())
    }

    @Test fun emojiUsageRanksFrequentAndRecentAndRoundTrips() {
        val u = EmojiUsage()
        // Fresh install still provides starter recents.
        assertTrue(u.recentStrip().contains("😂"))
        repeat(5) { u.record("🐸") }
        u.record("🔥")
        u.record("❤️")
        val ranked = u.ranked()
        assertEquals("🐸", ranked.first())
        assertTrue("❤️" in ranked && "🔥" in ranked)
        val back = EmojiUsage.decode(u.encode())
        assertEquals(ranked, back.ranked())
    }
}
