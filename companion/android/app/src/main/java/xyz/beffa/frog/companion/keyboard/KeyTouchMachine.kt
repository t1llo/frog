package xyz.beffa.frog.companion.keyboard

import kotlin.math.abs

/** What [KeyTouchMachine] needs to know about the drawn keyboard. Coordinates are keyboard-view pixels. */
interface KeyBoard<S : Any> {
    /** The key whose touch area holds ([x], [y]); every point of the key area belongs to a key. */
    fun slotAt(x: Float, y: Float): S?
    fun keyOf(slot: S): Key
    /** Squared distance from ([x], [y]) to the visible face of [slot]; 0 inside it. */
    fun faceDistanceSq(slot: S, x: Float, y: Float): Float
    fun faceCenterX(slot: S): Float
    fun faceTop(slot: S): Float
    val boardWidth: Float
    /** Highest y a long-press panel may reach; negative when the overlay reaches above the keys. */
    val popupMinTop: Float
    val shiftState: ShiftState
}

enum class TouchHaptic { TICK, LONG_PRESS }

/** Everything a touch sequence makes the keyboard do, in the order it must happen. */
interface TouchOutput<S : Any> {
    fun press(slot: S, down: Boolean)
    fun showPreview(pointer: Int, slot: S)
    fun hidePreview(pointer: Int, linger: Boolean)
    /** Haptic and sound for a key going down. */
    fun keyDownFeedback(kind: KeyFeedback)
    fun haptic(kind: TouchHaptic)
    /** Types the character of [slot] (cased by the current Shift state). */
    fun commitKey(slot: S)
    /** Types a long-press choice (cased by the current Shift state). */
    fun commitChoice(text: String)
    /**
     * Delete: 0 for a tap (on its release, or as another key lands while it is down), else 1, 2, 3, …
     * for a hold's repeats (from 400 ms, every 50 ms). Touch-down deletes nothing.
     */
    fun delete(repeat: Int)
    /** Thinned feedback for a held Delete (every other repeat, like LatinIME). */
    fun deleteRepeatFeedback()
    fun deleteSwipe(words: Int)
    fun deleteSwipeEnd(commit: Boolean)
    fun deleteRelease()
    fun space()
    fun enter()
    /** Shift changed; [held] is true while a finger is on Shift (letters typed meanwhile keep it on). */
    fun shift(state: ShiftState, held: Boolean)
    /** A layout, emoji or language key acted (layout keys on touch-down, emoji and globe on release). */
    fun switchKey(type: KeyType)
    /** ?123 was held while typing, or slid onto a symbol: go back to letters. */
    fun symbolChordEnd()
    /** Space (2+ languages only) or the globe was long-pressed: show the language card. */
    fun spaceLongPress()
    /** The finger that long-pressed space dragged sideways after all: close the card, a cursor drag follows. */
    fun spaceLongPressCancelled()
    fun trackpad(active: Boolean)
    fun cursor(steps: Int)
    fun showMoreKeys(pointer: Int, slot: S, items: List<String>, panel: MoreKeysPanel)
    /** [index] is -1 when the finger left the panel (lifting then types nothing). */
    fun selectMoreKey(index: Int)
    fun hideMoreKeys()
    /**
     * The long-press panel's text choice was just typed (in the same event, before this; a shortcut
     * choice closes it with [hideMoreKeys] instead): the panel closes,
     * though it may stay on screen a moment while the strip updates under it (Gboard). It no longer
     * owns any touch.
     */
    fun closeMoreKeysAfterChoice() = hideMoreKeys()
}

