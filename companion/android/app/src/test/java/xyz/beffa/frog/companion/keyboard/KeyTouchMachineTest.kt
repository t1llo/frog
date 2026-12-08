package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import kotlin.math.max

/**
 * Drives [KeyTouchMachine] with synthetic pointer sequences on a small fake keyboard (1 px = 1 dp,
 * keys 40 x 50 with 2 px gaps) and checks what it types, in which order, and with which modifiers.
 */
class KeyTouchMachineTest {

    /** Hit area [left]..[right] reaches the board edges; the face is the key's own cell inset by 2 px. */
    private class Slot(val key: Key, val left: Float, val top: Float, val right: Float, val bottom: Float, x: Float, w: Float) {
        val faceLeft = x + 2f
        val faceTop = top + 2f
        val faceRight = x + w - 2f
        val faceBottom = bottom - 2f
        override fun toString() = key.text.ifEmpty { key.type.name }
    }

    private class Board : KeyBoard<Slot> {
        var rows: List<List<Slot>> = emptyList()
        override var shiftState = ShiftState.OFF
        override val boardWidth = 400f
        override val popupMinTop = -50f

        override fun slotAt(x: Float, y: Float): Slot? {
            val row = rows.firstOrNull { y < it.first().bottom } ?: rows.last()
            return row.firstOrNull { x < it.right } ?: row.last()
        }

        override fun keyOf(slot: Slot) = slot.key
        override fun faceDistanceSq(slot: Slot, x: Float, y: Float): Float {
            val dx = max(0f, max(slot.faceLeft - x, x - slot.faceRight))
            val dy = max(0f, max(slot.faceTop - y, y - slot.faceBottom))
            return dx * dx + dy * dy
        }
        override fun faceCenterX(slot: Slot) = (slot.faceLeft + slot.faceRight) / 2f
        override fun faceTop(slot: Slot) = slot.faceTop

        fun find(text: String): Slot = rows.flatten().first { it.toString() == text }
    }

    private val letters = listOf(
        "qwertyuiop".mapIndexed { i, c ->
            val hint = "1234567890"[i].toString()
            if (c == 'e') Key.char("e", hint = hint, more = "é è ê ë ē") else Key.char(c.toString(), hint = hint)
        },
        "asdfghjkl".map { Key.char(it.toString()) },
        listOf(Key(KeyType.SHIFT, width = 1.5f)) + "zxcvbnm".map { Key.char(it.toString()) } + Key(KeyType.DELETE, width = 1.5f),
        listOf(Key(KeyType.TO_SYMBOLS, "?123", 1.5f), Key.char(","), Key(KeyType.EMOJI), Key(KeyType.SPACE, width = 4f), Key.char(".", more = ", ? !"), Key(KeyType.ENTER, width = 1.5f)),
    )
    private val symbols = listOf(
        "1234567890".map { Key.char(it.toString()) },
        "@#\$_&-+()/".map { Key.char(it.toString()) },
        listOf(Key(KeyType.TO_MORE_SYMBOLS, "=\\<", 1.5f)) + "*\"':;!?".map { Key.char(it.toString()) } + Key(KeyType.DELETE, width = 1.5f),
        listOf(Key(KeyType.TO_LETTERS, "ABC", 1.5f), Key.char(","), Key(KeyType.TO_NUMBERS, "1234"), Key(KeyType.SPACE, width = 4f), Key.char("."), Key(KeyType.ENTER, width = 1.5f)),
    )

    /** Letters with 2+ languages: the globe takes the emoji key's place. */
    private val lettersWithGlobe = letters.dropLast(1) + listOf(
        listOf(Key(KeyType.TO_SYMBOLS, "?123", 1.5f), Key.char(","), Key(KeyType.LANGUAGE), Key(KeyType.SPACE, width = 4f), Key.char(".", more = ", ? !"), Key(KeyType.ENTER, width = 1.5f)),
    )

    private fun place(layout: List<List<Key>>): List<List<Slot>> = layout.mapIndexed { r, row ->
        val units = row.sumOf { it.width.toDouble() }.toFloat()
        var x = (10f - units) / 2f * 40f
        row.mapIndexed { i, key ->
            val w = key.width * 40f
            val left = if (i == 0) 0f else x
            val right = if (i == row.lastIndex) 400f else x + w
            val slot = Slot(key, left, r * 50f, right, r * 50f + 50f, x, w)
            x += w
            slot
        }
    }

    private val board = Board()
    private val events = ArrayList<String>()
    private val typed = StringBuilder()
    private var heldShift = false
    private var moreKeysItems: List<String> = emptyList()
    /** What [KeyTouchMachine.isSymbolKeyHeld] said each time something was typed (the service asks then). */
    private val symbolHeldWhenTyped = ArrayList<Boolean>()
    /** Keys drawn pressed right now. */
    private val pressed = HashSet<String>()
    private lateinit var machine: KeyTouchMachine<Slot>

    private val output = object : TouchOutput<Slot> {
        override fun press(slot: Slot, down: Boolean) {
            if (down) pressed += slot.toString() else pressed -= slot.toString()
        }
        override fun showPreview(pointer: Int, slot: Slot) { events += "preview:$slot" }
        override fun hidePreview(pointer: Int, linger: Boolean) = Unit
        override fun keyDownFeedback(kind: KeyFeedback) { events += "feedback:$kind" }
        override fun haptic(kind: TouchHaptic) { events += "haptic:$kind" }
        override fun commitKey(slot: Slot) = type(slot.key.text)
        override fun commitChoice(text: String) = type(text)
        override fun delete(repeat: Int) {
            events += "delete:$repeat"
            if (typed.isNotEmpty()) typed.setLength(typed.length - 1)
        }
        override fun deleteRepeatFeedback() { events += "deleteFeedback" }
        override fun deleteSwipe(words: Int) { events += "swipe:$words" }
        override fun deleteSwipeEnd(commit: Boolean) { events += "swipeEnd:$commit" }
        override fun deleteRelease() { events += "deleteRelease" }
        override fun space() = type(" ")
        override fun enter() = type("\n")
        override fun shift(state: ShiftState, held: Boolean) {
            events += "shift:$state" + if (held) ":held" else ""
            board.shiftState = state
            heldShift = held
        }
        override fun switchKey(type: KeyType) {
            events += "switch:$type"
            when (type) {
                KeyType.TO_SYMBOLS -> board.rows = place(symbols)
                KeyType.TO_LETTERS -> board.rows = place(letters)
                else -> Unit
            }
        }
        override fun symbolChordEnd() {
            events += "symbolChordEnd"
            board.rows = place(letters)
        }
        override fun spaceLongPress() { events += "spaceLongPress" }
        override fun spaceLongPressCancelled() { events += "spaceLongPressCancelled" }
        override fun trackpad(active: Boolean) { events += "trackpad:$active" }
        override fun cursor(steps: Int) { events += "cursor:$steps" }
        override fun showMoreKeys(pointer: Int, slot: Slot, items: List<String>, panel: MoreKeysPanel) {
            events += "moreKeys:${items.joinToString("")}"
            moreKeysItems = items
        }
        override fun selectMoreKey(index: Int) { events += "select:$index" }
        override fun hideMoreKeys() { events += "hideMoreKeys" }
        override fun closeMoreKeysAfterChoice() { events += "closeMoreKeys" }

        private fun type(text: String) {
            val cased = if (board.shiftState != ShiftState.OFF && board.rows.first().first().key.text == "q") text.uppercase() else text
            symbolHeldWhenTyped += machine.isSymbolKeyHeld
            typed.append(cased)
            events += "text:$cased"
            // The service drops a one-shot Shift after one letter unless a finger holds it.
            if (!heldShift && board.shiftState == ShiftState.ON && cased.length == 1 && cased[0].isLetter()) board.shiftState = ShiftState.OFF
        }
    }

