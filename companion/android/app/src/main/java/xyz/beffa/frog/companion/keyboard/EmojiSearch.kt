package xyz.beffa.frog.companion.keyboard

import java.text.Normalizer
import java.util.Locale

/**
 * Offline emoji search over Unicode CLDR names and keywords (assets/emoji/kw_<lang>.txt) plus Frog's
 * own aliases, in every keyboard language at once.
 *
 * Every query word must match the start of a word in an emoji's name or keywords ("ant" finds 🐜,
 * not 🐘 elephant). Ranking: exact name, then exact keyword, then name prefix, then word matches,
 * with names before keywords; ties go to the emoji used most, then to the panel's order.
 * Accents and case are ignored ("coeur" finds ❤️ through "cœur").
 *
 * Built once off the main thread; [search] is a few binary searches, fast enough per keystroke.
 */
class EmojiSearch private constructor(
    private val emojis: Array<String>,
    private val order: IntArray,
    private val words: Array<String>,
    private val wordEmoji: IntArray,
    private val wordKind: ByteArray,
    private val exactName: Map<String, IntArray>,
    private val exactKeyword: Map<String, IntArray>,
    private val names: Array<String>,
) {
    val size: Int get() = emojis.size

    /** The localised CLDR name of [emoji] in the first language that has one, for accessibility. */
    fun nameOf(emoji: String): String? {
        val i = emojis.indexOf(emoji)
        return if (i >= 0) names[i].ifEmpty { null } else null
    }

    fun search(query: String, limit: Int = 60, usage: (String) -> Int = { 0 }): List<String> {
        val q = fold(query).trim()
        if (q.isEmpty()) return emptyList()
        val tokens = tokenize(q)
        if (tokens.isEmpty()) return emptyList()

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
                    KIND_NAME -> if (exact) 3f else 2f
                    else -> if (exact) 2.5f else 1.5f
                }
                if (s > arr[ti]) arr[ti] = s
                lo++
            }
        }
        if (scores.isEmpty()) return emptyList()
        val phraseName = exactName[q]
        val phraseKeyword = exactKeyword[q]

        val ranked = ArrayList<Ranked>(scores.size)
        for ((e, arr) in scores) {
            if (arr.any { it == 0f }) continue
            var score = arr.sum()
            if (phraseName != null && e in phraseName) score += 20f
            if (phraseKeyword != null && e in phraseKeyword) score += 12f
            if (names[e].startsWith(q)) score += 4f
            ranked.add(Ranked(e, score, usage(emojis[e])))
        }
        ranked.sortWith(
            compareByDescending<Ranked> { it.score }
                .thenByDescending { it.uses }
                .thenBy { order[it.emoji] },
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

    /**
     * The smiley faces named after [word], for the strip's emoji ([StripEmoji]): emoji whose CLDR name is
     * one word followed by [word] and that CLDR calls a face ("grinning cat" 😺 for "cat", "see-no-evil
     * monkey" 🙈 for "monkey"), in panel order. Names are read in the first language that has one.
     */
    fun facesNamedAfter(word: String): List<String> {
        val w = fold(word).trim()
        if (w.length < 2) return emptyList()
        val faces = exactKeyword[FACE] ?: return emptyList()
        var out: ArrayList<Int>? = null
        var i = lowerBound(w)
        while (i < words.size && words[i] == w) {
            val e = wordEmoji[i]
            val name = names[e]
            val space = name.indexOf(' ')
            if (wordKind[i] == KIND_NAME && space > 0 && space == name.length - w.length - 1 && name.endsWith(w) && e in faces) {
                if (out == null) out = ArrayList(4)
                out.add(e)
            }
            i++
        }
        if (out == null) return emptyList()
        out.sortBy { order[it] }
        return out.map { emojis[it] }
    }

    private class Ranked(val emoji: Int, val score: Float, val uses: Int)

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

        private fun id(emoji: String): Int? {
            ids[emoji]?.let { return it }
            if (order(emoji) == null) return null
            val id = emojis.size
            ids[emoji] = id
            emojis.add(emoji)
            names.add("")
            return id
        }

        /** Adds one kw_<lang>.txt file: emoji TAB name TAB keyword|keyword... */
        fun addKeywords(text: String): Builder {
            for (line in text.lineSequence()) {
                if (line.isEmpty() || line.isCommentLine()) continue
                val parts = line.split('\t')
                if (parts.size < 2) continue
                val e = id(parts[0]) ?: continue
                val name = fold(parts[1])
                if (name.isNotEmpty()) {
                    if (names[e].isEmpty()) names[e] = name
                    exactName.getOrPut(name) { HashSet() }.add(e)
                    for (w in tokenize(name)) entries.add(Triple(w, e, KIND_NAME))
                }
                if (parts.size > 2 && parts[2].isNotEmpty()) {
                    for (kw in parts[2].split('|')) {
                        val k = fold(kw)
                        if (k.isEmpty()) continue
                        exactKeyword.getOrPut(k) { HashSet() }.add(e)
                        for (w in tokenize(k)) entries.add(Triple(w, e, KIND_KEYWORD))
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

        fun build(): EmojiSearch {
            // One entry per (word, emoji), keeping the stronger kind (name beats keyword).
            entries.sortWith(compareBy<Triple<String, Int, Byte>> { it.first }.thenBy { it.second }.thenBy { it.third })
            val sorted = ArrayList<Triple<String, Int, Byte>>(entries.size)
            for (t in entries) {
                val prev = sorted.lastOrNull()
                if (prev != null && prev.first == t.first && prev.second == t.second) continue
                sorted.add(t)
            }
            val orderArr = IntArray(emojis.size) { order(emojis[it]) ?: Int.MAX_VALUE }
            return EmojiSearch(
                emojis = emojis.toTypedArray(),
                order = orderArr,
                words = Array(sorted.size) { sorted[it].first },
                wordEmoji = IntArray(sorted.size) { sorted[it].second },
                wordKind = ByteArray(sorted.size) { sorted[it].third },
                exactName = exactName.mapValues { it.value.toIntArray() },
                exactKeyword = exactKeyword.mapValues { it.value.toIntArray() },
                names = names.toTypedArray(),
            )
        }
    }

    companion object {
        private const val KIND_NAME: Byte = 0
        private const val KIND_KEYWORD: Byte = 1
        /** The CLDR keyword of the face emoji (English keywords are always loaded). */
        private const val FACE = "face"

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
