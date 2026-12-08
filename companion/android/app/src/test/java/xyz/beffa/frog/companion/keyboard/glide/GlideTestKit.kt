package xyz.beffa.frog.companion.keyboard.glide

import xyz.beffa.frog.companion.keyboard.FieldKind
import xyz.beffa.frog.companion.keyboard.KeyBox
import xyz.beffa.frog.companion.keyboard.KeyLayout
import xyz.beffa.frog.companion.keyboard.KeyType
import xyz.beffa.frog.companion.keyboard.KeyboardGeometry
import xyz.beffa.frog.companion.keyboard.KeyboardMetrics
import xyz.beffa.frog.companion.keyboard.Layouts
import xyz.beffa.frog.companion.keyboard.Lexicon
import java.io.File
import java.util.Random
import kotlin.math.hypot
import kotlin.math.max

/** Keyboards, lexicons and synthetic glide traces for the glide tests. */
object GlideTestKit {
    /** A 1080 px wide phone at 480 dpi (360 dp), Normal height, as KeyboardView lays it out. */
    fun keyboard(layout: KeyLayout = KeyLayout.QWERTY, widthPx: Float = 1080f, density: Float = 3f, numberRow: Boolean = false): GlideKeyboard {
        val widthScale = 360f / 411f
        val rowHeight = density * 58.9f * widthScale
        val side = density * 2f * widthScale
        val l = Layouts.letters(FieldKind.TEXT, numberRow, layout)
        val unit = (widthPx - side * 2f) / l.units
        val b = GlideKeyboard.Builder()
        l.rows.forEachIndexed { r, row ->
            var x = side + l.indent[r] * unit
            val cy = r * rowHeight + rowHeight / 2f
            for (key in row) {
                val w = key.width * unit
                if (key.type == KeyType.CHAR && key.text.length == 1 && key.text[0].isLetter()) b.add(key.text[0], x + w / 2f, cy)
                x += w
            }
        }
        return b.build(unit, rowHeight)!!
    }

    /** The shipped English dictionary (`assets/dict/en.dict`). */
    fun englishLexicon(): Lexicon {
        val candidates = listOf("src/main/assets/dict/en.dict", "app/src/main/assets/dict/en.dict")
        val f = candidates.map(::File).firstOrNull { it.exists() } ?: error("en.dict not found from ${File(".").absolutePath}")
        return f.inputStream().use(Lexicon::read)
    }

    /**
     * English exactly as the app indexes it: en.dict read through [Lexicon.glideLexicon] (what
     * SuggestionEngine.glideWords hands glide typing), plus [CoreWords].
     */
    fun shippedEnglish(): GlideLexicon = CoreWords.withCoreWords("en", englishLexicon().glideLexicon())!!

    /** The words of [shippedEnglish], most common first (a word listed twice keeps its best frequency). */
    fun shippedEnglishWords(): List<String> {
        val best = LinkedHashMap<String, Int>()
        shippedEnglish().forEachWord { w, f -> if (f > (best[w] ?: -1)) best[w] = f }
        return best.entries.sortedByDescending { it.value }.map { it.key }
    }

