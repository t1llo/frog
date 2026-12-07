package xyz.beffa.frog.companion.keyboard

import kotlin.math.roundToInt

/** Gboard's one-handed mode: which side the narrowed keyboard hugs, or [OFF] for full width. */
enum class OneHandedSide(val id: String) {
    OFF("off"),
    LEFT("left"),
    RIGHT("right");

    /** The side the keyboard moves to from the rail's switch-side button. */
    val other: OneHandedSide get() = when (this) {
        LEFT -> RIGHT
        RIGHT -> LEFT
        OFF -> OFF
    }

    companion object {
        fun byId(id: String?): OneHandedSide = entries.firstOrNull { it.id == id } ?: OFF
    }
}

/**
 * Horizontal split of the keyboard window in one-handed mode: the keyboard (bar, keys and panels)
 * on one side, the control rail (expand, switch side, resize) on the other. Pure so it is tested
 * on the JVM.
 */
object OneHandedGeometry {
    /** Gboard keeps about four fifths of a phone's width for the keys in one-handed mode. */
    const val KEYS_FRACTION = 0.82f

    data class Spans(val keysLeft: Int, val keysWidth: Int, val railLeft: Int, val railWidth: Int) {
        val keysRight: Int get() = keysLeft + keysWidth
        val railRight: Int get() = railLeft + railWidth
    }

    /**
     * Splits [totalWidth] px. The rail is never narrower than [minRailPx] (so its buttons stay
     * tappable) and the keys never narrower than half the width.
     */
    fun compute(totalWidth: Int, side: OneHandedSide, minRailPx: Int, fraction: Float = KEYS_FRACTION): Spans {
        val total = totalWidth.coerceAtLeast(0)
        if (side == OneHandedSide.OFF || total == 0) return Spans(0, total, total, 0)
        val wantedKeys = (total * fraction.coerceIn(0.5f, 1f)).roundToInt()
        val rail = (total - wantedKeys).coerceAtLeast(minRailPx.coerceAtLeast(0)).coerceAtMost(total / 2)
        val keys = total - rail
        return if (side == OneHandedSide.LEFT) {
            Spans(keysLeft = 0, keysWidth = keys, railLeft = keys, railWidth = rail)
        } else {
            Spans(keysLeft = rail, keysWidth = keys, railLeft = 0, railWidth = rail)
        }
    }
}

/** Gboard's Resize mode: dragging the top handle scales the key rows' height, persisted. */
object KeyboardResize {
    const val MIN_SCALE = 0.8f
    const val MAX_SCALE = 1.3f
    const val DEFAULT_SCALE = 1f
    /** Within this distance of the default the drag snaps to it, so "back to normal" is easy. */
    const val SNAP = 0.03f

    fun clamp(scale: Float): Float = if (scale.isNaN()) DEFAULT_SCALE else scale.coerceIn(MIN_SCALE, MAX_SCALE)

    /**
     * The scale after dragging the top handle up by [dragUpPx] (negative = down), starting from a key
     * area [startHeightPx] tall at [startScale].
     */
    fun scaleForDrag(startScale: Float, startHeightPx: Int, dragUpPx: Float): Float {
        if (startHeightPx <= 0) return clamp(startScale)
        val scaled = clamp(startScale * (startHeightPx + dragUpPx) / startHeightPx)
        return if (kotlin.math.abs(scaled - DEFAULT_SCALE) < SNAP) DEFAULT_SCALE else scaled
    }

    /** Height in px of a key area that is [heightAtScale1] tall at scale 1, shown at [scale]. */
    fun heightFor(heightAtScale1: Int, scale: Float): Int = (heightAtScale1 * clamp(scale)).roundToInt()
}
