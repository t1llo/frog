package xyz.beffa.frog.companion.keyboard

import java.util.Locale

/** What a key does. Character keys carry their text; the rest are actions. */
enum class KeyType { CHAR, SHIFT, DELETE, SPACE, ENTER, TO_SYMBOLS, TO_LETTERS, TO_MORE_SYMBOLS, TO_NUMBERS, EMOJI, LANGUAGE }

/**
 * One key. [width] is in key units (a row of ten letters is 10 units). [hint] is drawn small in the
 * corner and is the first choice of the long-press popup; [more] are the other choices. [label]
 * replaces [text] on the key face when they differ (a phone pad's "Pause" types ","), and [sub] is a
 * secondary caption drawn beside the main label (the "ABC" next to a phone pad's 2).
 */
data class Key(
    val type: KeyType,
    val text: String = "",
    val width: Float = 1f,
    val hint: String? = null,
    val more: List<String> = emptyList(),
    val label: String? = null,
    val sub: String? = null,
) {
    /** Long-press choices, hint first. */
    val popup: List<String> get() = listOfNotNull(hint) + more.filter { it != hint }

    companion object {
        fun char(
            text: String,
            hint: String? = null,
            more: String = "",
            width: Float = 1f,
            label: String? = null,
            sub: String? = null,
        ) = Key(KeyType.CHAR, text, width, hint, more.split(' ').filter { it.isNotEmpty() }, label, sub)
    }
}

/**
 * Rows of keys. [indent] lists, per row, how many key units of empty space sit on each side.
 * [hasNumberRow] marks a shorter digit row on top. [padStyle] draws Gboard's pill-shaped numpad keys
 * with large digits; [standalonePad] also gives the pad its own height (number and phone fields, where
 * the strip is hidden) instead of filling the letters keyboard's height.
 */
data class KeyboardLayout(
    val name: String,
    val rows: List<List<Key>>,
    val indent: List<Float> = rows.map { 0f },
    val hasNumberRow: Boolean = false,
    val padStyle: Boolean = false,
    val standalonePad: Boolean = false,
) {
    /** The widest row in key units, including its indent: the unit every row is laid out against. */
    val units: Float = rows.indices.maxOf { i -> rows[i].sumOf { it.width.toDouble() }.toFloat() + 2 * indent[i] }
}

/** What a long-press choice that runs an action instead of typing does (Gboard's comma-key panel). */
enum class ShortcutKind { EMOJI, ONE_HANDED, SETTINGS }

/**
 * Long-press choices are strings ([Key.more]); an action choice is a private-use marker followed by
 * its [ShortcutKind] name, so it can never be typed and passes through the touch machine unchanged
 * (its upper case is itself, so Shift leaves it alone too).
 */
object Choice {
    private const val SHORTCUT_MARK = ''

    fun shortcut(kind: ShortcutKind): String = SHORTCUT_MARK + kind.name

    /** The action [choice] stands for, or null when it is text to type. Allocates nothing. */
    fun shortcutOf(choice: String): ShortcutKind? {
        if (choice.length < 2 || choice[0] != SHORTCUT_MARK) return null
        for (kind in ShortcutKind.entries) {
            val name = kind.name
            if (choice.length == name.length + 1 && choice.regionMatches(1, name, 0, name.length)) return kind
        }
        return null
    }

    /** Where a committed long-press [choice] goes: an action to [onShortcut], text to [onText] (KeyboardView's commitChoice). */
    inline fun route(choice: String, onShortcut: (ShortcutKind) -> Unit, onText: (String) -> Unit) {
        val kind = shortcutOf(choice)
        if (kind != null) onShortcut(kind) else onText(choice)
    }

    /** What each shortcut runs (the service's onShortcut): the emoji key's action, the toolbar's one-handed tool, settings. */
    inline fun dispatch(kind: ShortcutKind, emoji: () -> Unit, tool: (ToolbarTool) -> Unit, settings: () -> Unit) {
        when (kind) {
            ShortcutKind.EMOJI -> emoji()
            ShortcutKind.ONE_HANDED -> tool(ToolbarTool.ONE_HANDED)
            ShortcutKind.SETTINGS -> settings()
        }
    }
}

/** How the editor wants its text, from EditorInfo, reduced to what changes the keyboard. */
enum class FieldKind { TEXT, EMAIL, URL, NUMBER, PHONE, PASSWORD }

/**
 * Physical key arrangement, decoupled from [SuggestionLanguage] so you can pair any layout with any
 * language (for example, English suggestions on a QWERTZ + ÄÖÜ keyboard).
 */
