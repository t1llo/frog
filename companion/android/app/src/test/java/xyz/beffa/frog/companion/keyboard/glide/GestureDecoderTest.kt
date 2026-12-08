package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.keyboard.KeyLayout
import xyz.beffa.frog.companion.keyboard.glide.GlideTestKit.decode
import xyz.beffa.frog.companion.keyboard.glide.GlideTestKit.keyboard
import xyz.beffa.frog.companion.keyboard.glide.GlideTestKit.trace

class GestureDecoderTest {
    private val kb = keyboard()
    private val english = GlideTestKit.shippedEnglishWords()
    private val index = GlideIndex.build(kb.chars.concatToString(), listOf(GlideTestKit.shippedEnglish()))
    private val decoder = GestureDecoder(index)

    private val common = listOf(
        "hello", "the", "keyboard", "world", "typing", "gesture", "quick", "brown", "jumps", "over", "is", "are",
        "lazy", "dog", "good", "morning", "thanks", "you", "how", "what", "time", "today", "tomorrow", "phone",
        "message", "call", "later", "love", "friend", "people", "was", "and", "that", "with", "have", "this",
    )

    @Test fun theShippedLexiconHasEveryTestWord() {
        // The decoder tests run on the words the app really glides (en.dict plus CoreWords), nothing added.
        val shipped = english.toHashSet()
        val missing = common.filter { it !in shipped }
        assertTrue("missing from the shipped glide words: $missing", missing.isEmpty())
        for (w in listOf("is", "was", "are", "were", "has", "had", "been", "did", "does", "said")) assertTrue(w, w in shipped)
    }

    @Test fun theLexiconAdapterScalesFrequenciesAndDropsOffensiveWords() {
        val lexicon = GlideTestKit.englishLexicon()
        val got = ArrayList<Pair<String, Int>>()
        lexicon.glideLexicon().forEachWord { w, f -> got.add(w to f) }
        // Every word but the offensive ones and those GlideCase never glides (a capital inside: "tRNA").
        val best = lexicon.cost(lexicon.wordByRank(0))
        val kept = (0 until lexicon.size).count {
            !lexicon.isOffensive(it) && GlideCase.DEFAULT.demotion(lexicon.display(it), lexicon.cost(it) - best, lexicon.language) != null
        }
        assertEquals(kept, got.size)
        assertTrue(kept > lexicon.size * 9 / 10)
        assertEquals(255, got.maxOf { it.second })
        assertTrue(got.all { it.second in 0..255 })
        val f = got.toMap()
        assertTrue("the is more common than keyboard", f.getValue("the") > f.getValue("keyboard"))
        assertTrue(got.none { it.first == "fuck" })
        assertTrue(got.none { (w, _) -> w == "tRNA" || w == "mRNA" || w == "kW" })
    }

    @Test fun cleanTracesOfCommonWordsDecodeFirst() {
        for (w in common) {
            val got = decode(decoder, kb, trace(kb, w))
            assertEquals("clean trace of '$w' gave $got", w, got.firstOrNull())
        }
    }

    @Test fun sloppyTracesOfCommonWordsStillDecode() {
        var top1 = 0
        var top3 = 0
        var total = 0
        val misses = ArrayList<String>()
        for (w in common) {
            for (seed in 1L..6L) {
                val got = decode(decoder, kb, trace(kb, w, aimSigma = 0.18f, cornerSigma = 0.3f, jitterPx = 1.5f, seed = seed))
                total++
                if (got.firstOrNull() == w) top1++ else misses.add("$w→${got.take(3)}")
                if (w in got.take(3)) top3++
            }
        }
        println("sloppy common: top1 ${top1 * 100 / total}% top3 ${top3 * 100 / total}% misses=$misses")
        assertTrue("top-1 ${top1}/$total misses=$misses", top1 >= total * 0.92)
        assertTrue("top-3 ${top3}/$total", top3 >= total * 0.98)
    }

    @Test fun mostCommonThousandWordsCleanAndSloppy() {
        val words = english.take(1000).filter { distinctKeys(it) >= 2 }
        val clean = accuracy(words, aim = 0f, corner = 0f, jitter = 0f, seeds = 1)
        val sloppy = accuracy(words, aim = 0.15f, corner = 0.25f, jitter = 1.5f, seeds = 2)
        val messy = accuracy(words, aim = 0.25f, corner = 0.4f, jitter = 2f, seeds = 2)
        println("en top1000 clean=$clean sloppy=$sloppy messy=$messy")
        assertTrue("clean $clean", clean.top1 >= 0.95f && clean.top3 >= 0.99f)
        assertTrue("sloppy $sloppy", sloppy.top1 >= 0.88f && sloppy.top3 >= 0.96f)
        assertTrue("messy $messy", messy.top3 >= 0.85f)
    }