    @Before fun setUp() {
        board.rows = place(letters)
        machine = KeyTouchMachine(board, output, TouchConfig(density = 1f))
    }

    private fun center(text: String): Pair<Float, Float> {
        val s = board.find(text)
        return (s.left + s.right) / 2f to (s.top + s.bottom) / 2f
    }

    private val downAt = HashMap<Int, Pair<Float, Float>>()

    private fun down(id: Int, key: String, t: Long) {
        val p = center(key)
        downAt[id] = p
        machine.down(id, p.first, p.second, t)
    }

    /** Lifts the finger where it went down (the layout may have changed under it). */
    private fun lift(id: Int, t: Long) {
        val (x, y) = downAt.getValue(id)
        machine.up(id, x, y, t)
    }

    private fun up(id: Int, key: String, t: Long) = center(key).let { (x, y) -> machine.up(id, x, y, t) }
    private fun move(id: Int, x: Float, y: Float, t: Long) = machine.move(id, x, y, t)
    private fun tap(key: String, t: Long, id: Int = 0) {
        down(id, key, t)
        lift(id, t + 60)
    }

    private fun shiftEvents() = events.filter { it.startsWith("shift:") }

    /** Fires every timer due by [t], as the view's handler would have. */
    private fun runTimersUntil(t: Long) {
        while (machine.nextDeadline() <= t) machine.onTimer(machine.nextDeadline())
    }

    private fun cursorTotal() = events.filter { it.startsWith("cursor:") }.sumOf { it.removePrefix("cursor:").toInt() }

    // region rollover

    @Test fun singleTapsTypeOnRelease() {
        down(0, "h", 0)
        assertEquals("", typed.toString())
        up(0, "h", 60)
        tap("i", 200)
        assertEquals("hi", typed.toString())
    }

    @Test fun twoThumbInterleavingKeepsExactOrder() {
        // a down, b down, b up, a up: the older finger is typed first when the newer one lifts.
        down(0, "a", 0)
        down(1, "b", 30)
        up(1, "b", 80)
        assertEquals("ab", typed.toString())
        up(0, "a", 120)
        assertEquals("ab", typed.toString())

        // Plain rollover: a down, b down, a up, b up.
        typed.clear()
        down(0, "c", 200)
        down(1, "d", 230)
        up(0, "c", 260)
        up(1, "d", 300)
        assertEquals("cd", typed.toString())
    }

    @Test fun threeFingersKeepOrder() {
        down(0, "t", 0)
        down(1, "h", 20)
        down(2, "e", 40)
        up(2, "e", 70)
        up(0, "t", 80)
        up(1, "h", 90)
        assertEquals("the", typed.toString())
    }

    @Test fun olderFingerCanStillSlideUntilTheNewerOneLifts() {
        down(0, "a", 0)
        down(1, "k", 20)
        // The older finger rolls onto s before the newer one lifts: s is what it types.
        val (sx, sy) = center("s")
        move(0, sx, sy, 40)
        up(1, "k", 70)
        assertEquals("sk", typed.toString())
        up(0, "s", 90)
        assertEquals("sk", typed.toString())
    }

    @Test fun rolloverDoesNotOpenTheOlderFingersPopup() {
        down(0, "e", 0)
        down(1, "r", 100)
        // e's long-press (due at 300) was cancelled by the second finger; r's is due at 400.
        machine.onTimer(350)
        assertFalse(machine.isMoreKeysOpen)
        up(1, "r", 380)
        up(0, "e", 390)
        assertEquals("er", typed.toString())
    }

    @Test fun modifierDownTypesOlderFingersFirst() {
        down(0, "a", 0)
        down(1, "SHIFT", 20)
        // a was typed in lower case before Shift went on.
        assertEquals("a", typed.toString())
        assertEquals("shift:ON:held", shiftEvents().single())
        up(1, "SHIFT", 80)
        up(0, "a", 90)
        tap("b", 150)
        assertEquals("aB", typed.toString())
    }

    @Test fun spaceHeldWhileTheNextLetterLandsIsTypedFirst() {
        down(0, "SPACE", 0)
        down(1, "w", 30)
        up(1, "w", 80)
        up(0, "SPACE", 100)
        assertEquals(" w", typed.toString())
    }

    @Test fun cancelledPointerTypesNothing() {
        down(0, "a", 0)
        machine.cancel(0)
        tap("b", 100)
        assertEquals("b", typed.toString())
    }

    @Test fun enterTappedWhileALetterIsHeldTypesTheLetterFirst() {
        down(0, "k", 0)
        tap("ENTER", 30, id = 1)
        assertEquals("k\n", typed.toString())
        up(0, "k", 120)
        assertEquals("k\n", typed.toString())
    }

    @Test fun reusedPointerIdWithoutAnUpDropsTheStaleLetter() {
        down(0, "a", 0)
        // The system lost a's UP and reuses id 0: a types nothing, b types normally.
        down(0, "b", 100)
        assertEquals(1, machine.pointerCount)
        up(0, "b", 160)
        assertEquals("b", typed.toString())
    }

    @Test fun anEleventhFingerIsIgnored() {
        val keys = "qwertyuiop"
        for (i in keys.indices) down(i, keys[i].toString(), i * 10L)
        assertEquals(KeyTouchMachine.MAX_POINTERS, machine.pointerCount)
        down(10, "a", 200)
        assertEquals(KeyTouchMachine.MAX_POINTERS, machine.pointerCount)
        for (i in keys.indices) lift(i, 300L + i)
        machine.up(10, 0f, 75f, 400)
        assertEquals(keys, typed.toString())
    }

    @Test fun aModifierLandingLeavesASpaceDragAlone() {
        down(0, "SPACE", 0)
        val (x, y) = center("SPACE")
        move(0, x + 30f, y, 40)
        assertTrue(events.contains("trackpad:true"))
        down(1, "SHIFT", 80)
        // The trackpad finger is in a gesture: it is not typed (no space) and keeps moving the cursor.
        assertEquals("", typed.toString())
        move(0, x + 60f, y, 120)
        assertEquals(5, cursorTotal())
        lift(1, 150)
        machine.up(0, x + 60f, y, 200)
        assertEquals("", typed.toString())
        assertEquals("trackpad:false", events.last { it.startsWith("trackpad") })
    }

    @Test fun cancelAllTypesNothing() {
        down(0, "a", 0)
        down(1, "b", 10)
        machine.cancelAll()
        up(0, "a", 50)
        up(1, "b", 60)
        assertEquals("", typed.toString())
        assertEquals(0, machine.pointerCount)
    }

    // endregion

    // region sliding