enum class KeyLayout(
    val id: String,
    val label: String,
    val caption: String,
    val row1: String,
    val row2: String,
    val row3: String,
) {
    QWERTY(
        id = "qwerty",
        label = "QWERTY",
        caption = "Standard",
        row1 = "qwertyuiop",
        row2 = "asdfghjkl",
        row3 = "zxcvbnm",
    ),
    QWERTZ(
        id = "qwertz",
        label = "QWERTZ",
        caption = "German / Swiss",
        row1 = "qwertzuiop",
        row2 = "asdfghjkl",
        row3 = "yxcvbnm",
    ),
    QWERTZ_UMLAUT(
        id = "qwertz_umlaut",
        label = "QWERTZ + ÄÖÜ",
        caption = "Dedicated ä, ö, ü keys",
        row1 = "qwertzuiopü",
        row2 = "asdfghjklöä",
        row3 = "yxcvbnm",
    ),
    AZERTY(
        id = "azerty",
        label = "AZERTY",
        caption = "French",
        row1 = "azertyuiop",
        row2 = "qsdfghjklm",
        row3 = "wxcvbn",
    ),
    QWERTY_ES(
        id = "qwerty_es",
        label = "QWERTY + Ñ",
        caption = "Dedicated ñ key",
        row1 = "qwertyuiop",
        row2 = "asdfghjklñ",
        row3 = "zxcvbnm",
    );

    companion object {
        fun byId(id: String): KeyLayout? = entries.firstOrNull { it.id == id }

        fun defaultFor(locale: Locale = Locale.getDefault()): KeyLayout = when (locale.language.lowercase(Locale.ROOT)) {
            "de" -> QWERTZ
            "fr" -> AZERTY
            "es" -> QWERTY_ES
            else -> QWERTY
        }
    }
}

/**
 * Dictionary and suggestion language. Multiple languages can be active at once for bilingual typing
 * without switching layouts; the first active language wins ties.
 */
enum class SuggestionLanguage(
    val id: String,
    val label: String,
    val shortCode: String,
    val locale: Locale,
    val accentOverrides: Map<String, String> = emptyMap(),
) {
    EN(
        id = "en",
        label = "English",
        shortCode = "EN",
        locale = Locale.US,
    ),
    DE(
        id = "de",
        label = "Deutsch",
        shortCode = "DE",
        locale = Locale.GERMANY,
        accentOverrides = mapOf(
            "a" to "ä à á â æ ã å ā",
            "o" to "ö ò ó ô õ ø œ ō",
            "u" to "ü ù ú û ū",
            "s" to "ß ś š",
        ),
    ),
    FR(
        id = "fr",
        label = "Français",
        shortCode = "FR",
        locale = Locale.FRANCE,
        accentOverrides = mapOf(
            "e" to "é è ê ë ē ę ė",
            "a" to "à â æ á ä ã å ā",
            "u" to "ù û ü ú ū",
            "i" to "î ï ì í ī į",
            "o" to "ô œ ò ó ö õ ø ō",
            "c" to "ç ć č",
        ),
    ),
    ES(
        id = "es",
        label = "Español",
        shortCode = "ES",
        locale = Locale.forLanguageTag("es-ES"),
        accentOverrides = mapOf(
            "a" to "á à â ä æ ã å ā",
            "e" to "é è ê ë ē ę ė",
            "i" to "í ì î ï ī į",
            "o" to "ó ò ô ö õ ø œ ō",
            "u" to "ú ü ù û ū",
            "n" to "ñ ń",
        ),
    ),
    IT(
        id = "it",
        label = "Italiano",
        shortCode = "IT",
        locale = Locale.ITALY,
        accentOverrides = mapOf(
            "a" to "à á â ä æ ã å ā",
            "e" to "è é ê ë ē ę ė",
            "i" to "ì í î ï ī į",
            "o" to "ò ó ô ö õ ø œ ō",
            "u" to "ù ú û ü ū",
        ),
    ),
    PT(
        id = "pt",
        label = "Português",
        shortCode = "PT",
        locale = Locale.forLanguageTag("pt-BR"),
        accentOverrides = mapOf(
            "a" to "ã á à â ä æ å ā",
            "e" to "é ê è ë ē ę ė",
            "i" to "í ì î ï ī į",
            "o" to "õ ó ô ò ö ø œ ō",
            "u" to "ú ù û ü ū",
            "c" to "ç ć č",
        ),
    ),
    NL(
        id = "nl",
        label = "Nederlands",
        shortCode = "NL",
        locale = Locale.forLanguageTag("nl-NL"),
        accentOverrides = mapOf(
            "e" to "ë é è ê ē ę ė",
            "i" to "ï í ì î ī į",
            "o" to "ö ó ò ô õ ø œ ō",
            "u" to "ü ú ù û ū",
            "a" to "á ä à â æ ã å ā",
        ),
    );

    companion object {
        fun byId(id: String): SuggestionLanguage? = entries.firstOrNull { it.id == id }

        fun defaultsFor(locale: Locale = Locale.getDefault()): List<SuggestionLanguage> {
            val primary = byId(locale.language.lowercase(Locale.ROOT)) ?: EN
            return if (primary == EN) listOf(EN) else listOf(primary, EN)
        }

        fun spaceLabel(languages: List<SuggestionLanguage>): String = when {
            languages.size <= 1 -> ""
            else -> languages.joinToString(" · ") { it.shortCode }
        }
    }
}

