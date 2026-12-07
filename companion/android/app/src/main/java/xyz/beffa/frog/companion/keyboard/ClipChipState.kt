package xyz.beffa.frog.companion.keyboard

/**
 * The bar's recent-clip chip, Gboard's "suggested paste": a fresh copy is offered for about a minute,
 * a clip from the Mac waits a little longer, and after a paste the chip turns into an Undo chip for a
 * few seconds. Pure (the caller passes the clock, SystemClock.elapsedRealtime()), so the rules are
 * tested on the JVM; the service only maps the result onto the strip.
 */
class ClipChipState {
    /** What the chip offers. [at] is when it appeared, on the caller's clock. */
    data class Recent(val text: String, val at: Long, val fromMac: Boolean = false, val undo: Boolean = false)

    /** What a tap on the chip has to do in the editor. */
    sealed interface Tap {
        /** Commit [text] at the cursor; the chip is now an Undo chip. */
        data class Paste(val text: String) : Tap
        /** Take back [text] if it still sits right before the cursor ([undoLength]); the chip is gone. */
        data class Undo(val text: String) : Tap
    }

    var recent: Recent? = null
        private set

    /** The chip still on offer at [now]; drops it once its lifetime is over. */
    fun current(now: Long): Recent? {
        val r = recent ?: return null
        if (now - r.at >= lifetime(r)) {
            recent = null
            return null
        }
        return r
    }

    /** Milliseconds until the current chip expires (at least 50), or null when there is none. */
    fun msUntilExpiry(now: Long): Long? = current(now)?.let { (lifetime(it) - (now - it.at)).coerceAtLeast(50L) }

    /** The strip's chip at [now]; in password fields the clip is masked (the Undo chip has no text). */
    fun chip(now: Long, password: Boolean): Strip.Chip? = current(now)?.let {
        Strip.Chip(it.text.take(PREVIEW_CHARS), kindOf(it), masked = password && !it.undo)
    }

    /**
     * A copy made on the phone. Any copy replaces the older phone clip on offer; Mac clips and the
     * Undo chip are not about the phone's clipboard and stay. The new copy is offered only when it
     * has text and clipboard history is on.
     */
    fun onLocalCopy(text: String?, historyOn: Boolean, now: Long) {
        if (recent?.let { !it.fromMac && !it.undo } == true) recent = null
        if (!text.isNullOrBlank() && historyOn) recent = Recent(text, now)
    }

    /** A clip that arrived from the Mac at [at] (may be in the past, for a clip that waited). */
    fun onMacClip(text: String, at: Long) {
        if (text.isNotEmpty()) recent = Recent(text, at, fromMac = true)
    }

    /** A tap on the chip at [now]: says what to do and moves on (paste → Undo chip, undo → gone). */
    fun tap(now: Long): Tap? {
        val r = current(now) ?: return null
        return if (r.undo) {
            recent = null
            Tap.Undo(r.text)
        } else {
            recent = Recent(r.text, now, undo = true)
            Tap.Paste(r.text)
        }
    }

    /** The clip is now in the open clipboard panel: Gboard drops the bar's offer (not an Undo chip). */
    fun dropOffer() {
        if (recent?.undo == false) recent = null
    }

    /** A clip with [text] was deleted from history. */
    fun onDeleted(text: String?) {
        if (text != null && recent?.text == text) recent = null
    }

    /** Typing or a new field: Gboard dismisses the chip. */
    fun clear() {
        recent = null
    }

    companion object {
        const val CHIP_MS = 60_000L
        const val MAC_CHIP_MS = 3 * 60_000L
        const val UNDO_CHIP_MS = 8_000L
        const val PREVIEW_CHARS = 160
        private val LINK = Regex("^\\s*(https?://|www\\.)", RegexOption.IGNORE_CASE)

        fun lifetime(r: Recent): Long = when {
            r.undo -> UNDO_CHIP_MS
            r.fromMac -> MAC_CHIP_MS
            else -> CHIP_MS
        }

        fun kindOf(r: Recent): Strip.ChipKind = when {
            r.undo -> Strip.ChipKind.UNDO
            r.fromMac -> Strip.ChipKind.MAC
            LINK.containsMatchIn(r.text.take(64)) -> Strip.ChipKind.LINK
            else -> Strip.ChipKind.CLIP
        }

        /**
         * How many characters an Undo removes: the whole paste while it still sits right before the
         * cursor ([before] is the text before the cursor, as long as the paste), else nothing.
         */
        fun undoLength(pasted: String, before: CharSequence?): Int =
            if (before != null && before.toString() == pasted) pasted.length else 0
    }
}
