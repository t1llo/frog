package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Corrections, completions and predictions against the real bundled dictionaries. */
class WordPredictorTest {
    private fun english(history: UserHistory = UserHistory()) =
        WordPredictor(listOf(Dictionaries.lexicon("en")), history, KeyLayout.QWERTY)

    private val en = english()

    private fun auto(typed: String, context: TypingContext = TypingContext.NONE, p: WordPredictor = en) =
        p.suggest(typed, context).autoCorrection

    @Test fun correctsCommonTypos() {
        val cases = mapOf(
            "teh" to "the", "helo" to "hello", "recieve" to "receive", "tgis" to "this", "Teh" to "The",
            "jsut" to "just", "waht" to "what", "thw" to "the", "becuase" to "because", "definately" to "definitely",
            "tommorow" to "tomorrow", "beutiful" to "beautiful", "accomodate" to "accommodate", "goign" to "going",
            "realy" to "really", "seperate" to "separate", "untill" to "until", "wich" to "which", "freind" to "friend",
            "happend" to "happened", "becaus" to "because", "rythm" to "rhythm",
        )
        val wrong = cases.filter { (typed, want) -> auto(typed) != want }.map { (t, w) -> "$t -> ${auto(t)} (want $w)" }
        assertTrue(wrong.joinToString(), wrong.isEmpty())
    }

    @Test fun addsApostrophesAndCapitalisesI() {
        assertEquals("I'm", auto("im"))
        assertEquals("I", auto("i"))
        assertEquals("I'll", auto("ill"))
        assertEquals("don't", auto("dont"))
        assertEquals("can't", auto("cant"))
        assertEquals("you're", auto("youre"))
        assertEquals("I've", auto("ive"))
        assertEquals("I'm", auto("Im"))
        // "seriously ill": the context expects the word, so it stays.
        assertNull(auto("ill", TypingContext("seriously", "is")))
    }

    @Test fun leavesValidWordsAndChatSpellingAlone() {
        for (word in listOf("the", "pizza", "hello", "lol", "gonna", "thx", "ok", "gmail", "wanna", "hey", "a", "Pizza",
            "selfie", "u", "www", "http", "tbh", "omw")) {
            assertNull(word, auto(word))
        }
        assertTrue(en.suggest("pizza", TypingContext.NONE).typedIsValid)
    }

    @Test fun neverCorrectsCapsDigitsOrKeptWords() {
        val teh = en.suggest("TEH", TypingContext.NONE)
        assertNull(teh.autoCorrection)
        assertEquals("THE", teh.suggestions.first())
        assertNull(auto("NASA"))
        assertNull(auto("4u"))
        assertNull(auto("b4"))
        val kept = UserHistory().apply { learn("teh", null, UserHistory.EXPLICIT) }
        assertNull(auto("teh", p = english(kept)))
        assertNull(en.suggest("teh", TypingContext.NONE, allowAutoCorrect = false).autoCorrection)
    }

    @Test fun fixesTheCaseOfNamesAndDays() {
        assertEquals("Monday", auto("monday"))
        assertEquals("London", auto("london"))
        assertNull(auto("Monday"))
    }

    @Test fun offersCompletionsAndTheCapitalisedWord() {
        val th = en.suggest("th", TypingContext.NONE)
        assertNull(th.autoCorrection)
        assertTrue(th.suggestions.take(3).containsAll(listOf("the", "that")))
        assertEquals("Pizza", en.suggest("pizza", TypingContext.NONE).suggestions.first())
        assertEquals("Tomorrow", en.suggest("Tomorr", TypingContext.NONE).suggestions.first())
    }

    @Test fun predictsTheNextWordFromContext() {
        assertTrue(en.predict(TypingContext("are", "how")).take(3).contains("you"))
        assertEquals("for", en.predict(TypingContext("you", "thank")).first())
        assertEquals("to", en.predict(TypingContext("going", "I'm")).first())
        assertEquals("I", en.predict(TypingContext.START).first())
        // Unknown context backs off to common words, so the strip keeps three.
        assertEquals(3, en.predict(TypingContext("zxqv")).size)
        assertEquals(3, en.predict(TypingContext.NONE).size)
    }

    @Test fun contextPicksTheLikelierCorrection() {
        // "thank yuo" -> "you"; "how are yoi" -> "you".
        assertEquals("you", auto("yuo", TypingContext("thank")))
        assertEquals("you", auto("yoi", TypingContext("are", "how")))
    }

