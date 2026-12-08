package xyz.beffa.frog.companion.keyboard

import android.view.MotionEvent
import xyz.beffa.frog.companion.keyboard.glide.GestureStartDetector
import xyz.beffa.frog.companion.keyboard.glide.GlideKeyboard
import kotlin.math.abs
import kotlin.math.sqrt

/** One finished (or in-progress) glide: its path in key-area pixels, the keys it ran over, and Shift then. */
class GlideStroke(val xs: FloatArray, val ys: FloatArray, val keyboard: GlideKeyboard, val shift: ShiftState) {
    val size: Int get() = xs.size
}

/**
 * Glide typing on the key area. [KeyboardView] tells it about letter-key touches in a few lines; it
 * decides when one becomes a glide ([GestureStartDetector]), records the path from every
 * [MotionEvent] sample (historical ones included), feeds the trail, and hands the stroke to its
 * [Listener]. Everything else about the touch (taps, slides to a neighbour, accents) stays the view's.
 *
 * Only one glide runs at a time, on the newest letter touch.
 */
class GlideInput(private val host: Host) {
    interface Host {
        /** Letter keys as laid out now, or null when this layout can't be glided on. */
        fun glideKeyboard(): GlideKeyboard?

        /**
         * Touch [pointerId] just became a glide: drop its press highlight, preview and long-press, and
         * mark it done so nothing else types its key.
         */
        fun onGlideStarted(pointerId: Int)

        /**
         * The glide on [pointerId] typed nothing, so its touch is a key press again, released at ([x], [y]):
         * undo [onGlideStarted]'s done mark and, when [retarget], move it to the letter under ([x], [y]).
         * Called just before [up] returns false, while the view still holds the touch.
         */
        fun onGlideReverted(pointerId: Int, x: Float, y: Float, retarget: Boolean)

        /** The trail to draw into, writing the key-area → trail offset into [offset]; null for none. */
        fun glideTrail(offset: FloatArray): GlideTrail?

        /** Asks for a frame of the trail. */
        fun invalidateTrail()

        val shift: ShiftState
    }

    interface Listener {
        fun onGlideStart()

        /**
         * The glide so far, for live suggestions: the moment it is recognised as a glide (right after
         * [onGlideStart]), then about every [UPDATE_MS] while it grows. Gboard has its first live word
         * up within a frame or two of the trail.
         */
        fun onGlideUpdate(stroke: GlideStroke)

        /** The glide lifted; returns true when it typed a word, false when it found none (the key is typed instead). */
        fun onGlideEnd(stroke: GlideStroke): Boolean

        fun onGlideCancel()
    }

    var listener: Listener? = null

    /** Whether letter touches may become glides at all (pref, field, lexicon ready). */
    var enabled = false
        set(value) {
            if (field == value) return
            field = value
            if (!value) cancel()
        }

    var showTrail = true

    /** True from the moment a touch becomes a glide until it lifts or is cancelled. */
    var isGliding = false
        private set

    private val detector = GestureStartDetector()
    private var pointerId = NO_POINTER
    private var keyboard: GlideKeyboard? = null
    private var shiftAtStart = ShiftState.OFF
    private var startX = 0f
    private var startY = 0f
    private var leftStartKey = false
    private var lastLetterUpTime = Long.MIN_VALUE / 2
    private var xs = FloatArray(256)
    private var ys = FloatArray(256)
    private var ts = LongArray(256)
    private var count = 0
    private var minStep = 1f
    private var pathLength = 0f
    private var lastUpdateTime = 0L
    private var lastUpdateLength = 0f
    private var trail: GlideTrail? = null
    private val trailOffset = FloatArray(2)

    /** A new touch went down; [letterKey] says whether it landed on a letter of a letters layout. */
    fun down(pointerId: Int, x: Float, y: Float, time: Long, letterKey: Boolean) {
        // A glide in progress keeps its finger; other fingers are ignored until it lifts.
        if (isGliding) return
        // A letter still held when the next key goes down is two-thumb rollover: fast typing.
        if (this.pointerId != NO_POINTER) lastLetterUpTime = time
        this.pointerId = NO_POINTER
        if (!enabled || !letterKey) return
        val kb = host.glideKeyboard() ?: return
        keyboard = kb
        this.pointerId = pointerId
        shiftAtStart = host.shift
        val key = kb.nearestKey(x, y)
        startX = kb.centerX[key]
        startY = kb.centerY[key]
        leftStartKey = false
        count = 0
        pathLength = 0f
        minStep = kb.keyWidth / 12f
        detector.down(x, y, time, kb.keyWidth, lastLetterUpTime)
        record(x, y, time, force = true)
    }

    /**
     * Feeds a move of the pointer at [index]. Returns true when that pointer is gliding, in which case
     * the view must not handle the move itself. [blocked] says the touch has already turned into
     * something else (a long-press popup, a committed key), which rules out a glide.
     */
    fun move(event: MotionEvent, index: Int, blocked: Boolean): Boolean {
        if (!startMove(event.getPointerId(index), blocked)) return false
        val history = event.historySize
        for (h in 0 until history) {
            sample(event.getHistoricalX(index, h), event.getHistoricalY(index, h), event.getHistoricalEventTime(h))
        }
        sample(event.getX(index), event.getY(index), event.eventTime)
        return finishMove(event.eventTime)
    }

    /**
     * [move] without a [MotionEvent]: [startMove], then [sample] for every sample oldest first, then
     * [finishMove]. [startMove] returns false when [pointerId] isn't a possible glide (skip the rest).
     */
    fun startMove(pointerId: Int, blocked: Boolean): Boolean {
        if (pointerId != this.pointerId || pointerId == NO_POINTER) return false
        if (blocked && !isGliding) {
            this.pointerId = NO_POINTER
            return false
        }
        return true
    }

