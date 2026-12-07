package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class GlideIndexTest {
    private val qwerty = "qwertyuiopasdfghjklzxcvbnm"

    @Test fun wordsBecomeKeySequencesWithRepeatsMerged() {
        val index = GlideIndex.build(qwerty, listOf(RankedWordList(listOf("hello", "don't", "für", "Straße", "well-known"))))
        assertEquals("helo", index.keysOf(index.idOf("hello")))
        assertEquals("dont", index.keysOf(index.idOf("don't")))
        assertEquals("fur", index.keysOf(index.idOf("für")))
        assertEquals("strase", index.keysOf(index.idOf("Straße")))
        assertEquals("welknown", index.keysOf(index.idOf("well-known")))
    }

    @Test fun dedicatedKeysWinOverFolding() {
        val index = GlideIndex.build("qwertzuiopüasdfghjklöäyxcvbnm", listOf(RankedWordList(listOf("für", "schön"))))
        assertEquals("für", index.keysOf(index.idOf("für")))
        assertEquals("schön", index.keysOf(index.idOf("schön")))
    }

    @Test fun unglideableWordsAreLeftOut() {
        val index = GlideIndex.build(qwerty, listOf(RankedWordList(listOf("a", "I", "aa", "4ever", "e.g.", "ok"))))
        assertEquals(1, index.wordCount)
        assertEquals("ok", index.word(0))
    }

    @Test fun priorsFollowRankAndLanguageOrder() {
        val en = RankedWordList(listOf("the", "and", "hello"))
        val de = RankedWordList(listOf("und", "hello"))
        val index = GlideIndex.build(qwerty, listOf(en, de))
        assertEquals(0f, index.prior[index.idOf("the")], 1e-4f)
        assertTrue(index.prior[index.idOf("and")] < 0f)
        // "hello" is in both: it keeps the better (English) prior and is indexed once.
        assertEquals(1, (0 until index.wordCount).count { index.word(it) == "hello" })
        val und = index.prior[index.idOf("und")]
        assertEquals(-GlideIndex.LANGUAGE_PENALTY, und, 1e-4f)
    }

    @Test fun bucketsHoldEachWordUnderItsFirstAndLastKey() {
        val words = listOf("the", "they", "then", "hello", "help", "world", "word")
        val index = GlideIndex.build(qwerty, listOf(RankedWordList(words)))
        val k = index.keyCount
        var total = 0
        for (b in 0 until k * k) {
            for (p in index.bucketStart[b] until index.bucketStart[b + 1]) {
                val keys = index.keysOf(index.bucketWords[p])
                assertEquals(b / k, qwerty.indexOf(keys.first()))
                assertEquals(b % k, qwerty.indexOf(keys.last()))
                total++
            }
        }
        assertEquals(words.size, total)
    }

    @Test fun frequencyFromRankIsZipfLike() {
        assertEquals(255, GlideLexicon.frequencyForRank(0))
        assertTrue(GlideLexicon.frequencyForRank(9) > GlideLexicon.frequencyForRank(99))
        assertTrue(GlideLexicon.frequencyForRank(1_000_000) >= 0)
    }

    @Test fun learnedWordsNeedEnoughUses() {
        val seen = ArrayList<String>()
        LearnedLexicon(listOf("frog" to 5, "zzq" to 1, "beffa" to 3), minCount = 3).forEachWord { w, f ->
            seen.add(w)
            assertTrue(f in 0..255)
        }
        assertEquals(listOf("frog", "beffa"), seen)
    }
}
