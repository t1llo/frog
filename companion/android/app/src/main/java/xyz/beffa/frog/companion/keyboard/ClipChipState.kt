package xyz.beffa.frog.companion.keyboard

/**
 * The bar's centred chip, Gboard's "suggested paste" and its Undo. Like Gboard, each copy is offered
 * once: the offer outlives typing, glides, new fields and the clipboard panel (the strip hides it while
 * suggestions show and brings it back once the strip is idle), and ends only with a paste through the
 * chip, the clip's deletion, a newer copy, an Undo chip taking the slot, or after [CHIP_MS]. A clip
 * from the Mac is offered the same way. After a paste the chip turns into an Undo chip for a few
 * seconds; a run of deletes that took away a whole word offers Undo too ([deleteUndo]). Pure (the caller
 * passes the clock, SystemClock.elapsedRealtime()), so the rules are tested on the JVM; the service only
 * maps the result onto the strip.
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
        /** Put back [text], which a run of deletes removed, at the cursor; the chip is gone. */
        data class Restore(val text: String) : Tap
    }

    var recent: Recent? = null
        private set

    /** Undo for the text a run of deletes removed; it wins over a clip while it is on offer. */
    val deleteUndo = DeleteUndo()

    /** The clip chip still on offer at [now]; drops it once its lifetime is over. */
    fun current(now: Long): Recent? {
        val r = recent ?: return null
        if (now - r.at >= lifetime(r)) {
            recent = null
            return null
        }
        return r
    }

    /** Milliseconds until the current clip chip expires (at least 50), or null when there is none. */
    fun msUntilExpiry(now: Long): Long? = current(now)?.let { (lifetime(it) - (now - it.at)).coerceAtLeast(50L) }

    /** Milliseconds until the chip changes by itself: a clip expires or a delete's Undo shows up. */
    fun msUntilChange(now: Long): Long? {
        val expiry = msUntilExpiry(now)
        val undo = deleteUndo.msUntilShown(now)
        return if (expiry == null) undo else if (undo == null) expiry else minOf(expiry, undo)
    }

    /**
     * The strip's chip at [now]. In password fields the clip is masked, one dot per character, so the
     * strip never holds the secret (the Undo chip shows no text).
     */
    fun chip(
        now: Long,
        password: Boolean,
        selStart: Int = DeleteUndo.UNCHECKED,
        selEnd: Int = DeleteUndo.UNCHECKED,
    ): Strip.Chip? {
        deleteUndo.text(now)?.let {
            // The cursor went elsewhere since the deletes: their Undo is gone (Gboard drops it too).
            if (deleteUndo.stillAt(selStart, selEnd)) {
                // The Undo wins the chip; the clip stays on offer unless the Undo is shown ([onUndoShown]).
                return Strip.Chip(it.take(PREVIEW_CHARS), Strip.ChipKind.UNDO)
            }
            deleteUndo.end()
        }
        val r = current(now) ?: return null
        return if (password && !r.undo) {
            Strip.Chip(MASK.repeat(r.text.length.coerceIn(1, MAX_MASK)), kindOf(r), masked = true)
        } else {
            Strip.Chip(r.text.take(PREVIEW_CHARS), kindOf(r))
        }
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

    /**
     * A tap on the chip at [now]: says what to do and moves on (paste → Undo chip, undo → gone, a
     * delete's Undo → the deleted text back).
     */
    fun tap(now: Long, selStart: Int = DeleteUndo.UNCHECKED, selEnd: Int = DeleteUndo.UNCHECKED): Tap? {
        if (deleteUndo.text(now) != null) {
            // Put back only where the deletes left the cursor, never at another spot or over a selection.
            if (!deleteUndo.stillAt(selStart, selEnd)) {
                deleteUndo.end()
                return null
            }
            deleteUndo.take(now)?.let { return Tap.Restore(it) }
        }
        // A paste (or its Undo) is input too: any run of deletes is over.
        deleteUndo.end()
        val r = current(now) ?: return null
        return if (r.undo) {
            recent = null
            Tap.Undo(r.text)
        } else {
            recent = Recent(r.text, now, undo = true)
            Tap.Paste(r.text)
        }
    }

    /**
     * The strip showed an Undo chip (of deletes) in the chip's slot: like Gboard, the clip on offer does
     * not come back. An Undo hidden behind suggestions leaves the offer alone.
     */
    fun onUndoShown() {
        if (recent?.undo == false) recent = null
    }

    /**
     * Clipboard history was turned off: the phone's clip on offer goes with it, as a copy made now would
     * not be offered either ([onLocalCopy]). A Mac clip and a paste's Undo stay.
     */
    fun onHistoryOff() {
        if (recent?.let { !it.fromMac && !it.undo } == true) recent = null
    }

    /** A clip with [text] was deleted from history. */
    fun onDeleted(text: String?) {
        if (text != null && recent?.text == text) recent = null
    }

    /**
     * Typing or a glide: a run of deletes and a paste's Undo are over. The clip on offer stays: the
     * strip shows suggestions over it and offers it again once it is idle (Gboard's "sentence" scene).
     */
    fun onInput() {
        if (recent?.undo == true) recent = null
        deleteUndo.end()
    }

    /** A new field: an Undo (of a paste or of deletes) belongs to the old one; the clip stays on offer. */
    fun onNewField() = onInput()

    /** Something other than a delete happened: a delete's Undo is no longer offered. */
    fun endDeleteRun() = deleteUndo.end()

    companion object {
        /** One offer per copy, for up to five minutes (Gboard still offered a copy 110 s after it). */
        const val CHIP_MS = 5 * 60_000L
        const val MAC_CHIP_MS = 5 * 60_000L
        const val UNDO_CHIP_MS = 8_000L
        const val PREVIEW_CHARS = 160
        const val MASK = "•"
        /** A masked clip shows one dot per character (Gboard: 14 for "Call Anna back"), up to this many. */
        const val MAX_MASK = 24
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

/**
 * Gboard's Undo after a bulk delete. Consecutive deletes (taps, held repeats, a swipe across the
 * delete key) make one run; any other input ends it ([end]). Once the run removed a whole word (the
 * word being typed went entirely, a word's start was crossed, the field start was reached, or a
 * swipe deleted words) and the deleting paused for [SETTLE_MS], the strip offers Undo, which puts the
 * text back at the cursor. A backspace over a single character offers nothing.
 *
 * The run also keeps where its deletes left the cursor ([cursor]), counted from the first delete's
 * cursor by the deletes alone. Once the deleting has settled, a selection anywhere else (a tap in the
 * app, a selection, the app clearing the field, typed text the caller did not report) ends the run,
 * so Undo never puts the text back in the wrong place or over a selection ([stillAt], [onSelection]).
 */
class DeleteUndo {
    private val removed = StringBuilder()
    private var wholeWord = false
    private var lastAt = 0L
    private var running = false
    // The run as it was before the latest delete, for [unrecordLast].
    private var lastLength = 0
    private var wholeBefore = false

    /** Where the run's deletes left the cursor; -1 when the first delete's cursor was not known. */
    var cursor = -1
        private set

    /** True while a run of deletes is being tracked. */
    val active: Boolean get() = running

    /**
     * [deleted] went from just before the cursor at [now]. [wordGone]: it finished off a whole word (the
     * word being typed went entirely, a word was deleted at once, or the delete reached a word's start).
     * [cursorBefore] is the cursor before this delete; only the run's first delete uses it, later ones
     * move the run's own [cursor] back, so a stale reading mid-run cannot shift it.
     */
    fun record(deleted: CharSequence, now: Long, wordGone: Boolean = false, cursorBefore: Int = -1) {
        if (deleted.isEmpty()) return
        if (!running) {
            removed.setLength(0)
            wholeWord = false
            running = true
            cursor = if (cursorBefore >= 0) cursorBefore else -1
        }
        if (removed.length + deleted.length > MAX_CHARS) {
            // Too much to give back reliably: this run offers nothing.
            end()
            return
        }
        lastLength = removed.length
        wholeBefore = wholeWord
        removed.insert(0, deleted)
        lastAt = now
        if (cursor >= 0) cursor = (cursor - deleted.length).coerceAtLeast(0)
        if (wordGone || crossesWordStart(removed)) wholeWord = true
    }

    /** A swipe across the delete key removed [deleted] (one or more words). */
    fun swiped(deleted: CharSequence, now: Long, cursorBefore: Int = -1) =
        record(deleted, now, wordGone = true, cursorBefore = cursorBefore)

    /** The latest delete was put back (the press turned into a swipe): forgets it. */
    fun unrecordLast(restored: CharSequence) {
        if (!running || removed.length - lastLength != restored.length) return
        for (i in restored.indices) if (removed[i] != restored[i]) return
        removed.delete(0, restored.length)
        wholeWord = wholeBefore
        lastLength = removed.length
        if (cursor >= 0) cursor += restored.length
    }

    /** Any other input: the run is over and its Undo gone. */
    fun end() {
        running = false
        removed.setLength(0)
        wholeWord = false
        cursor = -1
    }

    /**
     * Whether the selection [selStart]..[selEnd] is the bare cursor where the run's deletes left it.
     * [UNCHECKED] skips the check (a swipe is still selecting the words it will take).
     */
    fun stillAt(selStart: Int, selEnd: Int): Boolean {
        if (selStart == UNCHECKED || selEnd == UNCHECKED) return true
        return selStart == selEnd && (cursor < 0 || selStart == cursor)
    }

    /**
     * The editor reported a selection at [now]. Echoes of the run's own deletes can arrive late, so only
     * once the deleting settled does a selection away from [cursor] end the run. True when it did.
     */
    fun onSelection(selStart: Int, selEnd: Int, now: Long): Boolean {
        if (!running || now - lastAt < SETTLE_MS || stillAt(selStart, selEnd)) return false
        end()
        return true
    }

    private fun offered(): Boolean = running && wholeWord && removed.length >= MIN_CHARS

    /** The text the Undo chip would put back, once the deleting has paused; null while there is none. */
    fun text(now: Long): String? = if (offered() && now - lastAt >= SETTLE_MS) removed.toString() else null

    /** Milliseconds until the Undo chip shows up, or null when it is already up or will not. */
    fun msUntilShown(now: Long): Long? {
        if (!offered()) return null
        val left = SETTLE_MS - (now - lastAt)
        return if (left > 0) left else null
    }

    /** A tap on the Undo chip: the text to put back; the run is over. */
    fun take(now: Long): String? {
        val t = text(now) ?: return null
        end()
        return t
    }

    companion object {
        /** A selection argument that is not checked against the run's cursor ([stillAt]). */
        const val UNCHECKED = Int.MIN_VALUE
        /** Gboard shows a delete's Undo about half a second after the last delete (rec_typing: 0.5 s). */
        const val SETTLE_MS = 500L
        /** A single character is never worth an Undo chip. */
        const val MIN_CHARS = 2
        const val MAX_CHARS = 20_000

        /** True when a word's start was deleted: a removed word character follows a removed non-word one. */
        fun crossesWordStart(removed: CharSequence): Boolean {
            var sawBreak = false
            for (i in removed.indices) {
                val word = TextRules.isWordChar(removed[i])
                if (!word) sawBreak = true else if (sawBreak) return true
            }
            return false
        }

        /**
         * Whether deleting the last [count] chars of [before] (text before the cursor) reached a word's
         * start: the deleted text begins with a word character and a space or punctuation precedes it, or
         * nothing does and [atFieldStart] says the delete went back to the start of the field.
         */
        fun reachesWordStart(before: CharSequence, count: Int, atFieldStart: Boolean): Boolean {
            val first = before.length - count
            if (count <= 0 || first < 0 || !TextRules.isWordChar(before[first])) return false
            return if (first > 0) !TextRules.isWordChar(before[first - 1]) else atFieldStart
        }
    }
}
