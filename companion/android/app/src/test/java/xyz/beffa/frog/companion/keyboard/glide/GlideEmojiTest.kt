package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.keyboard.EmojiCatalog
import java.io.File

/**
 * The emoji the strip offers after a glide, on the shipped data: the English dictionary's emoji (as
 * GlideEngine.emojiFor asks for them) and the panel's catalog (assets/emoji/emoji.txt).
 */
class GlideEmojiTest {
    private val lexicon = GlideTestKit.shippedEnglish()
    private val catalog = EmojiCatalog.parse(File("src/main/assets/emoji/emoji.txt").readText())

    private fun afterGlide(word: String) =
        GlideRules.afterGlideEmoji(lexicon.emojiFor(word, strict = true), lexicon.emojiFor(word), catalog)

    @Test fun helloKeepsItsWordSlotAndWorldGetsItsGlobes() {
        // Gboard: "help | hello | hey" after gliding hello, "would | works | 🌎 🌍" after world.
        // The dictionary's strict list already gives hello none; the depict-something filter is the
        // second guard, for languages and lexicons whose strict list still has reactions.
        assertEquals(emptyList<String>(), lexicon.emojiFor("hello", strict = true))
        assertTrue("the plain lookup keeps hello's emoji", lexicon.emojiFor("hello").isNotEmpty())
        assertEquals(emptyList<String>(), afterGlide("hello"))
        val world = afterGlide("world")
        assertTrue("$world", world.isNotEmpty() && "🌍" in world)
        // With them the strip has Gboard's shape, two alternatives then the emoji.
        val slots = GlideRules.afterGlideSlots("world", listOf("world", "would", "works"), world)
        assertEquals(listOf("would", "works", ""), slots.words)
        assertEquals(world.take(2), slots.emoji)
        assertEquals(listOf("help", "hello", "hey"), GlideRules.afterGlideSlots("hello", listOf("hello", "help", "hey"), afterGlide("hello")).words)
    }

    @Test fun thingsKeepTheirEmojiReactionsDoNot() {
        assertEquals(listOf("🍕"), afterGlide("pizza"))
        assertTrue(afterGlide("cat").isNotEmpty())
        assertTrue(afterGlide("coffee").isNotEmpty())
        for (w in listOf("hi", "hey", "thanks", "lol", "sad", "ok")) assertEquals(w, emptyList<String>(), afterGlide(w))
        // A mix keeps only the emoji that depict something, in order: 😺 is a face, 🐱 the animal.
        assertEquals(listOf("🐱", "🍕"), GlideRules.afterGlideEmoji(listOf("😺", "🐱", "👋", "🍕"), catalog))
    }

    @Test fun nothingUntilTheCatalogHasLoadedOrForUnknownEmoji() {
        assertEquals(emptyList<String>(), GlideRules.afterGlideEmoji(listOf("🌍"), null))
        assertEquals(emptyList<String>(), GlideRules.afterGlideEmoji(listOf("x"), catalog))
        assertEquals(emptyList<String>(), GlideRules.afterGlideEmoji(emptyList(), catalog))
    }
}
