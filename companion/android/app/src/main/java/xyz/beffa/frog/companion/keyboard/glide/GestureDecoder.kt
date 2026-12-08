package xyz.beffa.frog.companion.keyboard.glide

import kotlin.math.ln
import kotlin.math.max
import kotlin.math.sqrt

/**
 * Turns a glide trace into words, in the manner of SHARK2 (Kristensson & Zhai, "SHARK2: a large
 * vocabulary shorthand writing system for pen-based computers", UIST 2004):
 *
 * 1. The trace is resampled to [SAMPLES] points spaced evenly along its length, in key widths.
 * 2. Only words whose first key lies within [START_RADIUS] of where the trace started and whose last key
 *    lies within [END_RADIUS] of where it ended are looked at ([GlideIndex] buckets them that way). How
 *    far off they are is a cost, not a cut: a finger often lands on the neighbour of the key it meant.
 *    Buckets are visited best ends first and the words in a bucket most common first, so the scan stops
 *    as soon as no word left can come within [SCORE_MARGIN] of the best one.
 * 3. Each candidate's ideal path (key centre to key centre, corners rounded by [Params.cornerCut] the
 *    way a moving finger rounds them) is resampled the same way and compared point by point twice: as
 *    it lies on the keyboard (location channel, ends weighted most) and centred and scaled to the same
 *    size (shape channel, forgiving where on the keys you drew).
 * 4. Both distances, the start and end costs, how the trace's length compares with the ideal path's
 *    (shorter is forgiven more than longer: fingers cut corners) and how close the trace came to each
 *    inner key in order become Gaussian log-likelihoods, added to the word's frequency prior and a bonus
 *    from the previous words ([Context]).
 *
 * The weights ([Params]) were tuned on the emulator eval's noisy paths and on synthetic traces of the
 * most common English words with aiming error, cut corners and over- and undershoot (GlideNoisyEvalTest,
 * GestureDecoderTest). Decoding allocates nothing but its result; use one instance per thread, it keeps
 * scratch buffers.
 */
class GestureDecoder(private val indexes: List<GlideIndex>, private val p: Params = Params()) {
    constructor(index: GlideIndex) : this(listOf(index))

    /**
     * Weights of the score, in natural-log units: sigmas are in key widths (shape: fraction of the
     * trace's size), the prior weight scales how much a word's frequency counts.
     */
    data class Params(
        val startSigma: Float = 0.224f,
        val endSigma: Float = 0.418f,
        val locSigma: Float = 0.3f,
        val shapeSigma: Float = 0.075f,
        val lengthBias: Float = -0.141f,
        /** Length sigma (log ratio) for a trace longer than the ideal path: wobble and overshoot. */
        val lengthSigma: Float = 0.12f,
        /** Length sigma for a trace shorter than the ideal path: cut corners. */
        val shortSigma: Float = 0.283f,
        val coverFree: Float = 1.059f,
        val coverWeight: Float = 1.125f,
        val priorWeight: Float = 0.743f,
        val endAlpha: Float = 0.57f,
        /**
         * How far towards its neighbours each inner corner of a word's rounded ideal path is cut, as a
         * fraction of the way (0: only the sharp path is tried)...
         */
        val cornerCut: Float = 0.15f,
        /** ...and at most this many key widths. */
        val maxCut: Float = 0.6f,
    )

