package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale

/** The US English long-press letters and Gboard's bottom row (emoji key, globe, comma shortcuts). */
class LayoutsTest {

    private val english = Layouts.letters(FieldKind.TEXT, numberRow = false)

    private fun letterKey(layout: KeyboardLayout, s: String): Key =
        layout.rows.flatten().first { it.type == KeyType.CHAR && it.text == s }

    private fun bottom(layout: KeyboardLayout) = layout.rows.last()

    private fun shortcuts(vararg kinds: ShortcutKind) = kinds.map(Choice::shortcut)

    @Test fun englishMoreKeysAreAospEnglish() {
        val expected = mapOf(
            "a" to listOf("à", "á", "â", "ä", "æ", "ã", "å", "ā"),
            "c" to listOf("ç"),
            "e" to listOf("3", "é", "è", "ê", "ë", "ē"),
            "i" to listOf("8", "î", "ï", "í", "ī", "ì"),
            "n" to listOf("ñ"),
            "o" to listOf("9", "ô", "ö", "ò", "ó", "œ", "ø", "ō", "õ"),
            "s" to listOf("ß"),
            "u" to listOf("7", "û", "ü", "ù", "ú", "ū"),
            "y" to listOf("6", "ÿ", "ý"),
        )
        for ((letter, popup) in expected) assertEquals("popup of $letter", popup, letterKey(english, letter).popup)
    }

    @Test fun lettersWithoutChoicesShowNoDotsOrHint() {
        for (s in "ghjklzxvbmdf".map(Char::toString)) {
            val key = letterKey(english, s)
            assertTrue("$s has no long-press choices", key.popup.isEmpty())
            assertNull("$s has no corner hint", key.hint)
        }
        // The top row's other letters have only their digit.
        for (s in "qwrtp".map(Char::toString)) assertEquals(1, letterKey(english, s).popup.size)
    }

    @Test fun oneLanguageBottomRowHasTheEmojiKey() {
        val row = bottom(english)
        assertEquals(
            listOf(KeyType.TO_SYMBOLS, KeyType.CHAR, KeyType.EMOJI, KeyType.SPACE, KeyType.CHAR, KeyType.ENTER),
            row.map { it.type },
        )
        assertEquals(listOf(1.5f, 1f, 1f, 4f, 1f, 1.5f), row.map { it.width })
        assertEquals(",", row[1].text)
        assertEquals(".", row[4].text)
        // The emoji key is there, so the comma offers one-handed mode and settings only.
        assertEquals(shortcuts(ShortcutKind.ONE_HANDED, ShortcutKind.SETTINGS), row[1].popup)
    }

    @Test fun twoLanguagesPutTheGlobeWhereTheEmojiKeyWas() {
        val layout = Layouts.letters(
            FieldKind.TEXT,
            numberRow = false,
            languages = listOf(SuggestionLanguage.EN, SuggestionLanguage.DE),
            showLanguageKey = true,
        )
        val row = bottom(layout)
        assertEquals(
            listOf(KeyType.TO_SYMBOLS, KeyType.CHAR, KeyType.LANGUAGE, KeyType.SPACE, KeyType.CHAR, KeyType.ENTER),
            row.map { it.type },
        )
        assertEquals(listOf(1.5f, 1f, 1f, 4f, 1f, 1.5f), row.map { it.width })
        // Emoji moves into the comma's panel, first.
        assertEquals(shortcuts(ShortcutKind.EMOJI, ShortcutKind.ONE_HANDED, ShortcutKind.SETTINGS), row[1].popup)
    }

    @Test fun passwordsGetNoEmojiAnywhere() {
        val row = bottom(Layouts.letters(FieldKind.PASSWORD, numberRow = false))
        assertFalse(row.any { it.type == KeyType.EMOJI })
        assertEquals(shortcuts(ShortcutKind.ONE_HANDED, ShortcutKind.SETTINGS), row.first { it.text == "," }.popup)
        val twoLanguages = bottom(Layouts.letters(FieldKind.PASSWORD, numberRow = false, showLanguageKey = true))
        assertEquals(shortcuts(ShortcutKind.ONE_HANDED, ShortcutKind.SETTINGS), twoLanguages.first { it.text == "," }.popup)
    }

