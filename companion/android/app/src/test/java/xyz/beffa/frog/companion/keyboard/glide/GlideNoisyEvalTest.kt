package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale

/**
 * The emulator glide eval (tools/keyboard_quality.py) on the JVM: the very paths it sends with adb
 * (tools/gen_glide_fixture.py writes them), on the key layout KeyboardView builds on that phone,
 * decoded with the shipped English words. A word counts when it comes out first, any case, as on the
 * emulator. Round 1 on the emulator: Gboard 30/30 clean and 27/30 on the noisy set.
 *
 * The noisy "hard" set was among the paths the decoder's weights were searched on, so its score is a
 * training score; the hold-out paths (other words, other seeds) were never tuned on and are the real
 * measure of how sloppy glides fare.
 */
class GlideNoisyEvalTest {
    private val kb = GlideTestKit.captureKeyboard()
    private val index = GlideIndex.build(kb.chars.concatToString(), listOf(GlideTestKit.shippedEnglish()))
    private val decoder = GestureDecoder(index)
    private val paths = GlideTestKit.evalPaths()

    private class Score(val set: String, val ok: Int, val total: Int, val misses: List<String>) {
        override fun toString() = "$set $ok/$total misses=$misses"
    }

    private fun score(set: String): Score {
        val rows = paths.filter { it.set == set }
        val misses = ArrayList<String>()
        var ok = 0
        for (p in rows) {
            val got = decoder.decode(kb, p.xs, p.ys, p.size).map { it.word }
            if (got.firstOrNull()?.lowercase(Locale.ROOT) == p.word) ok++ else misses.add("${p.word}#${p.seed}→${got.take(3)}")
        }
        return Score(set, ok, rows.size, misses).also { println("glide eval: $it") }
    }

    @Test fun theFixtureHoldsEverySet() {
        assertTrue(paths.count { it.set == "clean" } == 30)
        assertTrue(paths.count { it.set == "hard" } == 30)
        assertTrue(paths.count { it.set == "holdout" } == 60)
    }

    @Test fun cleanPathsAllDecode() {
        val s = score("clean")
        assertTrue(s.toString(), s.ok == s.total)
    }

    /** Gboard's score on these paths; a tuning set (see the class comment). */
    @Test fun noisyPathsDecodeAtLeastAsOftenAsOnGboard() {
        val s = score("hard")
        assertTrue(s.toString(), s.ok >= 27)
    }

    @Test fun noisyHoldOutPathsGeneralise() {
        val s = score("holdout")
        assertTrue(s.toString(), s.ok >= s.total * 0.85)
    }

    /**
     * No slower than the round-1 decoder + 20%, on any machine: each path is decoded and then run
     * through [GlideTimingReference]'s fixed arithmetic, interleaved in this JVM, and the medians
     * compared. The round-1 decoder measured [R1_RATIO] of the reference this way (0.70-0.73 over five
     * rounds, 0.083-0.089 ms against 0.12 ms); this one about 0.49 (0.058 ms).
     */
    @Test fun decodingStaysFast() {
        var sink = 0f
        repeat(8) { for (p in paths) { decoder.decode(kb, p.xs, p.ys, p.size); sink += GlideTimingReference.work(kb, p.xs, p.ys, p.size) } } // warm up the JIT
        val decode = ArrayList<Double>(paths.size * 3)
        val reference = ArrayList<Double>(paths.size * 3)
        repeat(3) {
            for (p in paths) {
                var s = System.nanoTime()
                decoder.decode(kb, p.xs, p.ys, p.size)
                decode.add((System.nanoTime() - s) / 1e6)
                s = System.nanoTime()
                sink += GlideTimingReference.work(kb, p.xs, p.ys, p.size)
                reference.add((System.nanoTime() - s) / 1e6)
            }
        }
        decode.sort()
        reference.sort()
        val median = decode[decode.size / 2]
        val p95 = decode[(decode.size * 95) / 100]
        val ratio = median / reference[reference.size / 2]
        println("glide eval decode: median ${"%.3f".format(median)} ms, p95 ${"%.3f".format(p95)} ms, ${"%.3f".format(ratio)} of the reference ($sink)")
        assertTrue("decode median $median ms is ${"%.3f".format(ratio)} of the reference; round 1 was $R1_RATIO", ratio <= R1_RATIO * 1.2)
    }

