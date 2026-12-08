package xyz.beffa.frog.companion.keyboard

import java.text.Normalizer
import java.util.Locale

/**
 * Offline emoji search over Unicode CLDR names and keywords (assets/emoji/kw_<lang>.txt), Frog's own
 * aliases and Frog's own related picks (assets/emoji/related.txt), in every keyboard language at once.
 *
 * Every query word must match the start of a word in an emoji's name or keywords ("ant" finds 🐜,
 * not 🐘 elephant; "cat" finds 🐛 through "caterpillar"). Results come in tiers ([Tier]): Frog's
 * picks for the whole query in their written order (cat: 🧶 🐅 🐆 ...), an emoji named exactly the
 * query, emoji matching every query word whole, then emoji matching only word starts, then the picks
 * written as "last". Within a tier names beat keywords, the emoji used most comes first, and then
 * Unicode code-point order, which keeps families together (the cat faces 😸 to 😾). A word start in
 * another keyboard language than the first counts for less than one in the first ("cat" finds 🐛
 * caterpillar before 🇶🇦 "Catar" when Spanish is a second language); whole words count the same.
 * Accents and case are ignored ("coeur" finds ❤️ through "cœur").
 *
 * Built once off the main thread; [search] is a few binary searches, fast enough per keystroke.
 */