    @Test fun slidingNeedsEightDpPastTheKeyFace() {
        down(0, "a", 0)
        val a = board.find("a")
        // 7 px past a's face edge (already inside s's hit area): still a.
        move(0, a.faceRight + 7f, 75f, 20)
        up(0, "a", 60)
        assertEquals("a", typed.toString())

        typed.clear()
        down(0, "a", 100)
        move(0, a.faceRight + 9f, 75f, 120)
        machine.up(0, a.faceRight + 9f, 75f, 160)
        assertEquals("s", typed.toString())
    }

    @Test fun slidingRestartsTheLongPressTimer() {
        down(0, "w", 0)
        val (ex, ey) = center("e")
        move(0, ex, ey, 250)
        machine.onTimer(320)
        assertFalse(machine.isMoreKeysOpen)
        machine.onTimer(550)
        assertTrue(machine.isMoreKeysOpen)
    }

    // endregion

    // region shift

    @Test fun shiftTapGivesOneCapital() {
        tap("SHIFT", 0)
        assertEquals(listOf("shift:ON:held", "shift:ON"), shiftEvents())
        tap("h", 500)
        tap("i", 700)
        assertEquals("Hi", typed.toString())
    }

    @Test fun shiftTapWhileOnTurnsItOffOnRelease() {
        board.shiftState = ShiftState.ON
        down(0, "SHIFT", 0)
        assertEquals(ShiftState.ON, board.shiftState)
        up(0, "SHIFT", 80)
        assertEquals(ShiftState.OFF, board.shiftState)
    }

    @Test fun doubleTapWithinThreeHundredMsOfReleaseLocksCaps() {
        tap("SHIFT", 0) // released at 60
        down(0, "SHIFT", 60 + 290)
        assertEquals(ShiftState.LOCKED, board.shiftState)
        up(0, "SHIFT", 420)
        assertEquals(ShiftState.LOCKED, board.shiftState)
        tap("a", 600)
        tap("b", 700)
        assertEquals("AB", typed.toString())
        // One more tap unlocks.
        tap("SHIFT", 1500)
        assertEquals(ShiftState.OFF, board.shiftState)
    }

    @Test fun doubleTapOutOfCapsLockStaysOff() {
        board.shiftState = ShiftState.LOCKED
        tap("SHIFT", 0) // unlocks, released at 60
        assertEquals(ShiftState.OFF, board.shiftState)
        down(0, "SHIFT", 60 + 200)
        assertEquals(ShiftState.OFF, board.shiftState)
        up(0, "SHIFT", 330)
        assertEquals(ShiftState.OFF, board.shiftState)
        tap("a", 500)
        assertEquals("a", typed.toString())
        // The ignored tap does not start a new double tap either; a later tap shifts as usual.
        tap("SHIFT", 600)
        assertEquals(ShiftState.ON, board.shiftState)
    }

    @Test fun slowTapAfterUnlockingShifts() {
        board.shiftState = ShiftState.LOCKED
        tap("SHIFT", 0) // unlocks, released at 60
        down(0, "SHIFT", 60 + 301)
        assertEquals(ShiftState.ON, board.shiftState)
        up(0, "SHIFT", 440)
        assertEquals(ShiftState.ON, board.shiftState)
    }

    @Test fun doubleTapFromOnLocksCaps() {
        board.shiftState = ShiftState.ON
        tap("SHIFT", 0) // ON -> OFF, released at 60
        assertEquals(ShiftState.OFF, board.shiftState)
        down(0, "SHIFT", 60 + 100)
        assertEquals(ShiftState.LOCKED, board.shiftState)
        up(0, "SHIFT", 220)
        assertEquals(ShiftState.LOCKED, board.shiftState)
    }

    @Test fun reusedPointerIdDoesNotUndoASettledShift() {
        // Shift is flushed (released) by a modifier landing, then its id comes back without an UP.
        tap("SHIFT", 0)
        assertEquals(ShiftState.ON, board.shiftState)
        down(0, "SHIFT", 1_000)
        down(1, "?123", 1_050) // flushes the Shift finger: ON -> OFF
        val settled = board.shiftState
        lift(1, 1_100)
        board.rows = place(letters)
        down(0, "a", 1_200) // id 0 reused while the machine still tracks the released Shift
        assertEquals(settled, board.shiftState)
        assertEquals(1, shiftEvents().count { it == "shift:$settled" })
    }

    @Test fun slowSecondTapDoesNotLock() {
        tap("SHIFT", 0) // released at 60
        down(0, "SHIFT", 60 + 301)
        up(0, "SHIFT", 440)
        assertEquals(ShiftState.OFF, board.shiftState)
    }

    @Test fun letterBetweenShiftTapsPreventsLock() {
        tap("SHIFT", 0)
        tap("a", 100)
        down(0, "SHIFT", 200)
        assertEquals(ShiftState.ON, board.shiftState)
    }

    @Test fun shiftChordThenTapDoesNotLock() {
        down(0, "SHIFT", 0)
        down(1, "a", 50)
        up(1, "a", 100)
        up(0, "SHIFT", 150)
        assertEquals(ShiftState.OFF, board.shiftState)
        down(0, "SHIFT", 250)
        assertEquals(ShiftState.ON, board.shiftState)
    }

    @Test fun shiftHeldAsChordTypesCapitalsThenReleases() {
        down(0, "SHIFT", 0)
        tap("a", 50, id = 1)
        tap("b", 150, id = 1)
        up(0, "SHIFT", 300)
        tap("c", 400)
        assertEquals("ABc", typed.toString())
        assertEquals(listOf("shift:ON:held", "shift:OFF"), shiftEvents())
    }

    @Test fun releasingShiftWhileTheLetterIsStillDownStillCapitalises() {
        down(0, "SHIFT", 0)
        down(1, "a", 50)
        up(0, "SHIFT", 90)
        up(1, "a", 120)
        assertEquals("A", typed.toString())
        assertEquals(ShiftState.OFF, board.shiftState)
    }

    @Test fun slideFromShiftOntoALetterTypesOneCapital() {
        down(0, "SHIFT", 0)
        val (zx, zy) = center("z")
        move(0, zx, zy, 40)
        machine.up(0, zx, zy, 80)
        tap("a", 200)
        assertEquals("Za", typed.toString())
        assertEquals(ShiftState.OFF, board.shiftState)
    }

    @Test fun shiftHeldWithRolledOverLettersCapitalisesBoth() {
        down(0, "SHIFT", 0)
        down(1, "a", 40)
        down(2, "b", 60)
        up(1, "a", 90)
        up(2, "b", 110)
        up(0, "SHIFT", 200)
        assertEquals("AB", typed.toString())
        assertEquals(ShiftState.OFF, board.shiftState)
    }

    @Test fun cancelledShiftPressRestoresTheStateBefore() {
        down(0, "SHIFT", 0)
        assertEquals(ShiftState.ON, board.shiftState)
        machine.cancelAll()
        assertEquals(ShiftState.OFF, board.shiftState)
        // Nor does it start a double tap.
        down(0, "SHIFT", 100)
        assertEquals(ShiftState.ON, board.shiftState)
    }

