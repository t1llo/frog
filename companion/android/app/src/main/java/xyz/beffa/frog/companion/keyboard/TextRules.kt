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
        val words = arrayOfNulls<String>(MAX_CONTEXT_WORDS)
        var count = 0
        var firstOfSentence = 0
        while (count < MAX_CONTEXT_WORDS) {
            val word = wordEndingAt(before, i) ?: break
            words[count++] = word.trim('\'', '’')
            i -= word.length
            // The word starts its sentence when only spaces separate it from the field start, a new line
            // or ". ", "! ", "? ".
            val j = skipSpaces(before, i)
            if (j <= 0 || before[j - 1] in SENTENCE_END) {
                firstOfSentence = count
                break
            }
            if (j == i) break
            i = j
        }
        if (count == 0) return TypingContext.NONE
        return TypingContext(words[0], words[1], sentenceStart = false, third = words[2], firstOfSentence = firstOfSentence)
    }

    /**
     * True when the next word starts a sentence and nothing of it is typed (the field start, ". ", a new
     * line): the strip then shows its toolbar rather than next-word predictions, as Gboard does.
     */
    fun showsToolbarAt(context: TypingContext): Boolean = context.sentenceStart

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

    /**
     * What the three strip slots show: words ("" leaves a slot empty), the slot drawn bold (or -1) and
     * Gboard's one emoji, drawn in the centre slot, whose word is then "". Never more than three slots.
     */
    data class StripSlots(val words: List<String>, val autoIndex: Int = -1, val emoji: String? = null) {
        companion object {
            val EMPTY = StripSlots(emptyList())
        }
    }

    /**
     * The strip while a word is typed, like Gboard: the typed word on the left, the best candidate in the
     * centre (bold when Space will commit it), then the next candidate. With an [emoji] for a word typed
     * right and nothing to correct, Gboard 15's emoji moment: the emoji takes the centre and the right shows
     * [besideEmoji] (the predictor's choice, [WordPredictor.Result.besideEmoji]) or else the best word that is
     * not [typed] in another case ("world | 🌍 | worlds", "pizza | 🍕 | Pizza"). A pending [autoCorrection]
     * never shows an emoji.
     */
    fun arrangeStrip(
        typed: String,
        suggestions: List<String>,
        autoCorrection: String?,
        emoji: String? = null,
        besideEmoji: String? = null,
    ): StripSlots {
        if (typed.isEmpty()) return StripSlots.EMPTY
        if (emoji != null && autoCorrection == null) {
            val right = besideEmoji?.takeIf { it != typed }
                ?: suggestions.firstOrNull { !it.equals(typed, ignoreCase = true) }
                ?: suggestions.firstOrNull { it != typed }
            return StripSlots(listOf(typed, "", right.orEmpty()), emoji = emoji)
        }
        val centre = autoCorrection ?: suggestions.firstOrNull { it != typed }
            ?: return StripSlots(listOf("", typed, ""))
        val right = suggestions.firstOrNull { it != centre && it != typed }.orEmpty()
        return StripSlots(listOf(typed, centre, right), if (autoCorrection != null) 1 else -1)
    }

    /**
     * Next-word predictions, best first, laid out best in the centre, second left, third right. Never an
     * emoji: Gboard shows none after a committed word ("hello " -> my | I | how).
     */
    fun arrangePredictions(predictions: List<String>): StripSlots {
        if (predictions.isEmpty()) return StripSlots.EMPTY
        return StripSlots(listOf(predictions.getOrElse(1) { "" }, predictions[0], predictions.getOrElse(2) { "" }))
    }

    /** Words of context read before the cursor: enough for 4-gram predictions. */
    private const val MAX_CONTEXT_WORDS = 3
    private const val SENTENCE_END = ".!?…"
    /** Chars a word may follow without a space and still stand on its own. */
    private const val OPENERS = "([{\"'“‘«¿¡-–—"
}
