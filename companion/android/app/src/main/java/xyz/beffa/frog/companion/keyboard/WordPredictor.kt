package xyz.beffa.frog.companion.keyboard

import java.util.Locale
import kotlin.math.exp
import kotlin.math.ln

/** The words before the cursor, as the predictor sees them. Keys are lower-case. */
data class TypingContext(
    /** The word right before the one being typed, or null (after punctuation, at a field start). */
    val previous: String? = null,
    /** The word before [previous], or null. */
    val beforePrevious: String? = null,
    /** True at the start of a sentence: the field start, or after ". ", "! ", "? " or a new line. */
    val sentenceStart: Boolean = false,
) {
    companion object {
        val NONE = TypingContext()
        val START = TypingContext(sentenceStart = true)
    }
}

/**
 * Gboard-style word prediction for one set of languages and one key layout.
 *
 * Each word typed is scored against every dictionary word as P(word | context) x P(typed | word): the
 * language model mixes unigram, bigram and trigram probabilities with the person's own words and word
 * pairs; the error model ([ErrorModel]) prices each slip by key distance. Candidates come from one
 * bounded edit-distance walk over each language's trie, which also yields completions, plus the
 * context's likely next words and the person's own words.
 *
 * Not thread-safe (it reuses its search buffers): [SuggestionEngine] runs it on one worker thread.
 */
