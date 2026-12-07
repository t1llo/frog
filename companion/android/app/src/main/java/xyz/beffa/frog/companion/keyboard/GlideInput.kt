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

        /** Touch [pointerId] just became a glide: drop its press highlight, preview and long-press. */
        fun onGlideStarted(pointerId: Int)

        /** The trail to draw into, writing the key-area → trail offset into [offset]; null for none. */
        fun glideTrail(offset: FloatArray): GlideTrail?

        /** Asks for a frame of the trail. */
        fun invalidateTrail()

        val shift: ShiftState
    }

    interface Listener {
        fun onGlideStart()

        /** The glide so far, about every 100 ms while it grows, for live suggestions. */
        fun onGlideUpdate(stroke: GlideStroke)

        fun onGlideEnd(stroke: GlideStroke)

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
        // A letter still held when the next key goes down is two-thumb rollover: fast typing.
        if (this.pointerId != NO_POINTER && !isGliding) lastLetterUpTime = time
        this.pointerId = NO_POINTER
        if (isGliding || !enabled || !letterKey) return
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
        if (event.getPointerId(index) != pointerId) return false
        if (blocked && !isGliding) {
            pointerId = NO_POINTER
            return false
        }
        val history = event.historySize
        for (h in 0..history) {
            val x: Float
            val y: Float
            val t: Long
            if (h < history) {
                x = event.getHistoricalX(index, h)
                y = event.getHistoricalY(index, h)
                t = event.getHistoricalEventTime(h)
            } else {
                x = event.getX(index)
                y = event.getY(index)
                t = event.eventTime
            }
            record(x, y, t, force = false)
            if (isGliding) {
                trail?.add(x + trailOffset[0], y + trailOffset[1], t)
            } else if (detector.move(x, y, t)) {
                begin(t)
            }
        }
        if (isGliding) {
            host.invalidateTrail()
            val kb = keyboard
            if (kb != null && event.eventTime - lastUpdateTime >= UPDATE_MS && pathLength - lastUpdateLength >= kb.keyWidth * 0.5f) {
                lastUpdateTime = event.eventTime
                lastUpdateLength = pathLength
                listener?.onGlideUpdate(snapshot(kb))
            }
        }
        return isGliding
    }

    /**
     * The pointer lifted. Returns true when it was a glide and has been handed to the listener; false
     * when the view should treat the touch as usual (including a "glide" that never left its key,
     * which is just a tap with a rolling finger).
     */
    fun up(pointerId: Int, x: Float, y: Float, time: Long): Boolean {
        if (pointerId != this.pointerId) return false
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
            lastLetterUpTime = time
            return false
        }
        trail?.lift(time)
        host.invalidateTrail()
        listener?.onGlideEnd(snapshot(kb))
        return true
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
        lastUpdateLength = 0f
        host.onGlideStarted(pointerId)
        trail = if (showTrail) host.glideTrail(trailOffset) else null
        trail?.let { tr ->
            tr.start()
            for (i in 0 until count) tr.add(xs[i] + trailOffset[0], ys[i] + trailOffset[1], ts[i])
        }
        host.invalidateTrail()
        listener?.onGlideStart()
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
        const val UPDATE_MS = 100L
        /** How far from the start key's centre (in key widths / rows) counts as having left it. */
        const val LEAVE_KEYS = 0.65f
    }
}
