package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [SymbolReturn] driven the way FrogKeyboardService wires it: onSwitch enters and leaves the symbols,
 * onText asks [SymbolReturn.onTyped] first and switches back last, Space and Enter ask
 * [SymbolReturn.shouldReturnOnSeparator], and the end of a ?123 chord always returns.
 */
class SymbolReturnTest {
    private var page = "letters"
    private var chordHeld = false
    private val rule = SymbolReturn(chordHeld = { chordHeld }, showingSymbols = { page == "symbols" || page == "more" })

    private fun returnToLetters() {
        rule.onLeaveSymbols()
        if (page == "symbols" || page == "more") page = "letters"
    }

    private fun switch(type: KeyType) {
        page = when (type) {
            KeyType.TO_SYMBOLS -> "symbols"
            KeyType.TO_MORE_SYMBOLS -> "more"
            KeyType.TO_NUMBERS -> "numbers"
            else -> "letters"
        }
        if (type == KeyType.TO_SYMBOLS || type == KeyType.TO_MORE_SYMBOLS) rule.onEnterSymbols() else rule.onLeaveSymbols()
    }

    private fun text(t: String) {
        val back = rule.onTyped(t)
        if (back) returnToLetters()
    }

    private fun separator() {
        if (rule.shouldReturnOnSeparator()) returnToLetters()
    }

    private fun chordEnd() = returnToLetters()

    @Test fun spaceRightAfterOpeningSymbolsStays() {
        switch(KeyType.TO_SYMBOLS)
        separator()
        assertEquals("symbols", page)
        separator()
        assertEquals("symbols", page)
        assertTrue(rule.inSymbols)
    }

    @Test fun spaceAfterASymbolReturnsToLetters() {
        switch(KeyType.TO_SYMBOLS)
        text("1")
        assertEquals("symbols", page)
        separator()
        assertEquals("letters", page)
        assertFalse(rule.inSymbols)
    }

    @Test fun enterAfterASymbolReturnsToLetters() {
        switch(KeyType.TO_SYMBOLS)
        text("1")
        separator() // Enter goes through the same hook
        assertEquals("letters", page)
    }

    @Test fun severalSymbolsThenSpaceReturnsOnce() {
        switch(KeyType.TO_SYMBOLS)
        text("1")
        text("2")
        text(":")
        separator()
        assertEquals("letters", page)
        // Back on the letters, Space and typing change nothing.
        text("a")
        separator()
        assertEquals("letters", page)
    }

    @Test fun apostropheReturnsToLettersAtOnce() {
        switch(KeyType.TO_SYMBOLS)
        text("'")
        assertEquals("letters", page)
        // A typographic apostrophe (from the ' key's long-press) does the same.
        switch(KeyType.TO_SYMBOLS)
        text("’")
        assertEquals("letters", page)
        // Another symbol first: still at once.
        switch(KeyType.TO_SYMBOLS)
        text("1")
        text("'")
        assertEquals("letters", page)
    }

    @Test fun apostropheOnTheLettersDoesNothing() {
        assertFalse(rule.onTyped("'"))
        assertFalse(rule.shouldReturnOnSeparator())
    }

    @Test fun pageTwoBehavesTheSame() {
        switch(KeyType.TO_SYMBOLS)
        switch(KeyType.TO_MORE_SYMBOLS)
        separator()
        assertEquals("more", page)
        text("%")
        separator()
        assertEquals("letters", page)

        switch(KeyType.TO_SYMBOLS)
        switch(KeyType.TO_MORE_SYMBOLS)
        text("©")
        separator() // Enter
        assertEquals("letters", page)
    }

    @Test fun switchingPagesStartsOverLikeLatinIme() {
        // LatinIME resets to "symbol begin" whenever a symbols page opens.
        switch(KeyType.TO_SYMBOLS)
        text("1")
        switch(KeyType.TO_MORE_SYMBOLS)
        separator()
        assertEquals("more", page)
        switch(KeyType.TO_SYMBOLS) // page 2's ?123 key
        separator()
        assertEquals("symbols", page)
    }

    @Test fun spacesDoNotCountAsSymbols() {
        switch(KeyType.TO_SYMBOLS)
        text(" ")
        text("")
        separator()
        assertEquals("symbols", page)
    }

    @Test fun numberPadNeverSwitchesBack() {
        switch(KeyType.TO_SYMBOLS)
        text("1")
        switch(KeyType.TO_NUMBERS)
        text("2")
        separator()
        assertEquals("numbers", page)
        assertFalse(rule.inSymbols)
    }

    @Test fun abcLeavesTheSymbols() {
        switch(KeyType.TO_SYMBOLS)
        text("1")
        switch(KeyType.TO_LETTERS)
        assertFalse(rule.inSymbols)
        separator()
        assertEquals("letters", page)
    }

    @Test fun chordPathIsUnchanged() {
        // ?123 held: the page switches on touch-down, symbols typed with the other thumb stay on it,
        // and so do Space and the apostrophe; lifting ?123 returns to letters.
        chordHeld = true
        switch(KeyType.TO_SYMBOLS)
        text("!")
        assertEquals("symbols", page)
        separator()
        assertEquals("symbols", page)
        text("'")
        assertEquals("symbols", page)
        chordHeld = false
        chordEnd()
        assertEquals("letters", page)
        assertFalse(rule.inSymbols)

        // A plain ?123 tap (no chord) leaves the symbols open for typing as usual.
        chordHeld = true
        switch(KeyType.TO_SYMBOLS)
        chordHeld = false
        separator()
        assertEquals("symbols", page)
        text("?")
        separator()
        assertEquals("letters", page)
    }

    @Test fun lettersPutUpElsewhereDropTheSymbolsState() {
        // Emoji search (or any other path) shows the letters without calling onLeaveSymbols.
        switch(KeyType.TO_SYMBOLS)
        text("1")
        page = "letters"
        assertFalse(rule.inSymbols)
        assertFalse(rule.shouldReturnOnSeparator())
        assertFalse(rule.onTyped("'"))
        // The next ?123 starts over at "symbol begin": Space stays on the symbols.
        switch(KeyType.TO_SYMBOLS)
        separator()
        assertEquals("symbols", page)
    }

    @Test fun lettersPutUpElsewhereFromSymbolBegin() {
        switch(KeyType.TO_SYMBOLS)
        page = "letters"
        text("a")
        separator()
        assertEquals("letters", page)
        assertFalse(rule.inSymbols)
    }

    @Test fun withoutAPageCheckTheStateIsKept() {
        // The default (no page check) keeps the pure LatinIME state.
        val bare = SymbolReturn()
        bare.onEnterSymbols()
        assertFalse(bare.onTyped("1"))
        assertTrue(bare.shouldReturnOnSeparator())
        assertTrue(bare.inSymbols)
    }
}
