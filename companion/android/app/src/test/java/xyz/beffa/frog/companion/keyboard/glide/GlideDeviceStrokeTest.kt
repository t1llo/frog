package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.keyboard.GlideInput
import xyz.beffa.frog.companion.keyboard.GlideStroke
import xyz.beffa.frog.companion.keyboard.GlideTrail
import xyz.beffa.frog.companion.keyboard.Lexicon
import xyz.beffa.frog.companion.keyboard.ShiftState
import java.io.File
import java.util.Locale

/**
 * Glides as the device records them, decoded on the JVM: the emulator eval's paths fed through
 * [GlideInput] the way `input motionevent` delivers them (one sample per event, ~35 ms apart, a
 * repeated letter held in place), and strokes logged on a device ([GlideStrokeLog], resource
 * `glide/device_strokes.txt`) decoded on the very keyboard they were drawn on.
 */
class GlideDeviceStrokeTest {
    private val kb = GlideTestKit.captureKeyboard()
    private val index = GlideIndex.build(kb.chars.concatToString(), listOf(GlideTestKit.shippedEnglish()))
    private val decoder = GestureDecoder(index)

    private class Host(private val keyboard: GlideKeyboard) : GlideInput.Host {
        override val shift = ShiftState.OFF
        override fun glideKeyboard(): GlideKeyboard = keyboard
        override fun onGlideStarted(pointerId: Int) = Unit
        override fun onGlideReverted(pointerId: Int, x: Float, y: Float, retarget: Boolean) = Unit
        override fun glideTrail(offset: FloatArray): GlideTrail? = null
        override fun invalidateTrail() = Unit
    }

    /** The stroke [GlideInput] hands over at the lift for the eval's events [xs], [ys], one per [eventMs]. */
    private fun strokeOf(keyboard: GlideKeyboard, xs: FloatArray, ys: FloatArray, eventMs: Long = 35): GlideStroke {
        var ended: GlideStroke? = null
        val input = GlideInput(Host(keyboard))
        input.listener = object : GlideInput.Listener {
            override fun onGlideStart() = Unit
            override fun onGlideUpdate(stroke: GlideStroke) = Unit
            override fun onGlideEnd(stroke: GlideStroke): Boolean {
                ended = stroke
                return true
            }
            override fun onGlideCancel() = Unit
        }
        input.enabled = true
        var t = 10_000L
        input.down(0, xs[0], ys[0], t, letterKey = true)
        for (i in 1 until xs.size) {
            t += eventMs
            if (input.startMove(0, blocked = false)) {
                input.sample(xs[i], ys[i], t)
                input.finishMove(t)
            }
        }
        // `input motionevent UP` lifts where the last move was.
        input.up(0, xs.last(), ys.last(), t + eventMs)
        return ended ?: throw AssertionError("no glide for ${xs.size} events")
    }

    private fun words(stroke: GlideStroke) = decoder.decodeWithAlternatives(stroke.keyboard, stroke.xs, stroke.ys, stroke.size)

    @Test fun theEvalsCleanPathsDecodeThroughGlideInput() {
        // Every event the eval sends, unthinned: GlideInput does the thinning, as on the device.
        val paths = GlideTestKit.evalPaths(minStep = 0f).filter { it.set == "clean" }
        assertEquals(30, paths.size)
        val misses = ArrayList<String>()
        for (p in paths) {
            // Up to the emulator's pace: each `input motionevent` is a process of its own, 100 ms or more
            // apart, so a repeated letter is held for a second.
            for (eventMs in longArrayOf(20, 35, 60, 150, 300)) {
                val got = words(strokeOf(kb, p.xs, p.ys, eventMs)).map { it.word }
                if (got.firstOrNull()?.lowercase(Locale.ROOT) != p.word) misses.add("${p.word}@${eventMs}ms→${got.take(3)}")
            }
        }
        assertTrue("misses: $misses", misses.isEmpty())
    }