class EmojiSearch private constructor(
    private val emojis: Array<String>,
    private val order: IntArray,
    private val codePointRank: IntArray,
    private val words: Array<String>,
    private val wordEmoji: IntArray,
    private val wordKind: ByteArray,
    private val exactName: Map<String, IntArray>,
    private val exactKeyword: Map<String, IntArray>,
    private val relatedFirst: Map<String, IntArray>,
    private val relatedLast: Map<String, IntArray>,
    private val names: Array<String>,
) {
    /** How strongly an emoji answers a query, strongest first. */
    private enum class Tier { PICK, NAME, WHOLE_WORDS, WORD_STARTS, LAST }

    val size: Int get() = emojis.size

    /** The localised CLDR name of [emoji] in the first language that has one, for accessibility. */
    fun nameOf(emoji: String): String? {
        val i = emojis.indexOf(emoji)
        return if (i >= 0) names[i].ifEmpty { null } else null
    }

    /** The emoji for [query], best first (see the class comment for the order). */
    fun search(query: String, limit: Int = 60, usage: (String) -> Int = { 0 }): List<String> {
        val q = fold(query).trim()
        if (q.isEmpty()) return emptyList()
        val tokens = tokenize(q)
        if (tokens.isEmpty()) return emptyList()
        val phrase = tokens.joinToString(" ")

        // Per emoji: best score per query token; an emoji must match every token.
        val scores = HashMap<Int, FloatArray>()
        for ((ti, token) in tokens.withIndex()) {
            var lo = lowerBound(token)
            while (lo < words.size && words[lo].startsWith(token)) {
                val e = wordEmoji[lo]
                val arr = scores.getOrPut(e) { FloatArray(tokens.size) }
                val exact = words[lo].length == token.length
                val kind = wordKind[lo]
                val s = when (kind) {
                    KIND_NAME -> if (exact) NAME_WORD else NAME_START
                    KIND_KEYWORD -> if (exact) KEYWORD_WORD else KEYWORD_START
                    KIND_OTHER_NAME -> if (exact) NAME_WORD else OTHER_NAME_START
                    else -> if (exact) KEYWORD_WORD else OTHER_KEYWORD_START
                }
                if (s > arr[ti]) arr[ti] = s
                lo++
            }
        }
        val first = relatedFirst[phrase]
        val last = relatedLast[phrase]
        if (scores.isEmpty() && first == null) return emptyList()
        val phraseName = exactName[q] ?: exactName[phrase]
        val phraseKeyword = exactKeyword[q] ?: exactKeyword[phrase]

        val ranked = ArrayList<Ranked>(scores.size + (first?.size ?: 0))
        first?.forEachIndexed { i, e -> ranked.add(Ranked(e, Tier.PICK, -i.toFloat(), 0)) }
        for ((e, arr) in scores) {
            if (first != null && e in first) continue
            if (arr.any { it == 0f }) continue
            var score = arr.sum()
            if (phraseKeyword != null && e in phraseKeyword) score += KEYWORD_WORD
            val tier = when {
                last != null && e in last -> Tier.LAST
                phraseName != null && e in phraseName -> Tier.NAME
                arr.all { it >= KEYWORD_WORD } -> Tier.WHOLE_WORDS
                else -> Tier.WORD_STARTS
            }
            ranked.add(Ranked(e, tier, score, usage(emojis[e])))
        }
        ranked.sortWith(
            compareBy<Ranked> { it.tier }
                .thenByDescending { it.score }
                .thenByDescending { it.uses }
                .thenBy { codePointRank[it.emoji] },
        )
        return ranked.asSequence().take(limit).map { emojis[it.emoji] }.toList()
    }

    /**
     * Emoji whose name or a keyword is exactly [word] ("pizza" -> 🍕), for emoji suggestions while
     * typing. Never matches partial words.
     */
    fun suggest(word: String, limit: Int = 2, usage: (String) -> Int = { 0 }): List<String> {
        val w = fold(word).trim()
        if (w.length < 2) return emptyList()
        val hits = LinkedHashSet<Int>()
        exactName[w]?.forEach { hits.add(it) }
        exactKeyword[w]?.forEach { hits.add(it) }
        if (hits.isEmpty()) return emptyList()
        return hits.sortedWith(compareByDescending<Int> { if (exactName[w]?.contains(it) == true) 1 else 0 }
            .thenByDescending { usage(emojis[it]) }
            .thenBy { order[it] })
            .take(limit)
            .map { emojis[it] }
    }

    private class Ranked(val emoji: Int, val tier: Tier, val score: Float, val uses: Int)

    private fun lowerBound(token: String): Int {
        var lo = 0
        var hi = words.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (words[mid] < token) lo = mid + 1 else hi = mid
        }
        return lo
    }

    class Builder(private val order: (String) -> Int?) {
        private val ids = HashMap<String, Int>()
        private val emojis = ArrayList<String>()
        private val names = ArrayList<String>()
        private val entries = ArrayList<Triple<String, Int, Byte>>()
        private val exactName = HashMap<String, MutableSet<Int>>()
        private val exactKeyword = HashMap<String, MutableSet<Int>>()
        private val relatedFirst = HashMap<String, IntArray>()
        private val relatedLast = HashMap<String, IntArray>()
        private var keywordFiles = 0

        private fun id(emoji: String): Int? {
            ids[emoji]?.let { return it }
            if (order(emoji) == null) return null
            val id = emojis.size
            ids[emoji] = id
            emojis.add(emoji)
            names.add("")
            return id
        }

        /**
         * Adds one kw_<lang>.txt file: emoji TAB name TAB keyword|keyword... The first file added is
         * the first keyboard language, whose word starts rank above the other languages' ones.
         */
        fun addKeywords(text: String): Builder {
            val first = keywordFiles++ == 0
            val nameKind = if (first) KIND_NAME else KIND_OTHER_NAME
            val keywordKind = if (first) KIND_KEYWORD else KIND_OTHER_KEYWORD
            for (line in text.lineSequence()) {
                if (line.isEmpty() || line.isCommentLine()) continue
                val parts = line.split('\t')
                if (parts.size < 2) continue
                val e = id(parts[0]) ?: continue
                val name = fold(parts[1])
                if (name.isNotEmpty()) {
                    if (names[e].isEmpty()) names[e] = name
                    exactName.getOrPut(name) { HashSet() }.add(e)
                    for (w in tokenize(name)) entries.add(Triple(w, e, nameKind))
                }
                if (parts.size > 2 && parts[2].isNotEmpty()) {
                    for (kw in parts[2].split('|')) {
                        val k = fold(kw)
                        if (k.isEmpty()) continue
                        exactKeyword.getOrPut(k) { HashSet() }.add(e)
                        for (w in tokenize(k)) entries.add(Triple(w, e, keywordKind))
                    }
                }
            }
            return this
        }

        /** Adds aliases.txt: emoji TAB space-separated words. */
        fun addAliases(text: String): Builder {
            for (line in text.lineSequence()) {
                val tab = line.indexOf('\t')
                if (tab <= 0) continue
                val e = id(line.substring(0, tab)) ?: continue
                for (w in tokenize(fold(line.substring(tab + 1)))) {
                    exactKeyword.getOrPut(w) { HashSet() }.add(e)
                    entries.add(Triple(w, e, KIND_KEYWORD))
                }
            }
            return this
        }

        /**
         * Adds related.txt: query TAB emoji shown first, in this order [TAB emoji shown last]. Frog's
         * own picks for common queries, for things the CLDR words miss (cat: 🧶 yarn, 🐾 paw prints).
         */
        fun addRelated(text: String): Builder {
            for (line in text.lineSequence()) {
                if (line.isEmpty() || line.startsWith("# ")) continue
                val parts = line.split('\t')
                if (parts.size < 2) continue
                val query = tokenize(fold(parts[0])).joinToString(" ")
                if (query.isEmpty()) continue
                fun ids(field: String?) = field.orEmpty().split(' ').filter { it.isNotEmpty() }
                    .mapNotNull { id(it) }.distinct().toIntArray()
                ids(parts[1]).takeIf { it.isNotEmpty() }?.let { relatedFirst[query] = it }
                ids(parts.getOrNull(2)).takeIf { it.isNotEmpty() }?.let { relatedLast[query] = it }
            }
            return this
        }

        fun build(): EmojiSearch {
            // Per (word, emoji) only the kinds no other one beats both whole and as a word start: a
            // first-language name beats everything, any other kind beats another language's keyword.
            entries.sortWith(compareBy<Triple<String, Int, Byte>> { it.first }.thenBy { it.second }.thenBy { it.third })
            val sorted = ArrayList<Triple<String, Int, Byte>>(entries.size)
            var groupKind: Byte = -1
            for (t in entries) {
                val prev = sorted.lastOrNull()
                if (prev != null && prev.first == t.first && prev.second == t.second) {
                    if (groupKind == KIND_NAME || t.third == KIND_OTHER_KEYWORD || t.third == prev.third) continue
                } else {
                    groupKind = t.third
                }
                sorted.add(t)
            }
            val orderArr = IntArray(emojis.size) { order(emojis[it]) ?: Int.MAX_VALUE }
            // String order is code-point order for emoji: UTF-16 only differs from it for U+E000 to
            // U+FFFF, where the one emoji character is the variation selector inside sequences.
            val byCodePoint = emojis.indices.sortedWith { a, b -> emojis[a].compareTo(emojis[b]) }
            val cpRank = IntArray(emojis.size).also { r -> byCodePoint.forEachIndexed { rank, e -> r[e] = rank } }
            return EmojiSearch(
                emojis = emojis.toTypedArray(),
                order = orderArr,
                codePointRank = cpRank,
                words = Array(sorted.size) { sorted[it].first },
                wordEmoji = IntArray(sorted.size) { sorted[it].second },
                wordKind = ByteArray(sorted.size) { sorted[it].third },
                exactName = exactName.mapValues { it.value.toIntArray() },
                exactKeyword = exactKeyword.mapValues { it.value.toIntArray() },
                relatedFirst = HashMap(relatedFirst),
                relatedLast = HashMap(relatedLast),
                names = names.toTypedArray(),
            )
        }
    }

    companion object {
        private const val KIND_NAME: Byte = 0
        private const val KIND_KEYWORD: Byte = 1
        // The same, in a keyboard language after the first.
        private const val KIND_OTHER_NAME: Byte = 2
        private const val KIND_OTHER_KEYWORD: Byte = 3

        // How well one query word matches one word of an emoji's name or keywords.
        private const val NAME_WORD = 3f
        private const val KEYWORD_WORD = 2.5f
        private const val NAME_START = 2f
        private const val KEYWORD_START = 1.5f
        private const val OTHER_NAME_START = 1.2f
        private const val OTHER_KEYWORD_START = 1f

        private val marks = Regex("\\p{Mn}+")

        /** Lower case, no accents, ligatures spelled out: "Cœur" -> "coeur", "Straße" -> "strasse". */
        fun fold(s: String): String {
            var t = s.lowercase(Locale.ROOT)
            if (t.any { it.code > 0x7F }) {
                t = t.replace("œ", "oe").replace("æ", "ae").replace("ß", "ss").replace('’', '\'')
                t = marks.replace(Normalizer.normalize(t, Normalizer.Form.NFD), "")
            }
            return t
        }

        /**
         * Result columns per page of [gridOrder] until the strip is measured: the 7.5 columns it
         * shows at 360 dp, rounded up. The bar passes its own ([EmojiSearchLayout.visibleColumns]).
         */
        const val GRID_PAGE_COLUMNS = 8

        /**
         * [ranked] (best first) reordered for a strip of [rows] that fills column by column, so the
         * strip reads best first along its rows: the first [pageColumns] results across the top row,
         * the next ones across the second, and so on for every further page of columns.
         */
        fun <T> gridOrder(ranked: List<T>, rows: Int, pageColumns: Int = GRID_PAGE_COLUMNS): List<T> {
            if (rows != 2 || pageColumns < 1 || ranked.size <= 1) return ranked
            val out = ArrayList<T>(ranked.size)
            val page = rows * pageColumns
            var start = 0
            while (start < ranked.size) {
                val n = minOf(page, ranked.size - start)
                // A short last page still splits evenly: its top row holds the extra one.
                val cols = (n + 1) / 2
                for (c in 0 until cols) {
                    out.add(ranked[start + c])
                    if (cols + c < n) out.add(ranked[start + cols + c])
                }
                start += n
            }
            return out
        }

        /** Words of an already folded string. */
        fun tokenize(s: String): List<String> {
            val out = ArrayList<String>(4)
            var start = -1
            for (i in 0..s.length) {
                val letter = i < s.length && Character.isLetterOrDigit(s[i])
                if (letter && start < 0) start = i
                if (!letter && start >= 0) {
                    out.add(s.substring(start, i))
                    start = -1
                }
            }
            return out
        }
    }
}
