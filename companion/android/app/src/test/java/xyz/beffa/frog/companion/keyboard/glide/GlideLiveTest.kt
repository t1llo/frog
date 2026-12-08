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
 * does and shown through [GlideRules.liveGuess]. Gboard (rec_glide) has its first live word up about
 * 80 ms after the stroke starts, within a frame of its trail.
 */
class GlideLiveTest {
    private val kb = GlideTestKit.captureKeyboard()
    private val index = GlideIndex.build(kb.chars.concatToString(), listOf(GlideTestKit.shippedEnglish()))
    private val decoder = GestureDecoder(index)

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
                val candidates = decoder.decode(stroke.keyboard, stroke.xs, stroke.ys, stroke.size, max = 6)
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

    @Test fun theFirstLiveWordComesWithinEightyMillisecondsOfTheGlide() {
        for (path in GlideTestKit.evalPaths().filter { it.word in setOf("world", "hello") && it.set != "holdout" }) {
            val r = replay(path)
            assertTrue("${path.set} ${path.word} never glided", r.startedAt >= 0)
            // The first update is the moment the touch is recognised as a glide.
            assertEquals(r.startedAt, r.updates.first())
            val first = r.guesses.firstOrNull()
            assertNotNull("${path.set} ${path.word}: no live word", first)
            assertTrue("${path.set} ${path.word}: first live word at +${first!!.first - r.startedAt} ms", first.first - r.startedAt <= 80)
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
            // Every prefix of the path, not only those the 50 ms updates happen to hit.
            for (n in 3..path.size) {
                val guess = GlideRules.liveGuess(decoder.decode(kb, path.xs, path.ys, n, max = 6))
                assertTrue("${path.set} prefix $n: $guess", guess != "Weldon")
            }
        }
    }
}
