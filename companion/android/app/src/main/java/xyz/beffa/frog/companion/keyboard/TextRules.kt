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

    /**
     * The words a new word follows, read from the text before it (without the word being typed):
     * "how are " gives previous "are" and "how". The field start, a new line or ". ", "! ", "? " start a
     * sentence; other punctuation, numbers and glued tokens ("me@mail") give no context.
     */
    fun typingContext(before: CharSequence): TypingContext {
        var i = skipSpaces(before, before.length)
        if (i <= 0 || before[i - 1] in SENTENCE_END) return TypingContext.START
        val previous = wordEndingAt(before, i) ?: return TypingContext.NONE
        i -= previous.length
        val j = skipSpaces(before, i)
        val beforePrevious = if (j in 1 until i) wordEndingAt(before, j) else null
        return TypingContext(previous.trim('\'', '’'), beforePrevious?.trim('\'', '’'), sentenceStart = false)
    }

    /** Index after the last non-space char at or before [end], or -1 when a new line comes first. */
    private fun skipSpaces(text: CharSequence, end: Int): Int {
        var i = end
        while (i > 0 && text[i - 1].isWhitespace()) {
            if (text[i - 1] == '\n') return -1
            i--
        }
        return i
    }

    /** The plain word (letters and apostrophes) that ends at [end] and stands on its own, or null. */
    private fun wordEndingAt(text: CharSequence, end: Int): String? {
        var i = end
        while (i > 0 && isWordChar(text[i - 1])) i--
        if (i == end || (i > 0 && !text[i - 1].isWhitespace() && text[i - 1] !in OPENERS)) return null
        val word = text.subSequence(i, end).toString()
        return word.takeIf { w -> w.none { it.isDigit() } && w.any { it.isLetter() } }
    }

    /**
     * True when the word being typed is glued to the text before it ("me@gmail", "example.com",
     * "#tag", "a/b"): part of an address or code that autocorrect must leave alone.
     */
    fun inhibitsAutocorrect(before: CharSequence): Boolean {
        val c = before.lastOrNull() ?: return false
        return !c.isWhitespace() && c !in OPENERS
    }

    /** What the three strip slots show: words, the slot drawn bold (or -1) and emoji for the right slot. */
    data class StripSlots(val words: List<String>, val autoIndex: Int = -1, val emoji: List<String> = emptyList()) {
        companion object {
            val EMPTY = StripSlots(emptyList())
        }
    }

    /**
     * The strip while a word is typed, like Gboard: the typed word on the left, the best candidate in the
     * centre (bold when Space will commit it), then the next candidate, or up to two emoji, on the right.
     */
    fun arrangeStrip(typed: String, suggestions: List<String>, autoCorrection: String?, emoji: List<String>): StripSlots {
        if (typed.isEmpty()) return StripSlots.EMPTY
        val centre = autoCorrection ?: suggestions.firstOrNull { it != typed }
            ?: return StripSlots(listOf("", typed, ""))
        val shownEmoji = emoji.take(MAX_STRIP_EMOJI)
        val right = if (shownEmoji.isNotEmpty()) "" else suggestions.firstOrNull { it != centre && it != typed }.orEmpty()
        return StripSlots(listOf(typed, centre, right), if (autoCorrection != null) 1 else -1, shownEmoji)
    }

    /** Next-word predictions, best first, laid out best in the centre, second left, third right. */
    fun arrangePredictions(predictions: List<String>): StripSlots {
        if (predictions.isEmpty()) return StripSlots.EMPTY
        return StripSlots(listOf(predictions.getOrElse(1) { "" }, predictions[0], predictions.getOrElse(2) { "" }))
    }

    private const val MAX_STRIP_EMOJI = 2
    private const val SENTENCE_END = ".!?…"
    /** Chars a word may follow without a space and still stand on its own. */
    private const val OPENERS = "([{\"'“‘«¿¡-–—"
}