    /**
     * The lift's decode (word plus two alternatives, [GestureDecoder.decodeWithAlternatives], on the
     * main thread) costs at most 2.5 times the plain decode in the median and 3 times at p95, measured
     * interleaved in this JVM, so [decodingStaysFast]'s gate carries over to what the lift really runs.
     * Many paths need the wider second look, so the median is about twice (0.13 ms against 0.06 ms
     * here, p95 1.5 times); an 8-nat second look measured 2.5 times and one single wide pass 4 times.
     */
    @Test fun decodingWithAlternativesStaysFast() {
        repeat(8) { for (p in paths) { decoder.decode(kb, p.xs, p.ys, p.size); decoder.decodeWithAlternatives(kb, p.xs, p.ys, p.size) } }
        val plain = ArrayList<Double>(paths.size * 3)
        val wide = ArrayList<Double>(paths.size * 3)
        repeat(3) {
            for (p in paths) {
                var s = System.nanoTime()
                decoder.decode(kb, p.xs, p.ys, p.size)
                plain.add((System.nanoTime() - s) / 1e6)
                s = System.nanoTime()
                decoder.decodeWithAlternatives(kb, p.xs, p.ys, p.size)
                wide.add((System.nanoTime() - s) / 1e6)
            }
        }
        plain.sort()
        wide.sort()
        val median = wide[wide.size / 2] / plain[plain.size / 2]
        val p95 = wide[wide.size * 95 / 100] / plain[plain.size * 95 / 100]
        println("glide eval decodeWithAlternatives: median ${"%.3f".format(wide[wide.size / 2])} ms (${"%.2f".format(median)}x), p95 ${"%.3f".format(wide[wide.size * 95 / 100])} ms (${"%.2f".format(p95)}x)")
        assertTrue("median ${"%.2f".format(median)}x the plain decode", median <= 2.5)
        assertTrue("p95 ${"%.2f".format(p95)}x the plain decode", p95 <= 3.0)
    }

    private fun alternativesOf(p: GlideTestKit.EvalPath): List<String> {
        val got = decoder.decodeWithAlternatives(kb, p.xs, p.ys, p.size).map { it.word }
        return got.drop(1).filter { GlideRules.offers(it, got.first()) }
    }

    /**
     * Gboard after gliding these: "help | hello | hey" and "would | works | 🌎 🌍". Never a blank slot
     * on the strip, so the decoder must find two words besides the one typed.
     */
    @Test fun helloAndWorldComeWithTwoAlternatives() {
        for (p in paths.filter { it.word == "hello" || it.word == "world" }) {
            val alternatives = alternativesOf(p)
            println("alternatives ${p.set} ${p.word}: $alternatives")
            assertTrue("${p.set} ${p.word}: $alternatives", alternatives.size >= 2)
            if (p.word == "hello") assertTrue(alternatives.toString(), "help" in alternatives)
        }
    }

    /** Looking wider for the strip never changes the word typed, and finds two alternatives for every word. */
    @Test fun alternativesNeverChangeTheWordAndAlwaysFillTheStrip() {
        val few = ArrayList<String>()
        for (p in paths) {
            val plain = decoder.decode(kb, p.xs, p.ys, p.size).first().word
            val got = decoder.decodeWithAlternatives(kb, p.xs, p.ys, p.size)
            assertEquals("${p.set} ${p.word}", plain, got.first().word)
            assertEquals(got.size, got.map { it.word.lowercase(Locale.ROOT) }.distinct().size)
            if (alternativesOf(p).size < 2) few.add("${p.word}#${p.seed}→${got.map { it.word }}")
        }
        assertTrue("fewer than two alternatives: $few", few.isEmpty())
    }

    private companion object {
        /** The round-1 decoder's median decode time over [GlideTimingReference.work]'s. */
        const val R1_RATIO = 0.71
    }
}
