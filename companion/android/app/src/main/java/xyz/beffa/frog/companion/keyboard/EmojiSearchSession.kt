package xyz.beffa.frog.companion.keyboard

/**
 * Emoji search's state in the service, kept out of Android so its transitions are tested on the JVM:
 * whether a search runs, the Enter look the host field had before it (restored when it ends), and
 * which keys the keyboard shows meanwhile.
 *
 * Gboard's search field is a plain text field of its own: while searching, every letters page is
 * [Layouts.emojiSearch] (no emoji key, no globe) built for [FieldKind.TEXT], whatever the host field
 * is, and the symbol pages carry no globe either. Every path that rebuilds the letters (ABC from the
 * symbols, a return after a symbol, a language or layout change) asks this class, so the emoji key
 * never comes back mid-search.
 */
class EmojiSearchSession {
    var active = false
        private set
    private var savedEnter = EnterLook.NEWLINE

    /** Starts a search over keys showing [enter]; returns the Enter look to show while it runs. */
    fun start(enter: EnterLook): EnterLook {
        // A second start (the panel's search tapped again) keeps the host field's look, not SEARCH.
        if (!active) savedEnter = enter
        active = true
        return EnterLook.SEARCH
    }

    /** Ends the search: the host field's Enter look to restore, or null when none was running. */
    fun end(): EnterLook? {
        if (!active) return null
        active = false
        return savedEnter
    }

    /** The field the keys are built for: the host's, or a plain text field while searching. */
    fun keysField(host: FieldKind): FieldKind = if (active) FieldKind.TEXT else host

    /** The letters page for the host [field]; the search keyboard while searching. */
    fun letters(
        field: FieldKind,
        numberRow: Boolean,
        keyLayout: KeyLayout,
        languages: List<SuggestionLanguage>,
        showLanguageKey: Boolean,
    ): KeyboardLayout = if (active) {
        Layouts.emojiSearch(Layouts.letters(FieldKind.TEXT, numberRow, keyLayout, languages, showLanguageKey = false))
    } else {
        Layouts.letters(field, numberRow, keyLayout, languages, showLanguageKey)
    }

    fun symbols(field: FieldKind, showLanguageKey: Boolean): KeyboardLayout =
        Layouts.symbols(keysField(field), showLanguageKey && !active)

    fun moreSymbols(field: FieldKind, showLanguageKey: Boolean): KeyboardLayout =
        Layouts.moreSymbols(keysField(field), showLanguageKey && !active)
}
