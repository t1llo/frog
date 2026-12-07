package xyz.beffa.frog.companion.keyboard.glide

/**
 * Letter keys of the keyboard being glided over: one lower-case character and one centre (pixels) per
 * key. [keyWidth] is the horizontal pitch between neighbouring letter keys and [rowHeight] the vertical
 * pitch between rows; the decoder measures every distance in key widths so it works at any size.
 */
class GlideKeyboard(
    val chars: CharArray,
    val centerX: FloatArray,
    val centerY: FloatArray,
    val keyWidth: Float,
    val rowHeight: Float,
) {
    init {
        require(chars.size == centerX.size && chars.size == centerY.size) { "one centre per key" }
        require(keyWidth > 0f && rowHeight > 0f) { "key pitch must be positive" }
    }

    val size: Int get() = chars.size

    /** Index of the key that types [c] (lower case), or -1. */
    fun indexOf(c: Char): Int {
        for (i in chars.indices) if (chars[i] == c) return i
        return -1
    }

    /** Index of the key whose centre is closest to ([x], [y]) in pixels, rows weighted by their height. */
    fun nearestKey(x: Float, y: Float): Int {
        var best = -1
        var bestD = Float.MAX_VALUE
        val ky = keyWidth / rowHeight
        for (i in chars.indices) {
            val dx = x - centerX[i]
            val dy = (y - centerY[i]) * ky
            val d = dx * dx + dy * dy
            if (d < bestD) {
                bestD = d
                best = i
            }
        }
        return best
    }

    /** Collects keys one at a time, in any order; [build] returns null when nothing usable was added. */
    class Builder {
        private val chars = StringBuilder()
        private val xs = ArrayList<Float>()
        private val ys = ArrayList<Float>()

        fun add(c: Char, centerX: Float, centerY: Float): Builder {
            val lower = c.lowercaseChar()
            if (lower.isLetter() && chars.indexOf(lower) < 0) {
                chars.append(lower)
                xs.add(centerX)
                ys.add(centerY)
            }
            return this
        }

        fun build(keyWidth: Float, rowHeight: Float): GlideKeyboard? {
            if (chars.length < 2 || keyWidth <= 0f || rowHeight <= 0f) return null
            return GlideKeyboard(chars.toString().toCharArray(), xs.toFloatArray(), ys.toFloatArray(), keyWidth, rowHeight)
        }
    }
}
