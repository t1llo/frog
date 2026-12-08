package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** The shipped emoji data, as the keyboard loads it: the panel's catalog and, with it, the strip's faces. */
object ShippedEmoji {
    private val dir = File("src/main/assets/emoji")

    val catalog: EmojiCatalog by lazy { EmojiCatalog.parse(File(dir, "emoji.txt").readText()) }

    val faces: StripEmoji.Faces by lazy { StripEmoji.Faces.parse(File(dir, "kw_en.txt").readText()) }

    /** The strip's emoji for [word] given the dictionary's [lexicon] emoji, on a phone that draws them all. */
    fun pick(word: String, lexicon: List<String>): String? = StripEmoji.forWord(word, lexicon, faces, catalog) { true }
}

/** Which one emoji the strip shows for a word: Gboard 15's captured choices on the shipped data. */
class StripEmojiTest {
    private val lexicon = Dictionaries.lexicon("en")

    private fun strip(word: String) = ShippedEmoji.pick(word, lexicon.emojiFor(word))

    @Test fun gboardsCapturedEmojiMoments() {
        // hello | 🤗 | …, world | 🌍 | worlds, cat | 😺 | catch, pizza | 🍕 | Pizza.
        assertEquals("🤗", strip("hello"))
        assertEquals("🌍", strip("world"))
        assertEquals("😺", strip("cat"))
        assertEquals("🍕", strip("pizza"))
    }

    @Test fun theFirstInThePickersOrderWins() {
        val order = StripEmoji.orderOf(ShippedEmoji.catalog)
        // The smileys come before the waving hand, the cat faces before the animals.
        assertTrue(order.indexOf("🤗") < order.indexOf("👋"))
        assertTrue(order.indexOf("😺") < order.indexOf("🐱"))
        assertTrue(order.indexOf("🌍") < order.indexOf("🌎"))
        assertEquals("🤗", StripEmoji.pick(listOf("👋", "🤗"), emptyList(), order) { true })
        assertEquals("😺", StripEmoji.pick(listOf("🐱", "🐈"), listOf("😺", "😽"), order) { true })
        // A variant counts at its cell's place; an emoji without a cell is never shown.
        assertEquals(order.indexOf("👋"), order.indexOf("👋🏽"))
        assertEquals(-1, order.indexOf("x"))
        assertNull(StripEmoji.pick(listOf("x"), emptyList(), order) { true })
        // The order is built once per catalog.
        assertTrue(order === StripEmoji.orderOf(ShippedEmoji.catalog))
    }

    @Test fun onlyEmojiThePhoneCanDraw() {
        val order = StripEmoji.orderOf(ShippedEmoji.catalog)
        assertEquals("👋", StripEmoji.pick(listOf("👋", "🤗"), emptyList(), order) { it != "🤗" })
        assertNull(StripEmoji.pick(listOf("👋", "🤗"), emptyList(), order) { false })
    }

    @Test fun noneUntilTheCatalogHasLoaded() {
        assertNull(StripEmoji.pick(listOf("🍕"), emptyList(), null) { true })
        assertNull(StripEmoji.forWord("pizza", listOf("🍕"), ShippedEmoji.faces, null) { true })
        // The faces load with the catalog, so "cat" is 😺 from the first strip on, whatever was opened before.
        assertEquals("😺", StripEmoji.forWord("cat", lexicon.emojiFor("cat"), ShippedEmoji.faces, ShippedEmoji.catalog) { true })
        assertEquals("😺", StripEmoji.forWord("Cat", lexicon.emojiFor("cat"), ShippedEmoji.faces, ShippedEmoji.catalog) { true })
    }

    @Test fun smileyFacesAreTheOnesNamedAfterTheWord() {
        val faces = ShippedEmoji.faces.of("cat")
        assertEquals("😺", faces.first())
        assertTrue(faces.all { it in "😺😽🙀😿😾" })
        assertEquals(listOf("🙈", "🙉", "🙊"), ShippedEmoji.faces.of("monkey"))
        // Not every emoji whose keywords hold the word: the mushroom some put on pizza, a bone for a dog,
        // the confetti ball (no face).
        for (word in listOf("pizza", "dog", "ball", "cloud", "hello", "you", "it", "a")) {
            assertEquals(word, emptyList<String>(), ShippedEmoji.faces.of(word))
        }
        // The parser: one word before the word, and the "face" keyword.
        val parsed = StripEmoji.Faces.parse("# comment\nA\tgrinning cat\tcat|face\nB\tcat\tcat|face\nC\tbig grinning cat\tface\nD\tsleepy cat\tcat\n")
        assertEquals(listOf("A"), parsed.of("cat"))
        assertEquals(emptyList<String>(), StripEmoji.Faces.NONE.of("cat"))
    }

    @Test fun everydayWordsKeepTheirDictionaryEmoji() {
        // The faces join only for the cat; elsewhere the dictionary's emoji decide, first in picker order.
        val expected = mapOf(
            "dog" to "🐶", "love" to "😍", "coffee" to "☕", "car" to "🚗", "home" to "🏠", "ok" to "👍",
            "fire" to "🔥", "ball" to "⚽", "hand" to "👋", "man" to "👨", "heart" to "❤️", "flag" to "🏁",
        )
        val wrong = expected.filter { (word, want) -> strip(word) != want }.map { (w, want) -> "$w -> ${strip(w)} (want $want)" }
        assertTrue(wrong.joinToString(), wrong.isEmpty())
        // Words without emoji have none, even where CLDR keywords would give some ("you" -> 😗, "it" -> 🇮🇹).
        for (word in listOf("you", "it", "the", "time", "a")) assertNull(word, strip(word))
    }
}
