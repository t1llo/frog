package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale

/**
 * The emulator glide eval (tools/keyboard_quality.py) on the JVM: the very paths it sends with adb
 * (tools/gen_glide_fixture.py writes them), on the key layout KeyboardView builds on that phone,
 * decoded with the shipped English words. A word counts when it comes out first, any case, as on the
 * emulator. Round 1 on the emulator: Gboard 30/30 clean and 27/30 on the noisy set.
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

    @Test fun noisyPathsDecodeAtLeastAsOftenAsOnGboard() {
        val s = score("hard")
        assertTrue(s.toString(), s.ok >= 27)
    }

    @Test fun noisyHoldOutPathsGeneralise() {
        val s = score("holdout")
        assertTrue(s.toString(), s.ok >= s.total * 0.85)
    }

    @Test fun decodingStaysFast() {
        repeat(5) { for (p in paths) decoder.decode(kb, p.xs, p.ys, p.size) } // warm up the JIT
        val times = paths.map { p ->
            val s = System.nanoTime()
            decoder.decode(kb, p.xs, p.ys, p.size)
            (System.nanoTime() - s) / 1e6
        }.sorted()
        val median = times[times.size / 2]
        val p95 = times[(times.size * 95) / 100]
        println("glide eval decode: median ${"%.3f".format(median)} ms, p95 ${"%.3f".format(p95)} ms over ${times.size} paths")
        assertTrue("median $median ms", median < 4.0)
    }
}