    /**
     * A 100k-word English-like lexicon: [base] first (common), then rare near-misses of those words
     * (one key swapped for a neighbour, a letter dropped or doubled, common suffixes) and finally
     * pseudo-words, so decoding faces the crowd of similar shapes a real large dictionary has.
     */
    fun bigLexicon(base: List<String>, size: Int = 100_000, seed: Long = 7): List<String> {
        val rnd = Random(seed)
        val out = LinkedHashSet<String>(size * 2)
        out.addAll(base)
        val neighbours = neighbourMap()
        val suffixes = listOf("s", "ed", "ing", "er", "ly", "ness", "able", "ment", "ers", "est")
        val prefixes = listOf("un", "re", "in", "dis", "over", "pre", "mis", "out")
        var guard = 0
        while (out.size < size && guard++ < size * 20) {
            val w = base[rnd.nextInt(base.size)].lowercase()
            if (w.length < 2 || !w.all { it in 'a'..'z' }) continue
            val variant = when (rnd.nextInt(6)) {
                0 -> w + suffixes[rnd.nextInt(suffixes.size)]
                1 -> prefixes[rnd.nextInt(prefixes.size)] + w
                2 -> {
                    val i = rnd.nextInt(w.length)
                    val n = neighbours[w[i]].orEmpty()
                    if (n.isEmpty()) continue
                    w.substring(0, i) + n[rnd.nextInt(n.length)] + w.substring(i + 1)
                }
                3 -> if (w.length > 3) {
                    val i = 1 + rnd.nextInt(w.length - 2)
                    w.removeRange(i, i + 1)
                } else continue
                4 -> {
                    val i = rnd.nextInt(w.length)
                    w.substring(0, i + 1) + ('a' + rnd.nextInt(26)) + w.substring(i + 1)
                }
                else -> pseudoWord(rnd)
            }
            out.add(variant)
        }
        while (out.size < size) out.add(pseudoWord(rnd))
        return out.toList()
    }

    private fun pseudoWord(rnd: Random): String {
        val consonants = "bcdfghjklmnprstvwyz"
        val vowels = "aeiou"
        val len = 3 + rnd.nextInt(8)
        return buildString {
            var vowel = rnd.nextBoolean()
            repeat(len) {
                append(if (vowel) vowels[rnd.nextInt(vowels.length)] else consonants[rnd.nextInt(consonants.length)])
                vowel = if (rnd.nextInt(4) == 0) vowel else !vowel
            }
        }
    }

    private fun neighbourMap(): Map<Char, String> {
        val kb = keyboard()
        val out = HashMap<Char, String>()
        for (i in 0 until kb.size) {
            out[kb.chars[i]] = buildString {
                for (j in 0 until kb.size) {
                    if (i == j) continue
                    val d = hypot((kb.centerX[i] - kb.centerX[j]) / kb.keyWidth, (kb.centerY[i] - kb.centerY[j]) / kb.rowHeight)
                    if (d < 1.2f) append(kb.chars[j])
                }
            }
        }
        return out
    }

    class Trace(val xs: FloatArray, val ys: FloatArray, val ts: LongArray) {
        val size get() = xs.size
    }

