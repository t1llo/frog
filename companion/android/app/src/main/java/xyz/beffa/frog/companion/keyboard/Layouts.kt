package xyz.beffa.frog.companion.keyboard

/** What a key does. Character keys carry their text; the rest are actions. */
enum class KeyType { CHAR, SHIFT, DELETE, SPACE, ENTER, TO_SYMBOLS, TO_LETTERS, TO_MORE_SYMBOLS, TO_NUMBERS, EMOJI }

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

object Layouts {
    private val accents = mapOf(
        "q" to "", "w" to "", "e" to "è é ê ë ē ę ė", "r" to "", "t" to "þ", "y" to "ÿ ý",
        "u" to "ù ú û ü ū", "i" to "ì í î ï ī į", "o" to "ò ó ô ö õ ø œ ō", "p" to "",
        "a" to "à á â ä æ ã å ā", "s" to "ß ś š", "d" to "ð", "f" to "", "g" to "ğ", "h" to "",
        "j" to "", "k" to "", "l" to "ł", "z" to "ž ź ż", "x" to "", "c" to "ç ć č",
        "v" to "", "b" to "", "n" to "ñ ń", "m" to "",
    )
    private val digits = "1234567890"

    private fun letterRow(letters: String, withDigits: Boolean) = letters.mapIndexed { i, c ->
        val s = c.toString()
        Key.char(s, hint = if (withDigits) digits[i].toString() else null, more = accents[s].orEmpty())
    }

    private val numberRow = digits.map { Key.char(it.toString()) }

    private fun bottomRow(field: FieldKind, toOther: Key): List<Key> {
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
        return if (field == FieldKind.PASSWORD) {
            listOf(toOther, left, Key(KeyType.SPACE, width = 5f), period, Key(KeyType.ENTER, width = 1.5f))
        } else {
            listOf(toOther, left, Key(KeyType.EMOJI), Key(KeyType.SPACE, width = 4f), period, Key(KeyType.ENTER, width = 1.5f))
        }
    }

    fun letters(field: FieldKind, numberRow: Boolean): KeyboardLayout {
        val rows = buildList {
            if (numberRow) add(this@Layouts.numberRow)
            add(letterRow("qwertyuiop", withDigits = !numberRow))
            add(letterRow("asdfghjkl", withDigits = false))
            add(listOf(Key(KeyType.SHIFT, width = 1.5f)) + letterRow("zxcvbnm", false) + Key(KeyType.DELETE, width = 1.5f))
            add(bottomRow(field, Key(KeyType.TO_SYMBOLS, "?123", 1.5f)))
        }
        val indent = rows.map { if (it.size == 9 && it.all { k -> k.type == KeyType.CHAR }) 0.5f else 0f }
        return KeyboardLayout("letters", rows, indent)
    }

    fun symbols(field: FieldKind): KeyboardLayout = KeyboardLayout(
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
            bottomRow(field, Key(KeyType.TO_LETTERS, "ABC", 1.5f)),
        ),
    )

    fun moreSymbols(field: FieldKind): KeyboardLayout = KeyboardLayout(
        "more",
        listOf(
            "~ ` | • √ π ÷ × ¶ ∆".split(' ').map { Key.char(it) },
            "£ ¥ € ¢ ^ ° = { } \\".split(' ').map { Key.char(it) },
            listOf(Key(KeyType.TO_SYMBOLS, "?123", 1.5f)) + "% © ® ™ ✓ [ ]".split(' ').map { Key.char(it) } +
                Key(KeyType.DELETE, width = 1.5f),
            bottomRow(field, Key(KeyType.TO_LETTERS, "ABC", 1.5f)),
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
