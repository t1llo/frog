package xyz.beffa.frog.companion.keyboard.glide

import kotlin.math.sqrt

/**
 * Decides when a touch that went down on a letter key stops being a tap (or a short slide to the
 * neighbouring key) and becomes a glide. It follows the LatinIME model Gboard uses:
 *
 * - Fast: once the finger has moved faster than [FAST_SPEED] key widths per second, a glide starts as
 *   soon as it is [START_DISTANCE] key widths from where it went down, [START_TIME] ms after the fast move.
 * - Right after fast typing (a letter tapped less than [FAST_TYPING_MS] before this touch), both
 *   thresholds start high and fall back over [DECAY_MS], so the roll of a quick tap never glides.
 * - Sustained: a slower drag still glides once it has travelled [SUSTAINED_PATH] key widths and is
 *   [SUSTAINED_DISTANCE] from where it started, so deliberate slow tracing works too. Shorter, slower
 *   drags stay slides that retarget the key.
 *
 * So a quick slide to the neighbouring key (one key in up to ~half a second) glides: that is how
 * two-letter words ("in", "on", "we") are glided, on Gboard too. A slower one stays a slide and types
 * the key it ends on.
 *
 * Feed it with [down], then every sample (historical ones included) with [move]. Pure and
 * allocation-free; times are milliseconds on any monotonic clock.
 */
class GestureStartDetector {
    private var keyWidth = 1f
    private var downX = 0f
    private var downY = 0f
    private var downTime = 0L
    private var lastX = 0f
    private var lastY = 0f
    private var lastTime = 0L
    private var path = 0f
    private var fastMoveTime = NONE
    private var afterFastTyping = false

    /** True from the sample that started the glide on, until the next [down]. */
    var started = false
        private set

    /**
     * A touch went down at ([x], [y]) on a letter key [keyWidthPx] wide; [lastLetterUpTime] is when the
     * previous tapped letter was released (or a long time ago).
     */
    fun down(x: Float, y: Float, time: Long, keyWidthPx: Float, lastLetterUpTime: Long = Long.MIN_VALUE / 2) {
        keyWidth = if (keyWidthPx > 0f) keyWidthPx else 1f
        downX = x
        downY = y
        downTime = time
        lastX = x
        lastY = y
        lastTime = time
        path = 0f
        fastMoveTime = NONE
        afterFastTyping = time - lastLetterUpTime in 0 until FAST_TYPING_MS
        started = false
    }

    /** Feeds one sample; returns true when this sample starts the glide (once). */
    fun move(x: Float, y: Float, time: Long): Boolean {
        if (started) return false
        val sx = (x - lastX) / keyWidth
        val sy = (y - lastY) / keyWidth
        val step = sqrt(sx * sx + sy * sy)
        path += step
        val dt = time - lastTime
        lastX = x
        lastY = y
        lastTime = time
        val dx = (x - downX) / keyWidth
        val dy = (y - downY) / keyWidth
        val fromDown = sqrt(dx * dx + dy * dy)

        if (fastMoveTime == NONE && dt > 0 && step / dt * 1000f >= FAST_SPEED && fromDown >= FAST_MIN_DISTANCE) {
            fastMoveTime = time
        }

        // Right after fast typing the thresholds start high and fall back to normal over DECAY_MS.
        val decay = if (afterFastTyping) ((time - downTime).toFloat() / DECAY_MS).coerceIn(0f, 1f) else 1f
        val distance = AFTER_TYPING_DISTANCE + (START_DISTANCE - AFTER_TYPING_DISTANCE) * decay
        val wait = AFTER_TYPING_TIME + (START_TIME - AFTER_TYPING_TIME) * decay
        val fast = fastMoveTime != NONE && fromDown >= distance && time - fastMoveTime >= wait
        val sustained = path >= SUSTAINED_PATH && fromDown >= SUSTAINED_DISTANCE
        if (fast || sustained) started = true
        return started
    }

    companion object {
        private const val NONE = Long.MIN_VALUE

        /**
         * Key widths per second that count as a deliberate fast move. LatinIME uses 1.5; 2 (half a key
         * in 250 ms) leaves unhurried slides to the neighbour as slides.
         */
        const val FAST_SPEED = 2f
        /** Movement within this many key widths of the down point is finger jitter, never a fast move. */
        const val FAST_MIN_DISTANCE = 0.1f
        const val START_DISTANCE = 0.5f
        const val START_TIME = 20f
        const val SUSTAINED_PATH = 1.5f
        const val SUSTAINED_DISTANCE = 1f
        const val FAST_TYPING_MS = 350L
        const val DECAY_MS = 450L
        const val AFTER_TYPING_DISTANCE = 3f
        const val AFTER_TYPING_TIME = 300f
    }
}
