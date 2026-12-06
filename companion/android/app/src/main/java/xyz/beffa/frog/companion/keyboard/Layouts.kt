package xyz.beffa.frog.companion.keyboard

import java.util.Locale

/** What a key does. Character keys carry their text; the rest are actions. */
enum class KeyType { CHAR, SHIFT, DELETE, SPACE, ENTER, TO_SYMBOLS, TO_LETTERS, TO_MORE_SYMBOLS, TO_NUMBERS, EMOJI, LANGUAGE }

/**
 * One key. [width] is in key units (a row of ten letters is 10 units). [hint] is drawn small in the
 * corner and is the first choice of the long-press popup; [more] are the other choices.
 */
data class Key(
    val type: KeyType,
    val text: String = "",
    val width: Float = 1f,
    val hint: String? = null,
    val more: List<String> = emptyList(),
) {
    /** Long-press choices, hint first. */
    val popup: List<String> get() = listOfNotNull(hint) + more.filter { it != hint }

    companion object {
        fun char(text: String, hint: String? = null, more: String = "", width: Float = 1f) =
            Key(KeyType.CHAR, text, width, hint, more.split(' ').filter { it.isNotEmpty() })
    }
}

/** Rows of keys. [indent] lists, per row, how many key units of empty space sit on each side. */
data class KeyboardLayout(val name: String, val rows: List<List<Key>>, val indent: List<Float> = rows.map { 0f }) {
    /** The widest row in key units, including its indent: the unit every row is laid out against. */
    val units: Float get() = rows.indices.maxOf { i -> rows[i].sumOf { it.width.toDouble() }.toFloat() + 2 * indent[i] }
}

/** How the editor wants its text, from EditorInfo, reduced to what changes the keyboard. */
enum class FieldKind { TEXT, EMAIL, URL, NUMBER, PHONE, PASSWORD }

/**
 * Supported keyboard languages and layouts. [id] is persisted in [KeyboardPrefs]; [spaceLabel] sits
 * on the space bar; [locale] drives upper-casing and Android's spell checker.
 */