/**
 * The keyboard's touch behaviour as a pure state machine, matched to Gboard and AOSP LatinIME:
 *
 * - Rollover: every finger stays live until it lifts. When a finger lifts, older fingers still down
 *   are typed first (LatinIME's releaseAllPointersOlderThan), so two-thumb typing keeps its exact
 *   order and an older finger can still slide to fix its key. A modifier (Shift, ?123, ABC, =\<)
 *   going down types every older finger first, and so does Delete, whose repeat may start while
 *   they are still down. A key landing while Delete waits for its release deletes first.
 * - Shift: shown on touch-down; a tap gives one capital, a second press within 300 ms of the first
 *   tap's release locks caps (a quick second tap after the tap that unlocks is ignored); held while
 *   typing with the other thumb it types capitals and drops on release; slid onto a letter it types
 *   one capital.
 * - ?123: switches on touch-down; held while typing, or slid onto a symbol, it returns to letters.
 * - Long-press (300 ms): the panel opens with the default item selected, right above the finger;
 *   from then on the cell nearest to where the finger really is gets selected (a finger still on
 *   the key picks from the bottom row); lifting types the selection.
 * - Delete, as on Gboard: touch-down deletes nothing; a tap deletes one character on release; a hold
 *   lets go of the pressed look and deletes its first character at 400 ms, then one every 50 ms
 *   (never whole words), with nothing more on release; a swipe left before 400 ms selects words to
 *   delete, nothing gone until it ends.
 * - Space types on release; a horizontal drag turns it into a cursor trackpad. Its long-press (the
 *   language card) is armed only with 2+ languages, after 500 ms, and never steals a drag: moving
 *   past touch slop first cancels it, and a sideways drag after it fired closes the card and moves
 *   the cursor anyway.
 *
 * Time is passed in by the caller (event time), and timers are deadlines the caller schedules via
 * [nextDeadline] / [onTimer], so tests run without a looper. Pointers are pooled: steady-state touch
 * handling allocates nothing.
 */
