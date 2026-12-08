package xyz.beffa.frog.companion.keyboard.glide

import kotlin.math.exp
import kotlin.math.sqrt

/**
 * A fixed piece of decoder-like arithmetic (every trace point against every key, through sqrt and exp,
 * a set number of times), timed beside the decoder in the same JVM so a speed gate compares like with
 * like on any machine: the decoder's median over this one's says whether decoding got slower, wherever
 * the tests run. Never change it, or [GlideNoisyEvalTest]'s baseline ratio means nothing.
 */
object GlideTimingReference {
    private const val PASSES = 24

    fun work(kb: GlideKeyboard, xs: FloatArray, ys: FloatArray, count: Int): Float {
        var acc = 0f
        val inv = 1f / kb.keyWidth
        for (pass in 0 until PASSES) {
            val shift = pass * 0.01f
            for (i in 0 until count) {
                var best = Float.MAX_VALUE
                for (k in 0 until kb.size) {
                    val dx = (xs[i] - kb.centerX[k]) * inv + shift
                    val dy = (ys[i] - kb.centerY[k]) * inv
                    val d = sqrt(dx * dx + dy * dy)
                    if (d < best) best = d
                    acc += exp(-d)
                }
                acc += best
            }
        }
        return acc
    }
}
