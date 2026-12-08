package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.keyboard.GlideInput
import xyz.beffa.frog.companion.keyboard.GlideStroke
import xyz.beffa.frog.companion.keyboard.GlideTrail
import xyz.beffa.frog.companion.keyboard.Lexicon
import xyz.beffa.frog.companion.keyboard.ShiftState
import java.io.File
import kotlin.math.hypot

/**
 * The live word during a glide, end to end on the JVM: the emulator eval's paths replayed through
 * [GlideInput] at a 60 Hz touch rate, each live update decoded at once the way GlideEngine's worker
 * does and shown through [GlideLiveGuess], as FrogKeyboardService does. Gboard (rec_glide) has a first
 * live word up within a frame of its trail, whatever it is ("https" for h-e), and its first real one
 * ("he", "we") about 100 ms into the trail. Frog's first word is any common one the start of the path
 * comes near ([GlideRules.LIVE_FIRST_MIN_FIT]), up within 100 ms, the noisy hello that starts
 * hesitantly too.
 */
class GlideLiveTest {
    private val kb = GlideTestKit.captureKeyboard()
    private val index = GlideIndex.build(kb.chars.concatToString(), listOf(GlideTestKit.shippedEnglish()))
    private val decoder = GestureDecoder(index)

    /** The decode GlideEngine runs on its worker for a live update. */
    private fun live(xs: FloatArray, ys: FloatArray, n: Int) =
        decoder.decode(kb, xs, ys, n, max = 12, margin = GlideRules.LIVE_DECODE_MARGIN)

    private class Replay(val startedAt: Long, val guesses: List<Pair<Long, String>>, val updates: List<Long>)

    /** Replays [path] at 60 Hz over [strokeMs], the finger moving at an even pace along it. */
    private fun replay(path: GlideTestKit.EvalPath, strokeMs: Long = 700): Replay {
        var now = 0L
        var startedAt = -1L
        val guesses = ArrayList<Pair<Long, String>>()
        val updates = ArrayList<Long>()
        val liveGuess = GlideLiveGuess()
        val host = object : GlideInput.Host {
            override val shift = ShiftState.OFF
            override fun glideKeyboard(): GlideKeyboard = kb
            override fun onGlideStarted(pointerId: Int) = Unit
            override fun onGlideReverted(pointerId: Int, x: Float, y: Float, retarget: Boolean) = Unit
            override fun glideTrail(offset: FloatArray): GlideTrail? = null
            override fun invalidateTrail() = Unit
        }
        val input = GlideInput(host)
        input.listener = object : GlideInput.Listener {
            override fun onGlideStart() {
                startedAt = now
                liveGuess.reset()
            }

            override fun onGlideUpdate(stroke: GlideStroke) {
                updates.add(now)
                val candidates = live(stroke.xs, stroke.ys, stroke.size)
                liveGuess.next(candidates)?.let { guesses.add(now to it) }
            }

            override fun onGlideEnd(stroke: GlideStroke): Boolean = true
            override fun onGlideCancel() = Unit
        }
        input.enabled = true

        val cum = FloatArray(path.size)
        for (i in 1 until path.size) cum[i] = cum[i - 1] + hypot(path.xs[i] - path.xs[i - 1], path.ys[i] - path.ys[i - 1])
        val total = cum.last()
        input.down(1, path.xs[0], path.ys[0], 0L, letterKey = true)
        var seg = 1
        var frame = 1
        while (true) {
            now = frame * 1000L / 60
            val d = (now.toFloat() / strokeMs).coerceAtMost(1f) * total
            while (seg < path.size - 1 && cum[seg] < d) seg++
            val span = (cum[seg] - cum[seg - 1]).coerceAtLeast(1e-3f)
            val f = ((d - cum[seg - 1]) / span).coerceIn(0f, 1f)
            val x = path.xs[seg - 1] + (path.xs[seg] - path.xs[seg - 1]) * f
            val y = path.ys[seg - 1] + (path.ys[seg] - path.ys[seg - 1]) * f
            if (input.startMove(1, blocked = false)) {
                input.sample(x, y, now)
                input.finishMove(now)
            }
            if (now >= strokeMs) break
            frame++
        }
        input.up(1, path.xs.last(), path.ys.last(), now + 16)
        return Replay(startedAt, guesses, updates)
    }