    /**
     * A finger glide for [word] over [kb]: through the centres of its keys (repeats merged), each
     * aimed with a gaussian error of [aimSigma] key widths, inner corners cut by |N(0, [cornerSigma])|
     * key widths towards the chord, smoothed (Catmull-Rom), sampled every ~2 mm at 3 key widths per
     * second plus [jitterPx] of sensor noise. The lift lands N(0, [overshoot]) key widths before or
     * past the last key, along the way the finger was going.
     */
    fun trace(
        kb: GlideKeyboard,
        word: String,
        aimSigma: Float = 0f,
        cornerSigma: Float = 0f,
        jitterPx: Float = 0f,
        seed: Long = 1,
        overshoot: Float = aimSigma,
    ): Trace {
        val rnd = Random(seed)
        val keyId = HashMap<Char, Int>()
        kb.chars.forEachIndexed { i, c -> keyId[c] = i }
        val seq = IntArray(64)
        val n = GlideIndex.encode(word, keyId, seq)
        require(n >= 2) { "$word has fewer than two keys" }
        val wx = FloatArray(n)
        val wy = FloatArray(n)
        for (j in 0 until n) {
            wx[j] = kb.centerX[seq[j]] + (rnd.nextGaussian() * aimSigma * kb.keyWidth).toFloat()
            wy[j] = kb.centerY[seq[j]] + (rnd.nextGaussian() * aimSigma * kb.keyWidth).toFloat()
        }
        if (cornerSigma > 0f) {
            val cx = wx.copyOf()
            val cy = wy.copyOf()
            for (j in 1 until n - 1) {
                val mx = (cx[j - 1] + cx[j + 1]) / 2f
                val my = (cy[j - 1] + cy[j + 1]) / 2f
                val d = hypot(mx - cx[j], my - cy[j])
                if (d < 1e-3f) continue
                val cut = minOf(kotlin.math.abs(rnd.nextGaussian().toFloat()) * cornerSigma * kb.keyWidth, d * 0.6f, kb.keyWidth * 0.6f)
                wx[j] = cx[j] + (mx - cx[j]) / d * cut
                wy[j] = cy[j] + (my - cy[j]) / d * cut
            }
        }
        if (overshoot > 0f) {
            val dx = wx[n - 1] - wx[n - 2]
            val dy = wy[n - 1] - wy[n - 2]
            val d = hypot(dx, dy)
            if (d > 1e-3f) {
                val o = (rnd.nextGaussian() * overshoot * kb.keyWidth).toFloat().coerceIn(-d * 0.5f, kb.keyWidth)
                wx[n - 1] += dx / d * o
                wy[n - 1] += dy / d * o
            }
        }
        val xs = ArrayList<Float>()
        val ys = ArrayList<Float>()
        val step = max(2f, kb.keyWidth / 18f)
        for (j in 0 until n - 1) {
            val p0x = wx[maxOf(j - 1, 0)]; val p0y = wy[maxOf(j - 1, 0)]
            val p1x = wx[j]; val p1y = wy[j]
            val p2x = wx[j + 1]; val p2y = wy[j + 1]
            val p3x = wx[minOf(j + 2, n - 1)]; val p3y = wy[minOf(j + 2, n - 1)]
            val segs = max(1, (hypot(p2x - p1x, p2y - p1y) / step).toInt())
            for (s in 0 until segs) {
                val t = s.toFloat() / segs
                xs.add(catmull(p0x, p1x, p2x, p3x, t))
                ys.add(catmull(p0y, p1y, p2y, p3y, t))
            }
        }
        xs.add(wx[n - 1])
        ys.add(wy[n - 1])
        val outX = FloatArray(xs.size)
        val outY = FloatArray(xs.size)
        val ts = LongArray(xs.size)
        val pxPerMs = 3f * kb.keyWidth / 1000f
        var t = 1_000L
        for (i in xs.indices) {
            outX[i] = xs[i] + (rnd.nextGaussian() * jitterPx).toFloat()
            outY[i] = ys[i] + (rnd.nextGaussian() * jitterPx).toFloat()
            if (i > 0) t += max(1L, (hypot(xs[i] - xs[i - 1], ys[i] - ys[i - 1]) / pxPerMs).toLong())
            ts[i] = t
        }
        return Trace(outX, outY, ts)
    }

    private fun catmull(p0: Float, p1: Float, p2: Float, p3: Float, t: Float): Float {
        val t2 = t * t
        val t3 = t2 * t
        return 0.5f * ((2f * p1) + (-p0 + p2) * t + (2f * p0 - 5f * p1 + 4f * p2 - p3) * t2 + (-p0 + 3f * p1 - 3f * p2 + p3) * t3)
    }

    fun decode(decoder: GestureDecoder, kb: GlideKeyboard, trace: Trace, context: GestureDecoder.Context? = null): List<String> =
        decoder.decode(kb, trace.xs, trace.ys, trace.size, context).map { it.word }

    /** Top of the key area on the 1080 x 2412 px capture phone: keyboard top 1515 plus the 156 px strip. */
    const val CAPTURE_KEYS_TOP = 1515f + 156f

    /**
     * The letter keys exactly as KeyboardView hands them to glide typing on the capture phone (1080 px
     * wide, 360 dp at 480 dpi, Normal height, no number row): [KeyboardGeometry]'s key faces, the
     * pitch between neighbouring face centres and between rows.
     */
    fun captureKeyboard(): GlideKeyboard {
        val layout = Layouts.letters(FieldKind.TEXT, numberRow = false)
        val grid = KeyboardGeometry.layout(layout, 1080, KeyboardMetrics(density = 3f, widthDp = 360f, heightDp = 804f))
        val b = GlideKeyboard.Builder()
        var pitch = 0f
        var rowPitch = 0f
        var firstRowY = Float.NaN
        layout.rows.forEachIndexed { r, row ->
            var prev: KeyBox? = null
            row.forEachIndexed { i, key ->
                val box = grid.rows[r][i]
                if (key.type != KeyType.CHAR || key.text.length != 1 || !key.text[0].isLetter()) {
                    prev = null
                    return@forEachIndexed
                }
                b.add(key.text[0], box.face.centerX, box.face.centerY)
                val p = prev
                if (p != null && pitch == 0f) pitch = box.face.centerX - p.face.centerX
                if (firstRowY.isNaN()) firstRowY = box.face.centerY
                else if (rowPitch == 0f && box.face.centerY > firstRowY + 1f) rowPitch = box.face.centerY - firstRowY
                prev = box
            }
        }
        return b.build(pitch, rowPitch)!!
    }