    @Test fun cancelledShiftChordKeepsWhatWasTyped() {
        down(0, "SHIFT", 0)
        tap("a", 40, id = 1)
        machine.cancel(0)
        assertEquals("A", typed.toString())
        assertEquals(ShiftState.OFF, board.shiftState)
        tap("b", 200)
        assertEquals("Ab", typed.toString())
    }

    @Test fun capsLockSurvivesAChord() {
        board.shiftState = ShiftState.LOCKED
        down(0, "SHIFT", 0)
        tap("a", 40, id = 1)
        up(0, "SHIFT", 120)
        assertEquals(ShiftState.LOCKED, board.shiftState)
    }

    // endregion

    // region ?123

    @Test fun symbolKeyTapStaysInSymbols() {
        tap("?123", 0)
        assertEquals("@", board.rows[1].first().toString())
        assertFalse(events.contains("symbolChordEnd"))
    }

    @Test fun symbolChordTypesASymbolAndReturnsToLetters() {
        down(0, "?123", 0)
        tap("!", 60, id = 1)
        lift(0, 200)
        assertEquals("!", typed.toString())
        assertTrue(events.contains("symbolChordEnd"))
        assertEquals("q", board.rows[0].first().toString())
    }

    @Test fun slideFromSymbolKeyOntoASymbolAndBack() {
        down(0, "?123", 0)
        val (x, y) = center("(")
        move(0, x, y, 50)
        machine.up(0, x, y, 120)
        assertEquals("(", typed.toString())
        assertTrue(events.contains("symbolChordEnd"))
        assertEquals("q", board.rows[0].first().toString())
    }

    @Test fun symbolKeyHeldOnlyWhileAFingerIsOnIt() {
        assertFalse(machine.isSymbolKeyHeld)
        down(0, "?123", 0)
        assertTrue(machine.isSymbolKeyHeld)
        // Typing with the other thumb keeps it held (the service must not switch back meanwhile).
        tap("!", 60, id = 1)
        assertEquals(listOf(true), symbolHeldWhenTyped)
        lift(0, 200)
        assertFalse(machine.isSymbolKeyHeld)

        // Rollover: ?123 lifted before the symbol finger, which is typed first, still as a chord.
        down(0, "?123", 1_000)
        down(1, "@", 1_040)
        lift(0, 1_080)
        assertEquals(listOf(true, true), symbolHeldWhenTyped)
        assertEquals("!@", typed.toString())
        lift(1, 1_100)
        assertEquals("!@", typed.toString())

        // Slid onto a symbol: by the time that symbol is typed, ?123 no longer counts as held.
        down(0, "?123", 2_000)
        val (x, y) = center("(")
        move(0, x, y, 2_050)
        assertFalse(machine.isSymbolKeyHeld)
        machine.up(0, x, y, 2_100)
        assertEquals("!@(", typed.toString())
        assertEquals(listOf(true, true, false), symbolHeldWhenTyped)
    }

    @Test fun spaceDuringASymbolChordTypesAndTheChordStillEnds() {
        down(0, "?123", 0)
        tap("1", 50, id = 1)
        tap("SPACE", 120, id = 1)
        assertEquals("1 ", typed.toString())
        assertFalse(events.contains("symbolChordEnd"))
        lift(0, 300)
        assertEquals(1, events.count { it == "symbolChordEnd" })
    }

    @Test fun cancellingASymbolChordReturnsToLetters() {
        down(0, "?123", 0)
        tap("!", 50, id = 1)
        machine.cancelAll()
        assertEquals(1, events.count { it == "symbolChordEnd" })
        assertEquals("q", board.rows[0].first().toString())
        // A plain ?123 press that is cancelled typed nothing, so it stays on the symbols.
        events.clear()
        down(0, "?123", 500)
        machine.cancel(0)
        assertFalse(events.contains("symbolChordEnd"))
    }

    @Test fun symbolsPageKeysSwitchOnTouchDownAndTypeNothing() {
        tap("?123", 0)
        down(0, "=\\<", 100)
        assertTrue(events.contains("switch:TO_MORE_SYMBOLS"))
        lift(0, 160)
        down(0, "1234", 300)
        assertTrue(events.contains("switch:TO_NUMBERS"))
        lift(0, 360)
        assertEquals("", typed.toString())
        assertFalse(events.contains("symbolChordEnd"))
    }

    @Test fun symbolKeyDownTypesAnOlderLetterFirst() {
        down(0, "a", 0)
        down(1, "?123", 30)
        assertEquals("a", typed.toString())
        assertEquals("switch:TO_SYMBOLS", events.last())
        lift(1, 80)
        lift(0, 100)
        assertEquals("a", typed.toString())
        assertFalse(events.contains("symbolChordEnd"))
    }

    @Test fun abcSwitchesOnTouchDown() {
        tap("?123", 0)
        down(0, "ABC", 200)
        assertTrue(events.contains("switch:TO_LETTERS"))
        lift(0, 260)
        assertEquals("", typed.toString())
    }

    // endregion

    // region long press

    @Test fun longPressNeedsThreeHundredMs() {
        down(0, "e", 1_000)
        machine.onTimer(1_299)
        assertFalse(machine.isMoreKeysOpen)
        assertEquals(1_300L, machine.nextDeadline())
        machine.onTimer(1_300)
        assertTrue(machine.isMoreKeysOpen)
        assertEquals("3éèêëē", events.first { it.startsWith("moreKeys:") }.removePrefix("moreKeys:"))
        assertTrue(events.contains("haptic:LONG_PRESS"))
    }

    @Test fun longPressDelayIsConfigurable() {
        machine.config.longPressMs = 500L
        down(0, "e", 0)
        machine.onTimer(400)
        assertFalse(machine.isMoreKeysOpen)
        machine.onTimer(500)
        assertTrue(machine.isMoreKeysOpen)
    }

    @Test fun releasingWithoutMovingTypesTheDefault() {
        down(0, "e", 0)
        machine.onTimer(300)
        up(0, "e", 600)
        assertEquals("3", typed.toString())
        assertTrue(events.contains("closeMoreKeys"))
    }

    @Test fun slidingSelectsAccentsAroundTheDigit() {
        down(0, "e", 0)
        machine.onTimer(300)
        val (ex, ey) = center("e")
        // Bottom row is è 3 é: one cell (40 px) left selects è.
        move(0, ex - 40f, ey, 350)
        machine.up(0, ex - 40f, ey, 400)
        assertEquals("è", typed.toString())
    }

    @Test fun slidingUpSelectsTheTopRow() {
        down(0, "e", 0)
        machine.onTimer(300)
        val (ex, ey) = center("e")
        move(0, ex, ey - 40f, 350)
        machine.up(0, ex, ey - 40f, 400)
        assertEquals("ê", typed.toString())
    }

    @Test fun slidingFarAwayCancelsTheChoice() {
        down(0, "e", 0)
        machine.onTimer(300)
        val (ex, ey) = center("e")
        move(0, ex + 300f, ey + 120f, 350)
        assertTrue(events.contains("select:-1"))
        machine.up(0, ex + 300f, ey + 120f, 400)
        assertEquals("", typed.toString())
    }

    @Test fun otherFingersAreIgnoredWhileThePopupIsOpen() {
        down(0, "e", 0)
        machine.onTimer(300)
        tap("k", 350, id = 1)
        up(0, "e", 500)
        assertEquals("3", typed.toString())
    }