    @Test fun theFirstLiveWordComesAsSoonAsGboardsFirstRealOne() {
        for (path in GlideTestKit.evalPaths().filter { it.word in setOf("world", "hello") && it.set != "holdout" }) {
            val r = replay(path)
            assertTrue("${path.set} ${path.word} never glided", r.startedAt >= 0)
            // The first update is the moment the touch is recognised as a glide.
            assertEquals(r.startedAt, r.updates.first())
            val first = r.guesses.firstOrNull()
            assertNotNull("${path.set} ${path.word}: no live word", first)
            println("first live word ${path.set} ${path.word}: ${first!!.second} at +${first.first - r.startedAt} ms")
            assertTrue("${path.set} ${path.word}: first live word at +${first.first - r.startedAt} ms", first.first - r.startedAt <= 100)
            // Then at most every 50 ms.
            for (i in 1 until r.updates.size) assertTrue(r.updates[i] - r.updates[i - 1] >= 50)
        }
    }

    /** Words half of h-e-l-l-o or w-o-r-l-d fits that rounds 4 and 5 showed, where Gboard shows common ones. */
    private val junk = setOf("hajj", "weepy", "whorl", "wort", "wiki", "wept", "he'll", "Wei", "WWII", "Wii", "Weldon", "HF", "Hedi")

    @Test fun noRareWordShowsUpWhileGlidingHelloOrWorld() {
        for (path in GlideTestKit.evalPaths().filter { it.word in setOf("world", "hello") && it.set != "holdout" }) {
            val r = replay(path)
            val shown = r.guesses.map { it.second }
            println("live ${path.set} ${path.word}: $shown")
            assertTrue("${path.set}: $shown", shown.none { it in junk })
            assertEquals(path.word, shown.last())
            // Every prefix of the path, not only those the updates happen to hit.
            for (n in 3..path.size) {
                val guess = GlideRules.liveGuess(live(path.xs, path.ys, n))
                assertTrue("${path.set} prefix $n: $guess", guess !in junk)
            }
        }
    }

    /**
     * The words the strip shows while the rec_glide stroke for [word] is drawn ([GlideTestKit.recGlidePath],
     * one `input motionevent` every [eventMs]): each live update decoded at once and shown unless
     * [GlideLiveGuess] keeps the last word, then the word the lift types.
     */
    private fun recLive(word: String, eventMs: Long): Pair<List<String>, String?> {
        val path = GlideTestKit.recGlidePath(word)
        return glideLive(decoder, path.xs, path.ys, LongArray(path.size) { 5_000L + it * eventMs })
    }

    /**
     * The words the strip shows while [xs], [ys] (touch samples at times [ts]) are glided over [kb] with
     * [decoder] (each live update decoded at once, the way GlideEngine's worker does, through a
     * [GlideLiveGuess] as FrogKeyboardService does), then the word the lift types.
     */
    private fun glideLive(decoder: GestureDecoder, xs: FloatArray, ys: FloatArray, ts: LongArray): Pair<List<String>, String?> {
        val shown = ArrayList<String>()
        var typed: String? = null
        val liveGuess = GlideLiveGuess()
        val host = object : GlideInput.Host {
            override val shift = ShiftState.OFF
            override fun glideKeyboard(): GlideKeyboard = kb
            override fun onGlideStarted(pointerId: Int) = Unit
            override fun onGlideReverted(pointerId: Int, x: Float, y: Float, retarget: Boolean) = Unit
            override fun glideTrail(offset: FloatArray): GlideTrail? = null
            override fun invalidateTrail() = Unit
        }
        val input = GlideInput(host)
        input.listener = object : GlideInput.Listener {
            override fun onGlideStart() = liveGuess.reset()
            override fun onGlideUpdate(stroke: GlideStroke) {
                val candidates = decoder.decode(kb, stroke.xs, stroke.ys, stroke.size, max = 12, margin = GlideRules.LIVE_DECODE_MARGIN)
                val guess = liveGuess.next(candidates) ?: return
                if (shown.lastOrNull() != guess) shown.add(guess)
            }
            override fun onGlideEnd(stroke: GlideStroke): Boolean {
                typed = decoder.decodeWithAlternatives(stroke.keyboard, stroke.xs, stroke.ys, stroke.size).firstOrNull()?.word
                return true
            }
            override fun onGlideCancel() = Unit
        }
        input.enabled = true
        input.down(0, xs[0], ys[0], ts[0], letterKey = true)
        for (i in 1 until xs.size) {
            if (input.startMove(0, blocked = false)) {
                input.sample(xs[i], ys[i], ts[i])
                input.finishMove(ts[i])
            }
        }
        input.up(0, xs.last(), ys.last(), ts.last() + 16)
        return shown to typed
    }

