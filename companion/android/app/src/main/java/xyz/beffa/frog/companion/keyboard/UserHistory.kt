package xyz.beffa.frog.companion.keyboard

import java.util.Locale

/**
 * What this person typed, kept on the phone only: words with how often and how they write them
 * ("Tillo", "iPhone"), which word followed which, and suggestions they removed. Feeds completions,
 * corrections into their own words, next-word predictions, and keeps autocorrect off words they use.
 *
 * Not thread-safe: the suggestion worker owns it. [encodeWords], [encodePairs] and [encodeBlocked] are
 * the storage format; [decode] also reads the older "word<TAB>count" lines.
 */
class UserHistory(
    private val maxWords: Int = 3_000,
    private val maxPairs: Int = 5_000,
    private val maxBlocked: Int = 1_000,
) {
    class Word(var display: String, var count: Int)

    private val words = HashMap<String, Word>()
    private val pairs = HashMap<String, HashMap<String, Int>>()
    private var pairCount = 0
    private val blocked = LinkedHashSet<String>()

    /** Sum of all word counts, for turning counts into probabilities. */
    var total = 0
        private set

    val wordCount: Int get() = words.size

    fun count(word: String): Int = words[keyOf(word)]?.count ?: 0

    fun word(key: String): Word? = words[key]

    fun forEachWord(action: (key: String, word: Word) -> Unit) = words.forEach { (k, w) -> action(k, w) }

    /** How often [word] followed [previous], and how often anything followed [previous]. */
    fun pairCount(previous: String, word: String): Int = pairs[keyOf(previous)]?.get(keyOf(word)) ?: 0

    fun followers(previous: String): Map<String, Int> = pairs[keyOf(previous)].orEmpty()

    fun followerTotal(previous: String): Int = pairs[keyOf(previous)]?.values?.sum() ?: 0

    fun isBlocked(word: String): Boolean = keyOf(word) in blocked

    /**
     * Counts one use of [word] after [previous] (null when unknown). [weight] > 1 for explicit choices,
     * such as tapping the typed word in the strip or undoing an autocorrection. [sentenceStart] tells a
     * capital letter that only starts the sentence apart from a name.
     */
    fun learn(word: String, previous: String?, weight: Int = 1, sentenceStart: Boolean = false) {
        if (word.isEmpty() || word.length > MAX_LENGTH || word.any { it.isDigit() || it.isWhitespace() }) return
        val key = keyOf(word)
        if (key in blocked) {
            if (weight < EXPLICIT) return
            blocked.remove(key)
        }
        val entry = words[key]
        val capitalOnlyForSentence = sentenceStart && word.length > 1 && word[0].isUpperCase() &&
            word.substring(1) == word.substring(1).lowercase(Locale.ROOT)
        if (entry == null) {
            words[key] = Word(if (capitalOnlyForSentence) key else word, weight)
        } else {
            entry.count += weight
            if (!capitalOnlyForSentence) entry.display = word
        }
        total += weight
        if (words.size > maxWords) evictWords()
        if (previous != null && previous.isNotEmpty()) {
            val prevKey = keyOf(previous)
            val followers = pairs.getOrPut(prevKey) { HashMap(4) }
            val before = followers[key]
            followers[key] = (before ?: 0) + 1
            if (before == null && ++pairCount > maxPairs) evictPairs()
        }
    }

    /** Takes back one [learn] (an autocorrection the person undid). */
    fun unlearn(word: String, previous: String?) {
        val key = keyOf(word)
        val entry = words[key] ?: return
        entry.count--
        total--
        if (entry.count <= 0) words.remove(key)
        if (previous != null) {
            val followers = pairs[keyOf(previous)] ?: return
            val c = followers[key] ?: return
            if (c <= 1) {
                followers.remove(key)
                pairCount--
                if (followers.isEmpty()) pairs.remove(keyOf(previous))
            } else {
                followers[key] = c - 1
            }
        }
    }

    /** Forgets [word] and never suggests it again (long-press "Remove suggestion"). */
    fun block(word: String) {
        val key = keyOf(word)
        words.remove(key)?.let { total -= it.count }
        pairs.values.forEach { if (it.remove(key) != null) pairCount-- }
        blocked.add(key)
        if (blocked.size > maxBlocked) blocked.remove(blocked.first())
    }

    fun clear() {
        words.clear()
        pairs.clear()
        blocked.clear()
        pairCount = 0
        total = 0
    }

    private fun evictWords() {
        // Drop the rarest tenth so a long-lived keyboard doesn't grow forever.
        words.entries.sortedBy { it.value.count }.take(maxWords / 10).forEach {
            words.remove(it.key)
            total -= it.value.count
        }
    }

    private fun evictPairs() {
        val all = ArrayList<Triple<String, String, Int>>(pairCount)
        pairs.forEach { (p, m) -> m.forEach { (w, c) -> all.add(Triple(p, w, c)) } }
        all.sortBy { it.third }
        for ((p, w, _) in all.take(maxPairs / 10)) {
            val m = pairs[p] ?: continue
            if (m.remove(w) != null) pairCount--
            if (m.isEmpty()) pairs.remove(p)
        }
    }

    fun encodeWords(): String = words.entries.joinToString("\n") { (k, w) ->
        if (w.display == k) "$k\t${w.count}" else "$k\t${w.count}\t${w.display}"
    }

    fun encodePairs(): String = buildString {
        pairs.forEach { (p, m) -> m.forEach { (w, c) -> append(p).append('\t').append(w).append('\t').append(c).append('\n') } }
    }.trimEnd()

    fun encodeBlocked(): String = blocked.joinToString("\n")

    companion object {
        const val MAX_LENGTH = 40

        /** Weight of an explicit choice; also how many uses make a word one autocorrect leaves alone. */
        const val EXPLICIT = 2

        fun keyOf(word: String): String = word.lowercase(Locale.ROOT).replace('’', '\'')

        fun decode(words: String?, pairs: String? = null, blocked: String? = null, maxWords: Int = 3_000): UserHistory =
            UserHistory(maxWords).apply {
                words?.lineSequence()?.forEach { line ->
                    val parts = line.split('\t')
                    if (parts.size < 2) return@forEach
                    val count = parts[1].toIntOrNull() ?: return@forEach
                    val key = keyOf(parts[0])
                    if (key.isEmpty() || count <= 0) return@forEach
                    val display = parts.getOrNull(2)?.takeIf { keyOf(it) == key } ?: key
                    this.words[key] = Word(display, count)
                    total += count
                }
                pairs?.lineSequence()?.forEach { line ->
                    val parts = line.split('\t')
                    if (parts.size != 3) return@forEach
                    val count = parts[2].toIntOrNull() ?: return@forEach
                    if (count <= 0) return@forEach
                    val m = this.pairs.getOrPut(parts[0]) { HashMap(4) }
                    if (m.put(parts[1], count) == null) pairCount++
                }
                blocked?.lineSequence()?.forEach { if (it.isNotBlank()) this.blocked.add(it) }
            }
    }
}