    @Test fun aChoiceIsTypedInTheSameEventThatClosesThePanel() {
        down(0, "e", 0)
        machine.onTimer(300)
        val (ex, ey) = center("e")
        machine.move(0, ex + 40f, ey, 350)
        events.clear()
        machine.up(0, ex + 40f, ey, 400)
        // One up event: the text first, then the panel closes (it may linger on screen while the strip
        // updates, as Gboard's does, but owns no touch any more); nothing is left for a later frame.
        assertEquals(listOf("text:é", "closeMoreKeys"), events.filter { it.startsWith("text:") || it.endsWith("MoreKeys") })
        assertEquals(KeyTouchMachine.NO_DEADLINE, machine.nextDeadline())
        assertFalse(machine.isMoreKeysOpen)
    }

    @Test fun popupChoiceFollowsShift() {
        board.shiftState = ShiftState.ON
        down(0, "e", 0)
        machine.onTimer(300)
        val (ex, ey) = center("e")
        machine.up(0, ex + 40f, ey, 400)
        assertEquals("É", typed.toString())
    }

    // endregion

    // region delete

    private fun deletes() = events.filter { it.startsWith("delete:") }

    @Test fun touchDownDeletesNothingAndATapDeletesOnRelease() {
        typed.append("abc")
        down(0, "DELETE", 0)
        assertEquals("abc", typed.toString())
        assertEquals(emptyList<String>(), deletes())
        assertTrue("DELETE" in pressed)
        up(0, "DELETE", 80)
        // Exactly one delete, on the release, then the release itself.
        assertEquals("ab", typed.toString())
        assertEquals(listOf("delete:0", "deleteRelease"), events.filter { it.startsWith("delete") })
        assertFalse("DELETE" in pressed)
        assertEquals(KeyTouchMachine.NO_DEADLINE, machine.nextDeadline())
    }

    @Test fun aHeldDeleteFollowsGboardsTimeline() {
        // rec_delete_hold (Gboard 15.1): nothing for 400 ms, then one character every 50 ms, the key
        // at its rest colour from the first repeat on, never a whole word, nothing more on release.
        down(0, "DELETE", 0)
        runTimersUntil(399)
        assertEquals(emptyList<String>(), deletes())
        assertTrue("DELETE" in pressed)
        assertEquals(400L, machine.nextDeadline())
        machine.onTimer(400)
        assertEquals(listOf("delete:1"), deletes())
        assertFalse("DELETE" in pressed)
        var t = 400L
        for (repeat in 2..73) {
            t += TouchConfig.REPEAT_INTERVAL_MS
            assertEquals(t, machine.nextDeadline())
            machine.onTimer(t)
            assertEquals("delete:$repeat", deletes().last())
            assertFalse(TouchRules.deletesWord(repeat))
        }
        // t = 4 s: still single characters, one per 50 ms.
        assertEquals(4_000L, t)
        assertEquals(73, deletes().size)
        assertFalse("DELETE" in pressed)
        up(0, "DELETE", 4_020)
        assertEquals(73, deletes().size)
        assertFalse(events.contains("delete:0"))
        assertEquals(1, events.count { it == "deleteRelease" })
        assertEquals(KeyTouchMachine.NO_DEADLINE, machine.nextDeadline())
    }

    @Test fun releasingDeleteMidRepeatStopsIt() {
        down(0, "DELETE", 0)
        runTimersUntil(500)
        assertEquals(listOf("delete:1", "delete:2", "delete:3"), deletes())
        up(0, "DELETE", 520)
        assertEquals(KeyTouchMachine.NO_DEADLINE, machine.nextDeadline())
        machine.onTimer(2_000)
        assertEquals("delete:3", deletes().last())
        assertEquals(1, events.count { it == "deleteRelease" })
    }

    @Test fun aReleaseJustBeforeTheFirstRepeatIsATap() {
        down(0, "DELETE", 0)
        machine.onTimer(399)
        up(0, "DELETE", 399)
        machine.onTimer(400)
        assertEquals(listOf("delete:0"), deletes())
    }

    @Test fun deleteRepeatTimingIsLatinImes() {
        // Gboard's held Delete repeats at LatinIME's 400/50 ms.
        assertEquals(400L, TouchConfig.REPEAT_START_MS)
        assertEquals(50L, TouchConfig.REPEAT_INTERVAL_MS)
        down(0, "DELETE", 1_000)
        assertEquals(1_400L, machine.nextDeadline())
        machine.onTimer(1_400)
        assertEquals(1_450L, machine.nextDeadline())
    }

    @Test fun deleteRepeatFeedbackIsThinned() {
        down(0, "DELETE", 0)
        machine.onTimer(400)
        machine.onTimer(450)
        machine.onTimer(500)
        machine.onTimer(550)
        assertEquals(2, events.count { it == "deleteFeedback" })
        // The touch-down's own feedback is the only one before the first repeat.
        assertEquals(1, events.count { it == "feedback:DELETE" })
    }

    @Test fun aCancelledDeleteTapDeletesNothing() {
        typed.append("ab")
        down(0, "DELETE", 0)
        machine.cancel(0)
        assertEquals("ab", typed.toString())
        assertEquals(emptyList<String>(), deletes())
        assertTrue(events.contains("deleteRelease"))
    }

    @Test fun swipeLeftFromDeleteSelectsWordsAndDeletesNothingUntilItEnds() {
        down(0, "DELETE", 0)
        val (x, y) = center("DELETE")
        move(0, x - 10f, y, 20)
        assertFalse(events.any { it.startsWith("swipe:") })
        move(0, x - 20f, y, 40)
        assertEquals("swipe:1", events.last { it.startsWith("swipe:") })
        move(0, x - 45f, y, 60)
        assertEquals("swipe:2", events.last { it.startsWith("swipe:") })
        // The repeat never starts once swiping.
        machine.onTimer(1_000)
        machine.up(0, x - 45f, y, 1_100)
        assertTrue(events.contains("swipeEnd:true"))
        assertFalse(events.contains("deleteRelease"))
        // Nothing was deleted on the way: the swipe's commit takes the words.
        assertEquals(emptyList<String>(), deletes())
    }

    @Test fun swipingBackToZeroCancels() {
        down(0, "DELETE", 0)
        val (x, y) = center("DELETE")
        move(0, x - 30f, y, 40)
        move(0, x - 5f, y, 80)
        assertEquals("swipe:0", events.last { it.startsWith("swipe:") })
        machine.up(0, x - 5f, y, 120)
        assertTrue(events.contains("swipeEnd:false"))
        assertEquals(emptyList<String>(), deletes())
    }

    @Test fun eachSwipeWordTicksOnce() {
        down(0, "DELETE", 0)
        val (x, y) = center("DELETE")
        move(0, x - 20f, y, 20) // 1 word
        move(0, x - 22f, y, 30) // jitter: still 1
        move(0, x - 45f, y, 40) // 2 words
        move(0, x - 20f, y, 60) // back to 1
        assertEquals(listOf("swipe:1", "swipe:2", "swipe:1"), events.filter { it.startsWith("swipe:") })
        assertEquals(3, events.count { it == "haptic:TICK" })
    }

