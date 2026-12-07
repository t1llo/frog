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

    /**
     * Whether [text] typed after a glided word keeps its pending space for the word after it:
     * punctuation usually followed by a space, as in LatinIME ("hello" "," then "w" gives "hello, w").
     */
    fun keepsPhantomSpace(text: String): Boolean = text.length == 1 && text[0] in FOLLOWED_BY_SPACE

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
    private const val FOLLOWED_BY_SPACE = ".,!?;:…"
}

/**
 * What the keyboard remembers about the last glide: the word (still composing, so a pick from the
 * strip can swap it), its alternatives, and the pending "phantom" space after it. Like LatinIME, the
 * space stays pending through punctuation that is usually followed by a space ("hello" "," "w" gives
 * "hello, w"). The service asks it what to do with the next input and tells it what happened; it never
 * touches the editor itself.
 */
class GlideSession {
    /** The glided word right before the cursor, or null (none, or punctuation has followed it). */
    var word: String? = null
        private set

    /** True while [word] is still the editor's composing text. */
    var composing = false
        private set

    /** Other candidates for [word], best first; the strip offers them. */
    var alternatives: List<String> = emptyList()
        private set

    /**
     * What the editor should have right before the cursor for the pending space to still apply: the
     * glided word, then that word plus the punctuation typed after it. Empty when nothing is pending.
     */
    var tail: String = ""
        private set

    /** True while a glided word, or the space pending after it, waits for the next input. */
    val active: Boolean get() = tail.isNotEmpty()

    /** A glide put [word] in the editor (as composing text when [composing]). */
    fun glided(word: String, alternatives: List<String>, composing: Boolean) {
        this.word = word
        this.alternatives = alternatives
        this.composing = composing
        tail = word
    }

    /** An alternative from the strip replaced the glided word; it is still glided for the space rules. */
    fun replaced(word: String) {
        if (this.word == null) return
        this.word = word
        tail = word
    }

    /**
     * [text] is about to be typed after the glided word (empty for Space or Enter). Returns true when
     * the pending space goes in first. That ends the session, as does anything else except punctuation
     * usually followed by a space: the glided word is then finished, but the space stays pending for
     * the next word and [text] joins [tail].
     */
    fun beforeTyping(text: String): Boolean {
        if (!active) return false
        if (GlideRules.takesPhantomSpace(text)) {
            clear()
            return true
        }
        if (GlideRules.keepsPhantomSpace(text)) {
            word = null
            composing = false
            alternatives = emptyList()
            tail += text
            return false
        }
        clear()
        return false
    }

    /** Backspace: true when it should take the whole glided word (the first press right after a glide). */
    fun deletesWholeWord(repeat: Int): Boolean {
        val whole = word != null && repeat == 0
        clear()
        return whole
    }

    /** Space, Enter, cursor moves and anything else that ends the word without the phantom space. */
    fun clear() {
        word = null
        composing = false
        alternatives = emptyList()
        tail = ""
    }
}
