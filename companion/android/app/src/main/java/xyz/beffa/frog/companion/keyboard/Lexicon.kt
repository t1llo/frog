package xyz.beffa.frog.companion.keyboard

import xyz.beffa.frog.companion.keyboard.glide.GlideLexicon
import java.io.IOException
import java.io.InputStream
import java.util.Locale
import kotlin.math.exp

/**
 * One language's dictionary, read from `assets/dict/<lang>.dict` (written by `tools/build_dictionaries.py`,
 * which documents the format): about 100k words with a unigram cost, their casing and flags, forced
 * corrections, next-word n-grams and emoji keywords. Version 2 files hold Kneser-Ney n-grams up to four
 * words, the sentence start as a context word, and each context's back-off weight ([Followers.backoff]).
 *
 * Words are kept as alphabet codes, sorted by lower-case key, in one byte array. On load a trie over the
 * keys is built as three flat arrays in pre-order, so node `n + 1` is the first child of `n` and every
 * subtree covers a contiguous range of word indices. Immutable once loaded and safe to read from any
 * thread. Costs are negative natural logs of probabilities.
 */
class Lexicon private constructor(
    val language: String,
    /** The file version: 2 has back-off weights, sentence-start contexts and 4-grams. */
    val version: Int,
    private val alphabet: CharArray,
    val size: Int,
    private val keyCodes: ByteArray,
    private val keyStart: IntArray,
    private val costs: ByteArray,
    private val flags: ByteArray,
    private val explicitDisplay: HashMap<Int, String>,
    private val whitelist: HashMap<String, String>,
    private val bigramContext: IntArray,
    private val bigramFirst: IntArray,
    private val trigramContext: LongArray,
    private val trigramFirst: IntArray,
    private val quadContext: LongArray,
    private val quadFirst: IntArray,
    /** Per context (bigrams, then trigrams, then 4-grams): -ln of its back-off weight x [FOLLOW_SCALE]; empty in v1. */
    private val backoffCost: ByteArray,
    private val followWord: IntArray,
    private val followCost: ByteArray,
    private val emoji: HashMap<String, List<String>>,
    /** Strict emoji ([emojiFor]) of the keywords whose strict list differs from their [emoji]. */
    private val strictEmoji: HashMap<String, List<String>>,
) {
    /** Trie node arrays: alphabet code, next sibling (-1 for none), first word index of the subtree. */
    internal val nodeCode: ByteArray
    internal val nodeNext: IntArray
    internal val nodeStart: IntArray
    internal val nodeCount: Int
    private val codeOfChar = IntArray(CODE_TABLE_SIZE)
    private val wordsByCost: IntArray

    init {
        for (i in alphabet.indices) {
            val c = alphabet[i].code
            if (c < CODE_TABLE_SIZE) codeOfChar[c] = i + 1
        }
        val capacity = keyCodes.size + 1
        val code = ByteArray(capacity)
        val next = IntArray(capacity)
        val start = IntArray(capacity)
        next[0] = -1
        var count = 1
        val path = IntArray(MAX_KEY + 1)
        var prevLen = 0
        for (w in 0 until size) {
            val s = keyStart[w]
            val len = keyStart[w + 1] - s
            var lcp = 0
            if (w > 0) {
                val ps = keyStart[w - 1]
                val limit = minOf(len, prevLen)
                while (lcp < limit && keyCodes[s + lcp] == keyCodes[ps + lcp]) lcp++
            }
            for (d in lcp + 1..len) {
                val node = count++
                code[node] = keyCodes[s + d - 1]
                start[node] = w
                next[node] = -1
                // The first new node continues the sibling chain of the previous key's node at this depth.
                if (d == lcp + 1 && prevLen >= d) next[path[d]] = node
                path[d] = node
            }
            prevLen = len
        }
        nodeCount = count
        nodeCode = code.copyOf(count)
        nodeNext = next.copyOf(count)
        nodeStart = start.copyOf(count)
        // Counting sort by cost, then index: the "rank" order the n-gram tables refer to.
        val buckets = IntArray(257)
        for (i in 0 until size) buckets[(costs[i].toInt() and 0xFF) + 1]++
        for (b in 1..256) buckets[b] += buckets[b - 1]
        wordsByCost = IntArray(size)
        for (i in 0 until size) wordsByCost[buckets[costs[i].toInt() and 0xFF]++] = i
    }

    val alphabetSize: Int get() = alphabet.size

    /** The char an alphabet code stands for (codes start at 1). */
    fun charOf(code: Int): Char = alphabet[code - 1]

    /** The alphabet code of [c], or 0 when the language never uses it. */
    fun codeOf(c: Char): Int = if (c.code < CODE_TABLE_SIZE) codeOfChar[c.code] else 0

    fun keyLength(word: Int): Int = keyStart[word + 1] - keyStart[word]

    fun keyCode(word: Int, position: Int): Int = keyCodes[keyStart[word] + position].toInt() and 0xFF

    /** Unigram cost: -ln P(word). */
    fun cost(word: Int): Float = (costs[word].toInt() and 0xFF) / UNIGRAM_SCALE

    /** Never offered as a suggestion or prediction, but still a valid word that is never corrected away. */
    fun isOffensive(word: Int): Boolean = flags[word].toInt() and FLAG_OFFENSIVE != 0

    /** A name the training sentences overuse ("Tom"): kept out of next-word predictions. */
    fun isName(word: Int): Boolean = flags[word].toInt() and FLAG_NAME != 0

    fun key(word: Int): String {
        val s = keyStart[word]
        val len = keyStart[word + 1] - s
        val chars = CharArray(len)
        for (i in 0 until len) chars[i] = alphabet[(keyCodes[s + i].toInt() and 0xFF) - 1]
        return String(chars)
    }

    /** The word as it is written: "Monday", "I'm", "iPhone". */
    fun display(word: Int): String = when (flags[word].toInt() and CASE_MASK) {
        CASE_LOWER -> key(word)
        CASE_CAPITALIZED -> key(word).let { it[0].uppercaseChar() + it.substring(1) }
        CASE_UPPER -> key(word).uppercase(Locale.ROOT)
        else -> explicitDisplay[word] ?: key(word)
    }

    /** True when the word is written all lower-case. */
    fun isLowerCase(word: Int): Boolean = flags[word].toInt() and CASE_MASK == CASE_LOWER

    /** Index of the first word whose key is [key] (followed by any other casings of it), or -1. */
    fun find(key: CharSequence): Int {
        var node = 0
        var end = size
        for (depth in 0 until key.length) {
            val code = codeOf(key[depth])
            if (code == 0) return -1
            // Skip the words that end at this node; the rest are its children's.
            var t = nodeStart[node]
            while (t < end && keyLength(t) == depth) t++
            if (t >= end) return -1
            var child = node + 1
            var found = -1
            while (child != -1) {
                if (nodeCode[child].toInt() and 0xFF == code) {
                    found = child
                    break
                }
                child = nodeNext[child]
            }
            if (found == -1) return -1
            val sibling = nodeNext[found]
            if (sibling != -1) end = nodeStart[sibling]
            node = found
        }
        val first = nodeStart[node]
        return if (first < end && keyLength(first) == key.length) first else -1
    }

    /** All indices sharing the key of [first] (as returned by [find]): usually one, "us"/"US" two. */
    fun sameKeyEnd(first: Int): Int {
        var i = first + 1
        while (i < size && sameKey(first, i)) i++
        return i
    }

    private fun sameKey(a: Int, b: Int): Boolean {
        val la = keyLength(a)
        if (la != keyLength(b)) return false
        val sa = keyStart[a]
        val sb = keyStart[b]
        for (i in 0 until la) if (keyCodes[sa + i] != keyCodes[sb + i]) return false
        return true
    }

    /** A forced correction for the lower-case [key] ("im" -> "I'm"), or null. */
    fun whitelisted(key: String): String? = whitelist[key]

    /**
     * Emoji for a lower-case keyword, best first: a word, or a phrase the text before the cursor may end with
     * ("how are you"). [strict] keeps only the emoji CLDR ties to the word itself, by name or as one of a
     * thing's few keywords ("world" -> 🌎 🌍), never moods or greetings ("hello" has none): for a word shown
     * on its own, such as a glide's.
     */
    fun emojiFor(key: String, strict: Boolean = false): List<String> =
        (if (strict) strictEmoji[key] ?: emoji[key] else emoji[key]).orEmpty()

    /**
     * Continuations of the word at [context] (the first index of its key), or of a sentence start for
     * [SENTENCE_START]. Null for any other negative index (a word the dictionary lacks).
     */
    fun followers(context: Int): Followers? {
        val ctx = contextIndex(context)
        if (ctx < 0) return null
        val i = bigramContext.binarySearch(ctx)
        return if (i < 0) null else Followers(bigramFirst[i], bigramFirst[i + 1], backoffOf(i))
    }

    /** Continuations of the word pair ([first], [second]): first indices of their keys; [first] may be [SENTENCE_START]. */
    fun followers(first: Int, second: Int): Followers? {
        val a = contextIndex(first)
        if (a < 0 || second < 0) return null
        val i = trigramContext.binarySearch((a.toLong() shl 32) or second.toLong())
        return if (i < 0) null else Followers(trigramFirst[i], trigramFirst[i + 1], backoffOf(bigramContext.size + i))
    }

    /** Continuations of three words ([first] may be [SENTENCE_START]); only version 2 files have them. */
    fun followers(first: Int, second: Int, third: Int): Followers? {
        val a = contextIndex(first)
        if (a < 0 || second < 0 || third < 0 || quadContext.isEmpty()) return null
        val i = quadContext.binarySearch((a.toLong() shl 42) or (second.toLong() shl 21) or third.toLong())
        return if (i < 0) null else Followers(quadFirst[i], quadFirst[i + 1], backoffOf(bigramContext.size + trigramContext.size + i))
    }

    private fun contextIndex(word: Int): Int = when {
        word == SENTENCE_START -> size
        word < 0 || word >= size -> -1
        else -> word
    }

    private fun backoffOf(context: Int): Float =
        if (backoffCost.isEmpty()) Float.NaN else exp(-(backoffCost[context].toInt() and 0xFF) / FOLLOW_SCALE)

    /** Words in order of falling probability, for back-off predictions. */
    fun wordByRank(rank: Int): Int = wordsByCost[rank]

    /**
     * The words glide typing may produce, as written ("I'm", "Monday"), with a frequency on
     * [GlideLexicon]'s 0..255 scale: [GlideLexicon.FREQ_PER_NAT] steps per nat of unigram cost below the
     * most common word, the same Zipf scale [GlideLexicon.frequencyForRank] uses, less [GlideCase]'s
     * demotion of rare names and acronyms. Offensive words are left out, as they are from suggestions: a
     * glide is committed without a second look. Its emoji are this dictionary's.
     */
    fun glideLexicon(): GlideLexicon = object : GlideLexicon {
        override fun forEachWord(action: (word: String, frequency: Int) -> Unit) {
            if (size == 0) return
            val best = cost(wordsByCost[0])
            for (w in 0 until size) {
                if (isOffensive(w)) continue
                val word = display(w)
                val nats = cost(w) - best
                val demotion = xyz.beffa.frog.companion.keyboard.glide.GlideCase.DEFAULT.demotion(word, nats, language) ?: continue
                val f = 255f - GlideLexicon.FREQ_PER_NAT * (nats + demotion)
                action(word, f.toInt().coerceIn(0, 255))
            }
        }

        override fun emojiFor(word: String): List<String> = emojiFor(word, strict = false)

        override fun emojiFor(word: String, strict: Boolean): List<String> =
            this@Lexicon.emojiFor(word.lowercase(Locale.ROOT).replace('\u2019', '\''), strict)
    }

    /**
     * A slice of the shared continuation arrays: words with cost -ln P(word | context). [backoff] is the
     * share of the context's probability left to the next shorter context (NaN in version 1 files): a word
     * not listed has about [backoff] x its probability there.
     */
    inner class Followers(val from: Int, val to: Int, val backoff: Float) {
        val count: Int get() = to - from
        fun word(i: Int): Int = followWord[from + i]
        fun cost(i: Int): Float = (followCost[from + i].toInt() and 0xFF) / FOLLOW_SCALE

        /** The cost of word [w] in this list, or NaN when it is not listed. */
        fun costOf(w: Int): Float {
            for (i in from until to) if (followWord[i] == w) return (followCost[i].toInt() and 0xFF) / FOLLOW_SCALE
            return Float.NaN
        }
    }

    companion object {
        const val UNIGRAM_SCALE = 12f
        const val FOLLOW_SCALE = 16f
        const val MAX_KEY = 255
        /** A context word standing for the start of a sentence. */
        const val SENTENCE_START = -2
        private const val CODE_TABLE_SIZE = 0x250
        private const val CASE_MASK = 3
        private const val CASE_LOWER = 0
        private const val CASE_CAPITALIZED = 1
        private const val CASE_UPPER = 2
        private const val FLAG_OFFENSIVE = 4
        private const val FLAG_NAME = 8
        /** Context indices of 4-grams are packed in 21 bits each. */
        private const val MAX_CONTEXT = (1 shl 21) - 1

        fun read(stream: InputStream): Lexicon = read(stream.readBytes())

        /** Parses a `.dict` file. Throws [IOException] when it is not one, or is damaged. */
        fun read(bytes: ByteArray): Lexicon = try {
            parse(bytes)
        } catch (e: RuntimeException) {
            throw IOException("damaged dictionary", e)
        }

        private fun emojiList(text: String): List<String> = text.split(' ').filter { it.isNotEmpty() }

        private fun parse(bytes: ByteArray): Lexicon = Reader(bytes).run {
            if (bytes.size < 5 || bytes[0] != 'F'.code.toByte() || bytes[1] != 'D'.code.toByte() ||
                bytes[2] != 'I'.code.toByte() || bytes[3] != 'C'.code.toByte()
            ) {
                throw IOException("not a Frog dictionary")
            }
            pos = 4
            val version = u8()
            if (version != 1 && version != 2) throw IOException("unsupported dictionary version")
            val v2 = version == 2
            val language = utf8()
            val alphabet = CharArray(u16()) { u16().toChar() }
            val n = count(u32())
            // Keys: front-coded alphabet codes.
            val keyStart = IntArray(n + 1)
            var codes = ByteArray(n * 10)
            var total = 0
            var prevStart = 0
            for (w in 0 until n) {
                val shared = u8()
                val suffix = u8()
                if (total + shared + suffix > codes.size) codes = codes.copyOf(maxOf(codes.size * 2, total + shared + suffix))
                keyStart[w] = total
                System.arraycopy(codes, prevStart, codes, total, shared)
                System.arraycopy(bytes, pos, codes, total + shared, suffix)
                pos += suffix
                prevStart = total
                total += shared + suffix
            }
            keyStart[n] = total
            val costs = bytes.copyOfRange(pos, pos + n).also { pos += n }
            val flags = bytes.copyOfRange(pos, pos + n).also { pos += n }
            val explicit = HashMap<Int, String>()
            var word = 0
            repeat(count(u32())) {
                word += varint()
                explicit[word] = utf8()
            }
            val whitelist = HashMap<String, String>()
            repeat(u16()) { whitelist[utf8()] = utf8() }
            // Continuations of all bigram and trigram contexts share two arrays.
            // Words are stored by frequency rank here and mapped to indices once the lexicon exists.
            val followWord = IntArrayBuilder()
            val followCost = ByteArrayBuilder()
            val backoff = ByteArrayBuilder()
            val bigramCount = count(u32())
            val bigramContext = IntArray(bigramCount)
            val bigramFirst = IntArray(bigramCount + 1)
            var ctx = 0
            for (i in 0 until bigramCount) {
                ctx += varint()
                bigramContext[i] = ctx
                bigramFirst[i] = followWord.size
                if (v2) backoff.add(bytes[pos++])
                repeat(u8()) {
                    followWord.add(varint())
                    followCost.add(bytes[pos++])
                }
            }
            bigramFirst[bigramCount] = followWord.size
            val trigramCount = count(u32())
            val trigramContext = LongArray(trigramCount)
            val trigramFirst = IntArray(trigramCount + 1)
            var a = 0
            var b = 0
            for (i in 0 until trigramCount) {
                val da = varint()
                val vb = varint()
                b = if (da == 0 && i > 0) b + vb else vb
                a += da
                trigramContext[i] = (a.toLong() shl 32) or b.toLong()
                trigramFirst[i] = followWord.size
                if (v2) backoff.add(bytes[pos++])
                repeat(u8()) {
                    followWord.add(varint())
                    followCost.add(bytes[pos++])
                }
            }
            trigramFirst[trigramCount] = followWord.size
            val quadCount = if (v2) count(u32()) else 0
            val quadContext = LongArray(quadCount)
            val quadFirst = IntArray(quadCount + 1)
            a = 0
            b = 0
            var c = 0
            for (i in 0 until quadCount) {
                val da = varint()
                val vb = varint()
                val vc = varint()
                val sameA = da == 0 && i > 0
                val sameB = sameA && vb == 0
                c = if (sameB) c + vc else vc
                b = if (sameA) b + vb else vb
                a += da
                if (a > MAX_CONTEXT || b > MAX_CONTEXT || c > MAX_CONTEXT) throw IOException("bad 4-gram context")
                quadContext[i] = (a.toLong() shl 42) or (b.toLong() shl 21) or c.toLong()
                quadFirst[i] = followWord.size
                backoff.add(bytes[pos++])
                repeat(u8()) {
                    followWord.add(varint())
                    followCost.add(bytes[pos++])
                }
            }
            quadFirst[quadCount] = followWord.size
            val emoji = HashMap<String, List<String>>()
            val strictEmoji = HashMap<String, List<String>>()
            repeat(u16()) {
                val keyword = utf8()
                val text = utf8()
                val bar = text.indexOf('|')
                emoji[keyword] = emojiList(if (bar < 0) text else text.substring(0, bar))
                if (bar >= 0) strictEmoji[keyword] = emojiList(text.substring(bar + 1))
            }
            if (pos != bytes.size) throw IOException("trailing bytes in dictionary")
            val ranks = followWord.toArray()
            Lexicon(
                language, version, alphabet, n, codes.copyOf(total), keyStart, costs, flags, explicit, whitelist,
                bigramContext, bigramFirst, trigramContext, trigramFirst, quadContext, quadFirst, backoff.toArray(),
                ranks, followCost.toArray(), emoji, strictEmoji,
            ).also { lexicon ->
                // N-gram words are stored by frequency rank; map them to word indices now that ranks exist.
                for (i in ranks.indices) ranks[i] = lexicon.wordByRank(ranks[i])
            }
        }
    }

    private class Reader(val bytes: ByteArray) {
        var pos = 0
        fun u8(): Int = bytes[pos++].toInt() and 0xFF
        fun u16(): Int = (u8() shl 8) or u8()
        fun u32(): Int = (u16() shl 16) or u16()
        fun varint(): Int {
            var result = 0
            var shift = 0
            while (true) {
                val b = u8()
                result = result or ((b and 0x7F) shl shift)
                if (b < 0x80) return result
                shift += 7
            }
        }
        /** A count read from the file, which can never exceed the bytes left. */
        fun count(n: Int): Int {
            if (n < 0 || n > bytes.size - pos) throw IOException("bad count in dictionary")
            return n
        }
        fun utf8(): String {
            val len = u8()
            return String(bytes, pos, len, Charsets.UTF_8).also { pos += len }
        }
    }

    private class IntArrayBuilder {
        private var data = IntArray(1 shl 16)
        var size = 0
            private set
        fun add(v: Int) {
            if (size == data.size) data = data.copyOf(size * 2)
            data[size++] = v
        }
        fun toArray(): IntArray = data.copyOf(size)
    }

    private class ByteArrayBuilder {
        private var data = ByteArray(1 shl 16)
        private var size = 0
        fun add(v: Byte) {
            if (size == data.size) data = data.copyOf(size * 2)
            data[size++] = v
        }
        fun toArray(): ByteArray = data.copyOf(size)
    }
}