    /**
     * The glide the capture script draws for [word] on the rec_glide recording (capture.py glide_path):
     * `input motionevent` events in key-area pixels of [captureKeyboard], six per key-to-key segment on
     * the straight line between the capture phone's key centres (whole pixels), then the last key; a
     * letter repeated ("hello") is held for six events.
     */
    fun recGlidePath(word: String): EvalPath {
        val rows = listOf("qwertyuiop" to (58 to 1726), "asdfghjkl" to (112 to 1877), "zxcvbnm" to (218 to 2033))
        val centres = word.map { c ->
            val (letters, at) = rows.first { c in it.first }
            (at.first + letters.indexOf(c) * 107) to at.second
        }
        val xs = ArrayList<Float>()
        val ys = ArrayList<Float>()
        for (i in 0 until centres.size - 1) {
            val (x0, y0) = centres[i]
            val (x1, y1) = centres[i + 1]
            for (k in 0 until 6) {
                xs.add((x0 + (x1 - x0) * k / 6.0).toInt().toFloat())
                ys.add((y0 + (y1 - y0) * k / 6.0).toInt() - CAPTURE_KEYS_TOP)
            }
        }
        xs.add(centres.last().first.toFloat())
        ys.add(centres.last().second - CAPTURE_KEYS_TOP)
        return EvalPath("rec_glide", word, 0, xs.toFloatArray(), ys.toFloatArray())
    }

    /** One path of `glide/eval_paths.tsv` (see tools/gen_glide_fixture.py), in [captureKeyboard] pixels. */
    class EvalPath(val set: String, val word: String, val seed: Int, val xs: FloatArray, val ys: FloatArray) {
        val size get() = xs.size
    }

    /**
     * The eval paths keyboard_quality.py glides on the emulator, as GlideInput would record them: moved
     * into key-area pixels and thinned to samples at least [minStep] apart (a twelfth of a key, as
     * GlideInput does), the lift always kept.
     */
    fun evalPaths(minStep: Float = captureKeyboard().keyWidth / 12f): List<EvalPath> {
        val stream = GlideTestKit::class.java.getResourceAsStream("/glide/eval_paths.tsv") ?: error("glide/eval_paths.tsv not on the test classpath")
        return stream.bufferedReader().useLines { parseEvalPaths(it, minStep) }
    }

    /** Eval paths in the format of `glide/eval_paths.tsv`, from any source. */
    fun parseEvalPaths(lines: Sequence<String>, minStep: Float = captureKeyboard().keyWidth / 12f): List<EvalPath> =
        lines.filter { it.isNotBlank() && !it.startsWith("#") }.map { line ->
            val (set, word, seed, points) = line.split('\t')
            val xs = ArrayList<Float>()
            val ys = ArrayList<Float>()
            val pts = points.split(' ')
            pts.forEachIndexed { i, p ->
                val (x, y) = p.split(',').map { it.toFloat() }
                val ky = y - CAPTURE_KEYS_TOP
                val last = i == pts.lastIndex
                if (xs.isEmpty() || last || hypot(x - xs.last(), ky - ys.last()) >= minStep) {
                    xs.add(x)
                    ys.add(ky)
                }
            }
            EvalPath(set, word, seed.toInt(), xs.toFloatArray(), ys.toFloatArray())
        }.toList()
}