    @Test fun atAndSlashOnlyOnEmailAndUrlLayouts() {
        val email = bottom(Layouts.letters(FieldKind.EMAIL, numberRow = false))
        assertEquals("@", email[1].text)
        assertEquals(KeyType.EMOJI, email[2].type)
        val url = bottom(Layouts.letters(FieldKind.URL, numberRow = false))
        assertEquals("/", url[1].text)
        assertEquals(KeyType.EMOJI, url[2].type)
        val comma = bottom(english)[1]
        assertFalse("@" in comma.popup)
        assertFalse("/" in comma.popup)
    }

    @Test fun symbolPagesKeepTheirNumpadKey() {
        val one = bottom(Layouts.symbols(FieldKind.TEXT))
        assertEquals(listOf(KeyType.TO_LETTERS, KeyType.CHAR, KeyType.TO_NUMBERS, KeyType.SPACE, KeyType.CHAR, KeyType.ENTER), one.map { it.type })
        val two = bottom(Layouts.symbols(FieldKind.TEXT, showLanguageKey = true))
        assertEquals(KeyType.LANGUAGE, two[2].type)
        assertEquals(KeyType.TO_NUMBERS, two[3].type)
        assertEquals(10f, two.sumOf { it.width.toDouble() }.toFloat(), 1e-4f)
    }

    @Test fun shortcutChoicesRoundTripAndNeverLookLikeText() {
        for (kind in ShortcutKind.entries) {
            val token = Choice.shortcut(kind)
            assertEquals(kind, Choice.shortcutOf(token))
            // Shift upper-cases popup choices; a token survives that in any locale.
            assertEquals(token, token.uppercase(Locale.ROOT))
            assertEquals(token, token.uppercase(Locale.forLanguageTag("tr")))
        }
        for (text in listOf(",", "", "EMOJI", "", "EMOJIS", "emoji", ".com")) assertNull(text, Choice.shortcutOf(text))
    }

    /** One keyboard row at 40 px per key unit and 50 px tall, as [KeyTouchMachine] sees it. */
    private class RowBoard(row: List<Key>) : KeyBoard<Int> {
        val keys = row
        val lefts = FloatArray(row.size)
        val rights = FloatArray(row.size)
        override val boardWidth = 400f
        override val popupMinTop = -400f
        override val shiftState = ShiftState.OFF

        init {
            var x = 0f
            row.forEachIndexed { i, k ->
                lefts[i] = x
                x += k.width * 40f
                rights[i] = x
            }
        }

        override fun slotAt(x: Float, y: Float): Int = rights.indexOfFirst { x < it }.let { if (it < 0) keys.lastIndex else it }
        override fun keyOf(slot: Int) = keys[slot]
        override fun faceDistanceSq(slot: Int, x: Float, y: Float): Float {
            val dx = maxOf(0f, lefts[slot] - x, x - rights[slot])
            val dy = maxOf(0f, -y, y - 50f)
            return dx * dx + dy * dy
        }
        override fun faceCenterX(slot: Int) = (lefts[slot] + rights[slot]) / 2f
        override fun faceTop(slot: Int) = 0f
    }

    /** Records what the machine commits; choices go through Choice.route, as in KeyboardView.commitChoice. */
    private class Recorder : TouchOutput<Int> {
        val shortcuts = ArrayList<ShortcutKind>()
        val typed = StringBuilder()
        var panel: MoreKeysPanel? = null