    @Test fun swipingRightFromDeleteIsStillATap() {
        down(0, "DELETE", 0)
        val (x, y) = center("DELETE")
        move(0, x + 40f, y, 30)
        assertFalse(events.any { it.startsWith("swipe:") })
        machine.up(0, x + 40f, y, 80)
        assertEquals(listOf("delete:0", "deleteRelease"), events.filter { it.startsWith("delete") })
    }

    @Test fun cancelledSwipeDoesNotCommit() {
        down(0, "DELETE", 0)
        val (x, y) = center("DELETE")
        move(0, x - 45f, y, 40)
        machine.cancel(0)
        assertEquals("swipeEnd:false", events.last())
        assertEquals(emptyList<String>(), deletes())
    }

    @Test fun aLetterLandingDuringASwipeKeepsTheSwipe() {
        down(0, "DELETE", 0)
        val (x, y) = center("DELETE")
        move(0, x - 45f, y, 40)
        tap("a", 60, id = 1)
        assertFalse(events.contains("deleteRelease"))
        machine.up(0, x - 45f, y, 200)
        assertEquals("swipeEnd:true", events.last())
        assertEquals(emptyList<String>(), deletes())
    }

    @Test fun noSwipeOnceTheRepeatStarted() {
        down(0, "DELETE", 0)
        machine.onTimer(400)
        val (x, y) = center("DELETE")
        move(0, x - 60f, y, 420)
        assertFalse(events.any { it.startsWith("swipe:") })
        up(0, "DELETE", 500)
    }

    @Test fun aLetterHeldUnderDeleteTypesOnItsOwnRelease() {
        // Delete rolls over like a letter: the older letter is not typed as Delete lands.
        typed.append("ab")
        down(0, "c", 0)
        down(1, "DELETE", 40)
        assertEquals(emptyList<String>(), events.filter { it.startsWith("text:") || it.startsWith("delete:") })
        assertEquals("ab", typed.toString())
        up(0, "c", 80)
        assertEquals(listOf("text:c"), events.filter { it.startsWith("text:") || it.startsWith("delete:") })
        up(1, "DELETE", 120)
        assertEquals(listOf("text:c", "delete:0"), events.filter { it.startsWith("text:") || it.startsWith("delete:") })
        assertEquals("ab", typed.toString())
    }

    @Test fun deleteTappedWhileALetterIsHeldTypesTheLetterFirst() {
        typed.append("ab")
        down(0, "c", 0)
        down(1, "DELETE", 40)
        up(1, "DELETE", 100)
        assertEquals(listOf("text:c", "delete:0"), events.filter { it.startsWith("text:") || it.startsWith("delete:") })
        up(0, "c", 150)
        assertEquals(1, events.count { it == "text:c" })
        assertEquals("ab", typed.toString())
    }

    @Test fun aLetterStillHeldWhenDeleteRepeatsTypesJustBeforeTheFirstDelete() {
        typed.append("ab")
        down(0, "c", 0)
        down(1, "DELETE", 40)
        // The letter's own long-press is settled by the newer key, as in letter rollover.
        machine.onTimer(400)
        assertEquals(emptyList<String>(), events.filter { it.startsWith("text:") || it.startsWith("delete:") })
        assertFalse(events.any { it.startsWith("moreKeys") })
        machine.onTimer(440)
        assertEquals(listOf("text:c", "delete:1"), events.filter { it.startsWith("text:") || it.startsWith("delete:") })
        up(0, "c", 460)
        up(1, "DELETE", 470)
        assertEquals(1, events.count { it == "text:c" })
        assertEquals(listOf("delete:1"), deletes())
    }

    @Test fun aLetterStillHeldWhenADeleteSwipeStartsTypesBeforeTheSwipe() {
        down(0, "c", 0)
        down(1, "DELETE", 40)
        assertFalse(events.any { it.startsWith("text:") })
        val (x, y) = center("DELETE")
        move(1, x - 45f, y, 80)
        val firstSwipe = events.indexOfFirst { it.startsWith("swipe:") }
        assertTrue(firstSwipe > 0)
        assertTrue(events.indexOf("text:c") in 0 until firstSwipe)
        up(0, "c", 100)
        assertEquals(1, events.count { it == "text:c" })
        machine.up(1, x - 45f, y, 140)
        assertEquals(emptyList<String>(), deletes())
    }

    @Test fun aLetterLandingOnAPendingDeleteTapDeletesFirst() {
        // Rollover: Delete down, "a" down 100 ms later (before the repeat): the delete goes first.
        typed.append("xy")
        down(0, "DELETE", 0)
        down(1, "a", 100)
        assertEquals(listOf("delete:0"), deletes())
        assertFalse("DELETE" in pressed)
        machine.onTimer(400)
        up(0, "DELETE", 150)
        up(1, "a", 200)
        assertEquals(listOf("delete:0", "text:a"), events.filter { it.startsWith("text:") || it.startsWith("delete:") })
        assertEquals("xa", typed.toString())
        assertEquals(1, events.count { it == "deleteRelease" })
        assertEquals(KeyTouchMachine.NO_DEADLINE, machine.nextDeadline())
    }

    @Test fun aLetterLandingStopsTheDeleteRepeat() {
        down(0, "DELETE", 0)
        runTimersUntil(450)
        down(1, "a", 460)
        machine.onTimer(500)
        // Already repeating: it just stops, with no extra delete for the press.
        assertEquals(listOf("delete:1", "delete:2"), deletes())
        up(1, "a", 520)
        up(0, "DELETE", 560)
        assertEquals(listOf("delete:1", "delete:2", "text:a"), events.filter { it.startsWith("text:") || it.startsWith("delete:") })
        assertEquals(1, events.count { it == "deleteRelease" })
    }

    @Test fun aModifierLandingOnAPendingDeleteTapDeletesFirst() {
        typed.append("ab")
        down(0, "DELETE", 0)
        down(1, "SHIFT", 100)
        assertEquals(listOf("delete:0", "shift:ON:held"), events.filter { it.startsWith("delete:") || it.startsWith("shift:") })
        up(0, "DELETE", 150)
        up(1, "SHIFT", 200)
        assertEquals(listOf("delete:0"), deletes())
        assertEquals("a", typed.toString())
    }

    @Test fun deleteKeepsAHeldShiftChordLive() {
        down(0, "SHIFT", 0)
        down(1, "DELETE", 40)
        assertEquals(ShiftState.ON, board.shiftState)
        up(1, "DELETE", 80)
        tap("a", 100, id = 1)
        up(0, "SHIFT", 200)
        assertEquals("A", typed.toString())
        assertEquals(ShiftState.OFF, board.shiftState)
    }

    // endregion

    // region space

    @Test fun spaceTypesOnRelease() {
        down(0, "SPACE", 0)
        assertEquals("", typed.toString())
        up(0, "SPACE", 70)
        assertEquals(" ", typed.toString())
    }