class KeyTouchMachine<S : Any>(
    private val board: KeyBoard<S>,
    private val out: TouchOutput<S>,
    val config: TouchConfig,
) {
    private class Pointer<S : Any> {
        var id = 0
        lateinit var slot: S
        var downX = 0f
        var downY = 0f
        var lastX = 0f
        var lastY = 0f
        /** Went down while a long-press panel was open: types nothing. */
        var ignored = false
        /** Already acted (typed by rollover, or a layout key that switched on touch-down): ignore until it lifts. */
        var released = false
        var longPressAt = NO_DEADLINE
        var repeatAt = NO_DEADLINE
        var repeats = 0
        var longPressed = false
        /** Space trackpad or Delete swipe in progress. */
        var dragging = false
        var anchorX = 0f
        var swipeWords = 0
        var slidOff = false
        var chord = CHORD_NONE
        var chordTyped = false
        /** Slid from Shift or ?123 onto a character key. */
        var slid = false
        var shiftPress = SHIFT_FROM_OFF
        var shiftBefore = ShiftState.OFF
        var choices: List<String> = emptyList()
        /** Glide typing owns this finger: its moves and lift are the glide's, and rollover never types its key. */
        var gliding = false

        fun reset(id: Int, slot: S, x: Float, y: Float) {
            this.id = id
            this.slot = slot
            downX = x
            downY = y
            lastX = x
            lastY = y
            ignored = false
            released = false
            longPressAt = NO_DEADLINE
            repeatAt = NO_DEADLINE
            repeats = 0
            longPressed = false
            dragging = false
            anchorX = x
            swipeWords = 0
            slidOff = false
            chord = CHORD_NONE
            chordTyped = false
            slid = false
            shiftPress = SHIFT_FROM_OFF
            shiftBefore = ShiftState.OFF
            choices = emptyList()
            gliding = false
        }
    }

    private val pool = ArrayList<Pointer<S>>(MAX_POINTERS)
    /** Pointers in the order they went down. */
    private val active = ArrayList<Pointer<S>>(MAX_POINTERS)
    private val moreKeys = MoreKeysPanel()
    private var moreKeysOwner: Pointer<S>? = null
    /** The last Shift release was a plain tap that may start a double tap to caps lock. */
    private var hasShiftTap = false
    /** The last Shift release was a plain tap that left caps lock; a quick second tap is ignored. */
    private var hasShiftUnlockTap = false
    private var shiftTapUpAt = 0L
    private var trackpadActive = false

    val isMoreKeysOpen: Boolean get() = moreKeysOwner != null
    val pointerCount: Int get() = active.size

    /** A finger is still holding ?123 (it has not slid off or been released): a chord may be in progress. */
    val isSymbolKeyHeld: Boolean
        get() {
            for (i in 0 until active.size) {
                val p = active[i]
                if (p.chord == CHORD_SYMBOL && !p.released && !p.ignored && !p.slid) return true
            }
            return false
        }

    // region events

    fun down(id: Int, x: Float, y: Float, time: Long) {
        find(id)?.let { stale ->
            // Same guard as cancel(): a pointer that already acted (or was ignored) must not be undone.
            if (!stale.ignored && !stale.released) abandon(stale)
            free(stale)
        }
        if (active.size >= MAX_POINTERS) return
        val slot = board.slotAt(x, y) ?: return
        val p = obtain(id, slot, x, y)
        if (moreKeysOwner != null) {
            // Gboard ignores other fingers while a long-press panel is open.
            p.ignored = true
            active.add(p)
            return
        }
        val type = board.keyOf(slot).type
        when {
            isModifier(type) -> releaseAll(except = null, time = time)
            // Delete may repeat while older fingers are still down, so they are typed first to keep the order.
            type == KeyType.DELETE -> flushBeforeDownAction(time)
            else -> for (i in 0 until active.size) settleForNewKey(active[i])
        }
        if (type != KeyType.SHIFT) clearShiftTap()
        active.add(p)
        out.press(slot, true)
        out.keyDownFeedback(feedbackOf(type))
        when (type) {
            KeyType.CHAR -> {
                out.showPreview(id, slot)
                scheduleLongPress(p, time)
            }
            // Nothing is deleted yet: a tap deletes on release, a hold from its first repeat.
            KeyType.DELETE -> p.repeatAt = time + TouchConfig.REPEAT_START_MS
            KeyType.SHIFT -> pressShift(p, time)
            KeyType.TO_SYMBOLS -> {
                p.chord = CHORD_SYMBOL
                out.switchKey(KeyType.TO_SYMBOLS)
            }
            KeyType.TO_LETTERS, KeyType.TO_MORE_SYMBOLS, KeyType.TO_NUMBERS -> {
                p.released = true
                out.switchKey(type)
            }
            KeyType.SPACE -> if (config.spaceLongPressEnabled) p.longPressAt = time + config.spaceLongPressMs
            KeyType.LANGUAGE -> p.longPressAt = time + config.longPressMs
            KeyType.EMOJI, KeyType.ENTER -> Unit
        }
    }

    fun move(id: Int, x: Float, y: Float, time: Long) {
        val p = find(id) ?: return
        if (p.ignored || p.released || p.gliding) return
        moveInternal(p, x, y, time)
    }

    fun up(id: Int, x: Float, y: Float, time: Long) {
        val p = find(id) ?: return
        if (p.released) {
            out.press(p.slot, false)
        } else if (!p.ignored) {
            moveInternal(p, x, y, time)
            if (isHeldModifier(p)) releaseAll(except = p, time = time) else releaseOlderThan(p, time)
            release(p, time)
        }
        free(p)
    }

    // region glide typing

    /**
     * Whether pointer [id] can no longer become a glide: it is unknown, ignored, already acted
     * (typed by rollover), or long-pressed.
     */
    fun blocksGlide(id: Int): Boolean {
        val p = find(id) ?: return true
        return p.ignored || p.released || p.longPressed || p === moreKeysOwner
    }

    /**
     * Pointer [id] became a glide: it lets go of its key silently (no press, preview or long-press),
     * and until [glideReverted] or [glideTyped] no rollover, chord release or Delete types its key.
     */
    fun glideStarted(id: Int) {
        val p = find(id) ?: return
        if (p.ignored || p.released) return
        p.gliding = true
        p.longPressAt = NO_DEADLINE
        out.press(p.slot, false)
        out.hidePreview(p.id, linger = false)
    }

    /**
     * The glide on [id] typed nothing: the pointer is a key press again, on [retarget] when given (the
     * letter under the finger), so the [up] that follows types that key.
     */
    fun glideReverted(id: Int, retarget: S?) {
        val p = find(id) ?: return
        p.gliding = false
        if (retarget != null && board.keyOf(retarget).type == KeyType.CHAR) p.slot = retarget
    }

    /**
     * The gliding pointer [id] is about to lift: older fingers still down are typed now, so they land
     * before the glided word (as rollover does for a tapped key).
     */
    fun flushOlderThanGlide(id: Int, time: Long) {
        val p = find(id) ?: return
        if (p.gliding) releaseOlderThan(p, time)
    }

    /** The gliding pointer [id] lifted and typed its word: it is forgotten without typing its key. */
    fun glideTyped(id: Int) {
        val p = find(id) ?: return
        p.released = true
        p.longPressAt = NO_DEADLINE
        p.repeatAt = NO_DEADLINE
        free(p)
    }

    // endregion

    /** The system cancelled one pointer (palm or accidental touch, MotionEvent.FLAG_CANCELED): it types nothing. */
    fun cancel(id: Int) {
        val p = find(id) ?: return
        if (!p.ignored && !p.released) abandon(p)
        free(p)
    }

    /** Ends every pointer without typing (gesture cancelled, layout replaced, keyboard hidden). */
    fun cancelAll() {
        for (i in 0 until active.size) {
            val p = active[i]
            if (!p.ignored && !p.released) abandon(p)
        }
        while (active.isNotEmpty()) free(active[active.lastIndex])
        clearShiftTap()
        moreKeysOwner = null
    }

    /** The earliest time [onTimer] has work, or [NO_DEADLINE]. */
    fun nextDeadline(): Long {
        var at = NO_DEADLINE
        for (i in 0 until active.size) {
            val p = active[i]
            if (p.ignored || p.released) continue
            if (p.longPressAt < at) at = p.longPressAt
            if (p.repeatAt < at) at = p.repeatAt
        }
        return at
    }

    /** Runs long-presses and Delete repeats due at [now]. */
    fun onTimer(now: Long) {
        var guard = 0
        while (guard++ < MAX_TIMER_STEPS) {
            var due: Pointer<S>? = null
            var dueAt = NO_DEADLINE
            var isRepeat = false
            for (i in 0 until active.size) {
                val p = active[i]
                if (p.ignored || p.released) continue
                if (p.longPressAt <= now && p.longPressAt < dueAt) {
                    due = p
                    dueAt = p.longPressAt
                    isRepeat = false
                }
                if (p.repeatAt <= now && p.repeatAt < dueAt) {
                    due = p
                    dueAt = p.repeatAt
                    isRepeat = true
                }
            }
            if (due == null) return
            if (isRepeat) fireRepeat(due, now) else fireLongPress(due)
        }
    }

    // endregion

    // region per-key behaviour

    private fun moveInternal(p: Pointer<S>, x: Float, y: Float, time: Long) {
        p.lastX = x
        p.lastY = y
        if (p === moreKeysOwner) {
            trackMoreKeys(x, y)
            return
        }
        when (board.keyOf(p.slot).type) {
            KeyType.CHAR -> slideChar(p, x, y, time)
            KeyType.SHIFT, KeyType.TO_SYMBOLS -> if (p.chord != CHORD_NONE && !p.chordTyped) slideFromModifier(p, x, y, time)
            KeyType.SPACE -> moveSpace(p, x, y)
            KeyType.DELETE -> moveDelete(p, x)
            KeyType.ENTER, KeyType.EMOJI, KeyType.LANGUAGE -> slideOff(p, x, y, config.actionSlideOff)
            KeyType.TO_LETTERS, KeyType.TO_MORE_SYMBOLS, KeyType.TO_NUMBERS -> Unit
        }
    }

    /** Sliding across letters re-targets the press once the finger is [TouchConfig.keyHysteresis] past the key face. */
    private fun slideChar(p: Pointer<S>, x: Float, y: Float, time: Long) {
        if (p.longPressed) return
        val h = config.keyHysteresis
        if (board.faceDistanceSq(p.slot, x, y) < h * h) return
        val next = board.slotAt(x, y) ?: return
        if (next == p.slot || board.keyOf(next).type != KeyType.CHAR) return
        moveTo(p, next, time)
    }

    private fun slideFromModifier(p: Pointer<S>, x: Float, y: Float, time: Long) {
        val next = board.slotAt(x, y) ?: return
        if (next == p.slot || board.keyOf(next).type != KeyType.CHAR) return
        val h = config.modifierSlideHysteresis
        if (board.faceDistanceSq(p.slot, x, y) < h * h) return
        p.slid = true
        moveTo(p, next, time)
    }

    private fun moveTo(p: Pointer<S>, next: S, time: Long) {
        out.press(p.slot, false)
        p.slot = next
        out.press(next, true)
        out.showPreview(p.id, next)
        scheduleLongPress(p, time)
    }

    private fun scheduleLongPress(p: Pointer<S>, time: Long) {
        val key = board.keyOf(p.slot)
        // Same test as Key.popup.isNotEmpty(), without building the list on every key press.
        p.longPressAt = if (key.hint != null || key.more.isNotEmpty()) time + config.longPressMs else NO_DEADLINE
    }

    private fun moveSpace(p: Pointer<S>, x: Float, y: Float) {
        if (!p.dragging) {
            val dx = x - p.downX
            val dy = y - p.downY
            // A finger that moves before the long-press fires is dragging, not holding.
            val slop = config.touchSlop
            if (p.longPressAt != NO_DEADLINE && dx * dx + dy * dy > slop * slop) p.longPressAt = NO_DEADLINE
            if (abs(dx) > config.trackpadStart && abs(dx) > abs(dy)) {
                if (p.longPressed) {
                    // The long-press fired, but a sideways drag still wins: close the card, move the cursor.
                    p.longPressed = false
                    out.spaceLongPressCancelled()
                }
                p.dragging = true
                p.longPressAt = NO_DEADLINE
                if (p.slidOff) {
                    p.slidOff = false
                    out.press(p.slot, true)
                }
                if (!trackpadActive) {
                    trackpadActive = true
                    out.trackpad(true)
                }
            } else {
                if (!p.longPressed) slideOff(p, x, y, config.spaceSlideOff)
                return
            }
        }
        // The cursor follows the finger from where it went down, one character per step.
        val steps = ((x - p.anchorX) / config.cursorStep).toInt()
        if (steps != 0) {
            p.anchorX += steps * config.cursorStep
            out.cursor(steps)
        }
    }

    private fun moveDelete(p: Pointer<S>, x: Float) {
        if (p.repeats > 0) return
        val dx = p.downX - x
        if (!p.dragging) {
            if (dx <= config.deleteSwipeStart) return
            p.dragging = true
            p.repeatAt = NO_DEADLINE
        }
        val words = TouchRules.swipeWords(dx, p.swipeWords, config)
        if (words != p.swipeWords) {
            p.swipeWords = words
            out.haptic(TouchHaptic.TICK)
            out.deleteSwipe(words)
        }
    }

    private fun slideOff(p: Pointer<S>, x: Float, y: Float, limit: Float) {
        val off = board.faceDistanceSq(p.slot, x, y) > limit * limit
        if (off == p.slidOff) return
        p.slidOff = off
        out.press(p.slot, !off)
        if (off) p.longPressAt = NO_DEADLINE
    }

    private fun trackMoreKeys(x: Float, y: Float) {
        val before = moreKeys.selected
        val now = moreKeys.track(x, y)
        if (now != before) {
            out.selectMoreKey(now)
            if (now >= 0) out.haptic(TouchHaptic.TICK)
        }
    }

    private fun fireLongPress(p: Pointer<S>) {
        p.longPressAt = NO_DEADLINE
        when (board.keyOf(p.slot).type) {
            KeyType.CHAR -> {
                val items = board.keyOf(p.slot).popup
                if (items.isEmpty()) return
                p.longPressed = true
                p.choices = items
                moreKeys.layout(items.size, board.faceCenterX(p.slot), board.faceTop(p.slot), board.boardWidth, board.popupMinTop, config.moreKeys)
                moreKeys.beginTracking(p.lastX, p.lastY)
                moreKeysOwner = p
                out.hidePreview(p.id, linger = false)
                out.haptic(TouchHaptic.LONG_PRESS)
                out.showMoreKeys(p.id, p.slot, items, moreKeys)
            }
            KeyType.SPACE, KeyType.LANGUAGE -> {
                p.longPressed = true
                out.haptic(TouchHaptic.LONG_PRESS)
                out.spaceLongPress()
            }
            else -> Unit
        }
    }

    private fun fireRepeat(p: Pointer<S>, now: Long) {
        p.repeats++
        // Gboard's held Delete shows its rest colour from the first repeat on, in one frame (no fade).
        if (p.repeats == 1) out.press(p.slot, false)
        if (p.repeats % 2 == 1) out.deleteRepeatFeedback()
        out.delete(p.repeats)
        p.repeatAt = now + TouchConfig.REPEAT_INTERVAL_MS
    }

    private fun pressShift(p: Pointer<S>, time: Long) {
        p.chord = CHORD_SHIFT
        val current = board.shiftState
        p.shiftBefore = current
        val elapsed = time - shiftTapUpAt
        val inDoubleTap = elapsed >= 0 && elapsed < TouchConfig.DOUBLE_TAP_SHIFT_MS
        if (inDoubleTap && hasShiftTap) {
            clearShiftTap()
            p.shiftPress = SHIFT_DOUBLE_TAP
            out.shift(ShiftState.LOCKED, held = true)
            return
        }
        if (inDoubleTap && hasShiftUnlockTap) {
            // The second tap of a double tap that left caps lock: ignore it, as LatinIME does, so
            // double-tapping out of caps lock does not lock again.
            clearShiftTap()
            p.shiftPress = SHIFT_IGNORED
            out.shift(current, held = true)
            return
        }
        clearShiftTap()
        p.shiftPress = when (current) {
            ShiftState.OFF -> SHIFT_FROM_OFF
            ShiftState.ON -> SHIFT_FROM_ON
            ShiftState.LOCKED -> SHIFT_FROM_LOCKED
        }
        out.shift(if (current == ShiftState.OFF) ShiftState.ON else current, held = true)
    }

    private fun releaseShift(p: Pointer<S>, time: Long, slidOntoKey: Boolean) {
        val chorded = p.chordTyped || slidOntoKey
        val state = when (p.shiftPress) {
            SHIFT_DOUBLE_TAP -> ShiftState.LOCKED
            SHIFT_FROM_LOCKED -> if (chorded) ShiftState.LOCKED else ShiftState.OFF
            SHIFT_FROM_OFF -> if (chorded) ShiftState.OFF else ShiftState.ON
            SHIFT_IGNORED -> p.shiftBefore
            else -> ShiftState.OFF
        }
        // Only a plain tap from the unlocked states can start a double tap that locks; a chord or a
        // slide never does. A plain tap that unlocks starts a window in which Shift is ignored.
        val plain = !chorded
        hasShiftTap = plain && (p.shiftPress == SHIFT_FROM_OFF || p.shiftPress == SHIFT_FROM_ON)
        hasShiftUnlockTap = plain && p.shiftPress == SHIFT_FROM_LOCKED
        shiftTapUpAt = time
        out.shift(state, held = false)
    }

    private fun cancelShift(p: Pointer<S>) {
        clearShiftTap()
        if (p.chordTyped) {
            releaseShift(p, 0L, slidOntoKey = true)
            clearShiftTap()
        } else {
            out.shift(p.shiftBefore, held = false)
        }
    }

    private fun clearShiftTap() {
        hasShiftTap = false
        hasShiftUnlockTap = false
    }

    // endregion

    // region rollover

    /**
     * Delete went down: older fingers are typed now, before its repeat could act while they are still
     * down, so text keeps the order the fingers landed in. Held modifiers and drags stay live.
     */
    private fun flushBeforeDownAction(time: Long) {
        for (i in 0 until active.size) {
            val o = active[i]
            if (o.ignored || o.released) continue
            if (isHeldModifier(o) || inGesture(o)) settleForNewKey(o) else release(o, time)
        }
    }

    /**
     * A non-modifier key went down: older fingers stay live, but stop long-pressing and repeating. A
     * Delete still waiting for its release deletes now, before the new key acts (as a rolled-over
     * letter types before the next); one already repeating just stops.
     */
    private fun settleForNewKey(o: Pointer<S>) {
        if (o.ignored || o.released) return
        when (board.keyOf(o.slot).type) {
            KeyType.CHAR, KeyType.SPACE, KeyType.LANGUAGE -> if (!o.longPressed) o.longPressAt = NO_DEADLINE
            KeyType.DELETE -> if (!o.dragging) {
                o.repeatAt = NO_DEADLINE
                o.released = true
                out.press(o.slot, false)
                if (o.repeats == 0) out.delete(0)
                out.deleteRelease()
            }
            KeyType.SHIFT, KeyType.TO_SYMBOLS -> if (o.chord != CHORD_NONE) o.chordTyped = true
            else -> Unit
        }
    }

    private fun releaseOlderThan(p: Pointer<S>, time: Long) {
        for (i in 0 until active.size) {
            val o = active[i]
            if (o === p) return
            if (o.ignored || o.released || isHeldModifier(o) || inGesture(o)) continue
            release(o, time)
        }
    }

    private fun releaseAll(except: Pointer<S>?, time: Long) {
        for (i in 0 until active.size) {
            val o = active[i]
            if (o === except || o.ignored || o.released || inGesture(o)) continue
            release(o, time)
        }
    }

    /** Acts on a pointer as if it lifted now: types its key or ends its modifier. */
    private fun release(p: Pointer<S>, time: Long) {
        p.released = true
        p.longPressAt = NO_DEADLINE
        p.repeatAt = NO_DEADLINE
        val slot = p.slot
        out.press(slot, false)
        when (board.keyOf(slot).type) {
            KeyType.CHAR -> {
                if (p === moreKeysOwner) {
                    val i = moreKeys.selected
                    moreKeysOwner = null
                    if (i >= 0 && i < p.choices.size) {
                        // Typed on the lift itself, before the panel goes, as Gboard does. Only typed
                        // text may leave the panel on screen a moment: a shortcut (emoji, one-handed,
                        // settings) can switch or resize the keyboard, so its panel goes at once.
                        val choice = p.choices[i]
                        out.commitChoice(choice)
                        if (Choice.shortcutOf(choice) != null) out.hideMoreKeys() else out.closeMoreKeysAfterChoice()
                    } else {
                        out.hideMoreKeys()
                    }
                } else {
                    out.commitKey(slot)
                    out.hidePreview(p.id, linger = true)
                }
                if (p.slid) endModifierSlide(p, time)
            }
            KeyType.SHIFT -> releaseShift(p, time, slidOntoKey = false)
            KeyType.TO_SYMBOLS -> if (p.chord == CHORD_SYMBOL && p.chordTyped) out.symbolChordEnd()
            KeyType.SPACE -> if (p.dragging) endTrackpad(p) else if (!p.longPressed && !p.slidOff) out.space()
            KeyType.DELETE -> if (p.dragging) {
                out.deleteSwipeEnd(p.swipeWords > 0)
            } else {
                // A tap deletes on its release; a hold already deleted from its first repeat on.
                if (p.repeats == 0) out.delete(0)
                out.deleteRelease()
            }
            KeyType.ENTER -> if (!p.slidOff) out.enter()
            KeyType.EMOJI -> if (!p.slidOff) out.switchKey(KeyType.EMOJI)
            KeyType.LANGUAGE -> if (!p.longPressed && !p.slidOff) out.switchKey(KeyType.LANGUAGE)
            KeyType.TO_LETTERS, KeyType.TO_MORE_SYMBOLS, KeyType.TO_NUMBERS -> Unit
        }
    }

    /** Ends a pointer without typing anything. */
    private fun abandon(p: Pointer<S>) {
        p.released = true
        p.longPressAt = NO_DEADLINE
        p.repeatAt = NO_DEADLINE
        out.press(p.slot, false)
        when (board.keyOf(p.slot).type) {
            KeyType.CHAR -> {
                if (p === moreKeysOwner) {
                    moreKeysOwner = null
                    out.hideMoreKeys()
                } else {
                    out.hidePreview(p.id, linger = false)
                }
                if (p.slid) endModifierSlide(p, 0L)
            }
            KeyType.SHIFT -> cancelShift(p)
            KeyType.TO_SYMBOLS -> if (p.chord == CHORD_SYMBOL && p.chordTyped) out.symbolChordEnd()
            KeyType.SPACE -> if (p.dragging) endTrackpad(p)
            KeyType.DELETE -> if (p.dragging) out.deleteSwipeEnd(false) else out.deleteRelease()
            else -> Unit
        }
    }

    private fun endModifierSlide(p: Pointer<S>, time: Long) {
        when (p.chord) {
            CHORD_SHIFT -> releaseShift(p, time, slidOntoKey = true)
            CHORD_SYMBOL -> out.symbolChordEnd()
        }
    }

    private fun endTrackpad(p: Pointer<S>) {
        for (i in 0 until active.size) {
            val o = active[i]
            if (o !== p && !o.released && o.dragging && board.keyOf(o.slot).type == KeyType.SPACE) return
        }
        if (trackpadActive) {
            trackpadActive = false
            out.trackpad(false)
        }
    }

    private fun isHeldModifier(p: Pointer<S>): Boolean =
        p.chord != CHORD_NONE && !p.slid && !p.ignored

    private fun inGesture(p: Pointer<S>): Boolean = p.dragging || p.longPressed || p.gliding

    // endregion

    // region pointer pool

    private fun find(id: Int): Pointer<S>? {
        for (i in 0 until active.size) if (active[i].id == id) return active[i]
        return null
    }

    private fun obtain(id: Int, slot: S, x: Float, y: Float): Pointer<S> {
        val p = if (pool.isEmpty()) Pointer() else pool.removeAt(pool.lastIndex)
        p.reset(id, slot, x, y)
        return p
    }

    private fun free(p: Pointer<S>) {
        if (p === moreKeysOwner) moreKeysOwner = null
        active.remove(p)
        p.choices = emptyList()
        if (pool.size < MAX_POINTERS) pool.add(p)
    }

    // endregion

    companion object {
        const val NO_DEADLINE = Long.MAX_VALUE
        const val MAX_POINTERS = 10
        private const val MAX_TIMER_STEPS = 64

        private const val CHORD_NONE = 0
        private const val CHORD_SHIFT = 1
        private const val CHORD_SYMBOL = 2

        private const val SHIFT_FROM_OFF = 0
        private const val SHIFT_FROM_ON = 1
        private const val SHIFT_FROM_LOCKED = 2
        private const val SHIFT_DOUBLE_TAP = 3
        private const val SHIFT_IGNORED = 4

        fun isModifier(type: KeyType): Boolean = when (type) {
            KeyType.SHIFT, KeyType.TO_SYMBOLS, KeyType.TO_LETTERS, KeyType.TO_MORE_SYMBOLS, KeyType.TO_NUMBERS -> true
            else -> false
        }

        fun feedbackOf(type: KeyType): KeyFeedback = when (type) {
            KeyType.DELETE -> KeyFeedback.DELETE
            KeyType.SPACE -> KeyFeedback.SPACE
            KeyType.ENTER -> KeyFeedback.ENTER
            else -> KeyFeedback.STANDARD
        }
    }
}