class WordPredictor(
    private val lexicons: List<Lexicon>,
    private val history: UserHistory,
    keyLayout: KeyLayout,
) {
    /** What the strip shows for a word being typed. */
    class Result(
        val typed: String,
        /** Best first, cased like [typed], never [typed] itself. */
        val suggestions: List<String>,
        /** What Space will commit instead of [typed], or null. */
        val autoCorrection: String?,
        /** [typed] is a word as written (dictionary or the person's own). */
        val typedIsValid: Boolean,
        /** Emoji for the word (the correction when there is one), best first. */
        val emoji: List<String>,
    ) {
        companion object {
            val EMPTY = Result("", emptyList(), null, false, emptyList())
        }
    }

    private val model = ErrorModel(keyLayout, lexicons.flatMap { lex -> (1..lex.alphabetSize).map { lex.charOf(it) } })
    private val lexToModel: Array<IntArray> = Array(lexicons.size) { lx ->
        val lex = lexicons[lx]
        IntArray(lex.alphabetSize + 1) { code -> if (code == 0) 0 else model.indexOf(lex.charOf(code)) }
    }

    /** ln of each language's share of the recent words: English typing keeps German corrections away. */
    private val languageShare = FloatArray(lexicons.size) {
        when {
            lexicons.size == 1 -> 1f
            it == 0 -> 0.6f
            else -> 0.4f / (lexicons.size - 1)
        }
    }

    // Search state, reused across queries -------------------------------------------------------------
    private val typedIdx = IntArray(MAX_TYPED)
    private val insertCost = FloatArray(MAX_TYPED)
    private var typedLen = 0
    private val rows = Array(MAX_DEPTH + 2) { FloatArray(MAX_TYPED + 1) }
    private val path = IntArray(MAX_DEPTH + 2)
    private var maxChannel = 0f
    private var completionPrefixMax = 0f
    private val collector = Collector(COLLECT)
    private var langPrior = 0f
    private var searchLex = 0

    // Context, resolved per lexicon and cached while it does not change.
    private var contextKey: TypingContext? = null
    private val contextPrev = IntArray(lexicons.size)
    private val contextBigrams = arrayOfNulls<Lexicon.Followers>(lexicons.size)
    private val contextTrigrams = arrayOfNulls<Lexicon.Followers>(lexicons.size)

    private val locale: Locale = SuggestionLanguage.byId(lexicons.firstOrNull()?.language.orEmpty())?.locale ?: Locale.ROOT

    val languages: List<String> get() = lexicons.map { it.language }

    /** Tells the language mix which word was just committed. */
    fun noteCommitted(word: String) {
        if (lexicons.size < 2) return
        val key = UserHistory.keyOf(word)
        var hits = 0
        val hit = BooleanArray(lexicons.size) { lexicons[it].find(key) >= 0 }
        for (h in hit) if (h) hits++
        if (hits == 0 || hits == lexicons.size) return
        for (i in languageShare.indices) {
            languageShare[i] = languageShare[i] * (1 - LANGUAGE_RATE) + (if (hit[i]) LANGUAGE_RATE / hits else 0f)
        }
    }

    // region suggestions

    fun suggest(typed: String, context: TypingContext, allowAutoCorrect: Boolean = true): Result {
        if (typed.isEmpty()) return Result.EMPTY
        val key = UserHistory.keyOf(typed)
        resolveContext(context)

        val valid = validity(typed, key)
        val candidates = HashMap<String, Candidate>()
        if (key.length <= MAX_TYPED && key.none { it.isWhitespace() }) {
            prepareTyped(key)
            for (lx in lexicons.indices) {
                collector.clear()
                searchLexicon(lx)
                collector.drain { word, channel, autoChannel -> offer(candidates, lx, word, channel, autoChannel) }
                offerFollowers(candidates, lx)
            }
            offerHistory(candidates, key)
        }

        val ranked = candidates.values.filter { !it.hidden }.sortedByDescending { it.score }
        val auto = if (allowAutoCorrect) autoCorrection(typed, key, valid, ranked) else null
        val shown = ArrayList<Pair<String, Float>>(ranked.size + 1)
        for (c in ranked) {
            // A word typed right is mostly being completed: other words it might be a slip for come later.
            val score = if (valid.asTyped && !startsWithFolded(c.key, key)) c.score - VALID_TYPED_CORRECTION else c.score
            shown.add(TextRules.matchCase(c.display, typed, locale) to score)
        }
        shown.sortByDescending { it.second }
        // Like Gboard, a valid lower-case word also offers its capitalised form ("pizza" -> "Pizza"), unless
        // it is a word the strip never offers.
        if (valid.asTyped && typed.length > 1 && typed[0].isLowerCase() && candidates[key]?.hidden != true) {
            val typedScore = candidates[key]?.score ?: 0f
            shown.add(typed.replaceFirstChar { it.titlecase(locale) } to typedScore - CAPITAL_VARIANT)
            shown.sortByDescending { it.second }
        }
        val suggestions = ArrayList<String>(MAX_SUGGESTIONS)
        if (auto != null) suggestions.add(auto)
        for ((word, _) in shown) {
            if (suggestions.size >= MAX_SUGGESTIONS) break
            if (word != typed && word !in suggestions) suggestions.add(word)
        }
        val emojiWord = auto ?: typed.takeIf { valid.asTyped }
        return Result(typed, suggestions, auto, valid.asTyped, emojiWord?.let { emojiFor(it) }.orEmpty())
    }

    /**
     * Whether [typed] is a word as written ([validIn] per language), and the casing it should have when
     * only its case is off ("monday" -> "Monday").
     */
    private class Validity(val asTyped: Boolean, val validIn: BooleanArray, val caseCorrection: String?)

    private fun validity(typed: String, key: String): Validity {
        var caseFix: String? = null
        var caseFixCost = Float.MAX_VALUE
        val validIn = BooleanArray(lexicons.size)
        for (lx in lexicons.indices) {
            val lex = lexicons[lx]
            val first = lex.find(key)
            if (first < 0) continue
            for (w in first until lex.sameKeyEnd(first)) {
                val display = lex.display(w)
                if (acceptsCase(display, typed, lex.isLowerCase(w))) {
                    validIn[lx] = true
                    break
                }
                val cost = lex.cost(w) - ln(languageShare[lx])
                if (cost < caseFixCost) {
                    caseFixCost = cost
                    caseFix = display
                }
            }
        }
        val mine = history.word(key)
        val mineValid = mine != null && mine.count >= UserHistory.EXPLICIT && acceptsCase(mine.display, typed, mine.display == key)
        val asTyped = mineValid || validIn.any { it }
        if (!asTyped && mine != null && mine.count >= UserHistory.EXPLICIT) caseFix = mine.display
        return Validity(asTyped, validIn, if (asTyped) null else caseFix)
    }

    /** [word] starts with [prefix], ignoring accents: "schön" continues "schon". */
    private fun startsWithFolded(word: String, prefix: String): Boolean {
        if (word.length < prefix.length) return false
        for (i in prefix.indices) {
            val a = word[i]
            val b = prefix[i]
            if (a != b && ErrorModel.baseOf(a) != ErrorModel.baseOf(b)) return false
        }
        return true
    }

    private fun acceptsCase(display: String, typed: String, lowerCaseEntry: Boolean): Boolean =
        display == typed || lowerCaseEntry ||
            (typed.length > 1 && typed.all { !it.isLetter() || it.isUpperCase() }) ||
            typed == display.replaceFirstChar { it.titlecase(locale) }

    private fun autoCorrection(typed: String, key: String, valid: Validity, ranked: List<Candidate>): String? {
        if (typed.any { it.isDigit() } || typed.count { it.isUpperCase() } >= 2) return null
        // Forced corrections ("im" -> "I'm"), unless the person keeps the word, the context expects it
        // ("feel ill") or it is a word of a language they are typing in more ("i" in Italian).
        for (lx in lexicons.indices) {
            val target = lexicons[lx].whitelisted(key) ?: continue
            if (valid.asTyped) {
                if (history.count(typed) >= UserHistory.EXPLICIT || followsContext(lx, key)) break
                if (lexicons.indices.any { it != lx && valid.validIn[it] && languageShare[it] >= languageShare[lx] }) break
            }
            return TextRules.matchCase(target, typed, locale)
        }
        if (valid.asTyped) return null
        valid.caseCorrection?.let { return TextRules.matchCase(it, typed, locale) }
        if (typed.length > MAX_TYPED) return null
        val limit = autoChannelLimit(typed.length)
        val floor = OOV_BASE - OOV_PER_CHAR * typed.length
        var best: Candidate? = null
        for (c in ranked) {
            if (c.autoChannel > limit || c.blocked) continue
            val s = c.lm - c.autoChannel
            if (s >= floor && (best == null || s > best.lm - best.autoChannel)) best = c
        }
        val word = best?.display ?: return null
        return TextRules.matchCase(word, typed, locale).takeIf { it != typed }
    }

    private fun followsContext(lx: Int, key: String): Boolean {
        val followers = contextBigrams[lx] ?: return false
        if (contextPrev[lx] < 0) return false
        return costOf(followers, lexicons[lx].find(key)) != null
    }

    private fun autoChannelLimit(length: Int): Float = when {
        length <= 1 -> 0.6f
        length == 2 -> 1.0f
        length == 3 -> 3.0f
        length == 4 -> 3.5f
        length <= 7 -> 5.0f
        else -> 6.5f
    }

    private fun prepareTyped(key: String) {
        typedLen = key.length
        for (i in 0 until typedLen) typedIdx[i] = model.indexOf(key[i])
        for (i in 0 until typedLen) insertCost[i] = model.insertion(typedIdx, typedLen, i)
        maxChannel = when {
            typedLen <= 2 -> 3.6f
            typedLen <= 4 -> 5.0f
            typedLen <= 7 -> 6.5f
            else -> 7.5f
        }
        completionPrefixMax = when {
            typedLen <= 2 -> 0.6f
            typedLen == 3 -> 3.0f
            else -> 4.0f
        }
    }

    private fun searchLexicon(lx: Int) {
        searchLex = lx
        langPrior = ln(languageShare[lx])
        val row0 = rows[0]
        row0[0] = 0f
        for (i in 1..typedLen) row0[i] = row0[i - 1] + insertCost[i - 1]
        visitChildren(lexicons[lx], lexToModel[lx], 0, 0, lexicons[lx].size)
    }

    private fun visitChildren(lex: Lexicon, map: IntArray, node: Int, depth: Int, end: Int) {
        var t = lex.nodeStart[node]
        while (t < end && lex.keyLength(t) == depth) t++
        if (t >= end) return
        var child = node + 1
        while (child != -1) {
            val next = lex.nodeNext[child]
            visit(lex, map, child, depth + 1, if (next != -1) lex.nodeStart[next] else end)
            child = next
        }
    }

    /** One step of the edit-distance walk: row [d] aligns the typed word with the trie path to [node]. */
    private fun visit(lex: Lexicon, map: IntArray, node: Int, d: Int, end: Int) {
        val c = map[lex.nodeCode[node].toInt() and 0xFF]
        path[d] = c
        val pc = if (d >= 2) path[d - 1] else 0
        val prev = rows[d - 1]
        val cur = rows[d]
        val n = typedLen
        val omit = model.omission(c, pc)
        cur[0] = prev[0] + omit + if (d == 1) ErrorModel.FIRST_LETTER else 0f
        var rowMin = cur[0]
        val digraphFirst = model.digraphFirst(c)
        for (i in 1..n) {
            val t = typedIdx[i - 1]
            var v = prev[i - 1] + model.substitution(t, c)
            if (d == 1 && i == 1 && t != c) v += ErrorModel.FIRST_LETTER
            val o = prev[i] + omit
            if (o < v) v = o
            val ins = cur[i - 1] + insertCost[i - 1]
            if (ins < v) v = ins
            if (i >= 2 && d >= 2 && t == pc && typedIdx[i - 2] == c && t != c) {
                val tr = rows[d - 2][i - 2] + ErrorModel.TRANSPOSITION
                if (tr < v) v = tr
            }
            if (digraphFirst != 0 && i >= 2 && typedIdx[i - 2] == digraphFirst && t == model.digraphSecond(c)) {
                val dg = prev[i - 2] + model.digraph(c)
                if (dg < v) v = dg
            }
            cur[i] = v
            if (v < rowMin) rowMin = v
        }
        val channel = cur[n]
        if (channel <= maxChannel) {
            var w = lex.nodeStart[node]
            while (w < end && lex.keyLength(w) == d) {
                collector.offer(w, channel, channel, langPrior - lex.cost(w) - channel)
                w++
            }
        }
        if (channel <= completionPrefixMax) scanCompletions(lex, node, d, end, channel)
        if (rowMin > maxChannel || d >= MAX_DEPTH) return
        visitChildren(lex, map, node, d, end)
    }

    /** Offers the longer words under [node] as completions of a typed word that ends here. */
    private fun scanCompletions(lex: Lexicon, node: Int, d: Int, end: Int, prefixCost: Float) {
        val autoAllowed = typedLen >= AUTO_COMPLETION_MIN
        var w = lex.nodeStart[node]
        while (w < end) {
            val rest = lex.keyLength(w) - d
            if (rest > 0) {
                val channel = prefixCost + COMPLETION_PER_CHAR * rest
                val prelim = langPrior - lex.cost(w) - channel
                if (prelim > collector.threshold) {
                    val auto = if (autoAllowed) prefixCost + AUTO_COMPLETION_BASE + AUTO_COMPLETION_PER_CHAR * rest else NO_AUTO
                    collector.offer(w, channel, auto, prelim)
                }
            }
            w++
        }
    }

    /** The context's likely next words that fit what was typed ("how are y" -> "you"). */
    private fun offerFollowers(candidates: HashMap<String, Candidate>, lx: Int) {
        val lex = lexicons[lx]
        for (list in arrayOf(contextTrigrams[lx], contextBigrams[lx])) {
            if (list == null) continue
            for (i in 0 until list.count) {
                val w = list.word(i)
                val (channel, auto) = channelTo(lex.key(w))
                if (channel <= maxChannel) offer(candidates, lx, w, channel, auto)
            }
        }
    }

    /** The person's own words that fit what was typed, including words no dictionary has. */
    private fun offerHistory(candidates: HashMap<String, Candidate>, key: String) {
        val first = key[0]
        history.forEachWord { wordKey, word ->
            if (word.count < 1 || wordKey.length + 2 < key.length) return@forEachWord
            if (wordKey[0] != first && !model.isNeighbour(model.indexOf(wordKey[0]), model.indexOf(first))) return@forEachWord
            if (candidates.containsKey(wordKey)) return@forEachWord
            val (channel, auto) = channelTo(wordKey)
            if (channel > maxChannel) return@forEachWord
            // Words a dictionary knows are scored through it; this adds only the person's own words.
            var inLexicon = false
            for (lx in lexicons.indices) {
                val w = lexicons[lx].find(wordKey)
                if (w >= 0) {
                    inLexicon = true
                    offer(candidates, lx, w, channel, auto)
                }
            }
            if (!inLexicon && word.count >= 1) {
                val c = Candidate(word.display, wordKey)
                c.channel = channel
                c.autoChannel = auto
                c.lm = ln(personalProbability(wordKey))
                c.score = c.lm - channel
                candidates[wordKey] = c
            }
        }
    }

    /** Channel cost of typing the current word for [key], as a whole word and as a completion. */
    private fun channelTo(key: String): Pair<Float, Float> {
        val n = typedLen
        if (key.length > MAX_DEPTH) return NO_AUTO to NO_AUTO
        val row0 = rows[0]
        row0[0] = 0f
        for (i in 1..n) row0[i] = row0[i - 1] + insertCost[i - 1]
        var completion = NO_AUTO
        var completionAuto = NO_AUTO
        for (d in 1..key.length) {
            val c = model.indexOf(key[d - 1])
            path[d] = c
            val pc = if (d >= 2) path[d - 1] else 0
            val prev = rows[d - 1]
            val cur = rows[d]
            val omit = model.omission(c, pc)
            cur[0] = prev[0] + omit + if (d == 1) ErrorModel.FIRST_LETTER else 0f
            val digraphFirst = model.digraphFirst(c)
            for (i in 1..n) {
                val t = typedIdx[i - 1]
                var v = prev[i - 1] + model.substitution(t, c)
                if (d == 1 && i == 1 && t != c) v += ErrorModel.FIRST_LETTER
                v = minOf(v, prev[i] + omit, cur[i - 1] + insertCost[i - 1])
                if (i >= 2 && d >= 2 && t == pc && typedIdx[i - 2] == c && t != c) v = minOf(v, rows[d - 2][i - 2] + ErrorModel.TRANSPOSITION)
                if (digraphFirst != 0 && i >= 2 && typedIdx[i - 2] == digraphFirst && t == model.digraphSecond(c)) v = minOf(v, prev[i - 2] + model.digraph(c))
                cur[i] = v
            }
            val rest = key.length - d
            if (rest > 0 && cur[n] <= completionPrefixMax) {
                completion = minOf(completion, cur[n] + COMPLETION_PER_CHAR * rest)
                if (n >= AUTO_COMPLETION_MIN) completionAuto = minOf(completionAuto, cur[n] + AUTO_COMPLETION_BASE + AUTO_COMPLETION_PER_CHAR * rest)
            }
        }
        val whole = rows[key.length][n]
        return minOf(whole, completion) to minOf(whole, completionAuto)
    }

    private fun offer(candidates: HashMap<String, Candidate>, lx: Int, w: Int, channel: Float, autoChannel: Float) {
        val lex = lexicons[lx]
        val display = lex.display(w)
        val key = UserHistory.keyOf(display)
        val lm = ln(languageModel(lx, w, key))
        val score = lm - channel
        val hidden = lex.isOffensive(w) || history.isBlocked(key)
        val existing = candidates[key]
        // "us" and "US" share a key: the likelier one is shown. A word one language flags as offensive
        // ("after" in German) never hides the same word of another language.
        if (existing == null || (if (hidden != existing.hidden) !hidden else score > existing.score)) {
            val c = existing ?: Candidate(display, key).also { candidates[key] = it }
            c.display = display
            c.channel = channel
            c.autoChannel = minOf(autoChannel, existing?.autoChannel ?: NO_AUTO)
            c.lm = lm
            c.score = score
            c.hidden = hidden
            c.blocked = hidden
        } else if (autoChannel < existing.autoChannel) {
            existing.autoChannel = autoChannel
        }
    }

    /** P(word | context) for word [w] of lexicon [lx], mixed with the person's own use of it. */
    private fun languageModel(lx: Int, w: Int, key: String): Float {
        val uni = exp(-lexicons[lx].cost(w))
        val bigrams = contextBigrams[lx]
        val trigrams = contextTrigrams[lx]
        val bi = bigrams?.let { costOf(it, w) }?.let { exp(-it) } ?: 0f
        val tri = trigrams?.let { costOf(it, w) }?.let { exp(-it) } ?: 0f
        val p = when {
            trigrams != null -> 0.25f * uni + 0.35f * bi + 0.4f * tri
            bigrams != null -> 0.4f * uni + 0.6f * bi
            else -> uni
        }
        return p * languageShare[lx] + personalProbability(key)
    }

    private fun costOf(list: Lexicon.Followers, w: Int): Float? {
        if (w < 0) return null
        for (i in 0 until list.count) if (list.word(i) == w) return list.cost(i)
        return null
    }

    private fun personalProbability(key: String): Float {
        var p = 0f
        val count = history.word(key)?.count ?: 0
        if (count > 0) p += USER_WEIGHT * count / (history.total + USER_SMOOTHING)
        val prev = contextKey?.previous
        if (prev != null) {
            val pair = history.pairCount(prev, key)
            if (pair > 0) p += USER_PAIR_WEIGHT * pair / (history.followerTotal(prev) + 2f)
        }
        return p
    }

    private fun resolveContext(context: TypingContext) {
        if (context == contextKey) return
        contextKey = context
        for (lx in lexicons.indices) {
            val lex = lexicons[lx]
            val prev = context.previous?.let { lex.find(UserHistory.keyOf(it)) } ?: -1
            val prev2 = context.beforePrevious?.let { lex.find(UserHistory.keyOf(it)) } ?: -1
            contextPrev[lx] = prev
            contextBigrams[lx] = when {
                prev >= 0 -> lex.followers(prev)
                context.sentenceStart -> lex.followers(-1)
                else -> null
            }
            contextTrigrams[lx] = lex.followers(prev2, prev)
        }
    }

    // endregion

    // region next word and emoji

    /** The [limit] most likely next words after [context], best first ("how are" -> "you", "things"). */
    fun predict(context: TypingContext, limit: Int = 3): List<String> {
        resolveContext(context)
        val scores = HashMap<String, Float>()
        val shown = HashMap<String, String>()
        fun add(display: String, p: Float) {
            val key = UserHistory.keyOf(display)
            if (history.isBlocked(key)) return
            scores[key] = (scores[key] ?: 0f) + p
            shown.putIfAbsent(key, display)
        }
        for (lx in lexicons.indices) {
            val lex = lexicons[lx]
            val share = languageShare[lx]
            val tri = contextTrigrams[lx]
            val bi = contextBigrams[lx]
            val triWeight = if (tri != null) 0.55f else 0f
            val biWeight = if (bi != null) 1f - triWeight else 0f
            tri?.let { for (i in 0 until it.count) if (predictable(lex, it.word(i))) add(lex.display(it.word(i)), share * triWeight * exp(-it.cost(i))) }
            bi?.let { for (i in 0 until it.count) if (predictable(lex, it.word(i))) add(lex.display(it.word(i)), share * biWeight * exp(-it.cost(i))) }
        }
        context.previous?.let { prev ->
            val total = history.followerTotal(prev)
            history.followers(prev).forEach { (key, count) ->
                if (count >= 2) add(history.word(key)?.display ?: key, USER_PAIR_WEIGHT * count / (total + 2f))
            }
        }
        // Back off to the most common words so the strip keeps three predictions.
        val primary = lexicons.firstOrNull()
        var rank = 0
        while (primary != null && scores.size < limit && rank < primary.size) {
            val w = primary.wordByRank(rank++)
            if (predictable(primary, w)) add(primary.display(w), 1e-6f * exp(-primary.cost(w)))
        }
        return scores.entries.sortedByDescending { it.value }.take(limit).map { shown.getValue(it.key) }
    }

    private fun predictable(lex: Lexicon, w: Int): Boolean = !lex.isOffensive(w) && !lex.isName(w)

    /** Emoji for [word] ("pizza" -> 🍕), from the first language that has some. */
    fun emojiFor(word: String): List<String> {
        val key = UserHistory.keyOf(word)
        for (lex in lexicons) {
            val list = lex.emojiFor(key)
            if (list.isNotEmpty()) return list
        }
        return emptyList()
    }

    // endregion

    private class Candidate(var display: String, val key: String) {
        var channel = 0f
        var autoChannel = NO_AUTO
        var lm = 0f
        var score = 0f
        var hidden = false
        var blocked = false
    }

    /** Keeps the [capacity] best (word, channel) pairs of one lexicon walk without allocating. */
    private class Collector(private val capacity: Int) {
        private val words = IntArray(capacity)
        private val channels = FloatArray(capacity)
        private val autos = FloatArray(capacity)
        private val scores = FloatArray(capacity)
        private var size = 0
        private var worst = 0

        /** Scores at or below this cannot get in. */
        var threshold = Float.NEGATIVE_INFINITY
            private set

        fun clear() {
            size = 0
            threshold = Float.NEGATIVE_INFINITY
        }

        fun offer(word: Int, channel: Float, auto: Float, score: Float) {
            for (i in 0 until size) {
                if (words[i] == word) {
                    if (auto < autos[i]) autos[i] = auto
                    if (score > scores[i]) {
                        scores[i] = score
                        channels[i] = channel
                        if (i == worst) findWorst()
                    }
                    return
                }
            }
            if (size < capacity) {
                words[size] = word
                channels[size] = channel
                autos[size] = auto
                scores[size] = score
                size++
                if (size == capacity) findWorst()
                return
            }
            if (score <= threshold) return
            words[worst] = word
            channels[worst] = channel
            autos[worst] = auto
            scores[worst] = score
            findWorst()
        }

        private fun findWorst() {
            var w = 0
            for (i in 1 until size) if (scores[i] < scores[w]) w = i
            worst = w
            threshold = if (size == capacity) scores[w] else Float.NEGATIVE_INFINITY
        }

        fun drain(action: (word: Int, channel: Float, auto: Float) -> Unit) {
            for (i in 0 until size) action(words[i], channels[i], autos[i])
            size = 0
        }
    }

    companion object {
        const val MAX_TYPED = 32
        private const val MAX_DEPTH = 48
        private const val COLLECT = 24
        private const val MAX_SUGGESTIONS = 4

        private const val COMPLETION_PER_CHAR = 0.2f
        private const val AUTO_COMPLETION_MIN = 4
        private const val AUTO_COMPLETION_BASE = 1.0f
        private const val AUTO_COMPLETION_PER_CHAR = 0.6f
        private const val NO_AUTO = 1e9f

        /** ln P that a typed string nobody knows was meant as is: falls with its length. */
        private const val OOV_BASE = -6.5f
        private const val OOV_PER_CHAR = 1.6f

        /** How far a valid word's capitalised variant ranks below it ("pizza" -> "Pizza" in the centre). */
        private const val CAPITAL_VARIANT = 0.7f

        /** How far other words rank down when the typed word is valid and they don't continue it. */
        private const val VALID_TYPED_CORRECTION = 2.5f

        private const val USER_WEIGHT = 0.3f
        private const val USER_SMOOTHING = 200f
        private const val USER_PAIR_WEIGHT = 0.5f
        private const val LANGUAGE_RATE = 0.2f
    }
}
