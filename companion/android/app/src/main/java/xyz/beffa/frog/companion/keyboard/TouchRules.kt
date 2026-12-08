package xyz.beffa.frog.companion.keyboard

import kotlin.math.max
import kotlin.math.min

/**
 * Timings and distances of touch typing, matched to Gboard (and AOSP LatinIME's config values where
 * Gboard behaves the same). Distances are pixels, built from dp by the density. [longPressMs] is a
 * plain var so a future "Key long press delay" setting can change it without touching the machine.
 */
class TouchConfig(
    density: Float,
    var longPressMs: Long = LONG_PRESS_MS,
) {
    /** A sliding finger moves to the neighbouring letter only once it is this far outside the key face. */
    val keyHysteresis = 8f * density
    /** Sliding off Shift or ?123 onto a letter needs only a small step outside the modifier's face. */
    val modifierSlideHysteresis = 2f * density
    /** Space, Enter, emoji and globe count as "slid off" (no action on release) this far outside their face. */
    val actionSlideOff = 18f * density
    val spaceSlideOff = 20f * density

    /**
     * Space opens the language card on a long-press only while 2+ languages are enabled, as on Gboard
     * (with one language a held space does nothing until it is lifted or dragged). The service sets it.
     */
    var spaceLongPressEnabled = false
    /** Space's long-press waits longer than a letter's, so resting on space before a cursor drag never opens it. */
    var spaceLongPressMs = SPACE_LONG_PRESS_MS
    /** Moving this far (Android's touch slop) before space's long-press fires cancels it. */
    val touchSlop = 8f * density

    /** A horizontal drag this long on the space bar turns it into a cursor trackpad (about a third of a key). */
    val trackpadStart = 12f * density
    /** One character of cursor movement per this much travel. */
    val cursorStep = 11f * density

    /** A leftward drag this long from Delete starts selecting words to delete. */
    val deleteSwipeStart = 18f * density
    /** Further travel per selected word, the start offset, and jitter hysteresis at word boundaries. */
    val deleteSwipeStep = 24f * density
    val deleteSwipeBase = 12f * density
    val deleteSwipeZero = 14f * density
    val deleteSwipeHysteresis = 4f * density

    val moreKeys = MoreKeysMetrics.forDensity(density)

    companion object {
        /** Gboard's default "Key long press delay" (LatinIME config_default_longpress_key_timeout). */
        const val LONG_PRESS_MS = 300L
        /** Space's long-press (language card, 2+ languages only); the globe keeps [LONG_PRESS_MS]. */
        const val SPACE_LONG_PRESS_MS = 500L
        /** A second Shift press this soon after the first tap's release locks caps (ViewConfiguration double-tap timeout). */
        const val DOUBLE_TAP_SHIFT_MS = 300L
        /** Delete starts repeating after this hold, then repeats every [REPEAT_INTERVAL_MS] (LatinIME 400/50). */
        const val REPEAT_START_MS = 400L
        const val REPEAT_INTERVAL_MS = 50L
        /** After this many single-character repeats (about 1.4 s of holding) Delete removes whole words; see [TouchRules.deletesWord]. */
        const val DELETE_WORDS_AFTER_REPEATS = 20
        const val REPEAT_WORD_INTERVAL_MS = 180L
        /** Two spaces this close together end the sentence (LatinIME config_double_space_period_timeout). */
        const val DOUBLE_SPACE_MS = 1_100L
    }
}

/** Pure rules behind delete, the space-bar trackpad and the double-space period, kept apart from Android for tests. */
object TouchRules {
    /** Whether Delete's [repeat] (0 = touch-down) removes a whole word: every repeat after the first [TouchConfig.DELETE_WORDS_AFTER_REPEATS]. */
    fun deletesWord(repeat: Int): Boolean = repeat > TouchConfig.DELETE_WORDS_AFTER_REPEATS