    /**
     * q_r03 glide[12]: the eval's clean 'meeting' (m, e held for six events, t, i, n, g) came out as
     * 'mewing' on the emulator (it passed in round 2). The decoder's scoring and the words' priors are
     * the same in both rounds, and on this keyboard it is 'meeting' by five nats, whatever the event
     * rate; no shift of the whole path up to 40 px loses it. 'mewing' first wins with the path some
     * 60 px (0.55 key) left of and 50 px or more above the keys it was aimed at, the held 'e' then
     * sitting between w and e. Event timing does not matter (theEvalsCleanPathsDecodeThroughGlideInput
     * runs it up to 300 ms per event) and no context bonus (2 nats at most) closes 5 nats, so what the
     * device decoded differs in its keys, its points, its languages or its learned words. OPEN: not
     * reproduced yet; the debug build's stroke log of the device miss, with all of those, goes into
     * glide/device_strokes.txt, where deviceStrokesDecodeToTheirWord replays it.
     */
    @Test fun meetingWinsClearlyAndMewingNeedsTheKeysMoved() {
        val p = GlideTestKit.evalPaths(minStep = 0f).first { it.set == "clean" && it.word == "meeting" }
        val got = words(strokeOf(kb, p.xs, p.ys))
        assertEquals("meeting", got[0].word)
        val mewing = got.firstOrNull { it.word == "mewing" }
        assertTrue("mewing ${mewing?.score} against ${got[0].score}", mewing == null || got[0].score - mewing.score >= 4f)
        var flips = 0
        for (dy in -40..40 step 10) {
            for (dx in -40..40 step 10) {
                val xs = FloatArray(p.size) { p.xs[it] + dx }
                val ys = FloatArray(p.size) { p.ys[it] + dy }
                if (words(strokeOf(kb, xs, ys)).first().word != "meeting") flips++
            }
        }
        assertEquals("shifts of up to 40 px that lose 'meeting'", 0, flips)
    }

    /** The two words the strip shows beside a glided word (and its emoji), as the service lays it out. */
    private fun sides(got: List<GestureDecoder.Candidate>): List<String> =
        got.drop(1).map { it.word }.filter { GlideRules.offers(it, got[0].word) }.distinct().take(2)

    /**
     * rec_glide after the lift: Gboard "works | 🌍 | worlds" and "helo | 🤗 | help"; round 4 offered
     * "wield | 🌍 | world's" (a rare word tracing nearly the same keys, and an apostrophe form of
     * "worlds") and "help | 🤗 | halo". The capture's own strokes, at its event pace, with and without
     * the context bonus "hello" gives "world" (which once pushed every other word out of reach).
     */
    @Test fun recGlideOffersCommonAlternatives() {
        val afterHello = GlideRules.contextOf(listOf("there", "world", "and", "everyone"))
        for (context in listOf(null, afterHello)) {
            for (eventMs in longArrayOf(34, 45)) {
                val world = GlideTestKit.recGlidePath("world")
                val glided = strokeOf(kb, world.xs, world.ys, eventMs)
                val w = decoder.decodeWithAlternatives(kb, glided.xs, glided.ys, glided.size, context)
                assertEquals("world", w[0].word)
                assertEquals("${w.map { it.word }}", setOf("works", "worlds"), sides(w).toSet())
                val hello = GlideTestKit.recGlidePath("hello")
                val stroke = strokeOf(kb, hello.xs, hello.ys, eventMs)
                val h = decoder.decodeWithAlternatives(kb, stroke.xs, stroke.ys, stroke.size, context)
                assertEquals("hello", h[0].word)
                val offered = sides(h)
                assertEquals("${h.map { it.word }}", 2, offered.size)
                assertTrue("${h.map { it.word }}", "help" in offered)
                assertTrue("${h.map { it.word }}", offered.all { index.prior[index.idOf(it)] >= GlideRules.COMMON_PRIOR })
            }
        }
    }

    @Test fun aLoggedStrokeReadsBackAsLogged() {
        val p = GlideTestKit.evalPaths().first { it.set == "clean" && it.word == "hello" }
        val line = "12-08 10:00:00.000 D/FrogGlideStroke( 123): " + GlideStrokeLog.format(
            kb, p.xs, p.ys, p.size, listOf("hello", "help", "hey"),
            languages = listOf("en", "de"), predictions = listOf("you", "there"), learned = listOf("Frog" to 4, "a b" to 3),
        )
        val e = GlideStrokeLog.parse(line)!!
        assertEquals(listOf("en", "de"), e.languages)
        assertEquals(listOf("you", "there"), e.predictions)
        assertEquals(listOf("Frog" to 4, "a b" to 3), e.learned)
        assertEquals(kb.chars.concatToString(), e.keyboard.chars.concatToString())
        assertEquals(kb.keyWidth, e.keyboard.keyWidth, 0.05f)
        assertEquals(kb.rowHeight, e.keyboard.rowHeight, 0.05f)
        for (i in 0 until kb.size) {
            assertEquals(kb.centerX[i], e.keyboard.centerX[i], 0.05f)
            assertEquals(kb.centerY[i], e.keyboard.centerY[i], 0.05f)
        }
        assertEquals(p.size, e.size)
        for (i in 0 until p.size) {
            assertEquals(p.xs[i], e.xs[i], 0.05f)
            assertEquals(p.ys[i], e.ys[i], 0.05f)
        }
        assertEquals(listOf("hello", "help", "hey"), e.words)
        assertEquals(null, GlideStrokeLog.parse("D/FrogGlide: something else"))
        // Cut short (logcat truncates an entry at about 4 KB): refused, not read as a shorter stroke.
        assertEquals(null, GlideStrokeLog.parse(line.substring(0, line.indexOf(" words="))))
        assertEquals(null, GlideStrokeLog.parse(line.substring(0, line.indexOf(" pts=") + 40)))
    }