    /**
     * The strip after a glide needs two alternatives; the best word's own first/last-key bucket can hold
     * it alone ("it": nothing else starts on i and ends on t here), so the decoder looks at the other
     * words starting on its first key. The word typed never changes.
     */
    @Test fun alternativesComeFromTheFirstKeyWhenTheBucketHoldsOnlyTheWord() {
        val words = listOf("it", "in", "is", "if", "hello", "the")
        val d = GestureDecoder(GlideIndex.build(kb.chars.concatToString(), listOf(RankedWordList(words))))
        val t = trace(kb, "it")
        val got = d.decodeWithAlternatives(kb, t.xs, t.ys, t.size).map { it.word }
        assertEquals("it", got.first())
        val alternatives = got.drop(1).filter { GlideRules.offers(it, "it") }
        assertTrue("$got", alternatives.size >= 2 && alternatives.all { it in listOf("in", "is", "if") })
    }

    /** Two alternatives for every common word, short ones included, clean and sloppy. */
    @Test fun everyCommonWordComesWithTwoAlternatives() {
        val words = english.take(1000).filter { distinctKeys(it) >= 2 }
        val few = ArrayList<String>()
        for (w in words) for (seed in 0L..1L) {
            val t = if (seed == 0L) trace(kb, w) else trace(kb, w, aimSigma = 0.15f, cornerSigma = 0.25f, jitterPx = 1.5f, seed = seed)
            val got = decoder.decodeWithAlternatives(kb, t.xs, t.ys, t.size).map { it.word }
            val first = got.firstOrNull() ?: continue
            if (got.drop(1).count { GlideRules.offers(it, first) } < 2) few.add("$w→$got")
        }
        assertTrue("fewer than two alternatives: $few", few.isEmpty())
    }

    @Test fun doubleLettersAndSameShapeWordsFallBackOnFrequency() {
        // "hello" glides h-e-l-o; "good" and "god" share g-o-d, the more common one wins and the other follows.
        val words = listOf("to", "of", "good", "hello", "too", "off", "hell", "god")
        val d = GestureDecoder(GlideIndex.build(kb.chars.concatToString(), listOf(RankedWordList(words))))
        assertEquals("hello", decode(d, kb, trace(kb, "hello")).first())
        assertEquals("hell", decode(d, kb, trace(kb, "hell")).first())
        val good = decode(d, kb, trace(kb, "god"))
        assertEquals(listOf("good", "god"), good.take(2))
        assertEquals(listOf("to", "too"), decode(d, kb, trace(kb, "too")).take(2))
    }

    @Test fun startKeyDecidesBetweenNeighbours() {
        assertEquals("in", decode(decoder, kb, trace(kb, "in")).first())
        assertEquals("on", decode(decoder, kb, trace(kb, "on")).first())
        assertEquals("it", decode(decoder, kb, trace(kb, "it")).first())
    }

    @Test fun traceStartingOnAKeyBorderStillFindsTheWord() {
        // Start halfway between k and l: both are candidates for the first letter.
        val t = trace(kb, "like")
        val k = kb.indexOf('k')
        val l = kb.indexOf('l')
        t.xs[0] = (kb.centerX[k] + kb.centerX[l]) / 2f
        assertEquals("like", decode(decoder, kb, t).first())
    }

    @Test fun previousWordContextBreaksTies() {
        // "an" and "am" end on neighbouring keys; a trace ending between them is ambiguous.
        val t = trace(kb, "am")
        val n = kb.indexOf('n')
        val m = kb.indexOf('m')
        t.xs[t.size - 1] = (kb.centerX[n] + kb.centerX[m]) / 2f
        t.ys[t.size - 1] = kb.centerY[m]
        val afterI = GestureDecoder.Context { w -> if (w == "am") 1.5f else 0f }
        assertEquals("am", decode(decoder, kb, t, afterI).first())
    }

    @Test fun tapsAndTinyWigglesDecodeToNothing() {
        val x = kb.centerX[kb.indexOf('g')]
        val y = kb.centerY[kb.indexOf('g')]
        val got = decoder.decode(kb, floatArrayOf(x, x + 3f, x + 1f), floatArrayOf(y, y + 2f, y), 3)
        assertTrue(got.toString(), got.isEmpty())
        assertTrue(decoder.decode(kb, floatArrayOf(x), floatArrayOf(y), 1).isEmpty())
    }

