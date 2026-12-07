package xyz.beffa.frog.companion.keyboard.glide

import xyz.beffa.frog.companion.keyboard.ShiftState
import java.util.Locale

/**
 * Text rules of glide typing, the way Gboard (and LatinIME's "phantom space") applies them: a glided
 * word goes in without a trailing space; a space appears in front of the next glided word, or of a
 * letter you tap next, but punctuation that attaches to a word swallows it ("hello," not "hello ,").
 */
object GlideRules {
    /** Whether a glided word typed right after [before] needs a space first. */
    fun needsLeadingSpace(before: CharSequence): Boolean {
        if (before.isEmpty()) return false
        val c = before[before.length - 1]
        return when {
            c.isWhitespace() -> false
            c.isLetterOrDigit() -> true
            // A straight quote after a space (or at the start) opens a quotation: the word hugs it.
            c == '"' || c == '\'' -> before.length >= 2 && !before[before.length - 2].isWhitespace()
            else -> c in CLOSING
        }
    }

    /**
     * Whether [text], typed right after a glided word, gets the pending space in front of it: letters
     * and digits ("hello w") and opening brackets ("hello ("), not attaching punctuation ("hello.").
     */
    fun takesPhantomSpace(text: String): Boolean {
        if (text.isEmpty()) return false
        val c = text[0]
        return c.isLetterOrDigit() || c in OPENING
    }

    /** The glided [word] as Shift was when the glide began: "Hello" with Shift, "HELLO" with caps lock. */
    fun applyShift(word: String, shift: ShiftState, locale: Locale): String = when (shift) {
        ShiftState.OFF -> word
        ShiftState.ON -> word.replaceFirstChar { if (it.isLowerCase()) it.titlecase(locale) else it.toString() }
        ShiftState.LOCKED -> word.uppercase(locale)
    }

    /** Strip slots for glide candidates, best first in: the best in the middle, as Gboard shows them. */
    fun stripSlots(candidates: List<String>): List<String> {
        if (candidates.isEmpty()) return emptyList()
        return listOf(candidates.getOrElse(1) { "" }, candidates[0], candidates.getOrElse(2) { "" })
    }

    private const val CLOSING = ".,!?:;)]}”’»…%&"
    private const val OPENING = "([{“«¿¡&"
}

/**
 * What the keyboard remembers about the last glide: the word (still composing, so a pick from the
 * strip can swap it), its alternatives, and the pending "phantom" space after it. The service asks it
 * what to do with the next input and tells it what happened; it never touches the editor itself.
 */
class GlideSession {
    /** The glided word a phantom space may follow, or null. */
    var word: String? = null
        private set

    /** True while [word] is still the editor's composing text. */
    var composing = false
        private set

    /** Other candidates for [word], best first; the strip offers them. */
    var alternatives: List<String> = emptyList()
        private set

    val active: Boolean get() = word != null

    /** A glide put [word] in the editor (as composing text when [composing]). */
    fun glided(word: String, alternatives: List<String>, composing: Boolean) {
        this.word = word
        this.alternatives = alternatives
        this.composing = composing
    }

    /** An alternative from the strip replaced the glided word; it is still glided for the space rules. */
    fun replaced(word: String) {
        if (!active) return
        this.word = word
    }

    /**
     * Something is about to be typed after the glided word: returns true when the phantom space goes
     * in first. Either way the session ends; the glided word stays as it is.
     */
    fun beforeTyping(text: String): Boolean {
        val pending = active
        clear()
        return pending && GlideRules.takesPhantomSpace(text)
    }

    /** Backspace: true when it should take the whole glided word (the first press right after a glide). */
    fun deletesWholeWord(repeat: Int): Boolean {
        val whole = active && repeat == 0
        clear()
        return whole
    }

    /** Space, Enter, cursor moves and anything else that ends the word without the phantom space. */
    fun clear() {
        word = null
        composing = false
        alternatives = emptyList()
    }
}
