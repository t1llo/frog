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
    private lateinit var machine: KeyTouchMachine<Slot>

    private val output = object : TouchOutput<Slot> {
        override fun press(slot: Slot, down: Boolean) = Unit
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
        override fun trackpad(active: Boolean) { events += "trackpad:$active" }
        override fun cursor(steps: Int) { events += "cursor:$steps" }
        override fun showMoreKeys(pointer: Int, slot: Slot, items: List<String>, panel: MoreKeysPanel) {
            events += "moreKeys:${items.joinToString("")}"
            moreKeysItems = items
        }
        override fun selectMoreKey(index: Int) { events += "select:$index" }
        override fun hideMoreKeys() { events += "hideMoreKeys" }

        private fun type(text: String) {
            val cased = if (board.shiftState != ShiftState.OFF && board.rows.first().first().key.text == "q") text.uppercase() else text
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
        assertTrue(events.contains("hideMoreKeys"))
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

    @Test fun deleteFiresOnTouchDown() {
        typed.append("abc")
        down(0, "DELETE", 0)
        assertEquals("ab", typed.toString())
        up(0, "DELETE", 80)
        assertEquals("ab", typed.toString())
        assertTrue(events.contains("deleteRelease"))
    }

    @Test fun deleteRepeatsAfterFourHundredMsEveryFiftyThenWords() {
        down(0, "DELETE", 0)
        machine.onTimer(399)
        assertEquals(listOf("delete:0"), events.filter { it.startsWith("delete:") })
        assertEquals(400L, machine.nextDeadline())
        var t = 400L
        for (i in 1..TouchConfig.DELETE_WORDS_AFTER_REPEATS) {
            machine.onTimer(t)
            assertEquals("delete:$i", events.last { it.startsWith("delete:") })
            t += TouchConfig.REPEAT_INTERVAL_MS
        }
        // After 20 characters (1.35 s) the repeats slow to whole words: the wait before the first word
        // is already the word interval, and the service deletes a word from that repeat on.
        assertFalse(TouchRules.deletesWord(TouchConfig.DELETE_WORDS_AFTER_REPEATS))
        assertTrue(TouchRules.deletesWord(TouchConfig.DELETE_WORDS_AFTER_REPEATS + 1))
        assertEquals(400L + 19 * 50 + TouchConfig.REPEAT_WORD_INTERVAL_MS, machine.nextDeadline())
        up(0, "DELETE", 1_500)
        assertEquals(KeyTouchMachine.NO_DEADLINE, machine.nextDeadline())
    }

    @Test fun deleteRepeatFeedbackIsThinned() {
        down(0, "DELETE", 0)
        machine.onTimer(400)
        machine.onTimer(450)
        machine.onTimer(500)
        machine.onTimer(550)
        assertEquals(2, events.count { it == "deleteFeedback" })
    }

    @Test fun swipeLeftFromDeleteSelectsWords() {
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
        assertFalse(events.contains("delete:1"))
        machine.up(0, x - 45f, y, 1_100)
        assertTrue(events.contains("swipeEnd:true"))
        assertFalse(events.contains("deleteRelease"))
    }

    @Test fun swipingBackToZeroCancels() {
        down(0, "DELETE", 0)
        val (x, y) = center("DELETE")
        move(0, x - 30f, y, 40)
        move(0, x - 5f, y, 80)
        assertEquals("swipe:0", events.last { it.startsWith("swipe:") })
        machine.up(0, x - 5f, y, 120)
        assertTrue(events.contains("swipeEnd:false"))
    }

    @Test fun noSwipeOnceTheRepeatStarted() {
        down(0, "DELETE", 0)
        machine.onTimer(400)
        val (x, y) = center("DELETE")
        move(0, x - 60f, y, 420)
        assertFalse(events.any { it.startsWith("swipe:") })
        up(0, "DELETE", 500)
    }

    @Test fun deleteWhileALetterIsHeldTypesTheLetterFirst() {
        typed.append("ab")
        down(0, "c", 0)
        down(1, "DELETE", 40)
        assertEquals(listOf("text:c", "delete:0"), events.filter { it.startsWith("text:") || it.startsWith("delete:") })
        assertEquals("ab", typed.toString())
        up(0, "c", 80)
        up(1, "DELETE", 120)
        assertEquals("ab", typed.toString())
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

    @Test fun aLetterLandingStopsTheDeleteRepeat() {
        down(0, "DELETE", 0)
        down(1, "a", 200)
        machine.onTimer(500)
        assertFalse(events.contains("delete:1"))
        up(1, "a", 260)
        up(0, "DELETE", 300)
        assertEquals(1, events.count { it == "deleteRelease" })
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

    @Test fun spaceLongPressAfterThreeHundredMs() {
        down(0, "SPACE", 0)
        machine.onTimer(300)
        assertTrue(events.contains("spaceLongPress"))
        up(0, "SPACE", 600)
        assertEquals("", typed.toString())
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
        assertEquals(listOf("delete:0"), events.filter { it.startsWith("delete:") || it.startsWith("text:") })
        lift(1, 160)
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
}
