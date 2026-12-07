package xyz.beffa.frog.companion.keyboard.glide

import kotlin.math.ln
import kotlin.math.max
import kotlin.math.sqrt

/**
 * Turns a glide trace into words, in the manner of SHARK2 (Kristensson & Zhai, "SHARK2: a large
 * vocabulary shorthand writing system for pen-based computers", UIST 2004):
 *
 * 1. The trace is resampled to [SAMPLES] points spaced evenly along its length, in key widths.
 * 2. Only words whose first key lies near where the trace started and whose last key lies near where
 *    it ended are looked at ([GlideIndex] buckets them that way), then only those whose path through
 *    the key centres is about as long as the trace, then only those whose every key the trace passes
 *    close to, in order.
 * 3. Each survivor's ideal path (key centre to key centre) is resampled the same way and compared
 *    point by point twice: as it lies on the keyboard (location channel, ends weighted most) and
 *    centred and scaled to the same size (shape channel, forgiving where on the keys you drew).
 * 4. Both distances, how far the trace started and ended from the word's first and last keys, and
 *    how its length compares with the ideal path's become Gaussian log-likelihoods, added to the
 *    word's frequency prior, a penalty for inner keys the trace only came near, and a bonus from the
 *    previous word ([Context]).
 *
 * The weights ([Params]) were tuned on synthetic traces of the most common English words with aiming
 * error, cut corners and over- and undershoot (see GestureDecoderTest). Decoding allocates nothing
 * but its result; use one instance per thread, it keeps scratch buffers.
 */
class GestureDecoder(private val indexes: List<GlideIndex>, private val p: Params = Params()) {
    constructor(index: GlideIndex) : this(listOf(index))

    /**
     * Weights of the score, in natural-log units: sigmas are in key widths (shape: fraction of the
     * trace's size), the prior weight scales how much a word's frequency counts.
     */
    data class Params(
        val startSigma: Float = 0.3f,
        val endSigma: Float = 0.42f,
        val locSigma: Float = 0.3f,
        val shapeSigma: Float = 0.1f,
        val lengthBias: Float = -0.06f,
        val lengthSigma: Float = 0.16f,
        val coverFree: Float = 0.45f,
        val coverWeight: Float = 2f,
        val priorWeight: Float = 0.42f,
        val endAlpha: Float = 1.8f,
    )

    data class Candidate(val word: String, val score: Float)

    /** Previous-word hook: extra log-likelihood for [word] in this context (0 when nothing is known). */
    fun interface Context {
        fun bonus(word: String): Float
    }

    private val n = SAMPLES
    private val ux = FloatArray(n)
    private val uy = FloatArray(n)
    private val unx = FloatArray(n)
    private val uny = FloatArray(n)
    private val tx = FloatArray(n)
    private val ty = FloatArray(n)
    private val tkx = FloatArray(MAX_TEMPLATE_KEYS)
    private val tky = FloatArray(MAX_TEMPLATE_KEYS)
    private val alpha = FloatArray(n)
    private val alphaSum: Float
    private val maxKeys = indexes.maxOfOrNull { it.keyCount } ?: 0
    private val keyX = FloatArray(maxKeys)
    private val keyY = FloatArray(maxKeys)
    private val keyOk = BooleanArray(maxKeys)
    private val starts = IntArray(maxKeys)
    private val ends = IntArray(maxKeys)
    private val topRef = IntArray(TOP)
    private val topScore = FloatArray(TOP)
    private var topCount = 0
    private var inputLength = 0f
    private var rowPitch = 1f

    init {
        require(indexes.size < 128) { "too many indexes" }
        var sum = 0f
        for (i in 0 until n) {
            // The first and last quarter weigh up to (1 + endAlpha) times the middle: where a glide starts
            // and stops is deliberate, the path between is where corners get cut.
            val fromEnd = minOf(i, n - 1 - i).toFloat() / (n - 1)
            alpha[i] = 1f + p.endAlpha * max(0f, 1f - fromEnd * 4f)
            sum += alpha[i]
        }
        alphaSum = sum
    }

