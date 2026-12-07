package xyz.beffa.frog.companion.keyboard

import android.content.Context
import xyz.beffa.frog.companion.keyboard.glide.GlideLexicon
import java.util.Locale
import kotlin.math.abs
import kotlin.math.min

/**
 * Fast on-device word predictor and autocorrector. Combines bundled frequency wordlists per language,
 * umlaut-aware matching (`ue` -> `ü`, `ae` -> `ä`, `oe` -> `ö`), Damerau-Levenshtein fuzzy typo
 * correction, and common next-word bigrams so recommendations work reliably on every phone even when
 * Android's system spell checker is disabled or returns no prefix completions.
 */
class WordPredictor(
    private val dicts: Map<String, LanguageDict>,
    private val bigrams: Map<String, Map<String, List<String>>> = DEFAULT_BIGRAMS,
) {
    data class Entry(val word: String, val lower: String, val folded: String, val rank: Int)

    class LanguageDict(words: List<String>) {
        val entries: List<Entry> = words.mapIndexedNotNull { rank, raw ->
            val w = raw.trim()
            if (w.isEmpty()) null else Entry(w, w.lowercase(Locale.ROOT), fold(w), rank)
        }
        private val byExact = HashMap<String, Entry>(entries.size * 2)
        private val byFolded = HashMap<String, MutableList<Entry>>(entries.size)
        private val byPrefix1 = HashMap<Char, MutableList<Entry>>(32)
        private val byPrefix2 = HashMap<String, MutableList<Entry>>(512)
        private val byLen = HashMap<Int, MutableList<Entry>>(24)

        init {
            for (e in entries) {
                byExact.putIfAbsent(e.lower, e)
                byFolded.getOrPut(e.folded) { ArrayList(2) }.add(e)
                val f = e.folded
                if (f.isNotEmpty()) byPrefix1.getOrPut(f[0]) { ArrayList() }.add(e)
                if (f.length >= 2) byPrefix2.getOrPut(f.substring(0, 2)) { ArrayList() }.add(e)
                byLen.getOrPut(f.length) { ArrayList() }.add(e)
            }
        }

        fun contains(word: String): Boolean = byExact.containsKey(word.lowercase(Locale.ROOT))

        fun exactEntry(word: String): Entry? = byExact[word.lowercase(Locale.ROOT)]

        /** Diacritic / umlaut matches, e.g. "fuer" -> "für", "uber" -> "über", "zuerich" -> "Zürich". */
        fun foldedMatches(typed: String): List<Entry> {
            val f = fold(typed)
            val direct = byFolded[f].orEmpty()
            val expanded = umlautVariants(f).flatMap { byFolded[it].orEmpty() }
            return (direct + expanded).distinctBy { it.lower }
        }

        /** Highest-frequency completions starting with [typed] (exact or folded prefix). */
        fun prefixCompletions(typed: String, limit: Int): List<Entry> {
            val f = fold(typed)
            if (f.isEmpty()) return emptyList()
            val bucket = when {
                f.length >= 2 -> byPrefix2[f.substring(0, 2)]
                else -> byPrefix1[f[0]]
            } ?: return emptyList()
            val out = ArrayList<Entry>(limit)
            for (e in bucket) {
                if (e.folded.length >= f.length && e.folded.startsWith(f) && e.lower != typed.lowercase(Locale.ROOT)) {
                    out.add(e)
                    if (out.size >= limit) break
                }
            }
            return out
        }

        /** Closest dictionary words within Damerau-Levenshtein distance 1 (or 2 for longer words). */
        fun fuzzyMatches(typed: String, limit: Int): List<Pair<Entry, Int>> {
            val f = fold(typed)
            if (f.length < 2) return emptyList()
            val maxDist = if (f.length >= 5) 2 else 1
            val candidates = ArrayList<Pair<Entry, Int>>()
            for (len in (f.length - maxDist)..(f.length + maxDist)) {
                val list = byLen[len] ?: continue
                for (e in list) {
                    if (e.folded == f) continue
                    // Quick first-letter filter for distance 1 unless first two chars could be transposed.
                    if (maxDist == 1 && e.folded[0] != f[0] && (f.length < 2 || e.folded[0] != f[1]) && e.folded.getOrNull(1) != f[0]) {
                        continue
                    }
                    val d = damerauDistance(f, e.folded, maxDist)
                    if (d in 1..maxDist) candidates.add(e to d)
                }
            }
            return candidates
                .sortedWith(compareBy<Pair<Entry, Int>> { it.second }.thenBy { it.first.rank })
                .take(limit)
        }
    }

    data class Result(
        val suggestions: List<String>,
        val autoCorrection: String?,
    )

    /**
     * Suggests completions and typo corrections for [typed] across [languages] (first language is
     * primary and wins ties). Returns up to 2 recommendations plus an optional confident autocorrection.
     */
    fun suggest(
        typed: String,
        languages: List<String>,
        locale: Locale,
        learnedCount: Int = 0,
        learnedCompletions: List<String> = emptyList(),
        spellerCheck: TextRules.Check? = null,
    ): Result {
        if (typed.isEmpty()) return Result(emptyList(), null)
        val activeDicts = languages.mapNotNull { dicts[it] }
        val inAnyDict = activeDicts.any { it.contains(typed) }
        val lower = typed.lowercase(Locale.ROOT)
        val scored = LinkedHashMap<String, Int>() // lower -> best score (lower is better)
        val canonical = HashMap<String, String>() // lower -> display word

        fun offer(word: String, score: Int) {
            if (word.isBlank()) return
            val w = applyCase(word, typed, locale)
            if (w == typed) return
            val key = w.lowercase(Locale.ROOT)
            val prev = scored[key]
            if (prev == null || score < prev) {
                scored[key] = score
                canonical[key] = w
            }
        }

        // 1. User's own learned completions rank right near the top.
        learnedCompletions.forEachIndexed { idx, w -> offer(w, 80 + idx * 40) }

        // 2. Exact diacritic / umlaut restoration (e.g. "fur" / "fuer" -> "für", "uber" -> "über").
        var umlautFix: String? = null
        activeDicts.forEachIndexed { langIdx, dict ->
            val langPenalty = langIdx * 220
            val folded = dict.foldedMatches(typed)
            for (e in folded) {
                if (e.lower != lower) {
                    val sc = 40 + langPenalty + e.rank / 25
                    offer(e.word, sc)
                    if (umlautFix == null && !inAnyDict && learnedCount < 2 && typed.length >= 3) {
                        umlautFix = applyCase(e.word, typed, locale)
                    }
                }
            }
        }

        // 3. Prefix completions (like Gboard: "tom" -> "tomorrow", "dan" -> "danke").
        var hasPrefixCompletion = false
        activeDicts.forEachIndexed { langIdx, dict ->
            val langPenalty = langIdx * 240
            for (e in dict.prefixCompletions(typed, 6)) {
                hasPrefixCompletion = true
                offer(e.word, 110 + langPenalty + e.rank / 6)
            }
        }

        // 4. Android system spell checker suggestions (when available).
        val spellerFix = TextRules.autocorrection(typed, spellerCheck, learnedCount, locale)
        spellerCheck?.takeIf { it.word == typed && !it.inDictionary }?.suggestions.orEmpty()
            .forEachIndexed { i, s -> offer(s, 90 + i * 60) }

        // 5. Offline fuzzy typo correction (also backfills slot 3 when fewer than 2 candidates exist).
        val spellerKnowsWord = spellerCheck?.word == typed && spellerCheck.inDictionary
        var fuzzyFix: String? = null
        if (typed.length >= 2 && typed.none { it.isDigit() }) {
            val typedFolded = fold(typed)
            val typedFoldedLen = typedFolded.length
            var bestFuzzyScore = Int.MAX_VALUE
            activeDicts.forEachIndexed { langIdx, dict ->
                val langPenalty = langIdx * 260
                for ((e, dist) in dict.fuzzyMatches(typed, 4)) {
                    val isShorter = e.folded.length < typedFoldedLen
                    // Never truncate a live prefix like "tom" (for "tomorrow") into a shorter word like "to".
                    if (isShorter && (hasPrefixCompletion || typedFoldedLen < 4)) continue
                    val lengthPenalty = if (isShorter) 60 else 0
                    val base = if (inAnyDict) 260 else if (dist == 1) 70 else 280
                    val sc = base + lengthPenalty + langPenalty + e.rank / 10
                    offer(e.word, sc)
                    // Only auto-correct high-confidence typos (common word or adjacent transposition) and never
                    // override a word Android's own spell checker confirmed as valid.
                    val isHighConfidence = e.rank < 450 || isAdjacentTransposition(typedFolded, e.folded)
                    val canAuto = !inAnyDict && !spellerKnowsWord && dist == 1 && isHighConfidence &&
                        (!isShorter || typedFoldedLen >= 4) && !hasPrefixCompletion
                    if (canAuto && sc < bestFuzzyScore && learnedCount < 2) {
                        bestFuzzyScore = sc
                        fuzzyFix = applyCase(e.word, typed, locale)
                    }
                }
            }
        }

        // Backfill capitalized form (e.g. "tom" -> "Tom") when still short of 2 suggestions, like Gboard.
        val topList = scored.entries.sortedBy { it.value }.mapNotNull { canonical[it.key] }.take(2).toMutableList()
        if (topList.size < 2 && typed.length >= 2 && typed.first().isLowerCase()) {
            val titled = typed.replaceFirstChar { it.titlecase(locale) }
            if (titled != typed && titled !in topList) topList.add(titled)
        }
        val top = topList.take(2)
        val auto = when {
            inAnyDict || learnedCount >= 2 || typed.length < 2 || typed.any { it.isDigit() } -> null
            umlautFix != null -> umlautFix
            spellerFix != null -> spellerFix
            fuzzyFix != null -> fuzzyFix
            else -> null
        }
        return Result(top, auto)
    }

    /** Next-word suggestions right after a space (e.g., "how " -> "are", "to", "much"). */
    fun nextWords(previousWord: String, languages: List<String>, userNext: List<String> = emptyList()): List<String> {
        val prev = previousWord.trim().lowercase(Locale.ROOT)
        if (prev.isEmpty()) return emptyList()
        val out = LinkedHashSet<String>()
        userNext.forEach { if (it.isNotBlank()) out.add(it) }
        for (lang in languages) {
            bigrams[lang]?.get(prev)?.forEach { out.add(it) }
            if (out.size >= 3) break
        }
        return out.take(3)
    }

    /**
     * The loaded words of [lang] for glide typing, with a frequency from each word's rank, or null when
     * that language isn't loaded. Glide reads the dictionary only through this adapter, so a new
     * dictionary format needs only a new body here. Safe from any thread: it reads immutable entries.
     */
    fun glideLexicon(lang: String): GlideLexicon? {
        val dict = dicts[lang] ?: return null
        if (dict.entries.isEmpty()) return null
        return GlideLexicon { action -> for (e in dict.entries) action(e.word, GlideLexicon.frequencyForRank(e.rank)) }
    }

    private fun applyCase(suggestion: String, typed: String, locale: Locale): String = when {
        typed.length > 1 && typed.all { !it.isLetter() || it.isUpperCase() } -> suggestion.uppercase(locale)
        typed.firstOrNull()?.isUpperCase() == true -> suggestion.replaceFirstChar { it.titlecase(locale) }
        // Preserve natural capitalization of German nouns (e.g. "Haus", "Zürich") when user typed lowercase.
        else -> suggestion
    }

    /** True when [a] and [b] differ by swapping one adjacent pair of letters (e.g. "teh" <-> "the"). */
    private fun isAdjacentTransposition(a: String, b: String): Boolean {
        if (a.length != b.length || a.length < 2) return false
        var i = 0
        while (i < a.length && a[i] == b[i]) i++
        if (i >= a.length - 1) return false
        if (a[i] != b[i + 1] || a[i + 1] != b[i]) return false
        var j = i + 2
        while (j < a.length) {
            if (a[j] != b[j]) return false
            j++
        }
        return true
    }

    companion object {
        fun loadFromAssets(context: Context): WordPredictor {
            val loaded = HashMap<String, LanguageDict>()
            for (lang in listOf("en", "de", "fr", "es", "it", "pt", "nl")) {
                val words = runCatching {
                    context.assets.open("dict/$lang.txt").bufferedReader().useLines { lines ->
                        lines.map { it.trim() }.filter { it.isNotEmpty() }.toList()
                    }
                }.getOrDefault(emptyList())
                if (words.isNotEmpty()) loaded[lang] = LanguageDict(words)
            }
            return WordPredictor(loaded)
        }

        fun fold(s: String): String = buildString(s.length) {
            for (c in s.lowercase(Locale.ROOT)) {
                append(
                    when (c) {
                        'ä', 'à', 'á', 'â', 'ã', 'å', 'ā' -> 'a'
                        'ö', 'ò', 'ó', 'ô', 'õ', 'ø', 'ō' -> 'o'
                        'ü', 'ù', 'ú', 'û', 'ū' -> 'u'
                        'é', 'è', 'ê', 'ë', 'ē', 'ę', 'ė' -> 'e'
                        'í', 'ì', 'î', 'ï', 'ī', 'į' -> 'i'
                        'ç', 'ć', 'č' -> 'c'
                        'ñ', 'ń' -> 'n'
                        'ś', 'š' -> 's'
                        'ß' -> "ss"
                        'ž', 'ź', 'ż' -> 'z'
                        'ÿ', 'ý' -> 'y'
                        'ł' -> 'l'
                        else -> c
                    },
                )
            }
        }

        /** Maps ASCII German digraphs (`ae`/`oe`/`ue`) back to folded vowels so `fuer` matches `für`. */
        private fun umlautVariants(folded: String): List<String> {
            if (!folded.contains("ae") && !folded.contains("oe") && !folded.contains("ue")) return emptyList()
            val out = ArrayList<String>(2)
            val replaced = folded.replace("ae", "a").replace("oe", "o").replace("ue", "u")
            if (replaced != folded) out.add(replaced)
            return out
        }

        /** Optimal String Alignment (Damerau-Levenshtein) bounded by [maxDist]. */
        fun damerauDistance(a: String, b: String, maxDist: Int): Int {
            val la = a.length
            val lb = b.length
            if (abs(la - lb) > maxDist) return maxDist + 1
            val prev2 = IntArray(lb + 1)
            var prev = IntArray(lb + 1) { it }
            var curr = IntArray(lb + 1)
            for (i in 1..la) {
                curr[0] = i
                var rowMin = i
                for (j in 1..lb) {
                    val cost = if (a[i - 1] == b[j - 1]) 0 else 1
                    var v = min(min(prev[j] + 1, curr[j - 1] + 1), prev[j - 1] + cost)
                    if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) {
                        v = min(v, prev2[j - 2] + 1)
                    }
                    curr[j] = v
                    if (v < rowMin) rowMin = v
                }
                if (rowMin > maxDist) return maxDist + 1
                System.arraycopy(prev, 0, prev2, 0, lb + 1)
                val tmp = prev
                prev = curr
                curr = tmp
            }
            return prev[lb]
        }

        private val DEFAULT_BIGRAMS: Map<String, Map<String, List<String>>> = mapOf(
            "en" to mapOf(
                "i" to listOf("am", "have", "will"),
                "i'm" to listOf("on", "not", "just"),
                "you" to listOf("can", "are", "have"),
                "we" to listOf("can", "are", "have"),
                "it" to listOf("is", "was", "works"),
                "this" to listOf("is", "was", "one"),
                "that" to listOf("is", "was", "would"),
                "how" to listOf("are", "to", "much"),
                "what" to listOf("is", "are", "time"),
                "where" to listOf("are", "is", "do"),
                "when" to listOf("are", "do", "can"),
                "can" to listOf("you", "we", "I"),
                "do" to listOf("you", "not", "we"),
                "did" to listOf("you", "not", "it"),
                "are" to listOf("you", "we", "they"),
                "thank" to listOf("you", "goodness", "God"),
                "thanks" to listOf("for", "a", "so"),
                "good" to listOf("morning", "night", "luck"),
                "see" to listOf("you", "if", "what"),
                "let" to listOf("me", "us", "you"),
                "let's" to listOf("do", "go", "meet"),
                "on" to listOf("my", "the", "it"),
                "in" to listOf("the", "a", "my"),
                "for" to listOf("the", "you", "me"),
                "with" to listOf("you", "the", "me"),
                "sounds" to listOf("good", "great", "like"),
                "no" to listOf("problem", "worries", "way"),
                "of" to listOf("course", "the", "us"),
                "a" to listOf("lot", "few", "little"),
            ),
            "de" to mapOf(
                "ich" to listOf("bin", "habe", "kann"),
                "du" to listOf("bist", "hast", "kannst"),
                "wir" to listOf("sind", "haben", "können"),
                "es" to listOf("ist", "war", "gibt"),
                "das" to listOf("ist", "war", "kann"),
                "wie" to listOf("geht", "viel", "lange"),
                "was" to listOf("ist", "machst", "gibt"),
                "wo" to listOf("bist", "ist", "sind"),
                "wann" to listOf("bist", "kommst", "wollen"),
                "guten" to listOf("Morgen", "Tag", "Abend"),
                "gute" to listOf("Nacht", "Idee", "Fahrt"),
                "vielen" to listOf("Dank", "Grüßen", "Leuten"),
                "danke" to listOf("dir", "für", "schön"),
                "bis" to listOf("bald", "später", "morgen"),
                "alles" to listOf("klar", "gut", "Gute"),
                "kein" to listOf("Problem", "Stress", "Ding"),
                "hast" to listOf("du", "Zeit", "noch"),
                "bist" to listOf("du", "schon", "noch"),
                "kannst" to listOf("du", "mir", "mal"),
                "können" to listOf("wir", "Sie", "das"),
                "in" to listOf("der", "Ordnung", "dem"),
                "auf" to listOf("dem", "der", "jeden"),
                "mit" to listOf("dir", "dem", "der"),
                "für" to listOf("die", "dich", "das"),
            ),
            "fr" to mapOf(
                "je" to listOf("suis", "vais", "peux"),
                "tu" to listOf("es", "as", "peux"),
                "on" to listOf("est", "peut", "se"),
                "c'est" to listOf("bon", "bien", "super"),
                "merci" to listOf("beaucoup", "pour", "bien"),
                "à" to listOf("bientôt", "demain", "plus"),
                "bonne" to listOf("journée", "soirée", "nuit"),
            ),
            "es" to mapOf(
                "buenos" to listOf("días", "momentos", "amigos"),
                "buenas" to listOf("tardes", "noches", "noticias"),
                "muchas" to listOf("gracias", "veces", "cosas"),
                "hasta" to listOf("luego", "mañana", "pronto"),
                "cómo" to listOf("estás", "vas", "te"),
            ),
        )
    }
}