    @Test fun accentsFoldUnlessTheLayoutHasTheirKey() {
        val de = listOf("für", "Zürich", "und", "fur", "Haus", "schön", "über", "Straße")
        val qwertz = keyboard(KeyLayout.QWERTZ)
        val i1 = GlideIndex.build(qwertz.chars.concatToString(), listOf(RankedWordList(de)))
        // On QWERTZ "für" glides like "fur" and wins on frequency; "fur" is the alternative.
        val furTrace = trace(qwertz, "fur")
        val got = decode(GestureDecoder(i1), qwertz, furTrace)
        assertEquals("für", got.first())
        assertTrue(got.toString(), "fur" in got)
        assertEquals("Straße", decode(GestureDecoder(i1), qwertz, trace(qwertz, "strase")).first())

        // With dedicated umlaut keys, ü is its own key: the u trace gives "fur", the ü trace "für".
        val umlaut = keyboard(KeyLayout.QWERTZ_UMLAUT)
        val i2 = GlideIndex.build(umlaut.chars.concatToString(), listOf(RankedWordList(de)))
        val d2 = GestureDecoder(i2)
        assertEquals("für", decode(d2, umlaut, trace(umlaut, "für")).first())
        assertEquals("fur", decode(d2, umlaut, trace(umlaut, "fur")).first())
        assertEquals("Zürich", decode(d2, umlaut, trace(umlaut, "zürich")).first())
    }

    @Test fun secondaryLanguageWordsDecodeOnlyWhenActive() {
        val de = listOf("danke", "und", "ich", "nicht", "bitte")
        val enOnly = GestureDecoder(GlideIndex.build(kb.chars.concatToString(), listOf(RankedWordList(english))))
        val both = GestureDecoder(GlideIndex.build(kb.chars.concatToString(), listOf(RankedWordList(english), RankedWordList(de))))
        val t = trace(kb, "danke")
        assertEquals("danke", decode(both, kb, t).first())
        assertTrue(decode(enOnly, kb, t).none { it == "danke" })
    }

    @Test fun aWordInTwoLexiconsKeepsScoreFitPriorAndBonusFromOne() {
        // "world" learned (typed so often it ranks like word #40, above its dictionary prior) and in the
        // dictionary, as Frog indexes the person's words: lower case, all common.
        val learned = GlideIndex.build(kb.chars.concatToString(), listOf(LearnedLexicon(listOf("world" to 6000, "zorbly" to 3), minCount = 3)), commonFrom = Float.NEGATIVE_INFINITY)
        assertTrue(learned.prior[learned.idOf("world")] > index.prior[index.idOf("world")])
        val both = GestureDecoder(listOf(index, learned))
        val pw = GestureDecoder.Params().priorWeight
        val context = GestureDecoder.Context { w -> if (w == "world" || w == "works") 1f else 0f }
        val t = trace(kb, "world")
        val got = both.decodeWithAlternatives(kb, t.xs, t.ys, t.size, context)
        assertEquals("world", got.first().word)
        for (c in got) assertEquals(c.word, c.score, c.fit + pw * c.prior + c.bonus, 1e-3f)
        // The learned prior scored it, so that is the prior it carries, with its context bonus.
        assertEquals(learned.prior[learned.idOf("world")], got.first().prior, 1e-6f)
        assertEquals(1f, got.first().bonus, 0f)
        // Common: in the dictionary's top words, and learned words are common whatever their rank.
        assertTrue(got.first().common)
        assertTrue(learned.common[learned.idOf("zorbly")] && learned.prior[learned.idOf("zorbly")] < GlideRules.COMMON_PRIOR)
    }

    @Test fun aSecondLanguageIsCommonByItsOwnRank() {
        val de = listOf("und", "ich", "nicht", "bitte", "danke")
        val both = GlideIndex.build(kb.chars.concatToString(), listOf(RankedWordList(english), RankedWordList(de)))
        val danke = both.idOf("danke")
        // Rank 5 in German: common, its prior lowered by the language penalty all the same.
        assertTrue(both.common[danke])
        assertEquals(GlideLexicon.frequencyForRank(4).let { (it - 255f) / GlideLexicon.FREQ_PER_NAT } - GlideIndex.LANGUAGE_PENALTY, both.prior[danke], 1e-4f)
        // The first language's words are common by their prior, as before.
        for (i in 0 until 6000 step 150) {
            val id = both.idOf(english[i])
            if (id >= 0 && english[i] !in de) assertEquals(english[i], both.prior[id] >= GlideRules.COMMON_PRIOR, both.common[id])
        }
    }

