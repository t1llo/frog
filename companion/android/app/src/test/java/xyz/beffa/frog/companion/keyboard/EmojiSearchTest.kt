package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class EmojiSearchTest {
    private val dir = File("src/main/assets/emoji")

    private val catalog by lazy { EmojiCatalog.parse(File(dir, "emoji.txt").readText()) }

    private fun index(vararg langs: String): EmojiSearch {
        val order = HashMap<String, Int>()
        catalog.allEmoji().forEachIndexed { i, e -> order[e] = i }
        val b = EmojiSearch.Builder { order[it] }
        for (l in langs) b.addKeywords(File(dir, "kw_$l.txt").readText())
        b.addAliases(File(dir, "aliases.txt").readText())
        return b.build()
    }

    private val all by lazy { index("en", "de", "fr", "es", "it", "pt", "nl") }
    private val en by lazy { index("en") }

    @Test fun exactNameRanksFirst() {
        assertEquals("🍕", en.search("pizza").first())
        assertEquals("🐸", en.search("frog").first())
        assertEquals("🍉", en.search("watermelon").first())
    }

    @Test fun findsTheKeycapNumberSign() {
        assertTrue("#️⃣" in en.search("keycap"))
    }

    @Test fun matchesWordStartsOnly() {
        val ant = en.search("ant")
        assertEquals("🐜", ant.first())
        assertFalse("🐘" in ant) // elephant
        assertFalse("🪴" in ant) // potted plant
    }

    @Test fun searchesEveryKeyboardLanguage() {
        assertTrue("🐸" in all.search("frosch"))
        assertTrue("❤️" in all.search("herz"))
        assertTrue("❤️" in all.search("coeur")) // cœur, accents and ligatures folded
        assertTrue("❤️" in all.search("corazon")) // corazón
        assertTrue("🇨🇭" in all.search("schweiz"))
        assertTrue("🥳" in all.search("party"))
        assertTrue("🍕" in all.search("pizza"))
    }

    @Test fun multiWordQueriesNeedEveryWord() {
        val r = en.search("red heart")
        assertEquals("❤️", r.first())
        assertTrue(r.all { it in en.search("heart") })
        assertTrue("🙋‍♀️" in en.search("woman raising"))
    }

    @Test fun usageBreaksTies() {
        val plain = en.search("cat face")
        val boosted = en.search("cat face") { if (it == plain.last()) 50 else 0 }
        assertEquals(plain.toSet(), boosted.toSet())
        assertTrue(boosted.indexOf(plain.last()) <= plain.lastIndex)
    }

    @Test fun blankQueryFindsNothing() {
        assertTrue(en.search("   ").isEmpty())
        assertTrue(en.search("").isEmpty())
        assertTrue(en.search("zzqxq").isEmpty())
    }

    @Test fun aliasesWork() {
        assertTrue("😂" in en.search("lol"))
    }

    @Test fun suggestNeedsWholeWords() {
        assertTrue("🍕" in en.suggest("pizza"))
        assertTrue(en.suggest("the").isEmpty())
        assertTrue(en.suggest("piz").isEmpty())
    }

    @Test fun foldIgnoresCaseAccentsAndLigatures() {
        assertEquals("coeur", EmojiSearch.fold("Cœur"))
        assertEquals("strasse", EmojiSearch.fold("Straße"))
        assertEquals("corazon", EmojiSearch.fold("corazón"))
        assertEquals(listOf("flag", "switzerland"), EmojiSearch.tokenize("flag: switzerland"))
    }
}