    @Test fun spaceDragMovesTheCursor() {
        down(0, "SPACE", 0)
        val (x, y) = center("SPACE")
        move(0, x + 11f, y, 20)
        assertFalse(events.contains("trackpad:true"))
        move(0, x + 13f, y, 30)
        assertTrue(events.contains("trackpad:true"))
        assertEquals("cursor:1", events.last { it.startsWith("cursor:") })
        move(0, x + 35f, y, 60)
        assertEquals("cursor:2", events.last { it.startsWith("cursor:") })
        move(0, x - 10f, y, 90)
        assertEquals("cursor:-3", events.last { it.startsWith("cursor:") })
        // The finger may leave the space bar; the long-press never fires while dragging.
        move(0, x - 10f, 10f, 120)
        machine.onTimer(800)
        assertFalse(events.contains("spaceLongPress"))
        machine.up(0, x - 10f, 10f, 900)
        assertEquals("", typed.toString())
        assertEquals("trackpad:false", events.last { it.startsWith("trackpad") })
    }

    @Test fun verticalDriftOnSpaceIsNotATrackpad() {
        down(0, "SPACE", 0)
        val (x, y) = center("SPACE")
        move(0, x + 14f, y - 20f, 30)
        assertFalse(events.contains("trackpad:true"))
        machine.up(0, x + 14f, y - 20f, 60)
        assertEquals(" ", typed.toString())
    }

    @Test fun spaceLongPressIsOffByDefault() {
        // One language: Gboard's held space does nothing.
        assertFalse(TouchConfig(density = 1f).spaceLongPressEnabled)
        down(0, "SPACE", 0)
        assertEquals(KeyTouchMachine.NO_DEADLINE, machine.nextDeadline())
    }

    // The rec_accent_cursor scene at 480 dpi (3 px per dp): space held 0.3 s, then 7 moves of -40 px
    // 80 ms apart. Gboard moved the cursor; the language card must never take the drag over.

    private fun useCaptureDensity(languages: Int) {
        machine = KeyTouchMachine(board, output, TouchConfig(density = 3f))
        machine.config.spaceLongPressEnabled = languages > 1
    }

    /** Holds space from 0 until [holdMs], then drags it left like the recording; timers run all along. */
    private fun holdThenDragSpaceLeft(holdMs: Long) {
        val (x, y) = center("SPACE")
        machine.down(0, x, y, 0)
        runTimersUntil(holdMs)
        var t = holdMs
        for (k in 1..7) {
            t += 80
            runTimersUntil(t)
            move(0, x - 40f * k, y, t)
        }
        machine.up(0, x - 280f, y, t + 10)
    }

    @Test fun oneLanguageHoldThenDragMovesTheCursor() {
        useCaptureDensity(languages = 1)
        holdThenDragSpaceLeft(holdMs = 300)
        // 280 px at 11 dp (33 px) per character.
        assertEquals(-8, cursorTotal())
        assertTrue(events.contains("trackpad:true"))
        assertEquals("trackpad:false", events.last { it.startsWith("trackpad") })
        assertFalse(events.contains("spaceLongPress"))
        assertFalse(events.contains("haptic:LONG_PRESS"))
        assertEquals("", typed.toString())
    }

    @Test fun oneLanguageLongStillHoldDoesNothingAndTypesASpace() {
        useCaptureDensity(languages = 1)
        down(0, "SPACE", 0)
        runTimersUntil(1_200)
        assertFalse(events.contains("spaceLongPress"))
        assertFalse(events.any { it.startsWith("haptic:") })
        up(0, "SPACE", 1_200)
        assertEquals(" ", typed.toString())
    }

    @Test fun twoLanguagesHoldThenDragMovesTheCursorWithoutTheCard() {
        useCaptureDensity(languages = 2)
        holdThenDragSpaceLeft(holdMs = 300)
        assertEquals(-8, cursorTotal())
        assertFalse(events.contains("spaceLongPress"))
        assertFalse(events.contains("spaceLongPressCancelled"))
        assertEquals("", typed.toString())
    }

    @Test fun twoLanguagesLongPressFiresOnceAndASidewaysDragStillMovesTheCursor() {
        useCaptureDensity(languages = 2)
        down(0, "SPACE", 0)
        runTimersUntil(499)
        assertFalse(events.contains("spaceLongPress"))
        runTimersUntil(600)
        assertEquals(1, events.count { it == "spaceLongPress" })
        assertEquals(1, events.count { it == "haptic:LONG_PRESS" })
        val (x, y) = center("SPACE")
        // Small moves after it fired keep the card.
        move(0, x - 20f, y + 5f, 650)
        assertFalse(events.contains("spaceLongPressCancelled"))
        // Past trackpadStart (12 dp = 36 px) sideways: the card closes and the cursor follows.
        move(0, x - 40f, y, 700)
        assertEquals(listOf("spaceLongPressCancelled", "trackpad:true", "cursor:-1"), events.takeLast(3))
        move(0, x - 140f, y, 780)
        assertEquals(-4, cursorTotal())
        machine.up(0, x - 140f, y, 800)
        assertEquals("trackpad:false", events.last())
        assertEquals(1, events.count { it == "spaceLongPress" })
        assertEquals("", typed.toString())
    }

    @Test fun twoLanguagesLongPressThenLiftTypesNothing() {
        useCaptureDensity(languages = 2)
        down(0, "SPACE", 0)
        runTimersUntil(500)
        assertTrue(events.contains("spaceLongPress"))
        lift(0, 900)
        assertEquals("", typed.toString())
        assertFalse(events.contains("spaceLongPressCancelled"))
    }

    @Test fun spaceLongPressSettingIsReadWhenSpaceGoesDown() {
        // KeyboardView refreshes the setting on every touch-down (emoji search or a language toggled
        // since): a space pressed while it is off neither buzzes nor swallows its space, and turning it
        // on mid-hold changes nothing for the finger already down.
        useCaptureDensity(languages = 2)
        machine.config.spaceLongPressEnabled = false
        down(0, "SPACE", 0)
        machine.config.spaceLongPressEnabled = true
        runTimersUntil(1_200)
        assertFalse(events.contains("spaceLongPress"))
        assertFalse(events.any { it.startsWith("haptic:") })
        up(0, "SPACE", 1_200)
        assertEquals(" ", typed.toString())

        // The next press sees it on; turning it off mid-hold does not disarm that press either.
        down(0, "SPACE", 2_000)
        machine.config.spaceLongPressEnabled = false
        runTimersUntil(2_500)
        assertEquals(1, events.count { it == "spaceLongPress" })
        lift(0, 2_600)
        assertEquals(" ", typed.toString())
    }

    @Test fun movingPastTouchSlopCancelsTheSpaceLongPress() {
        useCaptureDensity(languages = 2)
        val (x, y) = center("SPACE")
        // Jitter inside the 8 dp (24 px) slop keeps it armed.
        down(0, "SPACE", 0)
        move(0, x + 10f, y - 10f, 100)
        runTimersUntil(500)
        assertEquals(1, events.count { it == "spaceLongPress" })
        lift(0, 600)

        // An upward drift past the slop (not a trackpad drag) cancels it; lifting still types a space.
        events.clear()
        down(0, "SPACE", 1_000)
        move(0, x, y - 30f, 1_100)
        assertEquals(KeyTouchMachine.NO_DEADLINE, machine.nextDeadline())
        runTimersUntil(2_000)
        assertFalse(events.contains("spaceLongPress"))
        machine.up(0, x, y - 30f, 2_000)
        assertEquals(" ", typed.toString())
    }