object Layouts {
    /**
     * English (US) long-press letters, as Gboard and AOSP LatinIME's English more-keys table
     * (KeyboardTextsTable, locale "en", Apache License 2.0; see assets/licenses/aosp-latinime.txt)
     * have them: only a, c, e, i, n, o, s, u and y have choices, so no other letter shows the
     * preview's "…" or opens a panel. Other languages add theirs through
     * [SuggestionLanguage.accentOverrides]; the dedicated ä ö ü ñ keys keep their own sets.
     */
    private val defaultAccents = mapOf(
        "a" to "à á â ä æ ã å ā",
        "c" to "ç",
        "e" to "é è ê ë ē",
        "i" to "î ï í ī ì",
        "n" to "ñ",
        "o" to "ô ö ò ó œ ø ō õ",
        "s" to "ß",
        "u" to "û ü ù ú ū",
        "y" to "ÿ ý",
        "ä" to "à á â æ", "ö" to "ò ó ô œ ø", "ü" to "ù ú û", "ñ" to "n ń",
    )

    /** The comma key's long-press panel: Gboard's shortcuts, with emoji only where the emoji key is hidden. */
    private fun commaShortcuts(withEmoji: Boolean): String = buildList {
        if (withEmoji) add(Choice.shortcut(ShortcutKind.EMOJI))
        add(Choice.shortcut(ShortcutKind.ONE_HANDED))
        add(Choice.shortcut(ShortcutKind.SETTINGS))
    }.joinToString(" ")
    private val digits = "1234567890"

    private fun letterRow(letters: String, withDigits: Boolean, languages: List<SuggestionLanguage>) = letters.mapIndexed { i, c ->
        val s = c.toString()
        val hint = if (withDigits && i < digits.length) digits[i].toString() else null
        val more = languages.firstNotNullOfOrNull { it.accentOverrides[s] } ?: defaultAccents[s].orEmpty()
        Key.char(s, hint = hint, more = more)
    }

    private fun numberRow(totalUnits: Float): List<Key> {
        val w = totalUnits / digits.length
        return digits.map { Key.char(it.toString(), width = w) }
    }

    private fun bottomRow(
        field: FieldKind,
        toOther: Key,
        totalUnits: Float = 10f,
        showLanguageKey: Boolean = false,
        numpadToggle: Boolean = false,
    ): List<Key> {
        // Letters: Gboard's globe takes the emoji key's place once two or more languages are on, and
        // the comma's long-press then offers emoji. Symbol pages keep their 12/34 key beside the globe.
        val globeForEmoji = showLanguageKey && !numpadToggle
        val emojiKey = !numpadToggle && !globeForEmoji && field != FieldKind.PASSWORD
        val left = when (field) {
            FieldKind.EMAIL -> Key.char("@", more = ",")
            FieldKind.URL -> Key.char("/", more = ", :")
            else -> Key.char(",", more = commaShortcuts(withEmoji = !emojiKey && field != FieldKind.PASSWORD))
        }
        val period = when (field) {
            FieldKind.EMAIL, FieldKind.URL -> Key.char(".", more = ".com .org .net - _")
            // Gboard's 2 x 8 punctuation panel; MoreKeysPanel puts "," above the finger and the rest around it.
            else -> Key.char(".", more = ", ? ! # ) ( / ; ' @ : - \" + % &")
        }
        val centre: List<Key> = when {
            numpadToggle -> listOfNotNull(Key(KeyType.LANGUAGE).takeIf { showLanguageKey }, Key(KeyType.TO_NUMBERS, "1234"))
            globeForEmoji -> listOf(Key(KeyType.LANGUAGE))
            emojiKey -> listOf(Key(KeyType.EMOJI))
            // Passwords get no emoji key.
            else -> emptyList()
        }
        val fixed = toOther.width + left.width + centre.sumOf { it.width.toDouble() }.toFloat() + period.width + 1.5f
        val spaceWidth = totalUnits - fixed
        return buildList {
            add(toOther)
            add(left)
            addAll(centre)
            add(Key(KeyType.SPACE, width = spaceWidth))
            add(period)
            add(Key(KeyType.ENTER, width = 1.5f))
        }
    }