    /**
     * A [word] with its [score] for the trace, its [prior] (natural log, 0 for the most common word) and
     * its [fit]: the score without the prior and the context bonus, how well the trace alone matches
     * the word (0 at best). [bonus] is the context's part of the score, so [score] is [fit] plus the
     * weighted [prior] plus [bonus]. [common]: a word common in its own language or one the person
     * typed themselves ([GlideIndex.common]), which the strip may show while a glide is drawn and offer
     * beside a glided word.
     */
    data class Candidate(
        val word: String,
        val score: Float,
        val prior: Float = 0f,
        val fit: Float = score,
        val common: Boolean = prior >= GlideRules.COMMON_PRIOR,
        val bonus: Float = 0f,
    )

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
    private val cx = FloatArray(MAX_TEMPLATE_KEYS * 2)
    private val cy = FloatArray(MAX_TEMPLATE_KEYS * 2)
    private val alpha = FloatArray(n)
    private val alphaSum: Float
    private val maxKeys = indexes.maxOfOrNull { it.keyCount } ?: 0
    private val keyX = FloatArray(maxKeys)
    private val keyY = FloatArray(maxKeys)
    private val keyOk = BooleanArray(maxKeys)
    private val starts = IntArray(MAX_NEAR)
    private val ends = IntArray(MAX_NEAR)
    private val startCost = FloatArray(MAX_NEAR)
    private val endCost = FloatArray(MAX_NEAR)
    private val pairA = IntArray(MAX_NEAR * MAX_NEAR)
    private val pairB = IntArray(MAX_NEAR * MAX_NEAR)
    private val pairCost = FloatArray(MAX_NEAR * MAX_NEAR)
    private val topRef = IntArray(TOP)
    private val topScore = FloatArray(TOP)
    private val topBonus = FloatArray(TOP)
    private var topCount = 0
    private var inputLength = 0f
    private var margin = SCORE_MARGIN
    /** The index and id ([wordOf]) of the best word of the last [decode], or -1. */
    private var bestRef = -1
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
        margin: Float = SCORE_MARGIN,
    ): List<Candidate> {
        bestRef = -1
        if (count < 2 || indexes.isEmpty()) return emptyList()
        this.margin = margin
        val scale = 1f / keyboard.keyWidth
        rowPitch = keyboard.rowHeight * scale
        inputLength = resample(xs, ys, count, scale, ux, uy)
        if (inputLength < MIN_TRACE_KEYS) return emptyList()
        normalizeShape(ux, uy, unx, uny)

        topCount = 0
        scan(keyboard, scale)
        if (topCount == 0) return emptyList()

        for (i in 0 until topCount) topBonus[i] = 0f
        if (context != null) {
            for (i in 0 until topCount) {
                val b = context.bonus(wordOf(topRef[i]))
                topBonus[i] = b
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
                // The same word from another lexicon (learned words are stored lower case): the better
                // score with the prior and bonus it was made of, the earlier lexicon's spelling ("Zürich",
                // not "zürich"), common when either lexicon has it so.
                val common = out[dup].common || commonOf(ref)
                if (ref ushr 24 < source[dup]) {
                    out[dup] = out[dup].copy(word = w, common = common)
                    source[dup] = ref ushr 24
                    if (dup == 0) bestRef = ref
                } else if (common != out[dup].common) {
                    out[dup] = out[dup].copy(common = common)
                }
                continue
            }
            if (out.size >= max) break
            source[out.size] = ref ushr 24
            if (out.isEmpty()) bestRef = ref
            out.add(Candidate(w, topScore[i], priorOf(ref), topScore[i] - topBonus[i] - p.priorWeight * priorOf(ref), commonOf(ref), topBonus[i]))
        }
        return out
    }

    /**
     * [decode] for a glide that has lifted: the same best word first, then at least [alternatives] more
     * words the strip offers ([GlideRules.offers]) whenever the lexicon has any, as Gboard always offers
     * two ("works | 🌍 | worlds" for a glided "world", "helo | 🤗 | help" for "hello").
     *
     * The alternatives are the words whose path comes close to the trace's (no more than [ALT_FIT_MARGIN]
     * below the best word's [Candidate.fit], whatever their frequency or context), common ones (see
     * [Candidate.common]) unless they fit about as well as the best word ([ALT_RARE_FIT]), ranked by
     * fit, [ALT_PRIOR_WEIGHT] times the prior and the context bonus, the best word's inflections
     * ([GlideRules.inflections], looked up whether the decode found them or not) [INFLECTION_BONUS]
     * ahead, an apostrophe form left out for its plain twin ("worlds", not "world's"). So a rare word
     * that happens to trace nearly the same keys ("wield" for "world") gives way to a common one.
     * Should fewer than [alternatives] qualify, the others follow in score order.
     *
     * Candidates come from the decode first, then, only when they are too few, from a wider look at
     * words up to [WIDE_MARGIN] below the best rather than [SCORE_MARGIN], then from the most common
     * words starting and ending on the best word's keys and starting on its first key, however poorly
     * they fit ([sameEnds]).
     */
    fun decodeWithAlternatives(
        keyboard: GlideKeyboard,
        xs: FloatArray,
        ys: FloatArray,
        count: Int,
        context: Context? = null,
        alternatives: Int = 2,
        max: Int = 8,
    ): List<Candidate> {
        val narrow = decode(keyboard, xs, ys, count, context, max)
        val best = narrow.firstOrNull() ?: return narrow
        val bestOfNarrow = bestRef
        val pool = ArrayList<Candidate>(max + alternatives + 16)
        for (i in 1 until narrow.size) pool.add(narrow[i])
        inflections = GlideRules.inflections(best.word)
        for (form in inflections) addWord(keyboard, form, best, pool, context)
        addPlainTwins(keyboard, best, pool, context)
        if (admitted(best, pool) < alternatives) {
            // Pruning only drops words below the best, so a wider look finds the same best word; it stays
            // first whatever happens, the word typed must not depend on the strip.
            val wide = decode(keyboard, xs, ys, count, context, max + alternatives, WIDE_MARGIN)
            bestRef = bestOfNarrow
            for (c in wide) if (!c.word.equals(best.word, ignoreCase = true) && pool.none { it.word.equals(c.word, ignoreCase = true) }) pool.add(c)
            val missing = alternatives - admitted(best, pool)
            if (missing > 0) {
                pool.addAll(sameEnds(keyboard, best, pool, missing, alternatives - offered(best.word, pool), context))
                addPlainTwins(keyboard, best, pool, context)
            }
        }
        return ranked(best, pool, max + alternatives)
    }

    /** [GlideRules.inflections] of the best word of the [decodeWithAlternatives] under way. */
    private var inflections: List<String> = emptyList()

    private fun inflected(c: Candidate): Boolean = inflections.any { it.equals(c.word, ignoreCase = true) }

    /**
     * Whether the strip may offer [c] beside [best], before apostrophe twins are weighed: a word it
     * offers whose path comes within [ALT_FIT_MARGIN] of the best word's, common, an inflection of the
     * best word, or fitting within [ALT_RARE_FIT] of it.
     */
    private fun qualifies(best: Candidate, c: Candidate): Boolean {
        if (!GlideRules.offers(c.word, best.word)) return false
        val gap = best.fit - c.fit
        return gap <= ALT_FIT_MARGIN && (c.common || gap <= ALT_RARE_FIT || inflected(c))
    }

    /** How many words of [pool] the strip may offer beside [best] ([ranked]'s chosen ones). */
    private fun admitted(best: Candidate, pool: List<Candidate>): Int {
        val qualified = pool.filter { qualifies(best, it) }
        return qualified.count { !GlideRules.hasPlainTwin(it.word, qualified) }
    }

    private fun offered(word: String, pool: List<Candidate>): Int = pool.count { GlideRules.offers(it.word, word) }

    /** [best], then the qualifying words of [pool] best ranked first, then the rest by score, [limit] in all. */
    private fun ranked(best: Candidate, pool: List<Candidate>, limit: Int): List<Candidate> {
        val qualified = pool.filter { qualifies(best, it) }
        val chosen = qualified.filter { !GlideRules.hasPlainTwin(it.word, qualified) }
            .sortedByDescending { c -> c.fit + ALT_PRIOR_WEIGHT * c.prior + c.bonus + if (inflected(c)) INFLECTION_BONUS else 0f }
        val out = ArrayList<Candidate>(pool.size + 1)
        out.add(best)
        out.addAll(chosen)
        for (c in pool.sortedByDescending { it.score }) {
            if (out.size >= limit) break
            if (c !in chosen) out.add(c)
        }
        return out
    }

    /**
     * Adds the plain twin of each apostrophe form in [pool] the strip may offer ("hell" for "he'll"): the
     * same keys, so the same fit, and the strip offers the plain one ([GlideRules.hasPlainTwin]).
     */
    private fun addPlainTwins(keyboard: GlideKeyboard, best: Candidate, pool: ArrayList<Candidate>, context: Context?) {
        for (i in pool.indices) {
            val c = pool[i]
            if (c.word.none { it == '\'' || it == '’' } || !qualifies(best, c)) continue
            addWord(keyboard, c.word.filter { it != '\'' && it != '’' }, best, pool, context)
        }
    }

    private val findScratch = IntArray(MAX_TEMPLATE_KEYS * 2)

    /**
     * Adds [form] to [pool] when the lexicon has it and neither [best] nor [pool] holds it, scored on the
     * last [decode]'s trace without any cut (its trace and scratch state must still be that decode's).
     */
    private fun addWord(keyboard: GlideKeyboard, form: String, best: Candidate, pool: ArrayList<Candidate>, context: Context?) {
        if (form.equals(best.word, ignoreCase = true) || pool.any { it.word.equals(form, ignoreCase = true) }) return
        for (index in indexes) {
            val k = index.keysOf(form, findScratch)
            if (k < 2) continue
            loadKeys(keyboard, index, 1f / keyboard.keyWidth)
            val first = findScratch[0]
            val last = findScratch[k - 1]
            if (!keyOk[first] || !keyOk[last]) continue
            // Its fit is at most its ends' cost: a word starting or ending this far from the trace's ends
            // can't qualify, and isn't worth looking up.
            val endsTerm = endsTerm(first, last)
            if (endsTerm < best.fit - ALT_FIT_MARGIN) return
            val id = index.find(form, findScratch, k)
            if (id < 0) continue
            val prior = p.priorWeight * index.prior[id]
            lenient = true
            val s = try {
                scoreOf(index, id, prior, endsTerm, -Float.MAX_VALUE)
            } finally {
                lenient = false
            }
            if (s != NO_FIT) {
                val bonus = context?.bonus(index.words[id]) ?: 0f
                pool.add(Candidate(index.words[id], s + bonus, index.prior[id], s - prior, index.common[id], bonus))
            }
            return
        }
    }

    /**
     * Words not in [have], scored on the last [decode]'s trace without any cut, best score first: the
     * [FILL_SCAN] most common words starting and ending on [best]'s keys and, should those hold fewer
     * than [qualifying] words the strip may offer beside it or fewer than [offered] at all (a two-letter
     * word, a rare pair of keys, a learned word), the [FILL_NEAR] most common of every other bucket
     * starting on its first key. The trace and scratch state must still be that decode's.
     */
    private fun sameEnds(keyboard: GlideKeyboard, best: Candidate, have: List<Candidate>, qualifying: Int, offered: Int, context: Context?): List<Candidate> {
        val ref = bestRef
        if (ref < 0) return emptyList()
        val index = indexes[ref ushr 24]
        val bestId = ref and 0xFFFFFF
        loadKeys(keyboard, index, 1f / keyboard.keyWidth)
        val first = index.seq[index.seqStart[bestId]].toInt()
        val last = index.seq[index.seqStart[bestId + 1] - 1].toInt()
        val found = ArrayList<Candidate>()
        lenient = true
        try {
            fillFrom(index, first, last, FILL_SCAN, best, have, found, context)
            if (found.size < offered || found.count { qualifies(best, it) } < qualifying) {
                // Buckets whose words could qualify first (their ends' cost alone keeps the others out),
                // the rest only when the strip would otherwise have too few words.
                val floor = best.fit - ALT_FIT_MARGIN
                for (other in 0 until index.keyCount) {
                    if (other != last && keyOk[other] && endsTerm(first, other) >= floor) fillFrom(index, first, other, FILL_NEAR, best, have, found, context)
                }
                if (found.size < offered) {
                    for (other in 0 until index.keyCount) {
                        if (other != last && keyOk[other] && endsTerm(first, other) < floor) fillFrom(index, first, other, FILL_NEAR, best, have, found, context)
                    }
                }
            }
        } finally {
            lenient = false
        }
        found.sortByDescending { it.score }
        return found
    }

    /**
     * Adds to [found] the words among the [limit] most common of bucket [first]..[last] of [index] that
     * the strip offers for [best] and neither list holds yet, scored without cuts.
     */
    private fun fillFrom(index: GlideIndex, first: Int, last: Int, limit: Int, best: Candidate, have: List<Candidate>, found: ArrayList<Candidate>, context: Context?) {
        if (!keyOk[first] || !keyOk[last]) return
        val bucket = first * index.keyCount + last
        val from = index.bucketStart[bucket]
        val end = minOf(index.bucketStart[bucket + 1], from + limit)
        if (from >= end) return
        val endsTerm = endsTerm(first, last)
        for (w in from until end) {
            val id = index.bucketWords[w]
            val word = index.words[id]
            if (!GlideRules.offers(word, best.word)) continue
            if (have.any { it.word.equals(word, ignoreCase = true) } || found.any { it.word.equals(word, ignoreCase = true) }) continue
            val prior = p.priorWeight * index.prior[id]
            val s = scoreOf(index, id, prior, endsTerm, -Float.MAX_VALUE)
            if (s == NO_FIT) continue
            val bonus = context?.bonus(word) ?: 0f
            found.add(Candidate(word, s + bonus, index.prior[id], s - prior, index.common[id], bonus))
        }
    }

    /** The start and end cost of a word from key [first] to key [last] for the last [decode]'s trace ([loadKeys] done). */
    private fun endsTerm(first: Int, last: Int): Float {
        val sd = keyDistance(ux[0], uy[0], keyX[first], keyY[first]) / p.startSigma
        val ed = keyDistance(ux[n - 1], uy[n - 1], keyX[last], keyY[last]) / p.endSigma
        return -0.5f * (sd * sd + ed * ed)
    }

    private fun priorOf(ref: Int): Float = indexes[ref ushr 24].prior[ref and 0xFFFFFF]

    private fun commonOf(ref: Int): Boolean = indexes[ref ushr 24].common[ref and 0xFFFFFF]

    private fun wordOf(ref: Int): String = indexes[ref ushr 24].words[ref and 0xFFFFFF]

    /** Loads the key centres of [index] (in key widths) into [keyX], [keyY], [keyOk]. */
    private fun loadKeys(keyboard: GlideKeyboard, index: GlideIndex, scale: Float) {
        for (k in 0 until index.keyCount) {
            val j = keyboard.indexOf(index.keyChars[k])
            keyOk[k] = j >= 0
            if (j >= 0) {
                keyX[k] = keyboard.centerX[j] * scale
                keyY[k] = keyboard.centerY[j] * scale
            }
        }
    }

    private fun scan(keyboard: GlideKeyboard, scale: Float) {
        for (ii in indexes.indices) {
            val index = indexes[ii]
            val kk = index.keyCount
            loadKeys(keyboard, index, scale)
            val ns = nearKeys(kk, ux[0], uy[0], START_RADIUS, p.startSigma, starts, startCost)
            val ne = nearKeys(kk, ux[n - 1], uy[n - 1], END_RADIUS, p.endSigma, ends, endCost)
            // Every (first key, last key) bucket with its end cost, best first (insertion sort: a few dozen).
            var np = 0
            for (a in 0 until ns) {
                for (b in 0 until ne) {
                    val c = startCost[a] + endCost[b]
                    var q = np++
                    while (q > 0 && pairCost[q - 1] < c) {
                        pairCost[q] = pairCost[q - 1]
                        pairA[q] = pairA[q - 1]
                        pairB[q] = pairB[q - 1]
                        q--
                    }
                    pairCost[q] = c
                    pairA[q] = starts[a]
                    pairB[q] = ends[b]
                }
            }
            for (q in 0 until np) {
                val endsTerm = pairCost[q]
                // Every other term is at most 0 and words are sorted most common first, so a bucket (and
                // every bucket after it) is done once its best possible score can't make the list.
                if (endsTerm <= cutoff()) break
                val bucket = pairA[q] * kk + pairB[q]
                for (w in index.bucketStart[bucket] until index.bucketStart[bucket + 1]) {
                    val id = index.bucketWords[w]
                    val prior = p.priorWeight * index.prior[id]
                    if (prior + endsTerm <= cutoff()) break
                    score(index, id, (ii shl 24) or id, prior, endsTerm)
                }
            }
        }
    }

    /**
     * The worst score still worth scoring: below the last of the [TOP] kept, or more than [SCORE_MARGIN]
     * below the best (no context bonus lifts a word that far).
     */
    private fun cutoff(): Float {
        if (topCount == 0) return -Float.MAX_VALUE
        val floor = topScore[0] - margin
        return if (topCount == TOP) max(floor, topScore[TOP - 1]) else floor
    }

    /**
     * Keys within [radius] (key widths across, rows down) of ([x], [y]), nearest first, at most [MAX_NEAR];
     * writes their ids to [out] and their Gaussian cost for [sigma] to [cost].
     */
    private fun nearKeys(kk: Int, x: Float, y: Float, radius: Float, sigma: Float, out: IntArray, cost: FloatArray): Int {
        var c = 0
        val r2 = radius * radius
        for (k in 0 until kk) {
            if (!keyOk[k]) continue
            val dx = x - keyX[k]
            val dy = (y - keyY[k]) / rowPitch
            val d2 = dx * dx + dy * dy
            if (d2 > r2) continue
            val term = -0.5f * d2 / (sigma * sigma)
            if (c == MAX_NEAR && term <= cost[MAX_NEAR - 1]) continue
            var q = if (c < MAX_NEAR) c++ else MAX_NEAR - 1
            while (q > 0 && cost[q - 1] < term) {
                cost[q] = cost[q - 1]
                out[q] = out[q - 1]
                q--
            }
            cost[q] = term
            out[q] = k
        }
        return c
    }

    /** Scores word [id] of [index]; [prior] and [endsTerm] are its weighted prior and start/end cost. */
    private fun score(index: GlideIndex, id: Int, ref: Int, prior: Float, endsTerm: Float) {
        val s = scoreOf(index, id, prior, endsTerm, if (explaining) -Float.MAX_VALUE else cutoff())
        if (explaining || s == NO_FIT) return
        insertTop(ref, s)
    }

    /**
     * The score of word [id] of [index] ([prior] and [endsTerm] are its weighted prior and start/end
     * cost), or [NO_FIT] when it can't come above [floor].
     */
    private fun scoreOf(index: GlideIndex, id: Int, prior: Float, endsTerm: Float, floor: Float): Float {
        val a = index.seqStart[id]
        val k = index.seqStart[id + 1] - a
        if (k > MAX_TEMPLATE_KEYS) return NO_FIT
        for (j in 0 until k) {
            val key = index.seq[a + j].toInt()
            if (!keyOk[key]) return NO_FIT
            tkx[j] = keyX[key]
            tky[j] = keyY[key]
        }
        // Fingers glide either way: through the keys, or rounding the corners between them. The word
        // scores as the better of the two.
        val base = prior + endsTerm
        var best = fit(k, 0f, base, floor)
        // The rounded path only matters where it beats the sharp one.
        if (p.cornerCut > 0f && k >= 3) {
            val beat = if (explaining || best == NO_FIT) floor else max(floor, base + best)
            best = max(best, fit(k, p.cornerCut, base, beat))
        }
        return if (best == NO_FIT) NO_FIT else base + best
    }

    /**
     * Log-likelihood of the trace for the ideal path through the [k] keys in [tkx], [tky] with corners
     * cut by [cut]: length, coverage of the inner keys, location and shape. [NO_FIT] as soon as [base]
     * plus it can't come above [floor] (every term is at most 0, so the sum only falls).
     */
    private fun fit(k: Int, cut: Float, base: Float, floor: Float): Float {
        val m = template(k, cut)
        var len = 0f
        for (j in 1 until m) len += dist(cx[j - 1], cy[j - 1], cx[j], cy[j])
        // Far too short or far too long a path for this trace: not worth a closer look.
        if (!lenient && (len < inputLength * 0.4f - 1f || len > inputLength * 2.2f + 1.5f)) return NO_FIT
        val lr = ln(inputLength / max(len, 0.05f)) - p.lengthBias
        val ls = lr / (if (lr < 0f) p.shortSigma else p.lengthSigma)
        val length = -0.5f * ls * ls
        if (base + length <= floor) return NO_FIT

        // Each inner key in order: how close the trace came to it (first approach after the previous key),
        // to the point where a finger rounding the corner passes nearest the key.
        var cursor = 0
        var coverage = 0f
        for (j in 1 until k - 1) {
            val kx = (cx[2 * j] + cx[2 * j + 1]) * 0.5f
            val ky = (cy[2 * j] + cy[2 * j + 1]) * 0.5f
            var best = Float.MAX_VALUE
            var leave = Float.MAX_VALUE
            var bestI = cursor
            var i = cursor
            while (i < n) {
                val d = dist2(ux[i], uy[i], kx, ky)
                if (d < best) {
                    best = d
                    bestI = i
                    val r = sqrt(d) + BASIN_RISE
                    leave = r * r
                } else if (d > leave) {
                    break
                }
                i++
            }
            val miss = sqrt(best)
            // A key the trace never came near doesn't move the cursor: the keys after it may still match.
            if (miss <= PASS_RADIUS) cursor = bestI
            val over = miss - p.coverFree
            if (over > 0f) coverage += over * over
            if (!lenient && miss > MAX_MISS) return NO_FIT
            if (base + length - p.coverWeight * coverage <= floor) return NO_FIT
        }
        val cover = -p.coverWeight * coverage

        // The distance sums only grow: stop once they pass what the score can still afford.
        resample(cx, cy, m, 1f, tx, ty)
        val locLimit = alphaSum * p.locSigma * sqrt(2f * (base + length + cover - floor))
        var loc = 0f
        for (i in 0 until n) {
            loc += alpha[i] * sqrt(dist2(ux[i], uy[i], tx[i], ty[i]))
            if (loc >= locLimit) return NO_FIT
        }
        loc /= alphaSum
        val l = loc / p.locSigma
        val location = -0.5f * l * l

        normalizeShape(tx, ty, tx, ty)
        val shapeLimit = n * p.shapeSigma * sqrt(2f * (base + length + cover + location - floor))
        var shape = 0f
        for (i in 0 until n) {
            shape += sqrt(dist2(unx[i], uny[i], tx[i], ty[i]))
            if (shape >= shapeLimit) return NO_FIT
        }
        shape /= n
        val s = shape / p.shapeSigma
        val shapeTerm = -0.5f * s * s
        val total = length + cover + location + shapeTerm
        if (explaining) {
            explained += " [cut=%.2f len=%.2f(r=%.2f) cover=%.2f loc=%.2f(%.2f) shape=%.2f(%.3f) total=%.2f]".format(
                cut, length, ln(inputLength / len), cover, location, loc, shapeTerm, shape, base + total,
            )
        }
        return total
    }

    /**
     * The ideal path through the [k] keys in [tkx], [tky], into [cx], [cy]: two points per key (the
     * first and last key's twice), at [cut] of the way to the previous and the next key, at most
     * [Params.maxCut] key widths from it: key centre to key centre for 0, one Chaikin pass for 0.25.
     * Returns the number of points.
     */
    private fun template(k: Int, cut: Float): Int {
        var m = 0
        for (j in 0 until k) {
            if (j == 0 || cut <= 0f) {
                cx[m] = tkx[j]
                cy[m++] = tky[j]
            } else {
                cornerPoint(j, j - 1, cut, m++)
            }
            if (j == k - 1 || cut <= 0f) {
                cx[m] = tkx[j]
                cy[m++] = tky[j]
            } else {
                cornerPoint(j, j + 1, cut, m++)
            }
        }
        return m
    }

    private fun cornerPoint(j: Int, toward: Int, cut: Float, at: Int) {
        val dx = tkx[toward] - tkx[j]
        val dy = tky[toward] - tky[j]
        val d = sqrt(dx * dx + dy * dy)
        val f = if (d * cut > p.maxCut && d > 0f) p.maxCut / d else cut
        cx[at] = tkx[j] + dx * f
        cy[at] = tky[j] + dy * f
    }

    private var explaining = false
    /** Scoring without the cuts that rule a word out early (for [explain] and [sameEnds]). */
    private var lenient = false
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
            loadKeys(keyboard, index, scale)
            val first = index.seq[index.seqStart[id]].toInt()
            val last = index.seq[index.seqStart[id + 1] - 1].toInt()
            val sd = keyDistance(ux[0], uy[0], keyX[first], keyY[first]) / p.startSigma
            val ed = keyDistance(ux[n - 1], uy[n - 1], keyX[last], keyY[last]) / p.endSigma
            val prior = p.priorWeight * index.prior[id]
            val ends = -0.5f * (sd * sd + ed * ed)
            explained = "prior=%.2f ends=%.2f".format(prior, ends)
            explaining = true
            lenient = true
            try {
                score(index, id, 0, prior, ends)
            } finally {
                explaining = false
                lenient = false
            }
            return "$word: $explained"
        }
        return "$word: not in lexicon"
    }

    /** Distance in key cells: key widths across, rows down. */
    private fun keyDistance(x0: Float, y0: Float, x1: Float, y1: Float): Float {
        val dx = x1 - x0
        val dy = (y1 - y0) / rowPitch
        return sqrt(dx * dx + dy * dy)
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
            val b = topBonus[i]
            var j = i
            while (j > 0 && topScore[j - 1] < s) {
                topScore[j] = topScore[j - 1]
                topRef[j] = topRef[j - 1]
                topBonus[j] = topBonus[j - 1]
                j--
            }
            topScore[j] = s
            topRef[j] = r
            topBonus[j] = b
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
        private const val TOP = 12
        private const val MAX_TEMPLATE_KEYS = 32
        /** Most keys considered for the first or the last letter. */
        private const val MAX_NEAR = 12

        /** Traces shorter than this many key widths are taps, not words. */
        private const val MIN_TRACE_KEYS = 0.4f
        /** How far (key widths across, rows down) the first and last key may lie from the trace's ends. */
        private const val START_RADIUS = 1.5f
        private const val END_RADIUS = 1.6f
        /** A trace that came this close to an inner key passed it (the next key is searched after it). */
        private const val PASS_RADIUS = 1.2f
        /** An inner key the trace stayed this far from rules the word out. */
        private const val MAX_MISS = 2.6f
        /** Once the trace has moved this much further from a key than its closest point, it has left it. */
        private const val BASIN_RISE = 0.6f
        /** Words scoring this far below the best are not kept (about 55 times less likely; more than any context bonus). */
        private const val SCORE_MARGIN = 4f
        /** How far below the best [decodeWithAlternatives] looks when the usual margin leaves too few words. */
        private const val WIDE_MARGIN = 6f
        /** Most common words of the best word's bucket [decodeWithAlternatives] scores as a last resort. */
        private const val FILL_SCAN = 64
        /** Most common words of each other bucket on the best word's first key, when its own holds too few. */
        private const val FILL_NEAR = 6

        /** How far (nats) below the best word's fit an alternative's may be. */
        const val ALT_FIT_MARGIN = 10f

        /** A rare word fitting within this of the best word's fit may be an alternative too. */
        const val ALT_RARE_FIT = 2f

        /** Weight of the prior when ranking alternatives: twice the decoder's, common words first. */
        const val ALT_PRIOR_WEIGHT = 1.5f

        /** Lead of the best word's own inflections among its alternatives ("worlds" for "world"). */
        const val INFLECTION_BONUS = 1.5f
        private const val MIN_SHAPE_KEYS = 2f
        private const val NO_FIT = -Float.MAX_VALUE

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
