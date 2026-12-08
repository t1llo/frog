package xyz.beffa.frog.companion.keyboard.glide

import java.util.Locale
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min

/**
 * A lexicon prepared for gliding over one set of letter keys: every word as its sequence of keys
 * (letters folded onto the key that types them, repeated keys merged: "hello" is h-e-l-o), bucketed by
 * first and last key so a trace only looks at words that start and end near where it did, most common
 * first within a bucket so the decoder can stop early.
 *
 * Spellings of one word that differ only in case ("android", "Android") are one entry: their
 * probabilities add up and the more common spelling is the one typed, so a glide gives what the
 * dictionary writes most ("Monday", "I'm", "apple").
 *
 * It depends only on which characters the keys type, not on where they sit, so it survives resizing
 * and AZERTY/QWERTY swaps; build it off the main thread (100k words take ~100 ms on a phone) and
 * share it freely, it is immutable.
 */
class GlideIndex private constructor(
    /** Character typed by each key id. */
    val keyChars: CharArray,
    internal val words: Array<String>,
    /** Natural-log prior of each word, 0 for the most common, language penalty included. */
    internal val prior: FloatArray,
    /**
     * Whether each word is common in its own language (or in any source that has it): its prior before
     * the language penalty at least the `commonFrom` the index was built with ([GlideRules.COMMON_PRIOR],
     * about the 1800 most common words). A second language's common words count as common, though the
     * penalty puts their [prior] lower.
     */
    internal val common: BooleanArray,
    internal val seqStart: IntArray,
    internal val seq: ByteArray,
    internal val bucketStart: IntArray,
    /** Word ids per bucket, highest [prior] first. */
    internal val bucketWords: IntArray,
) {
    val keyCount: Int get() = keyChars.size
    val wordCount: Int get() = words.size

    fun word(id: Int): String = words[id]

    /** Key ids of word [id], for tests and debugging. */
    fun keysOf(id: Int): String = buildString {
        for (i in seqStart[id] until seqStart[id + 1]) append(keyChars[seq[i].toInt()])
    }

    /** Key id of each character a key types, for [find]. */
    private val keyIds: Map<Char, Int> = HashMap<Char, Int>(keyChars.size * 2).also { m -> keyChars.forEachIndexed { i, c -> m.putIfAbsent(c, i) } }

    /**
     * Id of [word] in any case, or -1: looked up in its first/last-key bucket by its keys, so a handful
     * of lookups per glide cost microseconds ([GestureDecoder.decodeWithAlternatives] looks up the
     * glided word's inflections). [scratch] holds the word's keys; at least as long as the longest word.
     */
    fun find(word: String, scratch: IntArray): Int = find(word, scratch, keysOf(word, scratch))

    /** Writes the keys that glide [word] on these keys into [scratch] and returns how many (0: it can't be glided). */
    fun keysOf(word: String, scratch: IntArray): Int = encode(word, keyIds, scratch)

    /** [find] for a [word] whose [n] keys [keysOf] has just written into [scratch]. */
    fun find(word: String, scratch: IntArray, n: Int): Int {
        if (n < 2) return -1
        val bucket = scratch[0] * keyCount + scratch[n - 1]
        words@ for (id in bucketStart[bucket] until bucketStart[bucket + 1]) {
            val a = seqStart[id]
            if (seqStart[id + 1] - a != n) continue
            for (j in 1 until n - 1) if (seq[a + j].toInt() != scratch[j]) continue@words
            if (words[id].equals(word, ignoreCase = true)) return id
        }
        return -1
    }

    /** Id of [word] in any case ("android" finds "Android"), or -1. */
    fun idOf(word: String): Int {
        val exact = words.indexOf(word)
        return if (exact >= 0) exact else words.indexOfFirst { it.equals(word, ignoreCase = true) }
    }

    companion object {
        /** Prior subtracted from each additional language after the first (in natural-log units). */
        const val LANGUAGE_PENALTY = 1.2f

        /** Above any prior: a merged case pair can reach ln 2 above the most common word. */
        private const val MAX_PRIOR = 1f
        private const val MAX_KEYS = 32

        /**
         * Indexes [sources] (primary language first, extra lexicons such as learned words after) for
         * keys typing [keyChars]. A word in several sources keeps its best prior and the first source's
         * spelling; case variants within one source are merged (see the class comment). A word is
         * [common] when its prior in a source, before that source's penalty, is at least [commonFrom]
         * (-infinity: every word, as for the person's own words).
         */
        fun build(
            keyChars: String,
            sources: List<GlideLexicon>,
            penalties: List<Float> = sources.indices.map { it * LANGUAGE_PENALTY },
            commonFrom: Float = GlideRules.COMMON_PRIOR,
        ): GlideIndex {
            val keys = keyChars.lowercase(Locale.ROOT).toCharArray()
            require(keys.size in 2..127) { "between 2 and 127 letter keys" }
            val keyId = HashMap<Char, Int>(keys.size * 2)
            keys.forEachIndexed { i, c -> keyId.putIfAbsent(c, i) }

            val words = ArrayList<String>(4096)
            var priors = FloatArray(4096)
            /** The best prior of each entry in any one source, without that source's penalty. */
            var ownPrior = FloatArray(4096)
            /** The best prior of a single spelling of each entry, which decides the spelling shown. */
            var spellingPrior = FloatArray(4096)
            var sourceOf = IntArray(4096)
            var seqStart = IntArray(4097)
            var seq = ByteArray(4096 * 6)
            var seqLen = 0
            val byKey = HashMap<String, Int>(8192)
            val scratch = IntArray(MAX_KEYS)

            sources.forEachIndexed { li, source ->
                val penalty = penalties.getOrElse(li) { li * LANGUAGE_PENALTY }
                source.forEachWord { raw, frequency ->
                    val word = raw.trim()
                    if (word.isEmpty()) return@forEachWord
                    val n = encode(word, keyId, scratch)
                    if (n < 2) return@forEachWord
                    val p = (frequency.coerceIn(0, 255) - 255f) / GlideLexicon.FREQ_PER_NAT - penalty
                    val key = word.lowercase(Locale.ROOT)
                    val existing = byKey[key]
                    if (existing != null) {
                        when {
                            sourceOf[existing] != li -> {
                                if (p > priors[existing]) priors[existing] = p
                                if (p + penalty > ownPrior[existing]) ownPrior[existing] = p + penalty
                            }
                            // The same spelling twice (a core word the dictionary has too): the better frequency.
                            words[existing] == word -> {
                                if (p > priors[existing]) priors[existing] = p
                                if (p + penalty > ownPrior[existing]) ownPrior[existing] = p + penalty
                                if (p > spellingPrior[existing]) spellingPrior[existing] = p
                            }
                            else -> {
                                priors[existing] = logAddExp(priors[existing], p)
                                ownPrior[existing] = max(ownPrior[existing], priors[existing] + penalty)
                                if (p > spellingPrior[existing]) {
                                    spellingPrior[existing] = p
                                    words[existing] = word
                                }
                            }
                        }
                        return@forEachWord
                    }
                    val id = words.size
                    if (id + 1 >= priors.size) {
                        priors = priors.copyOf(priors.size * 2)
                        ownPrior = ownPrior.copyOf(priors.size)
                        spellingPrior = spellingPrior.copyOf(priors.size)
                        sourceOf = sourceOf.copyOf(priors.size)
                        seqStart = seqStart.copyOf(priors.size + 1)
                    }
                    if (seqLen + n > seq.size) seq = seq.copyOf(maxOf(seq.size * 2, seqLen + n))
                    words.add(word)
                    byKey[key] = id
                    priors[id] = p
                    ownPrior[id] = p + penalty
                    spellingPrior[id] = p
                    sourceOf[id] = li
                    seqStart[id] = seqLen
                    for (k in 0 until n) seq[seqLen++] = scratch[k].toByte()
                    seqStart[id + 1] = seqLen
                }
            }

            val count = words.size
            val kk = keys.size
            val bucketStart = IntArray(kk * kk + 1)
            for (id in 0 until count) bucketStart[bucketOf(seq, seqStart, id, kk) + 1]++
            for (b in 1..kk * kk) bucketStart[b] += bucketStart[b - 1]
            val fill = bucketStart.copyOf(kk * kk)
            val bucketWords = IntArray(count)
            // Most common first: sort (quantised -prior, id) pairs once, then deal them into their buckets.
            // Offset by MAX_PRIOR so merged case variants (up to ln 2 above 0) still sort by prior.
            val order = LongArray(count) { id -> (((MAX_PRIOR - priors[id]) * 4096f).toLong().coerceAtLeast(0L) shl 24) or id.toLong() }
            order.sort()
            for (o in order) {
                val id = (o and 0xFFFFFF).toInt()
                bucketWords[fill[bucketOf(seq, seqStart, id, kk)]++] = id
            }

            // Words renumbered in bucket order, so a decoder walking a bucket reads its words' priors and
            // keys from consecutive memory.
            val outSeqStart = IntArray(count + 1)
            val outSeq = ByteArray(seqLen)
            var at = 0
            for (p in 0 until count) {
                val id = bucketWords[p]
                outSeqStart[p] = at
                for (i in seqStart[id] until seqStart[id + 1]) outSeq[at++] = seq[i]
            }
            outSeqStart[count] = at
            return GlideIndex(
                keyChars = keys,
                words = Array(count) { words[bucketWords[it]] },
                prior = FloatArray(count) { priors[bucketWords[it]] },
                common = BooleanArray(count) { ownPrior[bucketWords[it]] >= commonFrom },
                seqStart = outSeqStart,
                seq = outSeq,
                bucketStart = bucketStart,
                bucketWords = IntArray(count) { it },
            )
        }

        /** ln(e^a + e^b) without overflow. */
        internal fun logAddExp(a: Float, b: Float): Float {
            val hi = max(a, b)
            return hi + ln(1f + exp(min(a, b) - hi))
        }

        private fun bucketOf(seq: ByteArray, seqStart: IntArray, id: Int, kk: Int): Int =
            seq[seqStart[id]].toInt() * kk + seq[seqStart[id + 1] - 1].toInt()

        /**
         * Writes the keys that glide [word] into [out] and returns how many, or 0 when a character has no
         * key. Apostrophes and hyphens are skipped (glide "dont" for "don't"), accents fold onto their
         * base letter unless the layout has a key of its own for them (ü on QWERTZ + ÄÖÜ), and a key
         * repeated back to back counts once.
         */
        internal fun encode(word: String, keyId: Map<Char, Int>, out: IntArray): Int {
            var n = 0
            var last = -1
            for (ch in word) {
                if (ch == '\'' || ch == '’' || ch == '-') continue
                val c = ch.lowercaseChar()
                val direct = keyId[c]
                if (direct != null) {
                    if (direct != last) {
                        if (n == out.size) return 0
                        out[n++] = direct
                        last = direct
                    }
                    continue
                }
                val folded = fold(c) ?: return 0
                for (f in folded) {
                    val id = keyId[f] ?: return 0
                    if (id != last) {
                        if (n == out.size) return 0
                        out[n++] = id
                        last = id
                    }
                }
            }
            return n
        }

        /** Base letters of an accented letter ("ß" → "ss"), or null for anything that isn't a letter. */
        internal fun fold(c: Char): String? = when (c) {
            'ä', 'à', 'á', 'â', 'ã', 'å', 'ā', 'ą' -> "a"
            'æ' -> "ae"
            'ö', 'ò', 'ó', 'ô', 'õ', 'ø', 'ō' -> "o"
            'œ' -> "oe"
            'ü', 'ù', 'ú', 'û', 'ū' -> "u"
            'é', 'è', 'ê', 'ë', 'ē', 'ę', 'ė' -> "e"
            'í', 'ì', 'î', 'ï', 'ī', 'į' -> "i"
            'ç', 'ć', 'č' -> "c"
            'ñ', 'ń' -> "n"
            'ś', 'š' -> "s"
            'ß' -> "ss"
            'ž', 'ź', 'ż' -> "z"
            'ÿ', 'ý' -> "y"
            'ł' -> "l"
            else -> null
        }
    }
}