    fun letters(
        field: FieldKind,
        numberRow: Boolean,
        keyLayout: KeyLayout = KeyLayout.QWERTY,
        languages: List<SuggestionLanguage> = listOf(SuggestionLanguage.EN),
        showLanguageKey: Boolean = false,
    ): KeyboardLayout {
        // A phone field's main page is the phone pad, so "back" from its symbols page returns there.
        if (field == FieldKind.PHONE) return numbers(phone = true)
        val totalUnits = maxOf(keyLayout.row1.length, keyLayout.row2.length).toFloat()
        val sideWidth = (totalUnits - keyLayout.row3.length) / 2f
        val rows = buildList {
            if (numberRow) add(numberRow(totalUnits))
            add(
                letterRow(keyLayout.row1, withDigits = !numberRow, languages = languages).let { row ->
                    // Gboard shows no digit hints in password fields; the digit stays first in the long-press popup.
                    if (field == FieldKind.PASSWORD) row.map { k -> k.copy(hint = null, more = listOfNotNull(k.hint) + k.more) } else row
                },
            )
            add(letterRow(keyLayout.row2, withDigits = false, languages = languages))
            add(listOf(Key(KeyType.SHIFT, width = sideWidth)) + letterRow(keyLayout.row3, false, languages) + Key(KeyType.DELETE, width = sideWidth))
            add(bottomRow(field, Key(KeyType.TO_SYMBOLS, "?123", 1.5f), totalUnits = totalUnits, showLanguageKey = showLanguageKey))
        }
        val indent = rows.map { row ->
            val sum = row.sumOf { it.width.toDouble() }.toFloat()
            if (sum < totalUnits) (totalUnits - sum) / 2f else 0f
        }
        return KeyboardLayout("letters", rows, indent, hasNumberRow = numberRow)
    }

    /**
     * Gboard's letters while searching emoji: [letters] with no emoji key or globe in the bottom row
     * (the space bar takes their room) and no emoji shortcut on the comma.
     */
    fun emojiSearch(letters: KeyboardLayout): KeyboardLayout {
        val bottom = letters.rows.lastOrNull() ?: return letters
        val gone = { k: Key -> k.type == KeyType.EMOJI || k.type == KeyType.LANGUAGE }
        val freed = bottom.filter(gone).sumOf { it.width.toDouble() }.toFloat()
        val emojiShortcut = Choice.shortcut(ShortcutKind.EMOJI)
        val row = bottom.filterNot(gone).map { k ->
            when {
                k.type == KeyType.SPACE -> k.copy(width = k.width + freed)
                emojiShortcut in k.more -> k.copy(more = k.more - emojiShortcut)
                else -> k
            }
        }
        return letters.copy(rows = letters.rows.dropLast(1) + listOf(row))
    }

    fun symbols(field: FieldKind, showLanguageKey: Boolean = false): KeyboardLayout = KeyboardLayout(
        "symbols",
        listOf(
            "1 2 3 4 5 6 7 8 9 0".split(' ').map { d ->
                Key.char(d, more = mapOf("1" to "¹ ½ ⅓ ¼", "2" to "² ⅔", "3" to "³ ¾", "0" to "ⁿ ∅")[d].orEmpty())
            },
            listOf("@", "#", "$", "_", "&", "-", "+", "(", ")", "/").map { s ->
                Key.char(s, more = mapOf("$" to "€ £ ¥ ¢ ₹", "-" to "– — ·", "(" to "< { [", ")" to "> } ]", "&" to "§")[s].orEmpty())
            },
            listOf(Key(KeyType.TO_MORE_SYMBOLS, "=\\<", 1.5f)) +
                listOf("*", "\"", "'", ":", ";", "!", "?").map { s ->
                    Key.char(s, more = mapOf("*" to "★ †", "\"" to "“ ” „ « »", "'" to "‘ ’ ‚ ‹ ›", "!" to "¡", "?" to "¿")[s].orEmpty())
                } +
                Key(KeyType.DELETE, width = 1.5f),
            bottomRow(field, Key(KeyType.TO_LETTERS, "ABC", 1.5f), showLanguageKey = showLanguageKey, numpadToggle = true),
        ),
    )