    @Test fun restoresGermanUmlautsAndEszett() {
        val de = WordPredictor(listOf(Dictionaries.lexicon("de")), UserHistory(), KeyLayout.QWERTZ)
        assertEquals("für", auto("fuer", p = de))
        assertEquals("über", auto("uber", p = de))
        assertEquals("müssen", auto("mussen", p = de))
        assertEquals("schön", auto("schoen", p = de))
        assertEquals("tschüss", auto("tschuss", p = de))
        assertEquals("Zürich", auto("zuerich", p = de))
        assertNull(auto("schon", p = de))
        assertTrue(de.predict(TypingContext("ich")).isNotEmpty())
    }

    @Test fun typesInTwoLanguagesAtOnce() {
        val p = WordPredictor(listOf(Dictionaries.lexicon("en"), Dictionaries.lexicon("de")), UserHistory(), KeyLayout.QWERTY)
        assertNull(auto("danke", p = p))
        assertNull(auto("the", p = p))
        assertEquals("für", auto("fuer", p = p))
        assertEquals("the", auto("teh", p = p))
        // German typing shifts the mix toward German: "ich" stays, "Haus" is offered for "haus".
        repeat(5) { p.noteCommitted("und") }
        assertNull(auto("ich", p = p))
    }

    @Test fun learnsThePersonsWords() {
        val history = UserHistory()
        val p = english(history)
        assertEquals("till", auto("tillo", p = p))
        history.learn("Tillo", null, UserHistory.EXPLICIT)
        // Their word is kept as they write it: valid as typed, capitalised like a name otherwise.
        assertNull(auto("Tillo", p = p))
        assertEquals("Tillo", auto("tillo", p = p))
        assertTrue(p.suggest("till", TypingContext.NONE).suggestions.contains("Tillo"))
        assertEquals("Tillo", auto("Tilo", p = p))
        history.learn("frogger", null, UserHistory.EXPLICIT)
        assertNull(auto("frogger", p = p))
        // Their word pairs lead the predictions once seen a few times.
        repeat(3) { history.learn("ya", "see") }
        assertEquals("ya", p.predict(TypingContext("see")).first())
    }

    @Test fun removedAndOffensiveWordsAreNeverOffered() {
        val history = UserHistory()
        val p = english(history)
        assertTrue(p.suggest("helo", TypingContext.NONE).suggestions.contains("hello"))
        history.block("hello")
        val res = p.suggest("helo", TypingContext.NONE)
        assertFalse(res.suggestions.contains("hello"))
        assertTrue(res.autoCorrection != "hello")
        assertFalse(p.predict(TypingContext("say")).contains("hello"))
        // A flagged word typed in full is still a word (never corrected away), but never suggested.
        assertNull(auto("fuck"))
        assertFalse(en.suggest("fuc", TypingContext.NONE).suggestions.any { it.startsWith("fuck") })
    }

    @Test fun suggestsEmojiForTheWord() {
        assertEquals("🍕", en.suggest("pizza", TypingContext.NONE).emoji.first())
        assertEquals(listOf("👋", "🤗"), en.suggest("helo", TypingContext.NONE).emoji.take(2))
        assertTrue(en.suggest("qwzx", TypingContext.NONE).emoji.isEmpty())
    }

    @Test fun suggestsWithinTheKeystrokeBudget() {
        val words = listOf("t", "th", "the", "teh", "helo", "hello", "recieve", "tomorr", "definately", "accomodate",
            "becaus", "x", "qwertyuiop", "a", "im", "monday", "pizza", "goign", "jsut", "something")
        val contexts = listOf(TypingContext.NONE, TypingContext.START, TypingContext("are", "how"))
        repeat(WARM_UP) { for (w in words) en.suggest(w, contexts[it % 3]) }
        var worst = 0L
        val t0 = System.nanoTime()
        var n = 0
        repeat(ROUNDS) { round ->
            for (w in words) {
                val t = System.nanoTime()
                en.suggest(w, contexts[round % 3])
                worst = maxOf(worst, System.nanoTime() - t)
                n++
            }
            en.predict(contexts[round % 3])
        }
        val avgMs = (System.nanoTime() - t0) / 1e6 / n
        assertTrue("average $avgMs ms", avgMs < AVERAGE_BUDGET_MS)
        assertTrue("worst ${worst / 1e6} ms", worst / 1e6 < WORST_BUDGET_MS)
    }

    private companion object {
        const val WARM_UP = 30
        const val ROUNDS = 30
        /** A JVM budget a few times below what a keystroke can spend on a phone. */
        const val AVERAGE_BUDGET_MS = 3.0
        const val WORST_BUDGET_MS = 40.0
    }
}