    @Test fun spaceLongPressUsesItsOwnDelayAndTheGlobeKeepsTheKeyDelay() {
        board.rows = place(lettersWithGlobe)
        machine.config.spaceLongPressEnabled = true
        assertEquals(500L, machine.config.spaceLongPressMs)
        down(0, "SPACE", 0)
        assertEquals(500L, machine.nextDeadline())
        lift(0, 100)
        down(0, "LANGUAGE", 200)
        assertEquals(500L, machine.nextDeadline())
        runTimersUntil(500)
        assertEquals(1, events.count { it == "spaceLongPress" })
        lift(0, 700)
        assertFalse(events.contains("switch:LANGUAGE"))
    }

    @Test fun everyLongPressGivesExactlyOneHaptic() {
        board.rows = place(lettersWithGlobe)
        machine.config.spaceLongPressEnabled = true
        fun longPress(key: String, at: Long): List<String> {
            events.clear()
            down(0, key, at)
            runTimersUntil(at + 1_000)
            lift(0, at + 1_100)
            return events.filter { it.startsWith("haptic:") }
        }
        assertEquals(listOf("haptic:LONG_PRESS"), longPress("e", 0))
        assertEquals(listOf("haptic:LONG_PRESS"), longPress("SPACE", 5_000))
        assertEquals(listOf("haptic:LONG_PRESS"), longPress("LANGUAGE", 10_000))
        // The down feedback is separate (key sound / press haptic), once per key.
        assertEquals(1, events.count { it.startsWith("feedback:") })
    }

    @Test fun globeTapSwitchesLanguageOnRelease() {
        board.rows = place(lettersWithGlobe)
        down(0, "LANGUAGE", 0)
        assertFalse(events.contains("switch:LANGUAGE"))
        lift(0, 80)
        assertEquals(1, events.count { it == "switch:LANGUAGE" })
    }

    @Test fun slidingOffEnterCancelsIt() {
        down(0, "ENTER", 0)
        val (x, _) = center("ENTER")
        machine.up(0, x, 60f, 80)
        assertEquals("", typed.toString())
        tap("ENTER", 200)
        assertEquals("\n", typed.toString())
    }

    // endregion

    // region glide typing

    @Test fun releasingAHeldShiftNeverTypesTheGlideStartKey() {
        down(0, "SHIFT", 0)
        down(1, "h", 100)
        machine.glideStarted(1)
        assertTrue(machine.blocksGlide(5))
        up(0, "SHIFT", 300)
        assertEquals("", typed.toString())
        machine.flushOlderThanGlide(1, 500)
        machine.glideTyped(1)
        assertEquals("", typed.toString())
        assertEquals(0, machine.pointerCount)
    }

    @Test fun aLetterLiftedDuringAGlideTypesOnlyItself() {
        down(0, "a", 0)
        down(1, "h", 40)
        machine.glideStarted(1)
        up(0, "a", 200)
        assertEquals("a", typed.toString())
        machine.flushOlderThanGlide(1, 400)
        machine.glideTyped(1)
        assertEquals("a", typed.toString())
    }

    @Test fun anOlderLetterIsTypedBeforeTheGlidedWord() {
        down(0, "a", 0)
        down(1, "h", 40)
        machine.glideStarted(1)
        machine.flushOlderThanGlide(1, 400)
        assertEquals("a", typed.toString())
        machine.glideTyped(1)
        lift(0, 500)
        assertEquals("a", typed.toString())
    }

    @Test fun deleteDuringAGlideLeavesTheGlideAlone() {
        down(0, "h", 0)
        machine.glideStarted(0)
        down(1, "DELETE", 100)
        assertEquals(emptyList<String>(), events.filter { it.startsWith("delete:") || it.startsWith("text:") })
        lift(1, 160)
        assertEquals(listOf("delete:0"), events.filter { it.startsWith("delete:") || it.startsWith("text:") })
        machine.glideTyped(0)
        assertEquals("", typed.toString())
    }

    @Test fun aRevertedGlideTypesTheLetterUnderTheFinger() {
        down(0, "h", 0)
        machine.glideStarted(0)
        machine.move(0, 0f, 0f, 50) // ignored while gliding
        machine.glideReverted(0, board.find("j"))
        up(0, "j", 200)
        assertEquals("j", typed.toString())
    }

    @Test fun aLongPressedKeyBlocksGlide() {
        down(0, "e", 0)
        assertFalse(machine.blocksGlide(0))
        machine.onTimer(300)
        assertTrue(machine.blocksGlide(0))
    }

    // endregion

    @Test fun downFeedbackPerKeyType() {
        tap("a", 0)
        tap("SPACE", 100)
        tap("DELETE", 200)
        tap("ENTER", 300)
        assertEquals(
            listOf("feedback:STANDARD", "feedback:SPACE", "feedback:DELETE", "feedback:ENTER"),
            events.filter { it.startsWith("feedback:") },
        )
    }

    @Test fun liftingOffThePanelClosesItAtOnceWithoutTyping() {
        down(0, "e", 0)
        machine.onTimer(300)
        val (ex, ey) = center("e")
        move(0, ex + 300f, ey + 120f, 350)
        events.clear()
        machine.up(0, ex + 300f, ey + 120f, 400)
        // Nothing typed, so nothing lingers: the panel goes in this event.
        assertEquals(listOf("hideMoreKeys"), events.filter { it.startsWith("text:") || it.endsWith("MoreKeys") })
    }

    @Test fun aTypedTextChoiceLetsThePanelLingerButAShortcutClosesItAtOnce() {
        // Text: typed in the lift's own event, then the panel may stay on screen a moment (Gboard).
        down(0, "e", 0)
        machine.onTimer(300)
        events.clear()
        up(0, "e", 400)
        assertEquals(listOf("text:3", "closeMoreKeys"), events.filter { it.startsWith("text:") || it.endsWith("MoreKeys") })
        // A shortcut (the comma's settings) can switch or resize the keyboard, so its panel goes at once.
        val settings = Choice.shortcut(ShortcutKind.SETTINGS)
        board.rows = place(
            letters.dropLast(1) + listOf(
                listOf(
                    Key(KeyType.TO_SYMBOLS, "?123", 1.5f), Key.char(",", more = "$settings ${Choice.shortcut(ShortcutKind.EMOJI)}"),
                    Key(KeyType.EMOJI), Key(KeyType.SPACE, width = 4f), Key.char("."), Key(KeyType.ENTER, width = 1.5f),
                ),
            ),
        )
        down(0, ",", 1_000)
        machine.onTimer(1_300)
        events.clear()
        up(0, ",", 1_400)
        assertEquals(listOf("text:$settings", "hideMoreKeys"), events.filter { it.startsWith("text:") || it.endsWith("MoreKeys") })
        assertFalse(machine.isMoreKeysOpen)
    }

    @Test fun aTypedChoiceLeavesNoPanelOwningTouches() {
        down(0, "e", 0)
        machine.onTimer(300)
        up(0, "e", 400)
        // The next tap types normally even while the closed panel may still be drawn.
        events.clear()
        tap("k", 410)
        assertEquals("3k", typed.toString())
        assertFalse(machine.isMoreKeysOpen)
    }
}