enum class KeyboardLanguage(
    val id: String,
    val label: String,
    val caption: String,
    val spaceLabel: String,
    val locale: Locale,
    val row1: String,
    val row2: String,
    val row3: String,
    val accentOverrides: Map<String, String> = emptyMap(),
) {
    EN(
        id = "en",
        label = "English",
        caption = "QWERTY",
        spaceLabel = "English",
        locale = Locale.US,
        row1 = "qwertyuiop",
        row2 = "asdfghjkl",
        row3 = "zxcvbnm",
    ),
    DE(
        id = "de",
        label = "Deutsch",
        caption = "QWERTZ",
        spaceLabel = "Deutsch",
        locale = Locale.GERMANY,
        row1 = "qwertzuiop",
        row2 = "asdfghjkl",
        row3 = "yxcvbnm",
        accentOverrides = mapOf(
            "a" to "ä à á â æ ã å ā",
            "o" to "ö ò ó ô õ ø œ ō",
            "u" to "ü ù ú û ū",
            "s" to "ß ś š",
        ),
    ),
    DE_UMLAUT(
        id = "de_umlaut",
        label = "Deutsch (ÄÖÜ)",
        caption = "QWERTZ with ä, ö, ü keys",
        spaceLabel = "Deutsch",
        locale = Locale.GERMANY,
        row1 = "qwertzuiopü",
        row2 = "asdfghjklöä",
        row3 = "yxcvbnm",
        accentOverrides = mapOf(
            "a" to "ä à á â æ ã å ā",
            "o" to "ö ò ó ô õ ø œ ō",
            "u" to "ü ù ú û ū",
            "s" to "ß ś š",
        ),
    ),
    DE_CH(
        id = "de_ch",
        label = "Deutsch (Schweiz)",
        caption = "QWERTZ",
        spaceLabel = "Deutsch (CH)",
        locale = Locale.forLanguageTag("de-CH"),
        row1 = "qwertzuiop",
        row2 = "asdfghjkl",
        row3 = "yxcvbnm",
        accentOverrides = mapOf(
            "a" to "ä à á â æ ã å ā",
            "e" to "é è ê ë ē ę ė",
            "o" to "ö ò ó ô õ ø œ ō",
            "u" to "ü ù ú û ū",
            "c" to "ç ć č",
            "s" to "ß ś š",
        ),
    ),
    FR(
        id = "fr",
        label = "Français",
        caption = "AZERTY",
        spaceLabel = "Français",
        locale = Locale.FRANCE,
        row1 = "azertyuiop",
        row2 = "qsdfghjklm",
        row3 = "wxcvbn",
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
        caption = "QWERTY with ñ",
        spaceLabel = "Español",
        locale = Locale.forLanguageTag("es-ES"),
        row1 = "qwertyuiop",
        row2 = "asdfghjklñ",
        row3 = "zxcvbnm",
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
        caption = "QWERTY",
        spaceLabel = "Italiano",
        locale = Locale.ITALY,
        row1 = "qwertyuiop",
        row2 = "asdfghjkl",
        row3 = "zxcvbnm",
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
        caption = "QWERTY",
        spaceLabel = "Português",
        locale = Locale.forLanguageTag("pt-BR"),
        row1 = "qwertyuiop",
        row2 = "asdfghjkl",
        row3 = "zxcvbnm",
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
        caption = "QWERTY",
        spaceLabel = "Nederlands",
        locale = Locale.forLanguageTag("nl-NL"),
        row1 = "qwertyuiop",
        row2 = "asdfghjkl",
        row3 = "zxcvbnm",
        accentOverrides = mapOf(
            "e" to "ë é è ê ē ę ė",
            "i" to "ï í ì î ī į",
            "o" to "ö ó ò ô õ ø œ ō",
            "u" to "ü ú ù û ū",
            "a" to "á ä à â æ ã å ā",
        ),
    );

    companion object {
        fun byId(id: String): KeyboardLanguage? = entries.firstOrNull { it.id == id }

        /** Sensible starting languages for the phone's current locale. */
        fun defaultsFor(locale: Locale = Locale.getDefault()): List<KeyboardLanguage> {
            val lang = locale.language.lowercase(Locale.ROOT)
            val country = locale.country.uppercase(Locale.ROOT)
            val primary = when {
                lang == "de" && country == "CH" -> DE_CH
                lang == "de" -> DE
                lang == "fr" -> FR
                lang == "es" -> ES
                lang == "it" -> IT
                lang == "pt" -> PT
                lang == "nl" -> NL
                else -> EN
            }
            return if (primary == EN) listOf(EN) else listOf(primary, EN)
        }
    }
}

object Layouts {
    private val defaultAccents = mapOf(
        "q" to "", "w" to "", "e" to "è é ê ë ē ę ė", "r" to "", "t" to "þ", "y" to "ÿ ý",
        "u" to "ù ú û ü ū", "i" to "ì í î ï ī į", "o" to "ò ó ô ö õ ø œ ō", "p" to "",
        "a" to "à á â ä æ ã å ā", "s" to "ß ś š", "d" to "ð", "f" to "", "g" to "ğ", "h" to "",
        "j" to "", "k" to "", "l" to "ł", "z" to "ž ź ż", "x" to "", "c" to "ç ć č",
        "v" to "", "b" to "", "n" to "ñ ń", "m" to "",
        "ä" to "à á â æ", "ö" to "ò ó ô œ ø", "ü" to "ù ú û", "ñ" to "n ń",
    )
    private val digits = "1234567890"

    private fun letterRow(letters: String, withDigits: Boolean, language: KeyboardLanguage) = letters.mapIndexed { i, c ->
        val s = c.toString()
        val hint = if (withDigits && i < digits.length) digits[i].toString() else null
        val more = language.accentOverrides[s] ?: defaultAccents[s].orEmpty()
        Key.char(s, hint = hint, more = more)
    }

    private fun numberRow(totalUnits: Float): List<Key> {
        val w = totalUnits / digits.length
        return digits.map { Key.char(it.toString(), width = w) }
    }

