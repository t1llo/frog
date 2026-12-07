package xyz.beffa.frog.companion.keyboard

import kotlin.math.abs

/**
 * The finger that long-pressed an emoji, while the skin tone / gender popup is open.
 *
 * A slide only counts once the finger has moved more than [slop] from where the popup opened: a
 * touchscreen reports small moves while a finger is held still, and the popup can cover the pressed
 * cell, so without this a long-press and lift would pick whatever variant happened to be under it.
 * Lifting after a real slide picks the variant under the finger (or closes the popup when off it);
 * lifting without one leaves the popup open for a tap.
 */
class VariantPopupGesture(private val slop: Float) {

    enum class Release { PICK, DISMISS, STAY_OPEN }

    /** True once the finger has slid past [slop] since [start]. */
    var slid = false
        private set

    private var downX = 0f
    private var downY = 0f

    fun start(x: Float, y: Float) {
        downX = x
        downY = y
        slid = false
    }

    /** Feeds a move; returns whether the finger now counts as sliding (so the highlight follows it). */
    fun move(x: Float, y: Float): Boolean {
        if (!slid && (abs(x - downX) > slop || abs(y - downY) > slop)) slid = true
        return slid
    }

    /** What lifting the finger at ([x], [y]), over variant [index] (-1 for none), does. */
    fun release(x: Float, y: Float, index: Int): Release {
        move(x, y)
        return when {
            !slid -> Release.STAY_OPEN
            index >= 0 -> Release.PICK
            else -> Release.DISMISS
        }
    }

    companion object {
        /**
         * Top of a popup [h] tall for an emoji spanning [anchorTop]..[anchorBottom] in a container
         * [containerH] tall: above the emoji when it fits, else below it, else (a card taller than
         * either gap, such as the six rows of people facing a direction) on the roomier side, kept
         * inside the container. [gap] separates it from the emoji, [margin] from the container edges.
         */
        fun top(anchorTop: Float, anchorBottom: Float, h: Float, containerH: Float, gap: Float, margin: Float): Float {
            val above = anchorTop - gap - h
            if (above >= margin) return above
            val below = anchorBottom + gap
            if (below + h <= containerH - margin) return below
            val maxTop = maxOf(margin, containerH - margin - h)
            val roomAbove = anchorTop - margin
            val roomBelow = containerH - margin - anchorBottom
            return (if (roomAbove >= roomBelow) above else below).coerceIn(margin, maxTop)
        }
    }
}