    @Test fun aLongStrokeIsLoggedInPiecesThatJoinBack() {
        val p = GlideTestKit.evalPaths(minStep = 0f).first { it.set == "clean" && it.word == "keyboard" }
        // A long, slow glide: the path ten times over, some 400 points.
        val xs = FloatArray(p.size * 10) { p.xs[it % p.size] }
        val ys = FloatArray(p.size * 10) { p.ys[it % p.size] }
        val line = GlideStrokeLog.format(kb, xs, ys, xs.size, listOf("keyboard"), listOf("en"))
        val pieces = GlideStrokeLog.chunks(line)
        assertTrue("${line.length} chars in ${pieces.size} pieces", pieces.size >= 2)
        assertTrue(pieces.all { it.length <= GlideStrokeLog.CHUNK + 20 })
        val logged = pieces.map { "12-08 10:00:00.000 D/FrogGlideStroke( 123): $it" }
        assertEquals(line, GlideStrokeLog.join(listOf("D/Other: noise") + logged.reversed()))
        assertEquals(null, GlideStrokeLog.join(logged.drop(1)))
        assertEquals(xs.size, GlideStrokeLog.parse(GlideStrokeLog.join(logged)!!)!!.size)
        assertEquals(listOf(line), GlideStrokeLog.chunks(line, max = line.length))
    }

    /** A shipped dictionary (`assets/dict/<lang>.dict`) as the app indexes it for glide typing. */
    private fun shipped(lang: String): GlideLexicon {
        if (lang == "en") return GlideTestKit.shippedEnglish()
        val f = listOf("src/main/assets/dict/$lang.dict", "app/src/main/assets/dict/$lang.dict").map(::File).firstOrNull { it.exists() }
            ?: error("$lang.dict not found")
        return CoreWords.withCoreWords(lang, f.inputStream().use(Lexicon::read).glideLexicon())!!
    }

    /**
     * Strokes logged on a device (`word<TAB>logged line`, resource glide/device_strokes.txt) decode to
     * their word on the keyboard they were drawn on, with what the device decoded them with: its
     * languages, its next-word predictions (the context bonus) and its learned words.
     */
    @Test fun deviceStrokesDecodeToTheirWord() {
        val stream = GlideDeviceStrokeTest::class.java.getResourceAsStream("/glide/device_strokes.txt") ?: error("glide/device_strokes.txt not on the test classpath")
        val rows = stream.bufferedReader().readLines().filter { it.isNotBlank() && !it.startsWith("#") }
        assertTrue(rows.isNotEmpty())
        val misses = ArrayList<String>()
        for (row in rows) {
            val (word, line) = row.split('\t', limit = 2)
            val e = GlideStrokeLog.parse(line) ?: error("not a stroke: $line")
            val keys = e.keyboard.chars.concatToString()
            val indexes = listOfNotNull(
                GlideIndex.build(keys, e.languages.ifEmpty { listOf("en") }.map(::shipped)),
                // The learned words as GlideEngine indexes them (the log holds only those it kept).
                e.learned.takeIf { it.isNotEmpty() }?.let { GlideIndex.build(keys, listOf(LearnedLexicon(it, minCount = 0))) }?.takeIf { it.wordCount > 0 },
            )
            val got = GestureDecoder(indexes).decodeWithAlternatives(e.keyboard, e.xs, e.ys, e.size, GlideRules.contextOf(e.predictions)).map { it.word }
            if (got.firstOrNull()?.lowercase(Locale.ROOT) != word) misses.add("$word→${got.take(3)} (device: ${e.words.take(3)})")
        }
        assertTrue("misses: $misses", misses.isEmpty())
    }
}