    /**
     * Words for the trace ([xs], [ys]: [count] points in pixels on [keyboard]), best first, at most
     * [max]. Empty when the trace is too short or nothing in the lexicon fits.
     */
    fun decode(
        keyboard: GlideKeyboard,
        xs: FloatArray,
        ys: FloatArray,
        count: Int,
        context: Context? = null,
        max: Int = 8,
    ): List<Candidate> {
        if (count < 2 || indexes.isEmpty()) return emptyList()
        val scale = 1f / keyboard.keyWidth
        rowPitch = keyboard.rowHeight * scale
        inputLength = resample(xs, ys, count, scale, ux, uy)
        if (inputLength < MIN_TRACE_KEYS) return emptyList()
        normalizeShape(ux, uy, unx, uny)

        topCount = 0
        scan(keyboard, scale, relaxed = false)
        // A sloppy trace can miss every strict filter; try once more with wider tunnels rather than type nothing.
        if (topCount == 0) scan(keyboard, scale, relaxed = true)
        if (topCount == 0) return emptyList()

        if (context != null) {
            for (i in 0 until topCount) {
                val b = context.bonus(wordOf(topRef[i]))
                if (b != 0f) topScore[i] += b
            }
            sortTop()
        }
        val out = ArrayList<Candidate>(minOf(max, topCount))
        val source = IntArray(minOf(max, topCount))
        for (i in 0 until topCount) {
            val ref = topRef[i]
            val w = wordOf(ref)
            val dup = out.indexOfFirst { it.word.equals(w, ignoreCase = true) }
            if (dup >= 0) {
                // The same word from a later lexicon (learned words are stored lower case): keep the
                // better score but the earlier lexicon's spelling ("Zürich", not "zürich").
                if (ref ushr 24 < source[dup]) {
                    out[dup] = Candidate(w, out[dup].score)
                    source[dup] = ref ushr 24
                }
                continue
            }
            if (out.size >= max) break
            source[out.size] = ref ushr 24
            out.add(Candidate(w, topScore[i]))
        }
        return out
    }

    private fun wordOf(ref: Int): String = indexes[ref ushr 24].words[ref and 0xFFFFFF]

    private fun scan(keyboard: GlideKeyboard, scale: Float, relaxed: Boolean) {
        val startR = if (relaxed) START_RADIUS * 1.6f else START_RADIUS
        val endR = if (relaxed) END_RADIUS * 1.6f else END_RADIUS
        val passR = if (relaxed) PASS_RADIUS * 1.6f else PASS_RADIUS
        for (ii in indexes.indices) {
            val index = indexes[ii]
            val kk = index.keyCount
            for (k in 0 until kk) {
                val j = keyboard.indexOf(index.keyChars[k])
                keyOk[k] = j >= 0
                if (j >= 0) {
                    keyX[k] = keyboard.centerX[j] * scale
                    keyY[k] = keyboard.centerY[j] * scale
                }
            }
            val ns = nearKeys(kk, ux[0], uy[0], startR, starts)
            val ne = nearKeys(kk, ux[n - 1], uy[n - 1], endR, ends)
            for (a in 0 until ns) {
                for (b in 0 until ne) {
                    val bucket = starts[a] * kk + ends[b]
                    for (p in index.bucketStart[bucket] until index.bucketStart[bucket + 1]) {
                        val id = index.bucketWords[p]
                        score(index, id, (ii shl 24) or id, passR)
                    }
                }
            }
        }
    }

    /** Keys within [radius] (key widths across, rows down) of ([x], [y]); writes their ids to [out]. */
    private fun nearKeys(kk: Int, x: Float, y: Float, radius: Float, out: IntArray): Int {
        var c = 0
        val r2 = radius * radius
        for (k in 0 until kk) {
            if (!keyOk[k]) continue
            val dx = x - keyX[k]
            val dy = (y - keyY[k]) / rowPitch
            if (dx * dx + dy * dy <= r2) out[c++] = k
        }
        return c
    }

