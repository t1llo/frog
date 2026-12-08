package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.keyboard.GlideInput
import xyz.beffa.frog.companion.keyboard.GlideStroke
import xyz.beffa.frog.companion.keyboard.GlideTrail
import xyz.beffa.frog.companion.keyboard.ShiftState
import kotlin.math.hypot

/**
 * The live word during a glide, end to end on the JVM: the emulator eval's paths replayed through
 * [GlideInput] at a 60 Hz touch rate, each live update decoded at once the way GlideEngine's worker
 * does and shown through [GlideRules.liveGuess]. Gboard (rec_glide) has a first live word up within a
 * frame of its trail, a junk one ("https" for h-e), and its first real one ("he", "we") about 100 ms
 * into the trail. Frog shows no junk ([GlideRules.LIVE_MIN_FIT]), so its first word comes once the
 * path resembles one: within 100 ms on the clean paths, 150 on the noisy hello that starts hesitantly.
 */
class GlideLiveTest {
    private val kb = GlideTestKit.captureKeyboard()
    private val index = GlideIndex.build(kb.chars.concatToString(), listOf(GlideTestKit.shippedEnglish()))
    private val decoder = GestureDecoder(index)

    /** The decode GlideEngine runs on its worker for a live update. */
    private fun live(xs: FloatArray, ys: FloatArray, n: Int) =
        decoder.decode(kb, xs, ys, n, max = 12, margin = GlideRules.LIVE_RARE_MARGIN)

    private class Replay(val startedAt: Long, val guesses: List<Pair<Long, String>>, val updates: List<Long>)

    /** Replays [path] at 60 Hz over [strokeMs], the finger moving at an even pace along it. */
    private fun replay(path: GlideTestKit.EvalPath, strokeMs: Long = 700): Replay {
        var now = 0L
        var startedAt = -1L
        val guesses = ArrayList<Pair<Long, String>>()
        val updates = ArrayList<Long>()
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
            }

            override fun onGlideUpdate(stroke: GlideStroke) {
                updates.add(now)
                val candidates = live(stroke.xs, stroke.ys, stroke.size)
                GlideRules.liveGuess(candidates)?.let { guesses.add(now to it) }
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

    private fun worldPaths() = GlideTestKit.evalPaths().filter { it.word == "world" && it.set != "holdout" }

    @Test fun theFirstLiveWordComesAsSoonAsGboardsFirstRealOne() {
        for (path in GlideTestKit.evalPaths().filter { it.word in setOf("world", "hello") && it.set != "holdout" }) {
            val r = replay(path)
            assertTrue("${path.set} ${path.word} never glided", r.startedAt >= 0)
            // The first update is the moment the touch is recognised as a glide.
            assertEquals(r.startedAt, r.updates.first())
            val first = r.guesses.firstOrNull()
            assertNotNull("${path.set} ${path.word}: no live word", first)
            println("first live word ${path.set} ${path.word}: ${first!!.second} at +${first.first - r.startedAt} ms")
            assertTrue("${path.set} ${path.word}: first live word at +${first.first - r.startedAt} ms", first.first - r.startedAt <= 150)
            // Then at most every 50 ms.
            for (i in 1 until r.updates.size) assertTrue(r.updates[i] - r.updates[i - 1] >= 50)
        }
    }

    @Test fun noRareNameShowsUpWhileGlidingWorld() {
        for (path in worldPaths()) {
            val r = replay(path)
            val shown = r.guesses.map { it.second }
            println("live ${path.set} world: $shown")
            assertTrue("${path.set}: $shown", shown.none { it == "Weldon" || it == "Wei" || it == "WWII" || it == "Wii" })
            // Every prefix of the path, not only those the updates happen to hit.
            for (n in 3..path.size) {
                val guess = GlideRules.liveGuess(live(path.xs, path.ys, n))
                assertTrue("${path.set} prefix $n: $guess", guess != "Weldon")
            }
        }
    }

    /**
     * The words the strip shows while the rec_glide stroke for [word] is drawn ([GlideTestKit.recGlidePath],
     * one `input motionevent` every [eventMs]): each live update decoded at once and shown unless
     * [GlideRules.liveGuess] keeps the last word, then the word the lift types.
     */
    private fun recLive(word: String, eventMs: Long): Pair<List<String>, String?> {
        val path = GlideTestKit.recGlidePath(word)
        val shown = ArrayList<String>()
        var typed: String? = null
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
            override fun onGlideStart() = Unit
            override fun onGlideUpdate(stroke: GlideStroke) {
                val guess = GlideRules.liveGuess(live(stroke.xs, stroke.ys, stroke.size)) ?: return
                if (shown.lastOrNull() != guess) shown.add(guess)
            }
            override fun onGlideEnd(stroke: GlideStroke): Boolean {
                typed = decoder.decodeWithAlternatives(stroke.keyboard, stroke.xs, stroke.ys, stroke.size).firstOrNull()?.word
                return true
            }
            override fun onGlideCancel() = Unit
        }
        input.enabled = true
        var t = 5_000L
        input.down(0, path.xs[0], path.ys[0], t, letterKey = true)
        for (i in 1 until path.size) {
            t += eventMs
            if (input.startMove(0, blocked = false)) {
                input.sample(path.xs[i], path.ys[i], t)
                input.finishMove(t)
            }
        }
        input.up(0, path.xs.last(), path.ys.last(), t + eventMs)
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
        val rare = setOf("hajj", "weepy", "whorl", "wort", "wiki", "wept", "he'll", "Wei", "WWII", "Wii", "Weldon")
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
}
