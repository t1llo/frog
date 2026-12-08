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
        /**
         * After this many single-character repeats (2.35 s of holding) Delete removes whole words; see
         * [TouchRules.deletesWord]. Gboard's held Delete removed 26 single characters in a row (one per
         * 50 ms, no word jump within 1.3 s of repeating), so words start well after that; refit once a
         * longer Gboard hold is captured.
         */
        const val DELETE_WORDS_AFTER_REPEATS = 40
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
 * Key preview timing, as Gboard shows it (rec_typing, 30 fps): a 17 ms pop from 98% to full size;
 * after release the bubble stays fully opaque and full size for [LINGER_MS], then disappears in a
 * single frame. Bubbles linger independently, so fast typing shows two or three opaque bubbles at
 * once ("h", "e", "l" of "hello"; r03 showed e, h, l and o together), the newest on top; nothing ever
 * fades translucent over the keys. Every key is drawn normally again the moment it is let go
 * ([pressAmount]).
 */
object PreviewTiming {
    const val SHOW_MS = 17L
    const val LINGER_MS = 100L

    /** Gboard removes a released bubble in one frame: no fade, no shrink. */
    const val DISMISS_MS = 0L

    /**
     * How long a key without a preview bubble fades its pressed colour back after release: none.
     * Gboard shows the pressed fill only while the finger is down (r03: space pressed for the two
     * frames it was touched, at rest in the next; a tapped Delete never tinted), so it goes in one frame.
     */
    const val PRESS_FADE_MS = 0L

    /** A key held under its preview bubble keeps 30% of its label contrast (Gboard). */
    const val PRESSED_LABEL_FADE = 0.7f

    private const val SHOW_FROM_SCALE = 0.98f

    /**
     * How pressed a key looks at [now]: 1 while [pressed], then for a key without a preview a fade
     * to 0 over [PRESS_FADE_MS] after [releasedAt]; -1 once idle. A key that showed a preview
     * ([previewed]) is idle the moment it is released: its face and label come back at full strength.
     * With [PRESS_FADE_MS] 0 every key is idle the moment it is released.
     */
    fun pressAmount(pressed: Boolean, releasedAt: Long, now: Long, previewed: Boolean): Float {
        if (pressed) return 1f
        if (releasedAt == 0L || previewed || PRESS_FADE_MS <= 0L) return -1f
        val elapsed = now - releasedAt
        return if (elapsed in 0 until PRESS_FADE_MS) 1f - elapsed.toFloat() / PRESS_FADE_MS else -1f
    }

    /**
     * Label alpha (0..255) of a key at [press] ([pressAmount]). Only a key held under its own preview
     * bubble is faded; nothing else dims, also not while the space bar is a cursor trackpad.
     */
    fun labelAlpha(press: Float, underPreview: Boolean): Int =
        if (press > 0f && underPreview) (255f * (1f - PRESSED_LABEL_FADE * press)).toInt() else 255

    /**
     * The bubbles on screen, as plain bookkeeping (the overlay keeps their rects and labels in arrays
     * of the same [capacity]). Every bubble lingers on its own after its key-up; a new key going down
     * never removes the others. Nothing is allocated after construction.
     */
    class Pool(val capacity: Int) {
        private val pointer = IntArray(capacity) { -1 }
        private val key = IntArray(capacity) { NO_KEY }
        private val shownAt = LongArray(capacity)
        /** Order of showing, for drawing the newest bubble on top (equal timestamps still order). */
        private val serial = LongArray(capacity)
        private val releasedAt = LongArray(capacity)
        private val active = BooleanArray(capacity)
        private var nextSerial = 1L

        /**
         * A finger's bubble shows for [keyId] (key down, or the finger slid onto another key) at [now],
         * and the index to draw into is returned. The finger's own held bubble moves along; a key whose
         * bubble still lingers gets that bubble back; otherwise a free index is used, and with none left
         * the oldest released bubble (or, with every bubble held, the oldest one) is taken over.
         */
        fun show(pointerId: Int, now: Long, keyId: Int = NO_KEY): Int {
            var slot = held(pointerId)
            if (keyId != NO_KEY) {
                val lingering = lingering(keyId, now)
                if (lingering >= 0) {
                    // The finger slid here: its bubble on the key it left goes, as a sliding bubble would.
                    if (slot >= 0 && slot != lingering) active[slot] = false
                    slot = lingering
                }
            }
            if (slot < 0) slot = takeSlot(now)
            pointer[slot] = pointerId
            key[slot] = keyId
            shownAt[slot] = now
            serial[slot] = nextSerial++
            releasedAt[slot] = 0L
            active[slot] = true
            return slot
        }