    @Test fun apostrophesAreSkipped() {
        assertEquals("don't", decode(decoder, kb, trace(kb, "dont")).first())
    }

    @Test fun largeLexiconKeepsCommonWordsOnTop() {
        val big = GlideTestKit.bigLexicon(english, 100_000)
        val bigIndex = GlideIndex.build(kb.chars.concatToString(), listOf(RankedWordList(big)))
        assertTrue(bigIndex.wordCount > 90_000)
        val d = GestureDecoder(bigIndex)
        var top1 = 0
        var top3 = 0
        var total = 0
        val misses = ArrayList<String>()
        for (w in common) {
            for (seed in 1L..3L) {
                val got = decode(d, kb, trace(kb, w, aimSigma = 0.15f, cornerSigma = 0.25f, jitterPx = 1.5f, seed = seed))
                total++
                if (got.firstOrNull() == w) top1++ else misses.add("$w→${got.take(3)}")
                if (w in got.take(3)) top3++
            }
        }
        println("big lexicon: top1 ${top1 * 100 / total}% top3 ${top3 * 100 / total}% misses=$misses")
        assertTrue("top-1 $top1/$total misses=$misses", top1 >= total * 0.85)
        assertTrue("top-3 $top3/$total misses=$misses", top3 >= total * 0.95)
    }

    @Test fun decodesAHundredThousandWordLexiconFast() {
        val big = GlideTestKit.bigLexicon(english, 100_000)
        val t0 = System.nanoTime()
        val bigIndex = GlideIndex.build(kb.chars.concatToString(), listOf(RankedWordList(big)))
        val buildMs = (System.nanoTime() - t0) / 1e6
        val d = GestureDecoder(bigIndex)
        val words = english.take(400).filter { distinctKeys(it) >= 2 }
        val traces = words.mapIndexed { i, w -> trace(kb, w, aimSigma = 0.15f, cornerSigma = 0.25f, jitterPx = 1.5f, seed = i.toLong()) }
        repeat(3) { for (t in traces) d.decode(kb, t.xs, t.ys, t.size) } // warm up the JIT
        val times = traces.map { t ->
            val s = System.nanoTime()
            d.decode(kb, t.xs, t.ys, t.size)
            (System.nanoTime() - s) / 1e6
        }.sorted()
        val median = times[times.size / 2]
        val p95 = times[(times.size * 95) / 100]
        println("100k lexicon: build ${"%.0f".format(buildMs)} ms, decode median ${"%.2f".format(median)} ms, p95 ${"%.2f".format(p95)} ms")
        assertTrue("median $median ms", median < 8.0)
        assertTrue("p95 $p95 ms", p95 < 20.0)
    }

    data class Accuracy(val top1: Float, val top3: Float, val misses: List<String>) {
        override fun toString() = "top1=${"%.3f".format(top1)} top3=${"%.3f".format(top3)} misses(${misses.size})=${misses.take(40)}"
    }

    private fun accuracy(words: List<String>, aim: Float, corner: Float, jitter: Float, seeds: Int): Accuracy {
        val keyId = HashMap<Char, Int>()
        kb.chars.forEachIndexed { i, c -> keyId[c] = i }
        val bySeq = HashMap<String, String>()
        // The most common word for each key sequence: a trace can't tell same-sequence words apart.
        for (w in english) {
            val k = keysOf(w, keyId) ?: continue
            bySeq.putIfAbsent(k, w)
        }
        var top1 = 0
        var top3 = 0
        var total = 0
        val misses = ArrayList<String>()
        for (w in words) {
            val expect = bySeq[keysOf(w, keyId)] ?: w
            for (seed in 1..seeds) {
                val got = decode(decoder, kb, trace(kb, w, aim, corner, jitter, seed.toLong()))
                total++
                if (got.firstOrNull() == expect) top1++ else misses.add("$w→${got.take(3)}")
                if (w in got.take(3)) top3++
            }
        }
        return Accuracy(top1.toFloat() / total, top3.toFloat() / total, misses)
    }

    private fun keysOf(w: String, keyId: Map<Char, Int>): String? {
        val out = IntArray(64)
        val n = GlideIndex.encode(w, keyId, out)
        return if (n < 2) null else out.take(n).joinToString(",")
    }

    private fun distinctKeys(w: String): Int {
        val keyId = HashMap<Char, Int>()
        kb.chars.forEachIndexed { i, c -> keyId[c] = i }
        return GlideIndex.encode(w, keyId, IntArray(64))
    }
}