    /** Characters at the end of [text] that [wordCount] whole words take, with the spaces after them. */
    fun spanForWordsFromEnd(text: CharSequence, wordCount: Int): Int {
        if (wordCount <= 0 || text.isEmpty()) return 0
        var i = text.length
        var found = 0
        while (i > 0 && found < wordCount) {
            while (i > 0 && text[i - 1].isWhitespace()) i--
            if (i == 0) break
            val end = i
            while (i > 0 && !text[i - 1].isWhitespace()) i--
            if (i < end) found++
        }
        return text.length - i
    }

    /**
     * Words a swipe [dx] pixels left from Delete selects, given [current]: the first word as soon as the
     * swipe starts, one more per [TouchConfig.deleteSwipeStep], with hysteresis so jitter never flickers.
     */
    fun swipeWords(dx: Float, current: Int, cfg: TouchConfig): Int {
        if (dx <= cfg.deleteSwipeZero) return 0
        val step = cfg.deleteSwipeStep
        val raw = ((dx - cfg.deleteSwipeBase) / step).toInt() + 1
        return when {
            raw > current -> if (dx >= cfg.deleteSwipeBase + current * step + cfg.deleteSwipeHysteresis) raw else current
            raw < current -> if (dx <= cfg.deleteSwipeBase + (current - 1) * step - cfg.deleteSwipeHysteresis) raw else current
            else -> current
        }
    }

    /** A trackpad step of [delta] characters, kept inside the text: [roomBefore] / [roomAfter] characters around the cursor. */
    fun clampCursorStep(delta: Int, roomBefore: Int, roomAfter: Int): Int = when {
        delta > 0 -> min(delta, max(0, roomAfter))
        delta < 0 -> max(delta, -max(0, roomBefore))
        else -> 0
    }

    /** Whether a space at [now] follows the previous one at [lastSpaceAt] closely enough for "word. " (0 = none). */
    fun isDoubleSpace(now: Long, lastSpaceAt: Long): Boolean =
        lastSpaceAt > 0L && now >= lastSpaceAt && now - lastSpaceAt < TouchConfig.DOUBLE_SPACE_MS

    /** What Backspace right after a double-space period puts back: the two spaces that were typed. */
    const val DOUBLE_SPACE_REVERT = "  "
}

/**
 * Key preview timing, as AOSP LatinIME (and Gboard) animate it: a 17 ms pop from 98% to full size,
 * then after release a 70 ms linger and a 53 ms shrink to 94% while fading out.
 */
object PreviewTiming {
    const val SHOW_MS = 17L
    const val LINGER_MS = 70L
    const val DISMISS_MS = 53L
    private const val SHOW_FROM_SCALE = 0.98f
    private const val DISMISS_TO_SCALE = 0.94f

    /** True once a preview released at [releasedAt] (0 = still held) has finished dismissing. */
    fun isGone(now: Long, releasedAt: Long): Boolean = releasedAt != 0L && now - releasedAt >= LINGER_MS + DISMISS_MS

    /** True while the preview still changes from frame to frame. */
    fun isAnimating(now: Long, shownAt: Long, releasedAt: Long): Boolean =
        now - shownAt < SHOW_MS || (releasedAt != 0L && !isGone(now, releasedAt))

    /** Opacity 0..1. */
    fun alpha(now: Long, releasedAt: Long): Float {
        val t = dismissProgress(now, releasedAt)
        return 1f - t * t
    }

    /** Scale around the bubble's bottom centre. */
    fun scale(now: Long, shownAt: Long, releasedAt: Long): Float {
        val dismiss = dismissProgress(now, releasedAt)
        if (dismiss > 0f) return 1f - (1f - DISMISS_TO_SCALE) * dismiss * dismiss
        val shown = ((now - shownAt).toFloat() / SHOW_MS).coerceIn(0f, 1f)
        val eased = 1f - (1f - shown) * (1f - shown)
        return SHOW_FROM_SCALE + (1f - SHOW_FROM_SCALE) * eased
    }

    private fun dismissProgress(now: Long, releasedAt: Long): Float {
        if (releasedAt == 0L) return 0f
        return ((now - releasedAt - LINGER_MS).toFloat() / DISMISS_MS).coerceIn(0f, 1f)
    }
}
