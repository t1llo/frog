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
        b.addRelated(File(dir, "related.txt").readText())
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

    /** The [rows] x 8 cells the strip shows first for [results], row by row, as the bar places them. */
    private fun visible(results: List<String>, rows: Int = EmojiSearchLayout.RESULT_ROWS): List<List<String>> {
        val grid = List(rows) { MutableList(8) { "" } }
        EmojiSearch.gridOrder(results, rows).forEachIndexed { i, e ->
            val col = EmojiSearchLayout.resultColumn(i, rows)
            if (col < 8) grid[EmojiSearchLayout.resultRow(i, rows)][col] = e
        }
        return grid
    }

    @Test fun catFillsTheStripLikeGboard() {
        // Gboard 15.1's first two result rows for "cat": related animals and things on top, the
        // cat-named faces in code-point order below, then a word that only starts with "cat".
        val rows = visible(en.search("cat"))
        assertEquals(listOf("🧶", "🐅", "🐆", "🐈", "🐯", "🐱", "🐾", "😿"), rows[0])
        assertEquals(listOf("😸", "😹", "😺", "😻", "😼", "😽", "😾", "🐛"), rows[1])
        // The rest still come, after them.
        val all = en.search("cat")
        assertTrue("🙀" in all && "🐈‍⬛" in all)
        assertEquals("🧶", all.first())
    }

    @Test fun commonQueriesHaveASensibleTopResult() {
        assertEquals("❤️", en.search("heart").first())
        assertEquals("🐕", en.search("dog").first())
        assertEquals("😊", en.search("smile").first())
        assertEquals("❤️", all.search("herz").first())
        // Picks only lead for the whole query: a longer one ranks by the words as usual.
        assertEquals("🐶", en.search("dog face").first())
        assertEquals("🧡", en.search("orange heart").first())
    }

    @Test fun wordStartsInsideNamesMatchAfterWholeWords() {
        val r = en.search("cat")
        assertTrue(r.indexOf("🐛") > r.indexOf("😾")) // caterpillar
        assertTrue(r.indexOf("🫴") > r.indexOf("😾")) // palm up hand: "catch"
    }

    @Test fun gridOrderReadsAlongTheRows() {
        val ranked = (0 until 20).map { it }
        // Page one: 0..7 on top, 8..15 below; the short last page splits 16, 17 over 18, 19.
        assertEquals(
            listOf(0, 8, 1, 9, 2, 10, 3, 11, 4, 12, 5, 13, 6, 14, 7, 15, 16, 18, 17, 19),
            EmojiSearch.gridOrder(ranked, rows = 2),
        )
        assertEquals(listOf(0, 3, 1, 4, 2), EmojiSearch.gridOrder(listOf(0, 1, 2, 3, 4), rows = 2))
        // One row: nothing to reorder.
        assertEquals(ranked, EmojiSearch.gridOrder(ranked, rows = 1))
    }

    @Test fun foldIgnoresCaseAccentsAndLigatures() {
        assertEquals("coeur", EmojiSearch.fold("Cœur"))
        assertEquals("strasse", EmojiSearch.fold("Straße"))
        assertEquals("corazon", EmojiSearch.fold("corazón"))
        assertEquals(listOf("flag", "switzerland"), EmojiSearch.tokenize("flag: switzerland"))
    }
}
