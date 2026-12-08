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

    @Test fun caseVariantsMergeAndShowTheCommonerSpelling() {
        val lexicon = GlideLexicon { action ->
            action("monday", 150)
            action("Monday", 200)
            action("apple", 220)
            action("Apple", 200)
            action("US", 230)
            action("us", 240)
        }
        val index = GlideIndex.build(qwerty, listOf(lexicon))
        assertEquals(3, index.wordCount)
        assertEquals("Monday", index.word(index.idOf("monday")))
        assertEquals("apple", index.word(index.idOf("Apple")))
        assertEquals("us", index.word(index.idOf("US")))
        // Both spellings' probability counts: the merged word is likelier than either alone.
        val apple = index.prior[index.idOf("apple")]
        val lower = (220 - 255) / GlideLexicon.FREQ_PER_NAT
        val upper = (200 - 255) / GlideLexicon.FREQ_PER_NAT
        assertEquals(GlideIndex.logAddExp(lower, upper), apple, 1e-4f)
        assertTrue(apple > lower)
    }

    @Test fun theShippedDictionaryGlidesProperNounsInTheirUsualSpelling() {
        val index = GlideIndex.build(qwerty, listOf(GlideTestKit.shippedEnglish()))
        // en.dict has "android" less often than "Android"; the brand list makes sure of it either way.
        assertEquals("Android", index.word(index.idOf("android")))
        assertEquals("iPhone", index.word(index.idOf("iphone")))
        // Brands the dictionary only has with a capital inside still glide.
        assertEquals("iPad", index.word(index.idOf("ipad")))
        assertEquals("LinkedIn", index.word(index.idOf("linkedin")))
        // "I" alone is one key, never glided; its contractions are, capitalised.
        assertEquals(-1, index.idOf("i"))
        assertEquals("I'm", index.word(index.idOf("i'm")))
        assertEquals("Monday", index.word(index.idOf("monday")))
        // The fruit is commoner than the company in lower case: it stays a word.
        assertEquals("apple", index.word(index.idOf("apple")))
        assertEquals("hello", index.word(index.idOf("hello")))
        // Words with a capital inside (chemistry, product codes) never glide, apart from the brands.
        val brands = setOf("iPhone", "iPad", "YouTube", "WhatsApp", "PayPal", "LinkedIn")
        val innerCapital = (0 until index.wordCount).map(index::word).filter { w ->
            w !in brands && w.zipWithNext().any { (a, b) -> a.isLowerCase() && b.isUpperCase() }
        }
        assertEquals(emptyList<String>(), innerCapital)
    }
}