    private fun score(index: GlideIndex, id: Int, ref: Int, passR: Float) {
        val a = index.seqStart[id]
        val k = index.seqStart[id + 1] - a
        if (k > MAX_TEMPLATE_KEYS) return
        var len = 0f
        for (j in 0 until k) {
            val key = index.seq[a + j].toInt()
            if (!keyOk[key]) return
            tkx[j] = keyX[key]
            tky[j] = keyY[key]
            if (j > 0) len += dist(tkx[j - 1], tky[j - 1], tkx[j], tky[j])
        }
        // Corner cutting makes traces shorter than the ideal path, wobble and overshoot longer.
        if (!explaining && (len < inputLength * 0.55f - 1f || len > inputLength * 1.7f + 1.2f)) return

        // Every inner key must be passed close by, in order; how close feeds a coverage penalty.
        var cursor = 0
        var coverage = 0f
        val pass2 = passR * passR
        for (j in 1 until k - 1) {
            val cx = tkx[j]
            val cy = tky[j]
            var i = cursor
            while (i < n && dist2(ux[i], uy[i], cx, cy) > pass2) i++
            if (i == n) {
                if (!explaining) return
                coverage += 99f
                continue
            }
            var best = dist2(ux[i], uy[i], cx, cy)
            while (i + 1 < n) {
                val d = dist2(ux[i + 1], uy[i + 1], cx, cy)
                if (d > best) break
                best = d
                i++
            }
            cursor = i
            val miss = sqrt(best) - p.coverFree
            if (miss > 0f) coverage += miss * miss
        }

        val sd = keyDistance(ux[0], uy[0], tkx[0], tky[0]) / p.startSigma
        val ed = keyDistance(ux[n - 1], uy[n - 1], tkx[k - 1], tky[k - 1]) / p.endSigma
        val lr = (ln(inputLength / len) - p.lengthBias) / p.lengthSigma
        val ends = -0.5f * (sd * sd + ed * ed)
        val length = -0.5f * lr * lr
        val prior = p.priorWeight * index.prior[id]
        val cover = -p.coverWeight * coverage
        val bound = prior + ends + length + cover
        if (!explaining && topCount == TOP && bound <= topScore[TOP - 1]) return

        resample(tkx, tky, k, 1f, tx, ty)
        var loc = 0f
        for (i in 0 until n) loc += alpha[i] * sqrt(dist2(ux[i], uy[i], tx[i], ty[i]))
        loc /= alphaSum
        val l = loc / p.locSigma
        val location = -0.5f * l * l
        if (!explaining && topCount == TOP && bound + location <= topScore[TOP - 1]) return

        normalizeShape(tx, ty, tx, ty)
        var shape = 0f
        for (i in 0 until n) shape += sqrt(dist2(unx[i], uny[i], tx[i], ty[i]))
        shape /= n
        val s = shape / p.shapeSigma
        val shapeTerm = -0.5f * s * s
        if (explaining) {
            explained = "prior=%.2f ends=%.2f(s=%.2f e=%.2f) len=%.2f(r=%.2f) cover=%.2f loc=%.2f(%.2f) shape=%.2f(%.3f) total=%.2f".format(
                prior, ends, sd * p.startSigma, ed * p.endSigma, length, ln(inputLength / len), cover, location, loc, shapeTerm, shape,
                bound + location + shapeTerm,
            )
            return
        }
        insertTop(ref, bound + location + shapeTerm)
    }

    /** Distance in key cells: key widths across, rows down. */
    private fun keyDistance(x0: Float, y0: Float, x1: Float, y1: Float): Float {
        val dx = x1 - x0
        val dy = (y1 - y0) / rowPitch
        return sqrt(dx * dx + dy * dy)
    }

    private var explaining = false
    private var explained = ""

    /** How [word] scores against a trace, term by term; for tuning and tests. */
    internal fun explain(keyboard: GlideKeyboard, xs: FloatArray, ys: FloatArray, count: Int, word: String): String {
        val scale = 1f / keyboard.keyWidth
        rowPitch = keyboard.rowHeight * scale
        inputLength = resample(xs, ys, count, scale, ux, uy)
        normalizeShape(ux, uy, unx, uny)
        for (index in indexes) {
            val id = index.idOf(word)
            if (id < 0) continue
            for (kk in 0 until index.keyCount) {
                val j = keyboard.indexOf(index.keyChars[kk])
                keyOk[kk] = j >= 0
                if (j >= 0) {
                    keyX[kk] = keyboard.centerX[j] * scale
                    keyY[kk] = keyboard.centerY[j] * scale
                }
            }
            explaining = true
            try {
                score(index, id, 0, PASS_RADIUS)
            } finally {
                explaining = false
            }
            return "$word: $explained"
        }
        return "$word: not in lexicon"
    }