        override fun commitChoice(text: String) = Choice.route(text, onShortcut = { shortcuts += it }) { typed.append(it) }
        override fun commitKey(slot: Int) = Unit
        override fun showMoreKeys(pointer: Int, slot: Int, items: List<String>, panel: MoreKeysPanel) { this.panel = panel }
        override fun press(slot: Int, down: Boolean) = Unit
        override fun showPreview(pointer: Int, slot: Int) = Unit
        override fun hidePreview(pointer: Int, linger: Boolean) = Unit
        override fun keyDownFeedback(kind: KeyFeedback) = Unit
        override fun haptic(kind: TouchHaptic) = Unit
        override fun delete(repeat: Int) = Unit
        override fun deleteRepeatFeedback() = Unit
        override fun deleteSwipe(words: Int) = Unit
        override fun deleteSwipeEnd(commit: Boolean) = Unit
        override fun deleteRelease() = Unit
        override fun space() = Unit
        override fun enter() = Unit
        override fun shift(state: ShiftState, held: Boolean) = Unit
        override fun switchKey(type: KeyType) = Unit
        override fun symbolChordEnd() = Unit
        override fun spaceLongPress() = Unit
        override fun spaceLongPressCancelled() = Unit
        override fun trackpad(active: Boolean) = Unit
        override fun cursor(steps: Int) = Unit
        override fun selectMoreKey(index: Int) = Unit
        override fun hideMoreKeys() = Unit
    }

    @Test fun longPressingTheCommaDispatchesItsShortcuts() {
        val board = RowBoard(bottom(Layouts.letters(FieldKind.TEXT, numberRow = false, showLanguageKey = true)))
        val out = Recorder()
        val machine = KeyTouchMachine(board, out, TouchConfig(density = 1f))
        val comma = board.keys.indexOfFirst { it.text == "," }
        val x = board.faceCenterX(comma)

        // Held and released in place: the default cell, emoji (the globe took the emoji key's place).
        machine.down(0, x, 25f, 0L)
        machine.onTimer(TouchConfig.LONG_PRESS_MS)
        machine.up(0, x, 25f, 400L)
        assertEquals(listOf(ShortcutKind.EMOJI), out.shortcuts)

        // Slid to the last cell: settings. Nothing is ever typed.
        machine.down(1, x, 25f, 1_000L)
        machine.onTimer(1_000L + TouchConfig.LONG_PRESS_MS)
        val panel = requireNotNull(out.panel)
        val last = panel.count - 1
        // Rows are tracked relative to where the finger was when the panel opened, so only x moves.
        val sx = (panel.cellLeft(last) + panel.cellRight(last)) / 2f
        machine.move(1, sx, 25f, 1_350L)
        machine.up(1, sx, 25f, 1_400L)
        assertEquals(listOf(ShortcutKind.EMOJI, ShortcutKind.SETTINGS), out.shortcuts)
        assertEquals("", out.typed.toString())
    }

    @Test fun routeSendsShortcutsToTheirActionAndTextToTheEditor() {
        val actions = ArrayList<ShortcutKind>()
        val typed = ArrayList<String>()
        for (kind in ShortcutKind.entries) Choice.route(Choice.shortcut(kind), { actions += it }) { typed += it }
        for (text in listOf("é", "@", "/", "SETTINGS", "")) Choice.route(text, { actions += it }) { typed += it }
        assertEquals(ShortcutKind.entries.toList(), actions)
        // Text that merely spells a shortcut's name is typed; a marker never reaches the editor.
        assertEquals(listOf("é", "@", "/", "SETTINGS", ""), typed)
    }

    @Test fun eachShortcutRunsItsOwnEntryPoint() {
        val ran = ArrayList<String>()
        fun run(kind: ShortcutKind) =
            Choice.dispatch(kind, emoji = { ran += "emoji" }, tool = { ran += "tool:$it" }, settings = { ran += "settings" })
        run(ShortcutKind.EMOJI)
        run(ShortcutKind.ONE_HANDED)
        run(ShortcutKind.SETTINGS)
        assertEquals(listOf("emoji", "tool:${ToolbarTool.ONE_HANDED}", "settings"), ran)
    }
}