        /**
         * The finger lifted at [now]: its bubble lingers for [LINGER_MS], or with [linger] false goes
         * at once. Other bubbles, held or lingering, are left alone. Returns its index or -1.
         */
        fun release(pointerId: Int, now: Long, linger: Boolean): Int {
            val i = held(pointerId)
            if (i < 0) return -1
            if (linger) releasedAt[i] = now.coerceAtLeast(1L) else active[i] = false
            return i
        }

        fun clear() {
            for (i in 0 until capacity) active[i] = false
        }

        /** Whether bubble [i] is still on screen at [now]; a bubble whose linger is over is freed. */
        fun isVisible(i: Int, now: Long): Boolean {
            if (!active[i]) return false
            if (PreviewTiming.isGone(now, releasedAt[i])) {
                active[i] = false
                return false
            }
            return true
        }

        fun visibleCount(now: Long): Int {
            var n = 0
            for (i in 0 until capacity) if (isVisible(i, now)) n++
            return n
        }

        /**
         * Writes the visible bubbles' indices into [out], oldest first (so drawing in that order puts
         * the newest on top), and returns how many there are. Allocation-free.
         */
        fun drawOrder(now: Long, out: IntArray): Int {
            var n = 0
            for (i in 0 until capacity) {
                if (!isVisible(i, now)) continue
                // Insertion sort by serial: at most a handful of bubbles.
                var j = n
                while (j > 0 && serial[out[j - 1]] > serial[i]) {
                    out[j] = out[j - 1]
                    j--
                }
                out[j] = i
                n++
            }
            return n
        }

        /** True while bubble [i] still changes: popping in, or lingering towards its removal frame. */
        fun isAnimating(i: Int, now: Long): Boolean = active[i] && PreviewTiming.isAnimating(now, shownAt[i], releasedAt[i])

        /** Always opaque: Gboard never fades a bubble. */
        fun alpha(i: Int, now: Long): Float = PreviewTiming.alpha(now, releasedAt[i])

        fun scale(i: Int, now: Long): Float = PreviewTiming.scale(now, shownAt[i], releasedAt[i])

        private fun held(pointerId: Int): Int {
            for (i in 0 until capacity) if (active[i] && releasedAt[i] == 0L && pointer[i] == pointerId) return i
            return -1
        }

        private fun lingering(keyId: Int, now: Long): Int {
            for (i in 0 until capacity) if (isVisible(i, now) && releasedAt[i] != 0L && key[i] == keyId) return i
            return -1
        }

        /** A free index; else the oldest released bubble; with every bubble held, the oldest one. */
        private fun takeSlot(now: Long): Int {
            var oldestReleased = -1
            var oldest = 0
            for (i in 0 until capacity) {
                if (!isVisible(i, now)) return i
                if (releasedAt[i] != 0L && (oldestReleased < 0 || serial[i] < serial[oldestReleased])) oldestReleased = i
                if (serial[i] < serial[oldest]) oldest = i
            }
            return if (oldestReleased >= 0) oldestReleased else oldest
        }

        companion object {
            const val NO_KEY = Int.MIN_VALUE
        }
    }

    /** True once a preview released at [releasedAt] (0 = still held) has lingered its time. */
    fun isGone(now: Long, releasedAt: Long): Boolean = releasedAt != 0L && now - releasedAt >= LINGER_MS + DISMISS_MS

    /**
     * True while the preview still needs frames: popping in, or released and waiting for its removal
     * frame (the overlay must draw again once [isGone] turns true).
     */
    fun isAnimating(now: Long, shownAt: Long, releasedAt: Long): Boolean =
        now - shownAt < SHOW_MS || (releasedAt != 0L && !isGone(now, releasedAt))

    /** Opacity 0..1: a bubble is opaque for as long as it is on screen. */
    @Suppress("UNUSED_PARAMETER")
    fun alpha(now: Long, releasedAt: Long): Float = 1f

    /** Scale around the bubble's bottom centre: the short pop-in, then full size until it goes. */
    @Suppress("UNUSED_PARAMETER")
    fun scale(now: Long, shownAt: Long, releasedAt: Long): Float {
        val shown = ((now - shownAt).toFloat() / SHOW_MS).coerceIn(0f, 1f)
        val eased = 1f - (1f - shown) * (1f - shown)
        return SHOW_FROM_SCALE + (1f - SHOW_FROM_SCALE) * eased
    }
}