    /** Gboard's second symbols page (=\<): < and > take the places of the comma and period keys. */
    fun moreSymbols(field: FieldKind, showLanguageKey: Boolean = false): KeyboardLayout {
        if (field == FieldKind.PHONE) return phoneSymbols()
        val bottom = bottomRow(field, Key(KeyType.TO_LETTERS, "ABC", 1.5f), showLanguageKey = showLanguageKey, numpadToggle = true)
        val firstChar = bottom.indexOfFirst { it.type == KeyType.CHAR }
        val lastChar = bottom.indexOfLast { it.type == KeyType.CHAR }
        return KeyboardLayout(
            "more",
            listOf(
                "~ ` | • √ π ÷ × § ∆".split(' ').map { Key.char(it) },
                "£ ¢ € ¥ ^ ° = { } \\".split(' ').map { Key.char(it) },
                listOf(Key(KeyType.TO_SYMBOLS, "?123", 1.5f)) + "% © ® ™ ✓ [ ]".split(' ').map { Key.char(it) } +
                    Key(KeyType.DELETE, width = 1.5f),
                bottom.mapIndexed { i, k ->
                    when (i) {
                        firstChar -> Key.char("<", more = "‹ ≤ «")
                        lastChar -> Key.char(">", more = "› ≥ »")
                        else -> k
                    }
                },
            ),
        )
    }

    /**
     * Gboard's numpad (number fields) and phone pad (phone fields): four columns of pill keys. The
     * phone pad shows each digit's letters beside it and keeps + on a long press of 0. Reached from
     * the symbols page ([allowReturnToLetters]) the numpad fills the letters keyboard's height instead.
     */
    fun numbers(phone: Boolean, allowReturnToLetters: Boolean = false): KeyboardLayout {
        val dash = Key.char("-", label = "–")
        val rows = if (phone) {
            listOf(
                // "1" has no letters but stands in the digit column like the others (an empty caption).
                listOf(Key.char("1", sub = ""), Key.char("2", sub = "ABC"), Key.char("3", sub = "DEF"), dash),
                listOf(Key.char("4", sub = "GHI"), Key.char("5", sub = "JKL"), Key.char("6", sub = "MNO"), Key(KeyType.SPACE)),
                listOf(Key.char("7", sub = "PQRS"), Key.char("8", sub = "TUV"), Key.char("9", sub = "WXYZ"), Key(KeyType.DELETE)),
                listOf(Key(KeyType.TO_MORE_SYMBOLS, "*#", label = "* #"), Key.char("0", more = "+", sub = "+"), Key.char("."), Key(KeyType.ENTER)),
            )
        } else {
            val bottomLeft = if (allowReturnToLetters) Key(KeyType.TO_LETTERS, "ABC") else Key.char(",")
            listOf(
                listOf(Key.char("1"), Key.char("2"), Key.char("3"), dash),
                listOf(Key.char("4"), Key.char("5"), Key.char("6"), Key(KeyType.SPACE)),
                listOf(Key.char("7"), Key.char("8"), Key.char("9"), Key(KeyType.DELETE)),
                listOf(bottomLeft, Key.char("0"), Key.char("."), Key(KeyType.ENTER)),
            )
        }
        return KeyboardLayout("numbers", rows, padStyle = true, standalonePad = !allowReturnToLetters)
    }

    /** The phone pad's second page (behind *#): dialling symbols, with "123" back to the pad. */
    fun phoneSymbols(): KeyboardLayout = KeyboardLayout(
        "phone_symbols",
        listOf(
            listOf(Key.char("("), Key.char(")"), Key.char("/"), Key.char("-", label = "–")),
            listOf(Key.char("N"), Key.char(",", label = "Pause"), Key.char(";", label = "Wait"), Key(KeyType.SPACE)),
            listOf(Key.char("*"), Key.char("#"), Key.char("+"), Key(KeyType.DELETE)),
            listOf(Key(KeyType.TO_LETTERS, "123"), Key.char("."), Key.char(","), Key(KeyType.ENTER)),
        ),
        padStyle = true,
        standalonePad = true,
    )
}