    /**
     * rec_glide: Gboard shows "he hey hell hello" and "we WI would woot work working world" while
     * hello and world are drawn; round 4 showed "hajj", "he'll", "wiki", "weepy", "wept" and "whorl",
     * words half the path happens to fit. Every word shown is a common one now, at the pace the
     * capture sends its events (Gboard's ~34 ms, Frog's ~45 ms before unbuffered touch, slower), and
     * the last one before the lift is the word the lift types.
     */
    @Test fun recGlideShowsCommonWordsEndingOnTheWord() {
        val rare = junk
        val wrong = ArrayList<String>()
        for (word in listOf("hello", "world")) {
            for (eventMs in longArrayOf(17, 34, 45, 60)) {
                val (shown, typed) = recLive(word, eventMs)
                println("rec_glide live $word @${eventMs}ms: $shown -> $typed")
                assertEquals(word, typed)
                val ok = shown.none { it in rare } && shown.all { index.prior[index.idOf(it)] >= GlideRules.COMMON_PRIOR } && shown.lastOrNull() == word
                if (!ok) wrong.add("$word @$eventMs: $shown")
            }
            // Whatever prefix an update happens to land on.
            val path = GlideTestKit.recGlidePath(word)
            for (n in 2..path.size) {
                val guess = GlideRules.liveGuess(live(path.xs, path.ys, n)) ?: continue
                if (guess in rare || index.prior[index.idOf(guess)] < GlideRules.COMMON_PRIOR) wrong.add("$word prefix $n: $guess")
            }
        }
        assertTrue("$wrong", wrong.isEmpty())
    }

    /** A finger glide for [word] ([GlideTestKit.trace], some aiming error) at 6 key widths a second. */
    private fun fingerGlide(word: String, seed: Long, aim: Float = 0.15f): GlideTestKit.Trace {
        val t = GlideTestKit.trace(kb, word.lowercase(), aimSigma = aim, cornerSigma = 0.1f, seed = seed)
        return GlideTestKit.Trace(t.xs, t.ys, LongArray(t.size) { t.ts[0] + (t.ts[it] - t.ts[0]) / 2 })
    }

