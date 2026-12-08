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

    @Test fun itsBecomesItIsAfterAVerbOfThinkingOrSaying() {
        // The sentence scene: "I think its fine." -> "I think it's fine.", as on Gboard.
        assertEquals("it's", auto("its", TextRules.typingContext("I think ")))
        for (before in listOf("I guess ", "I hope ", "I believe ", "I suppose ", "I bet ", "I'm sure ", "I know ", "she said ")) {
            assertEquals(before, "it's", auto("its", TextRules.typingContext(before)))
        }
        assertEquals("It's", auto("Its", TextRules.typingContext("I Think ")))
        // Alone at a field or sentence start it stays: the eval's standalone "its".
        assertNull(auto("its"))
        assertNull(auto("its", TypingContext.START))
        assertNull(auto("its", TextRules.typingContext("I think so. ")))
        // A possessive stays: after a verb's object, a preposition or a conjunction.
        for (before in listOf("the dog wagged ", "the company and ", "on ", "the city lost ", "one of ")) {
            assertNull(before, auto("its", TextRules.typingContext(before)))
        }
        // A possessive after a thing that says or knows, or after "make sure": "the company said its results".
        for (before in listOf("the company said ", "the report said ", "make sure ", "makes sure ", "we know ")) {
            val want = if (before == "we know ") "it's" else null
            assertEquals(before, want, auto("its", TextRules.typingContext(before)))
        }
        // Someone who writes "its" there on purpose keeps it (an undone correction counts as explicit).
        val keeps = UserHistory().apply { learn("its", "think", UserHistory.EXPLICIT) }
        assertNull(auto("its", TextRules.typingContext("I think "), english(keeps)))
        // Writing the possessive elsewhere, however often, does not turn the correction off.
        val possessive = UserHistory().apply {
            repeat(5) {
                learn("its", "wagged", beforePrevious = "dog")
                learn("its", null)
            }
        }
        assertEquals("it's", auto("its", TextRules.typingContext("I think "), english(possessive)))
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
    }

    /** Learns "[words] [next]" as the keyboard does: each word typed and committed with Space, [next] picked. */
    private fun learnPhrase(history: UserHistory, words: String, next: String) {
        var context = TypingContext.START
        for (word in words.split(' ')) {
            history.learn(word, context.previous, 1, context.sentenceStart, context.secondWord)
            context = context.then(word)
        }
        history.learn(next, context.previous, 1, false, context.secondWord, picked = true)
    }

    @Test fun learnsContinuationsModestly() {
        val history = UserHistory()
        val p = english(history)
        val talk = p.predict(TextRules.typingContext("talk to you ")).first()
        val doYou = p.predict(TextRules.typingContext("do you ")).first()
        // One "what are you going" does not take over what follows "you" elsewhere.
        learnPhrase(history, "what are you", "going")
        assertEquals(talk, p.predict(TextRules.typingContext("talk to you ")).first())
        assertEquals(doYou, p.predict(TextRules.typingContext("do you ")).first())
        // One pick does not beat a continuation the dictionaries are sure of.
        learnPhrase(history, "talk to you", "tonight")
        assertEquals(talk, p.predict(TextRules.typingContext("talk to you ")).first())
        // Two picks of "send" after "can you" make it the first prediction there.
        assertTrue(p.predict(TextRules.typingContext("can you ")).first() != "send")
        repeat(2) { learnPhrase(history, "can you", "send") }
        assertEquals("send", p.predict(TextRules.typingContext("can you ")).first())
        // A continuation of "you" alone, however often, only re-ranks what the dictionaries give "can you".
        val often = UserHistory()
        repeat(6) { learnPhrase(often, "what are you", "doing") }
        val oftenP = english(often)
        assertEquals("doing", oftenP.predict(TextRules.typingContext("what are you ")).first())
        for (typed in listOf("can you ", "thank you ", "talk to you ")) {
            assertFalse(typed, oftenP.predict(TextRules.typingContext(typed)).contains("doing"))
        }
        // Words typed count less than picks: typed twice, "see ya" does not lead yet.
        val typedOnly = UserHistory()
        repeat(2) {
            typedOnly.learn("see", null, 1, true, null)
            typedOnly.learn("ya", "see", 1, false, UserHistory.SENTENCE_START)
        }
        assertTrue(english(typedOnly).predict(TextRules.typingContext("see ")).first() != "ya")
    }

    @Test fun neverPredictsTheWordJustWritten() {
        for (word in listOf("the", "very", "so", "no", "bye", "ha", "really", "that", "had", "is", "you")) {
            for (before in listOf("$word ", "I $word ", "and $word ", "${word.replaceFirstChar(Char::titlecase)} ")) {
                val predictions = en.predict(TextRules.typingContext(before))
                assertTrue("'$before' -> $predictions", predictions.none { it.equals(word, ignoreCase = true) })
            }
        }
        // Not even once the person wrote it twice.
        val history = UserHistory()
        val p = english(history)
        repeat(3) { learnPhrase(history, "so", "so") }
        assertTrue(p.predict(TextRules.typingContext("so ")).none { it == "so" })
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

    private fun predictor(lang: String, layout: KeyLayout = KeyLayout.QWERTY) =
        WordPredictor(listOf(Dictionaries.lexicon(lang)), UserHistory(), layout)

    /** Words [typed] brings up anywhere: the strip's suggestions and what Space commits. */
    private fun offered(p: WordPredictor, typed: String): List<String> {
        val r = p.suggest(typed, TypingContext.NONE)
        return r.suggestions + listOfNotNull(r.autoCorrection)
    }

    @Test fun profanityIsNeverOfferedInAnyLanguage() {
        // The AOSP lists mark most of these with possibly_offensive, or not at all, rather than flags=offensive.
        val cases = mapOf(
            "en" to mapOf("bitc" to "bitch", "slu" to "slut", "retar" to "retard", "bitche" to "bitches"),
            "de" to mapOf("arschl" to "arschloch", "fick" to "ficken", "neg" to "neger"),
            "fr" to mapOf("puta" to "putain", "putai" to "putain", "merd" to "merde", "salop" to "salope", "conna" to "connard",
                "putin" to "putains"),
            "es" to mapOf("mierd" to "mierda", "jode" to "joder", "pendej" to "pendejo", "cabro" to "cabrón"),
            "it" to mapOf("cazz" to "cazzo", "stronz" to "stronzo", "puttan" to "puttana", "vaffanc" to "vaffanculo"),
            "nl" to mapOf("klootz" to "klootzak", "kur" to "kut", "neuk" to "neuken"),
            "pt" to mapOf("caralh" to "caralho", "porr" to "porra", "merd" to "merda", "buce" to "buceta"),
        )
        val leaks = cases.flatMap { (lang, words) ->
            val p = predictor(lang)
            words.mapNotNull { (typed, bad) ->
                offered(p, typed).firstOrNull { UserHistory.keyOf(it) == bad }?.let { "$lang: $typed -> $it" }
            }
        }
        assertTrue(leaks.joinToString(), leaks.isEmpty())
        // Typed in full they are still words: left alone, and not offered again capitalised.
        val es = predictor("es")
        val puta = es.suggest("puta", TypingContext.NONE)
        assertTrue(puta.typedIsValid)
        assertNull(puta.autoCorrection)
        assertFalse(puta.suggestions.contains("Puta"))
    }

    @Test fun ordinaryWordsTheListsMarkAsOffensiveAreStillOffered() {
        // possibly_offensive also marks "kommen", "crianças", "au sein de" or "sedere": these stay.
        val cases = mapOf(
            "de" to mapOf("komm" to "kommen", "jüdis" to "jüdisch", "schrit" to "schritt"),
            "fr" to mapOf("relatio" to "relation", "poitri" to "poitrine", "sei" to "sein"),
            "es" to mapOf("amaril" to "amarillo", "perr" to "perro"),
            "it" to mapOf("seder" to "sedere", "ragazz" to "ragazze"),
            "pt" to mapOf("crianc" to "crianças", "botao" to "botão"),
            "nl" to mapOf("gezich" to "gezicht", "volwass" to "volwassen"),
            "en" to mapOf("scre" to "screw", "urin" to "urine"),
        )
        val missing = cases.flatMap { (lang, words) ->
            val p = predictor(lang)
            words.mapNotNull { (typed, want) ->
                "$lang: $typed -> ${offered(p, typed)}".takeIf { offered(p, typed).none { UserHistory.keyOf(it) == want } }
            }
        }
        assertTrue(missing.joinToString(), missing.isEmpty())
        // A word one language flags never hides the same word of another ("after" is flagged in German).
        val both = WordPredictor(listOf(Dictionaries.lexicon("en"), Dictionaries.lexicon("de")), UserHistory(), KeyLayout.QWERTY)
        assertTrue(both.suggest("afte", TypingContext.NONE).suggestions.contains("after"))
    }

    @Test fun predictionsNeverOfferFlaggedWords() {
        for (lang in listOf("en", "de", "fr", "es", "it", "pt", "nl")) {
            val lex = Dictionaries.lexicon(lang)
            val p = predictor(lang)
            for (rank in 0 until 400) {
                val w = lex.wordByRank(rank)
                for (word in p.predict(TypingContext(lex.display(w)), limit = 3)) {
                    val i = lex.find(UserHistory.keyOf(word))
                    val flagged = i >= 0 && (i until lex.sameKeyEnd(i)).any { lex.display(it) == word && lex.isOffensive(it) }
                    assertFalse("$lang: ${lex.display(w)} -> $word", flagged)
                }
            }
        }
    }

    @Test fun addsApostrophesToFrenchAndItalianElisions() {
        val fr = predictor("fr", KeyLayout.AZERTY)
        for ((typed, want) in listOf("cest" to "c'est", "jai" to "j'ai", "jaime" to "j'aime", "quil" to "qu'il",
            "daccord" to "d'accord", "aujourdhui" to "aujourd'hui", "Cest" to "C'est")) {
            assertEquals(typed, want, auto(typed, p = fr))
        }
        val it = predictor("it")
        for ((typed, want) in listOf("cè" to "c'è", "dovè" to "dov'è", "comè" to "com'è", "lho" to "l'ho")) {
            assertEquals(typed, want, auto(typed, p = it))
        }
        assertNull(auto("dove", p = it))
        assertNull(auto("come", p = it))
    }

    @Test fun offersTheDictionarysEmojiOnlyForAWordTypedRight() {
        assertEquals(listOf("🍕"), en.suggest("pizza", TypingContext.NONE).emoji)
        assertEquals(listOf("👋", "🤗"), en.suggest("hello", TypingContext.NONE).emoji)
        // Neither a word nor corrected: none.
        assertTrue(en.suggest("qwzx", TypingContext.NONE).emoji.isEmpty())
        // A typo has none, corrected or not: Gboard shows "helo | hello | help".
        assertTrue(en.suggest("helo", TypingContext.NONE).emoji.isEmpty())
        assertTrue(en.suggest("helo", TypingContext.NONE, allowAutoCorrect = false).emoji.isEmpty())
        // Nor does a valid word Space will change ("I think its" -> "it's").
        assertTrue(en.suggest("its", TextRules.typingContext("I think ")).emoji.isEmpty())
        // Strict, the emoji the word itself names.
        assertEquals(listOf("🌎", "🌍"), en.emojiFor("world", strict = true))
        assertTrue(en.emojiFor("hello", strict = true).isEmpty())
    }

    // region Gboard 15's emoji moments: one test per strip captured on Gboard (typed -> left / centre / right)

    private fun typingStrip(typed: String, context: TypingContext = TypingContext.NONE): TextRules.StripSlots {
        val r = en.suggest(typed, context)
        val emoji = if (r.typedIsValid && r.autoCorrection == null) ShippedEmoji.pick(typed, r.emoji) else null
        return TextRules.arrangeStrip(typed, r.suggestions, r.autoCorrection, emoji, r.besideEmoji)
    }

    /** Types [text] as the keyboard commits it (Space autocorrects); the context after it and its strip. */
    private fun committed(text: String): TypingContext {
        var context = TypingContext.START
        for (word in text.trim().split(' ')) context = context.then(en.suggest(word, context).autoCorrection ?: word)
        return context
    }

    private fun predictionStrip(text: String): TextRules.StripSlots = TextRules.arrangePredictions(en.predict(committed(text)))

    /** "hello": hello / 🤗 / …, the one emoji in the centre. */
    @Test fun helloTypedRightShowsTheHuggingFace() {
        val strip = typingStrip("hello", committed("I said "))
        assertEquals("\uD83E\uDD17", strip.emoji)
        assertEquals(listOf("hello", ""), strip.words.take(2))
        assertTrue(strip.words[2].isNotEmpty())
    }

    /** "pizza": pizza / 🍕 / Pizza. */
    @Test fun pizzaShowsItsEmojiThenTheCapitalisedWord() {
        val strip = typingStrip("pizza", committed("I love "))
        assertEquals(TextRules.StripSlots(listOf("pizza", "", "Pizza"), -1, "\uD83C\uDF55"), strip)
    }

    /** "world": world / 🌍 / worlds, the Europe-Africa globe first, as in Google's picker. */
    @Test fun worldShowsTheEuropeAfricaGlobe() {
        // rec_typing: "hello how are you teh world" (Gboard leaves "teh"); also after "the" and "hello".
        for (before in listOf("hello how are you teh ", "hello how are you the ", "hello ")) {
            val strip = typingStrip("world", TextRules.typingContext(before))
            // Gboard shows the plural, not the typed word again in capitals ("World"), its possessive
            // ("world's") or the longer "worldwide".
            assertEquals(before, TextRules.StripSlots(listOf("world", "", "worlds"), -1, "🌍"), strip)
        }
    }

    /**
     * rec_typing, "hello" at the field start: Gboard shows hello / 🤗 / hellos. The shipped dictionary lacks
     * "hellos" (AOSP frequency 25, outside its 100,000 words) and no other common word continues "hello",
     * so the capitalised word fills the slot, as "Pizza" does; never a correction such as "help".
     */
    @Test fun helloAtTheFieldStartShowsAnInflectionOrElseItsCapital() {
        val strip = typingStrip("hello", TypingContext.START)
        assertEquals(listOf("hello", ""), strip.words.take(2))
        assertEquals("🤗", strip.emoji)
        assertTrue(strip.words[2], strip.words[2] in setOf("hellos", "Hello"))
    }

    /** The capitalised typed word ("He", "World") only fills a slot no common continuing word takes. */
    @Test fun theCapitalisedWordNeverPushesOutACommonContinuation() {
        // rec_typing: Gboard shows he / hey / he's, never "He" while hey, help or hell are there.
        for (before in listOf("", "hello how are you teh ", "hello how are you the ", "I think ")) {
            val r = en.suggest("he", TextRules.typingContext(before))
            assertFalse("'$before': ${r.suggestions}", r.suggestions.contains("He"))
            assertTrue("'$before': ${r.suggestions}", r.suggestions.take(2).all { it.startsWith("he") && it != "he" })
        }
        // Nor "The", "World", "Cat" or "Love" while "they", "worlds", "catch" or "loved" are there.
        for ((typed, twin) in listOf("the" to "The", "world" to "World", "cat" to "Cat", "love" to "Love")) {
            val r = en.suggest(typed, TypingContext.NONE)
            assertFalse("$typed: ${r.suggestions}", r.suggestions.take(3).contains(twin))
        }
        // When only rare words continue it ("pizzas", "pizzazz"), the capital leads, as on Gboard.
        assertEquals("Pizza", en.suggest("pizza", TextRules.typingContext("I love ")).suggestions.first())
        // A name the dictionary writes with a capital is no twin: it is the word's own spelling.
        assertEquals("London", en.suggest("london", TypingContext.NONE).autoCorrection)
    }

    /**
     * A word typed right is being completed or respelt with an apostrophe, not cut short: rec_typing's
     * "hel" gives hel / hell / help on Gboard, never "he", which the person typed past.
     */
    @Test fun aWordTypedRightOffersItsContinuationsBeforeShorterWordsAndItsCapital() {
        for (before in listOf("", "hello how are you the ")) {
            val context = TextRules.typingContext(before)
            val hel = en.suggest("hel", context).suggestions
            assertTrue("'$before' hel: $hel", hel.take(2).all { it.startsWith("hel") })
            val hell = typingStrip("hell", context)
            assertEquals("'$before'", listOf("hell", "hello", "help"), hell.words)
        }
        // "were" -> "weren't", "we're": spelt with an apostrophe it is another common word, not "Were".
        val were = en.suggest("were", TypingContext.NONE).suggestions
        assertTrue("$were", were.take(2).containsAll(listOf("weren't", "we're")))
    }

    /**
     * The right of the emoji follows the same rule whether the emoji comes from the dictionary or from the
     * word's smiley faces ([StripEmoji]): the predictor gives it for every word typed right.
     */
    @Test fun theWordBesideTheEmojiIsSetForEveryWordTypedRight() {
        for (typed in listOf("world", "cat", "pizza", "hello", "monkey", "rain")) {
            val beside = en.suggest(typed, TypingContext.NONE).besideEmoji
            assertTrue("$typed: $beside", beside != null && beside != typed)
        }
        // A typo or a pending correction has no emoji moment, so nothing beside it.
        assertNull(en.suggest("helo", TypingContext.NONE).besideEmoji)
        // The strip uses it with a face emoji too ("monkey" -> 🙈 from the faces table).
        val monkey = en.suggest("monkey", TypingContext.NONE)
        val strip = TextRules.arrangeStrip("monkey", monkey.suggestions, monkey.autoCorrection, "🙈", monkey.besideEmoji)
        assertEquals(monkey.besideEmoji, strip.words[2])
        assertFalse(strip.words[2], strip.words[2] == "Monkey" && monkey.suggestions.any { it.startsWith("monkey") && it != "monkey" })
    }

    /**
     * Beside the emoji, neither the possessive ("party's", the typed word again) nor a name ("Iceland" for
     * "ice") counts as the typed word's continuation: with no common lower-case one, the capital takes it.
     */
    @Test fun neitherThePossessiveNorANameSitsBesideTheEmoji() {
        for (typed in listOf("party", "today", "ice", "cat", "world", "pizza")) {
            val beside = en.suggest(typed, TypingContext.NONE).besideEmoji
            assertTrue("$typed: $beside", beside != null && beside != "$typed's")
            // Only the typed word's own capital may start with one.
            assertTrue("$typed: $beside", beside!![0].isLowerCase() || beside.equals(typed, ignoreCase = true))
        }
        assertEquals("Party", en.suggest("party", TypingContext.NONE).besideEmoji)
        assertEquals("Ice", en.suggest("ice", TypingContext.NONE).besideEmoji)
        // Nor does a name push the capital down the strip: "ice" offers "Ice" before "Iceland".
        val ice = en.suggest("ice", TypingContext.NONE).suggestions
        assertTrue("$ice", "Ice" in ice && (ice.indexOf("Ice") < ice.indexOf("Iceland") || "Iceland" !in ice))
    }

    /** "cat" (the emoji search strip): cat / 😺 / …, the grinning cat before the animals, "catch" not "Cat". */
    @Test fun catShowsTheGrinningCat() {
        val strip = typingStrip("cat")
        assertEquals("\uD83D\uDE3A", strip.emoji)
        assertEquals(listOf("cat", "", "catch"), strip.words)
        // The emoji search strip asks without autocorrection and shows the same.
        assertEquals("catch", en.suggest("cat", TypingContext.NONE, allowAutoCorrect = false).besideEmoji)
    }

    /** "helo": helo / **hello** / help, no emoji for a typo or a pending correction. */
    @Test fun aTypoShowsItsCorrectionAndNoEmoji() {
        val strip = typingStrip("helo")
        assertEquals(TextRules.StripSlots(listOf("helo", "hello", "help"), 1), strip)
        // "worl" is completed, not decorated: worl / world / work.
        val worl = typingStrip("worl")
        assertNull(worl.emoji)
        assertEquals("world", worl.words[1])
    }

    /** "th": th / the / …, no emoji for a word still being typed. */
    @Test fun aWordBeingTypedHasNoEmoji() {
        val strip = typingStrip("th")
        assertEquals("the", strip.words[1])
        assertNull(strip.emoji)
    }

    /** After a committed word Gboard never shows an emoji: "hello " -> my / I / how. */
    @Test fun noEmojiAfterACommittedWord() {
        for (text in listOf("hello ", "how are you ", "hello how are you ", "how are ", "teh ", "I love pizza ")) {
            val strip = predictionStrip(text)
            assertNull(text, strip.emoji)
            assertTrue(text, strip.words[1].isNotEmpty())
        }
    }

    // endregion

    @Test fun aWordInCapitalsIsNeverTheCorrectionOrTheCentreForLowerCaseTyping() {
        // Gboard: "wor" -> work / world / word.
        assertEquals(listOf("work", "world", "word"), en.suggest("wor", TypingContext.NONE).suggestions.take(3))
        for (typed in listOf("wor", "usa", "nasa", "fbi", "uk", "sms")) {
            val r = en.suggest(typed, TypingContext.NONE)
            val centre = TextRules.arrangeStrip(typed, r.suggestions, r.autoCorrection).words[1]
            assertTrue("$typed -> auto ${r.autoCorrection}", r.autoCorrection == null || r.autoCorrection.any { it.isLowerCase() })
            assertTrue("$typed -> centre $centre", centre.any { it.isLowerCase() })
        }
        // "usa": "USA" would be the best correction, so the word stays as typed rather than becoming "us".
        assertNull(auto("usa"))
        // Typed capitals ask for it.
        assertTrue(en.suggest("NAS", TypingContext.NONE).suggestions.contains("NASA"))
        // "hel" never bolds "he'll".
        assertNull(auto("hel"))
        // Only when the dictionary has nothing else for the letters ("tv": TV, TV's, TVs) is the entry in
        // capitals the centre, unbolded: Space keeps what was typed.
        for (typed in listOf("tv", "pc")) assertNull(typed, auto(typed))
    }

    @Test fun weakFollowersStayOutOfTheTopThree() {
        // "hello" is followed by a name or "how", never by the dialogs' "assistant".
        assertFalse(en.predict(TextRules.typingContext("hello ")).contains("assistant"))
        // The commonest words follow "the", never a rare one a few sentences start with.
        val lex = Dictionaries.lexicon("en")
        val rank = HashMap<Int, Int>()
        for (r in 0 until 1000) rank[lex.wordByRank(r)] = r
        for (word in en.predict(TextRules.typingContext("the "))) {
            assertTrue("the -> $word", (rank[lex.find(UserHistory.keyOf(word))] ?: Int.MAX_VALUE) < 500)
        }
    }

    @Test fun passesTheAutocorrectEval() {
        // tools/keyboard_quality.py AUTOCORRECT: typed (tapped exactly), expected; the last five must stay.
        val cases = listOf(
            "teh" to "the", "helo" to "hello", "recieve" to "receive", "becuase" to "because", "definately" to "definitely",
            "wierd" to "weird", "tommorow" to "tomorrow", "occured" to "occurred", "seperate" to "separate", "untill" to "until",
            "thier" to "their", "freind" to "friend", "beleive" to "believe", "jsut" to "just", "taht" to "that",
            "waht" to "what", "knwo" to "know", "yuo" to "you", "hte" to "the", "adn" to "and",
            "dont" to "don't", "im" to "I'm", "i" to "I", "cant" to "can't", "wont" to "won't",
            "thnaks" to "thanks", "tgis" to "this", "wprld" to "world", "peopel" to "people", "realy" to "really",
            "goign" to "going", "abuot" to "about", "meetign" to "meeting", "tomorow" to "tomorrow", "woudl" to "would",
            "the" to "the", "cat" to "cat", "quaint" to "quaint", "zephyr" to "zephyr", "its" to "its",
        )
        val wrong = cases.filter { (typed, want) -> (auto(typed) ?: typed) != want }
            .map { (typed, want) -> "$typed -> ${auto(typed)} (want $want)" }
        println("autocorrect eval: ${cases.size - wrong.size}/${cases.size} $wrong")
        assertTrue("${cases.size - wrong.size}/${cases.size}: $wrong", wrong.size <= 1)
        // Swapped letters are the commonest slip.
        for ((typed, want) in listOf("thier" to "their", "teh" to "the", "hte" to "the", "adn" to "and", "taht" to "that")) {
            assertEquals(want, auto(typed))
        }
    }

    @Test fun shortPrefixesAndRareCapitalsStayAsTyped() {
        // "hel" starts "hello" and "help" far more often than it misses "he'll"'s apostrophe and second l.
        assertTrue(auto("hel") != "he'll")
        assertTrue(auto("hel") != "Hel")
        // A rare entry spelt with a capital ("Hel", the goddess) is only offered when a capital is typed.
        assertTrue(en.suggest("hel", TypingContext.NONE).suggestions.none { it == "Hel" })
        // The apostrophe alone is still added to short words.
        assertEquals("I've", auto("ive"))
    }

    @Test fun anAccentedLetterAloneCompletesLikeItsPlainLetter() {
        val accented = en.suggest("ë", TypingContext.NONE)
        assertTrue("${accented.suggestions}", accented.suggestions.isNotEmpty())
        assertTrue(accented.suggestions.all { it.first().lowercaseChar() in "eë" })
        assertNull(accented.autoCorrection)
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
