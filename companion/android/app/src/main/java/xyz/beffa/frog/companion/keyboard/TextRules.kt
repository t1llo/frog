package xyz.beffa.frog.companion.keyboard

import java.util.Locale

/** Pure text rules of the keyboard, kept apart from Android so they can be unit tested. */
object TextRules {
    fun isWordChar(c: Char): Boolean = c.isLetterOrDigit() || c == '\'' || c == '’'

    /** The word the cursor sits at the end of, or "" when the text before it ends in a space or punctuation. */
    fun wordBefore(before: CharSequence): String {
        var i = before.length
        while (i > 0 && isWordChar(before[i - 1])) i--
        return before.subSequence(i, before.length).toString().trimStart('\'', '’')
    }

    /** Gives [suggestion] the case the user typed: "Teh" → "The", "TEH" → "THE". */
    fun matchCase(suggestion: String, typed: String, locale: Locale = Locale.getDefault()): String = when {
        typed.length > 1 && typed.all { !it.isLetter() || it.isUpperCase() } -> suggestion.uppercase(locale)
        typed.firstOrNull()?.isUpperCase() == true -> suggestion.replaceFirstChar { it.titlecase(locale) }
        else -> suggestion
    }

    /** "word␣" + space → "word. ": two spaces after a word end the sentence. */
    fun doubleSpaceMakesPeriod(before: CharSequence): Boolean {
        if (before.length < 2 || before[before.length - 1] != ' ') return false
        val c = before[before.length - 2]
        return c.isLetterOrDigit() || c == ')' || c == '"' || c == '\'' || c == '’' || c == '”'
    }

    /** Punctuation that attaches to the word before it, swallowing a space the keyboard added. */
    fun attachesToWord(text: String): Boolean = text.length == 1 && text[0] in ".,!?;:)…"

    /** Spelling-check verdict for one word, as reported by Android's spell checker. */
    data class Check(val word: String, val inDictionary: Boolean, val looksLikeTypo: Boolean, val recommended: Boolean, val suggestions: List<String>)

    /**
     * Whether to replace [typed] with the checker's first suggestion when the word ends. Only words the
     * checker is confident about, never a word the user typed and kept before.
     */
    fun autocorrection(typed: String, check: Check?, learnedCount: Int, locale: Locale = Locale.getDefault()): String? {
        if (check == null || check.word != typed || typed.length < 2) return null
        if (check.inDictionary || !check.recommended || learnedCount >= 2) return null
        if (typed.any { it.isDigit() }) return null
        val best = check.suggestions.firstOrNull { it.isNotBlank() && !it.equals(typed, ignoreCase = true) } ?: return null
        return matchCase(best, typed, locale)
    }

    /**
     * The three strip slots for [typed]: what you typed on the left, the best guess in the middle, another on
     * the right. Empty slots are "".
     */
    fun stripSuggestions(typed: String, check: Check?, completions: List<String>, locale: Locale = Locale.getDefault()): List<String> {
        if (typed.isEmpty()) return emptyList()
        val corrections = check?.takeIf { it.word == typed && !it.inDictionary }?.suggestions.orEmpty()
            .map { matchCase(it, typed, locale) }
        val pool = (corrections + completions.map { matchCase(it, typed, locale) })
            .filter { it.isNotBlank() && it != typed }
            .distinct()
        return listOf(typed, pool.getOrElse(0) { "" }, pool.getOrElse(1) { "" })
    }
}

/**
 * Words this person typed, with how often, for completions ("frog" after "fr") and so autocorrect leaves
 * them alone. Kept on the phone only; [encode] / [decode] are its storage format.
 */
class LearnedWords(private val max: Int = 3_000) {
    private val counts = HashMap<String, Int>()

    fun count(word: String): Int = counts[word.lowercase()] ?: 0

    fun learn(word: String) {
        if (word.length < 2 || word.length > 40 || word.any { it.isDigit() }) return
        val key = word.lowercase()
        counts[key] = (counts[key] ?: 0) + 1
        if (counts.size > max) {
            // Drop the rarest tenth so a long-lived keyboard doesn't grow forever.
            counts.entries.sortedBy { it.value }.take(max / 10).forEach { counts.remove(it.key) }
        }
    }

    fun forget(word: String) {
        counts.remove(word.lowercase())
    }

    /** Known words that start with [prefix] and are longer than it, most used first. */
    fun completions(prefix: String, limit: Int = 2): List<String> {
        if (prefix.length < 2) return emptyList()
        val p = prefix.lowercase()
        return counts.entries
            .filter { it.key.length > p.length && it.key.startsWith(p) && it.value >= 2 }
            .sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key.length })
            .take(limit)
            .map { it.key }
    }

    /** Words typed at least [minCount] times, with their counts (glide typing makes them glideable). */
    fun frequent(minCount: Int): List<Pair<String, Int>> = counts.entries.filter { it.value >= minCount }.map { it.key to it.value }

    fun encode(): String = counts.entries.joinToString("\n") { "${it.key}\t${it.value}" }

    companion object {
        fun decode(text: String?, max: Int = 3_000): LearnedWords = LearnedWords(max).apply {
            text?.lineSequence()?.forEach { line ->
                val tab = line.lastIndexOf('\t')
                if (tab > 0) line.substring(tab + 1).toIntOrNull()?.let { counts[line.substring(0, tab)] = it }
            }
        }
    }
}