    /**
     * Words outside the ~1800 common ones: once the whole path is drawn the strip shows the word the lift
     * types, as Gboard's does (round 5's first cut showed "glove" for glide and nothing for penguin: a
     * common word, or none, whenever the path fitted a rare word less than nearly perfectly).
     */
    @Test fun aRareWordGlidedToTheEndIsTheLastLiveWord() {
        // The live decode runs every 50 ms or so: a lift soon after the last update can leave the word
        // before it on the strip until the lift types the word. Most glides end on it.
        val wrong = ArrayList<String>()
        var named = 0
        for (word in listOf("glide", "penguin", "buffers", "genial", "mealtime", "threats", "tiles")) {
            for (seed in 1L..3L) {
                val t = fingerGlide(word, seed)
                val (shown, typed) = glideLive(decoder, t.xs, t.ys, t.ts)
                println("live $word #$seed: $shown -> $typed")
                if (typed != word) continue
                named++
                if (shown.lastOrNull() != word) wrong.add("$word #$seed: $shown")
            }
        }
        assertTrue("$wrong", wrong.size <= named / 5)
        for (word in listOf("glide", "penguin", "threats")) {
            val t = fingerGlide(word, 1)
            assertEquals(word, glideLive(decoder, t.xs, t.ys, t.ts).first.last())
        }

        // And across the dictionary's rarer words: the live word ends on the typed one for most of them,
        // where the first cut managed about one in ten.
        val rnd = java.util.Random(11)
        val rare = (0 until index.wordCount).filter {
            val w = index.word(it)
            !index.common[it] && index.prior[it] > -11f && w.length >= 4 && w.all { c -> c.isLowerCase() }
        }.shuffled(rnd).take(300)
        var typedRight = 0
        var endsOnIt = 0
        for (id in rare) {
            val word = index.word(id)
            val t = fingerGlide(word, id.toLong())
            val (shown, typed) = glideLive(decoder, t.xs, t.ys, t.ts)
            if (typed != word) continue
            typedRight++
            if (shown.lastOrNull() == word) endsOnIt++
        }
        println("rare words: the live word ends on the typed one in $endsOnIt of $typedRight")
        assertTrue("$endsOnIt of $typedRight", endsOnIt >= typedRight * 0.75)
    }

    /** The person's own words and a second language's common ones are common: the strip shows them live. */
    @Test fun learnedAndSecondLanguageWordsShowLive() {
        val chars = kb.chars.concatToString()
        val learned = GlideIndex.build(chars, listOf(LearnedLexicon(listOf("zorbly" to 3, "quokkas" to 3), minCount = 3)), commonFrom = Float.NEGATIVE_INFINITY)
        assertTrue(learned.common.all { it })
        // Typed three times: ranked like a word around #2000, below COMMON_PRIOR, common all the same.
        assertTrue(learned.prior.all { it < GlideRules.COMMON_PRIOR })
        val withLearned = GestureDecoder(listOf(index, learned))
        for (word in listOf("zorbly", "quokkas")) {
            val t = fingerGlide(word, 5, aim = 0.1f)
            val (shown, typed) = glideLive(withLearned, t.xs, t.ys, t.ts)
            println("learned $word: $shown -> $typed")
            assertEquals(word, typed)
            assertEquals(word, shown.lastOrNull())
        }

        val f = listOf("src/main/assets/dict/de.dict", "app/src/main/assets/dict/de.dict").map(::File).first { it.exists() }
        val german = CoreWords.withCoreWords("de", f.inputStream().use(Lexicon::read).glideLexicon())!!
        val both = GlideIndex.build(chars, listOf(GlideTestKit.shippedEnglish(), german))
        val bilingual = GestureDecoder(both)
        // German words common in German, though the second language's penalty puts their prior below
        // COMMON_PRIOR, and not English words.
        val words = (0 until both.wordCount).filter {
            val w = both.word(it)
            both.common[it] && both.prior[it] < GlideRules.COMMON_PRIOR && index.idOf(w) < 0 && w.length >= 5 && w.all { c -> c in 'a'..'z' }
        }.sortedByDescending { both.prior[it] }.take(20).map { both.word(it) }
        assertTrue(words.size >= 10)
        var typedRight = 0
        var endsOnIt = 0
        for (word in words) {
            val t = fingerGlide(word, 7, aim = 0.1f)
            val (shown, typed) = glideLive(bilingual, t.xs, t.ys, t.ts)
            println("german $word: $shown -> $typed")
            if (typed != word) continue
            typedRight++
            if (shown.lastOrNull() == word) endsOnIt++
        }
        println("german: the live word ends on the typed one in $endsOnIt of $typedRight")
        assertTrue("$endsOnIt of $typedRight", typedRight >= 10 && endsOnIt >= typedRight * 0.8)
    }
}
