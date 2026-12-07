package xyz.beffa.frog.companion.keyboard.glide

import java.util.Locale

/**
 * A lexicon prepared for gliding over one set of letter keys: every word as its sequence of keys
 * (letters folded onto the key that types them, repeated keys merged: "hello" is h-e-l-o), bucketed by
 * first and last key so a trace only looks at words that start and end near where it did.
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
    internal val seqStart: IntArray,
    internal val seq: ByteArray,
    internal val bucketStart: IntArray,
    internal val bucketWords: IntArray,
) {
    val keyCount: Int get() = keyChars.size
    val wordCount: Int get() = words.size

    fun word(id: Int): String = words[id]

    /** Key ids of word [id], for tests and debugging. */
    fun keysOf(id: Int): String = buildString {
        for (i in seqStart[id] until seqStart[id + 1]) append(keyChars[seq[i].toInt()])
    }

    fun idOf(word: String): Int = words.indexOf(word)

    companion object {
        /** Prior subtracted from each additional language after the first (in natural-log units). */
        const val LANGUAGE_PENALTY = 1.2f
        private const val MAX_KEYS = 32

        /**
         * Indexes [sources] (primary language first, extra lexicons such as learned words after) for
         * keys typing [keyChars]. A word in several sources keeps its best prior.
         */
        fun build(keyChars: String, sources: List<GlideLexicon>, penalties: List<Float> = sources.indices.map { it * LANGUAGE_PENALTY }): GlideIndex {
            val keys = keyChars.lowercase(Locale.ROOT).toCharArray()
            require(keys.size in 2..127) { "between 2 and 127 letter keys" }
            val keyId = HashMap<Char, Int>(keys.size * 2)
            keys.forEachIndexed { i, c -> keyId.putIfAbsent(c, i) }

            val words = ArrayList<String>(4096)
            var priors = FloatArray(4096)
            var seqStart = IntArray(4097)
            var seq = ByteArray(4096 * 6)
            var seqLen = 0
            val byWord = HashMap<String, Int>(8192)
            val scratch = IntArray(MAX_KEYS)

            sources.forEachIndexed { li, source ->
                val penalty = penalties.getOrElse(li) { li * LANGUAGE_PENALTY }
                source.forEachWord { raw, frequency ->
                    val word = raw.trim()
                    if (word.isEmpty()) return@forEachWord
                    val n = encode(word, keyId, scratch)
                    if (n < 2) return@forEachWord
                    val p = (frequency.coerceIn(0, 255) - 255f) / GlideLexicon.FREQ_PER_NAT - penalty
                    val existing = byWord[word]
                    if (existing != null) {
                        if (p > priors[existing]) priors[existing] = p
                        return@forEachWord
                    }
                    val id = words.size
                    if (id + 1 >= priors.size) {
                        priors = priors.copyOf(priors.size * 2)
                        seqStart = seqStart.copyOf(seqStart.size * 2)
                    }
                    if (seqLen + n > seq.size) seq = seq.copyOf(maxOf(seq.size * 2, seqLen + n))
                    words.add(word)
                    byWord[word] = id
                    priors[id] = p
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
            for (id in 0 until count) bucketWords[fill[bucketOf(seq, seqStart, id, kk)]++] = id

            return GlideIndex(
                keyChars = keys,
                words = words.toTypedArray(),
                prior = priors.copyOf(count),
                seqStart = seqStart.copyOf(count + 1),
                seq = seq.copyOf(seqLen),
                bucketStart = bucketStart,
                bucketWords = bucketWords,
            )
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