    private fun bottomRow(field: FieldKind, toOther: Key, totalUnits: Float = 10f, showLanguageKey: Boolean = false): List<Key> {
        val left = when (field) {
            FieldKind.EMAIL -> Key.char("@", more = ",")
            FieldKind.URL -> Key.char("/", more = ", :")
            else -> Key.char(",", more = "@ /")
        }
        val period = when (field) {
            FieldKind.EMAIL, FieldKind.URL -> Key.char(".", more = ".com .org .net - _")
            else -> Key.char(".", hint = "!", more = "? , ' \" - : ; …")
        }
        // Passwords get no emoji key: the space bar takes its room.
        val hasEmoji = field != FieldKind.PASSWORD
        val fixed = toOther.width + left.width +
            (if (showLanguageKey) 1f else 0f) +
            (if (hasEmoji) 1f else 0f) +
            period.width + 1.5f
        val spaceWidth = totalUnits - fixed
        return buildList {
            add(toOther)
            add(left)
            if (showLanguageKey) add(Key(KeyType.LANGUAGE))
            if (hasEmoji) add(Key(KeyType.EMOJI))
            add(Key(KeyType.SPACE, width = spaceWidth))
            add(period)
            add(Key(KeyType.ENTER, width = 1.5f))
        }
    }

    fun letters(
        field: FieldKind,
        numberRow: Boolean,
        language: KeyboardLanguage = KeyboardLanguage.EN,
        showLanguageKey: Boolean = false,
    ): KeyboardLayout {
        val totalUnits = maxOf(language.row1.length, language.row2.length).toFloat()
        val sideWidth = (totalUnits - language.row3.length) / 2f
        val rows = buildList {
            if (numberRow) add(numberRow(totalUnits))
            add(letterRow(language.row1, withDigits = !numberRow, language = language))
            add(letterRow(language.row2, withDigits = false, language = language))
            add(listOf(Key(KeyType.SHIFT, width = sideWidth)) + letterRow(language.row3, false, language) + Key(KeyType.DELETE, width = sideWidth))
            add(bottomRow(field, Key(KeyType.TO_SYMBOLS, "?123", 1.5f), totalUnits = totalUnits, showLanguageKey = showLanguageKey))
        }
        val indent = rows.map { row ->
            val sum = row.sumOf { it.width.toDouble() }.toFloat()
            if (sum < totalUnits) (totalUnits - sum) / 2f else 0f
        }
        return KeyboardLayout("letters", rows, indent)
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
            bottomRow(field, Key(KeyType.TO_LETTERS, "ABC", 1.5f), showLanguageKey = showLanguageKey),
        ),
    )

    fun moreSymbols(field: FieldKind, showLanguageKey: Boolean = false): KeyboardLayout = KeyboardLayout(
        "more",
        listOf(
            "~ ` | • √ π ÷ × ¶ ∆".split(' ').map { Key.char(it) },
            "£ ¥ € ¢ ^ ° = { } \\".split(' ').map { Key.char(it) },
            listOf(Key(KeyType.TO_SYMBOLS, "?123", 1.5f)) + "% © ® ™ ✓ [ ]".split(' ').map { Key.char(it) } +
                Key(KeyType.DELETE, width = 1.5f),
            bottomRow(field, Key(KeyType.TO_LETTERS, "ABC", 1.5f), showLanguageKey = showLanguageKey),
        ),
    )

    fun numbers(phone: Boolean): KeyboardLayout {
        val side = if (phone) listOf("+", "*", "#") else listOf("-", ",", ".")
        return KeyboardLayout(
            "numbers",
            listOf(
                listOf(Key.char("1"), Key.char("2"), Key.char("3"), Key.char(side[0])),
                listOf(Key.char("4"), Key.char("5"), Key.char("6"), Key(KeyType.SPACE)),
                listOf(Key.char("7"), Key.char("8"), Key.char("9"), Key(KeyType.DELETE)),
                listOf(Key.char(side[1]), Key.char("0"), Key.char(side[2]), Key(KeyType.ENTER)),
            ),
        )
    }
}
