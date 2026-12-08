package xyz.beffa.frog.companion.keyboard

/**
 * When the symbols pages hand back to the letters, as AOSP LatinIME's KeyboardState (and Gboard) do:
 *
 * - Opening a symbols page (either one) starts "symbol begin": Space or Enter there stays on symbols.
 * - Typing anything that is not a space moves on to "symbol": the next Space or Enter returns to
 *   the letters.
 * - A layout switch-back character (the apostrophe for English, so "don't" types straight through)
 *   returns to the letters at once.
 * - While ?123 is held ([chordHeld]), nothing here switches: lifting ?123 does (the chord path).
 * - [showingSymbols] says whether a symbols page is really on screen. Something else may put the letters
 *   up without telling this class (emoji search does); the state then drops back to letters the next
 *   time it is asked, so it can never act on a page that is gone.
 *
 * Pure state, no Android: the service calls the hooks and does the switching.
 */
class SymbolReturn(
    private val switchBack: String = ENGLISH_SWITCH_BACK,
    private val chordHeld: () -> Boolean = { false },
    private val showingSymbols: () -> Boolean = { true },
) {
    private var state = LETTERS

    /** True from [onEnterSymbols] until [onLeaveSymbols]. */
    val inSymbols: Boolean get() = current() != LETTERS

    /** A symbols page opened (?123 from the letters, or a switch between the two symbols pages). */
    fun onEnterSymbols() {
        state = SYMBOL_BEGIN
    }

    /** The letters (or the number pad) are showing again. */
    fun onLeaveSymbols() {
        state = LETTERS
    }

    /** [text] was typed. Returns true when it switches back to the letters right away. */
    fun onTyped(text: String): Boolean {
        if (current() == LETTERS || text.isBlank()) return false
        state = SYMBOL
        return text.length == 1 && switchBack.indexOf(text[0]) >= 0 && !chordHeld()
    }

    /** Space or Enter was typed: true when that returns to the letters (a symbol was typed since the page opened). */
    fun shouldReturnOnSeparator(): Boolean = current() == SYMBOL && !chordHeld()

    /** The state, first dropped to letters if the symbols page was replaced behind this class's back. */
    private fun current(): Int {
        if (state != LETTERS && !showingSymbols()) state = LETTERS
        return state
    }

    companion object {
        /** English switches back on the apostrophe, straight or typographic. */
        const val ENGLISH_SWITCH_BACK = "'’"

        private const val LETTERS = 0
        private const val SYMBOL_BEGIN = 1
        private const val SYMBOL = 2
    }
}