    /** One sample of the current move; see [startMove]. */
    fun sample(x: Float, y: Float, time: Long) {
        record(x, y, time, force = false)
        if (isGliding) {
            trail?.add(x + trailOffset[0], y + trailOffset[1], time)
        } else if (detector.move(x, y, time)) {
            begin(time)
        }
    }

    /** Ends the current move at [eventTime]; returns true when the pointer is gliding (the view leaves the move alone). */
    fun finishMove(eventTime: Long): Boolean {
        if (isGliding) {
            host.invalidateTrail()
            val kb = keyboard
            if (kb != null && eventTime - lastUpdateTime >= UPDATE_MS && pathLength - lastUpdateLength >= kb.keyWidth * UPDATE_KEYS) {
                lastUpdateTime = eventTime
                lastUpdateLength = pathLength
                listener?.onGlideUpdate(snapshot(kb))
            }
        }
        return isGliding
    }

    /**
     * The pointer lifted. Call it while the view still holds the touch. Returns true when it was a
     * glide that typed a word; false when the view should treat the touch as a key press: no glide, a
     * "glide" that never left its key (a tap with a rolling finger: its key), or a short one that
     * decoded to no word (the letter under the finger, like a slide to the neighbour).
     * [Host.onGlideReverted] has handed such a touch back by then.
     */
    fun up(pointerId: Int, x: Float, y: Float, time: Long): Boolean {
        if (pointerId != this.pointerId || pointerId == NO_POINTER) return false
        this.pointerId = NO_POINTER
        if (!isGliding) {
            lastLetterUpTime = time
            return false
        }
        isGliding = false
        record(x, y, time, force = true)
        val kb = keyboard
        if (!leftStartKey || kb == null) {
            trail?.clear()
            host.invalidateTrail()
            listener?.onGlideCancel()
            host.onGlideReverted(pointerId, x, y, retarget = false)
            lastLetterUpTime = time
            return false
        }
        val typed = listener?.onGlideEnd(snapshot(kb)) ?: false
        if (!typed) {
            trail?.clear()
            host.invalidateTrail()
            lastLetterUpTime = time
            // A short slide with no word for it types the letter it ended on, as a slide to the
            // neighbour would; a long stroke with no word types nothing (no stray letter).
            if (pathLength > kb.keyWidth * SHORT_SLIDE_KEYS) return true
            host.onGlideReverted(pointerId, x, y, retarget = true)
            return false
        }
        trail?.lift(time)
        host.invalidateTrail()
        return true
    }

    /** Whether [pointerId] is the finger of the glide in progress. */
    fun isGlidingPointer(pointerId: Int): Boolean = isGliding && pointerId == this.pointerId

    /** The system cancelled [pointerId] (palm rejection): drop it, and its glide if it was gliding. */
    fun cancelPointer(pointerId: Int) {
        if (pointerId != this.pointerId) return
        if (isGliding) cancel() else this.pointerId = NO_POINTER
    }

    /** Drops any glide in progress (touch cancelled, layout changed, keyboard hidden). */
    fun cancel() {
        val was = isGliding
        isGliding = false
        pointerId = NO_POINTER
        trail?.clear()
        trail = null
        if (was) {
            host.invalidateTrail()
            listener?.onGlideCancel()
        }
    }

    private fun begin(time: Long) {
        isGliding = true
        lastUpdateTime = time
        lastUpdateLength = pathLength
        host.onGlideStarted(pointerId)
        trail = if (showTrail) host.glideTrail(trailOffset) else null
        trail?.let { tr ->
            tr.start()
            for (i in 0 until count) tr.add(xs[i] + trailOffset[0], ys[i] + trailOffset[1], ts[i])
        }
        host.invalidateTrail()
        listener?.onGlideStart()
        // The first live word right away, not one update interval later.
        keyboard?.let { kb -> if (isGliding) listener?.onGlideUpdate(snapshot(kb)) }
    }

    private fun record(x: Float, y: Float, time: Long, force: Boolean) {
        val kb = keyboard ?: return
        if (count > 0) {
            val dx = x - xs[count - 1]
            val dy = y - ys[count - 1]
            val d = sqrt(dx * dx + dy * dy)
            if (!force && d < minStep) return
            pathLength += d
        }
        if (count == xs.size) {
            xs = xs.copyOf(count * 2)
            ys = ys.copyOf(count * 2)
            ts = ts.copyOf(count * 2)
        }
        xs[count] = x
        ys[count] = y
        ts[count] = time
        count++
        // Leaving the start key's cell (by a margin): a "glide" that never does is a rolled tap.
        if (!leftStartKey && (abs(x - startX) > kb.keyWidth * LEAVE_KEYS || abs(y - startY) > kb.rowHeight * LEAVE_KEYS)) {
            leftStartKey = true
        }
    }

    private fun snapshot(kb: GlideKeyboard) = GlideStroke(xs.copyOf(count), ys.copyOf(count), kb, shiftAtStart)

    private companion object {
        const val NO_POINTER = -1
        /** Live updates at most this often (the decode runs on a worker; stale results are dropped)... */
        const val UPDATE_MS = 50L
        /** ...and only once the path has grown this many key widths. */
        const val UPDATE_KEYS = 0.25f
        /** How far from the start key's centre (in key widths / rows) counts as having left it. */
        const val LEAVE_KEYS = 0.65f
        /** Up to this path length (key widths) a glide that found no word falls back to typing a key. */
        const val SHORT_SLIDE_KEYS = 2.5f
    }
}
