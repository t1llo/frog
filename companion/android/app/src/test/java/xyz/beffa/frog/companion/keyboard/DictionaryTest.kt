package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException

/** The bundled dictionaries (built by tools/build_dictionaries.py) and their reader. */
class DictionaryTest {
    @Test fun everyLanguageLoadsWithAHundredThousandWords() {
        for (lang in SuggestionLanguage.entries.map { it.id }) {
            val lex = Dictionaries.lexicon(lang)
            assertEquals(lang, lex.language)
            assertTrue("$lang has ${lex.size} words", lex.size >= 90_000)
            assertNotNull("$lang predicts sentence starts", lex.followers(Lexicon.SENTENCE_START))
        }
    }

    @Test fun loadsWellUnderTheBudget() {
        val bytes = File(Dictionaries.path("en")).readBytes()
        repeat(3) { Lexicon.read(bytes) } // warm up the JIT, as a running keyboard would be
        val best = (0 until 5).minOf {
            val t = System.nanoTime()
            Lexicon.read(bytes)
            (System.nanoTime() - t) / 1_000_000
        }
        assertTrue("en.dict took $best ms", best < LOAD_BUDGET_MS)
    }

    @Test fun findsWordsTheOldListsMissed() {
        val en = Dictionaries.lexicon("en")
        for (word in listOf("pizza", "tonight", "receive", "weekend", "gonna", "lol", "the", "I'm")) {
            assertTrue(word, en.find(UserHistory.keyOf(word)) >= 0)
        }
        assertEquals(-1, en.find("recieve"))
        assertEquals(-1, en.find("qzxv"))
    }

    @Test fun keepsCasingNamesAndFlags() {
        val en = Dictionaries.lexicon("en")
        assertEquals("Monday", en.display(en.find("monday")))
        assertEquals("I'm", en.display(en.find("i'm")))
        assertTrue(en.isLowerCase(en.find("pizza")))
        assertFalse(en.isLowerCase(en.find("london")))
        // "us" and "US" share a key: both are listed, the more likely first.
        val us = en.find("us")
        assertTrue(en.sameKeyEnd(us) - us >= 2)
        val de = Dictionaries.lexicon("de")
        assertEquals("für", de.display(de.find("für")))
        assertEquals("Straße", de.display(de.find("straße")))
    }

    @Test fun carriesWhitelistNgramsAndEmoji() {
        val en = Dictionaries.lexicon("en")
        assertEquals("I'm", en.whitelisted("im"))
        assertEquals("I", en.whitelisted("i"))
        assertNull(en.whitelisted("the"))
        val how = en.find("how")
        val are = en.find("are")
        val trigram = en.followers(how, are)
        assertNotNull(trigram)
        assertTrue((0 until trigram!!.count).any { en.display(trigram.word(it)) == "you" })
        val starts = en.followers(Lexicon.SENTENCE_START)!!
        assertTrue((0 until 5).any { en.display(starts.word(it)) == "I" })
        assertEquals("🍕", en.emojiFor("pizza").first())
        assertTrue(Dictionaries.lexicon("de").emojiFor("hallo").isNotEmpty())
    }

    @Test fun ranksEmojiByHowCommonTheyAreWithTheRegionsGlobeFirst() {
        val en = Dictionaries.lexicon("en")
        // The globes are what people send for "world", the Americas first in English; the world map trails.
        assertEquals(listOf("🌎", "🌍"), en.emojiFor("world"))
        assertEquals(listOf("🌎", "🌍"), en.emojiFor("earth"))
        assertEquals("🌍", Dictionaries.lexicon("de").emojiFor("erde").firstOrNull())
        // An emoji people send often beats a rarer one CLDR ties as closely to the word.
        assertEquals("🌙", en.emojiFor("moon").first())
        assertEquals("⚽", en.emojiFor("ball").first())
        assertEquals("🎃", en.emojiFor("halloween").first())
    }

    @Test fun strictEmojiAreTheOnesTheWordNames() {
        val en = Dictionaries.lexicon("en")
        assertEquals(listOf("🌎", "🌍"), en.emojiFor("world", strict = true))
        assertEquals(listOf("🍕"), en.emojiFor("pizza", strict = true))
        // A greeting is only a keyword of faces and gestures ("hello": 👋 🤗), never their name.
        assertEquals(listOf("👋", "🤗"), en.emojiFor("hello"))
        assertTrue(en.emojiFor("hello", strict = true).isEmpty())
        assertTrue(en.emojiFor("thanks", strict = true).isEmpty())
        // The glide strip's view of the dictionary reads them too, ignoring case.
        assertEquals(listOf("🌎", "🌍"), en.glideLexicon().emojiFor("World", strict = true))
        assertTrue(en.glideLexicon().emojiFor("hello", strict = true).isEmpty())
        assertEquals(listOf("👋", "🤗"), en.glideLexicon().emojiFor("hello"))
        // As GlideEngine reads it: through the core words added to the English glide lexicon.
        val glide = xyz.beffa.frog.companion.keyboard.glide.CoreWords.withCoreWords("en", en.glideLexicon())!!
        assertEquals(listOf("🌎", "🌍"), glide.emojiFor("world", true))
        assertTrue(glide.emojiFor("hello", true).isEmpty())
        assertEquals(listOf("👋", "🤗"), glide.emojiFor("hello", false))
        assertEquals(listOf("👋", "🤗"), glide.emojiFor("hello"))
    }

    @Test fun carriesEmojiForPhrases() {
        val en = Dictionaries.lexicon("en")
        assertEquals(listOf("👋", "☺️"), en.emojiFor("how are you"))
        assertTrue(en.emojiFor("how are you", strict = true).isEmpty())
        assertTrue(en.emojiFor("you").isEmpty())
    }

    @Test fun rejectsFilesThatAreNotDictionaries() {
        assertThrows { Lexicon.read(ByteArray(0)) }
        assertThrows { Lexicon.read("hello world".toByteArray()) }
        val bytes = File(Dictionaries.path("en")).readBytes()
        assertThrows { Lexicon.read(bytes.copyOf(bytes.size / 2)) }
    }

    private fun assertThrows(block: () -> Unit) {
        try {
            block()
        } catch (e: IOException) {
            return
        } catch (e: IndexOutOfBoundsException) {
            return
        }
        throw AssertionError("expected the reader to reject the input")
    }

    private companion object {
        const val LOAD_BUDGET_MS = 150L
    }
}

/** Loads each bundled dictionary once for all tests. */
object Dictionaries {
    private val cache = HashMap<String, Lexicon>()

    fun path(language: String) = "src/main/assets/dict/$language.dict"

    @Synchronized
    fun lexicon(language: String): Lexicon = cache.getOrPut(language) { File(path(language)).inputStream().use(Lexicon::read) }
}