    private fun insertTop(ref: Int, score: Float) {
        if (topCount == TOP && score <= topScore[TOP - 1]) return
        var i = if (topCount < TOP) topCount++ else TOP - 1
        while (i > 0 && topScore[i - 1] < score) {
            topScore[i] = topScore[i - 1]
            topRef[i] = topRef[i - 1]
            i--
        }
        topScore[i] = score
        topRef[i] = ref
    }

    private fun sortTop() {
        for (i in 1 until topCount) {
            val s = topScore[i]
            val r = topRef[i]
            var j = i
            while (j > 0 && topScore[j - 1] < s) {
                topScore[j] = topScore[j - 1]
                topRef[j] = topRef[j - 1]
                j--
            }
            topScore[j] = s
            topRef[j] = r
        }
    }

    /** Centres a resampled path on its centroid and scales its larger side to 1 (at least [MIN_SHAPE_KEYS]). */
    private fun normalizeShape(x: FloatArray, y: FloatArray, ox: FloatArray, oy: FloatArray) {
        var sx = 0f
        var sy = 0f
        var minX = Float.MAX_VALUE
        var maxX = -Float.MAX_VALUE
        var minY = Float.MAX_VALUE
        var maxY = -Float.MAX_VALUE
        for (i in 0 until n) {
            val px = x[i]
            val py = y[i]
            sx += px
            sy += py
            if (px < minX) minX = px
            if (px > maxX) maxX = px
            if (py < minY) minY = py
            if (py > maxY) maxY = py
        }
        val cx = sx / n
        val cy = sy / n
        // A floor on the size keeps the jitter of a short trace from being blown up into a shape.
        val inv = 1f / max(max(maxX - minX, maxY - minY), MIN_SHAPE_KEYS)
        for (i in 0 until n) {
            ox[i] = (x[i] - cx) * inv
            oy[i] = (y[i] - cy) * inv
        }
    }

    companion object {
        /** Points a trace and every template are resampled to. */
        const val SAMPLES = 48
        private const val TOP = 24
        private const val MAX_TEMPLATE_KEYS = 32

        /** Traces shorter than this many key widths are taps, not words. */
        private const val MIN_TRACE_KEYS = 0.4f
        private const val START_RADIUS = 1.05f
        private const val END_RADIUS = 1.3f
        private const val PASS_RADIUS = 1.05f
        private const val MIN_SHAPE_KEYS = 2f

        private fun dist2(x0: Float, y0: Float, x1: Float, y1: Float): Float {
            val dx = x1 - x0
            val dy = y1 - y0
            return dx * dx + dy * dy
        }

        private fun dist(x0: Float, y0: Float, x1: Float, y1: Float): Float = sqrt(dist2(x0, y0, x1, y1))

        /**
         * Resamples the polyline ([sx], [sy], [m] points, multiplied by [scale]) to [ox].size points
         * spaced evenly along it, and returns its scaled length.
         */
        fun resample(sx: FloatArray, sy: FloatArray, m: Int, scale: Float, ox: FloatArray, oy: FloatArray): Float {
            val n = ox.size
            var total = 0f
            for (i in 1 until m) total += dist(sx[i - 1], sy[i - 1], sx[i], sy[i])
            total *= scale
            val lastX = sx[m - 1] * scale
            val lastY = sy[m - 1] * scale
            ox[0] = sx[0] * scale
            oy[0] = sy[0] * scale
            if (m < 2 || total <= 0f) {
                for (j in 1 until n) {
                    ox[j] = ox[0]
                    oy[j] = oy[0]
                }
                return 0f
            }
            val step = total / (n - 1)
            var j = 1
            var cum = 0f
            for (i in 1 until m) {
                if (j >= n - 1) break
                val x0 = sx[i - 1] * scale
                val y0 = sy[i - 1] * scale
                val x1 = sx[i] * scale
                val y1 = sy[i] * scale
                val seg = dist(x0, y0, x1, y1)
                if (seg <= 0f) continue
                val end = cum + seg
                while (j < n - 1 && j * step <= end) {
                    val t = (j * step - cum) / seg
                    ox[j] = x0 + (x1 - x0) * t
                    oy[j] = y0 + (y1 - y0) * t
                    j++
                }
                cum = end
            }
            while (j < n) {
                ox[j] = lastX
                oy[j] = lastY
                j++
            }
            ox[n - 1] = lastX
            oy[n - 1] = lastY
            return total
        }
    }
}
