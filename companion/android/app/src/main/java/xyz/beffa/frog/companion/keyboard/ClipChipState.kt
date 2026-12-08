package xyz.beffa.frog.companion.keyboard

/**
 * The bar's centred chip, Gboard's "suggested paste" and its Undo. Like Gboard, each copy is offered
 * once: the offer outlives single characters, cursor moves, deletes, new fields and the clipboard panel
 * (the strip hides it while suggestions or a delete's Undo show and brings it back once the strip is
 * idle), and ends with the first word committed with a separator ([onWordCommitted]: Gboard's "sentence"
 * scene shows its toolbar after "I think it's fine. "), a paste through the chip, a delete's Undo used
 * in its place, the clip's deletion, a newer copy, or after [CHIP_MS]. A copy made while another
 * keyboard was in use is offered when a field opens, from when it was copied ([onSystemClip]); a clip
 * from the Mac is offered the same way. After a paste the chip turns into an Undo chip for a few
 * seconds; a swipe across Delete offers Undo too ([deleteUndo]). Pure (the caller passes the clock,
 * SystemClock.elapsedRealtime()), so the rules are tested on the JVM; the service only maps the result
 * onto the strip.
 */
class ClipChipState {
    /**
     * What the chip offers. [at] is when it was copied or arrived, on the caller's clock. [key] says which
     * system clip a phone copy is (null when unknown); a [sensitive] clip is masked everywhere.
     */
    data class Recent(
        val text: String,
        val at: Long,
        val fromMac: Boolean = false,
        val undo: Boolean = false,
        val key: ClipKey? = null,
        val sensitive: Boolean = false,
    )

    /**
     * One copy on the system clipboard: when it was copied (ClipDescription.getTimestamp, [UNKNOWN] when
     * it could not be read) and a hash of its text, so the same copy read again is known, and a new copy
     * of the same text is not.
     */
    data class ClipKey(val copiedAt: Long, val textHash: Int) {
        /** The same copy: the same text, stamped the same unless a stamp is not known. */
        fun sameCopy(other: ClipKey): Boolean =
            textHash == other.textHash && (copiedAt == other.copiedAt || copiedAt == UNKNOWN || other.copiedAt == UNKNOWN)

        companion object {
            const val UNKNOWN = -1L

            fun of(copiedAt: Long, text: String) = ClipKey(copiedAt, text.hashCode())
        }
    }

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

    /**
     * The last system clip whose offer ended (pasted, expired, deleted, pushed out): it may still be on
     * the clipboard, but a field opening later does not offer it again ([onSystemClip]).
     */
    var ended: ClipKey? = null
        private set

    /** The stamp of the last system clip [onSystemClip] looked at. */
    private var seen = ClipKey.UNKNOWN

    /** Undo for the text a bulk delete removed; it hides the clip on offer while it shows. */
    val deleteUndo = DeleteUndo()

    /** The clip chip still on offer at [now]; drops it once its lifetime is over. */
    fun current(now: Long): Recent? {
        val r = recent ?: return null
        if (now - r.at >= lifetime(r)) {
            drop()
            return null
        }
        return r
    }

    /** Milliseconds until the current clip chip expires (at least 50), or null when there is none. */
    fun msUntilExpiry(now: Long): Long? = current(now)?.let { (lifetime(it) - (now - it.at)).coerceAtLeast(50L) }

    /** Milliseconds until the chip changes by itself: a clip expires, or a delete's Undo shows up or goes. */
    fun msUntilChange(now: Long): Long? {
        val expiry = msUntilExpiry(now)
        val undo = deleteUndo.msUntilChange(now)
        return if (expiry == null) undo else if (undo == null) expiry else minOf(expiry, undo)
    }

    /**
     * The strip's chip at [now]. A delete's Undo takes the slot while it shows; the clip on offer waits
     * behind it and comes back when the Undo goes unused. In password fields, and for a clip the app
     * marked sensitive, the clip is masked, one dot per character, so the strip never holds the secret
     * (the Undo chip shows no text).
     */
    fun chip(
        now: Long,
        password: Boolean,
        selStart: Int = DeleteUndo.UNCHECKED,
        selEnd: Int = DeleteUndo.UNCHECKED,
    ): Strip.Chip? {
        deleteUndo.text(now)?.let {
            // The cursor went elsewhere since the deletes: their Undo is gone (Gboard drops it too).
            if (deleteUndo.stillAt(selStart, selEnd)) return Strip.Chip(it.take(PREVIEW_CHARS), Strip.ChipKind.UNDO)
            deleteUndo.end()
        }
        val r = current(now) ?: return null
        return if ((password || r.sensitive) && !r.undo) {
            Strip.Chip(MASK.repeat(r.text.length.coerceIn(1, MAX_MASK)), kindOf(r), masked = true)
        } else {
            Strip.Chip(r.text.take(PREVIEW_CHARS), kindOf(r))
        }
    }

    /**
     * A copy made on the phone, stamped [copiedAt] by the clipboard ([ClipKey.UNKNOWN] when not known).
     * Any copy replaces the older phone clip on offer; Mac clips and the Undo chip are not about the
     * phone's clipboard and stay. The new copy is offered only when it has text and clipboard history is on.
     */
    fun onLocalCopy(text: String?, historyOn: Boolean, now: Long, copiedAt: Long = ClipKey.UNKNOWN) {
        if (recent?.let { !it.fromMac && !it.undo } == true) drop()
        if (!text.isNullOrBlank() && historyOn) {
            drop()
            recent = Recent(text, now, key = ClipKey.of(copiedAt, text))
        }
    }

    /**
     * The clip on the system clipboard when a field opens: [text], copied [age] ms ago ([ageOf]) and
     * stamped [copiedAt] by the clipboard. Gboard offers a copy made while another keyboard was in use
     * too. It is offered from when it was copied, as if seen live, unless it is too old, its offer
     * already [ended], Frog already offers it or something newer, or clipboard history is off. A
     * [sensitive] clip is offered masked. True when it is now on offer.
     */
    fun onSystemClip(text: String?, copiedAt: Long, age: Long?, sensitive: Boolean, historyOn: Boolean, now: Long): Boolean {
        if (!historyOn) return false
        // Read once: a copy passed over now (too old, or older than the offer) stays passed over.
        seen = copiedAt
        if (text.isNullOrBlank() || age == null || age < 0L || age >= CHIP_MS) return false
        val key = ClipKey.of(copiedAt, text)
        if (ended?.sameCopy(key) == true) return false
        val at = now - age
        current(now)?.let { r ->
            // Never a second offer of the same copy, and never over a paste's Undo or a newer clip.
            if (r.undo || r.key?.sameCopy(key) == true || r.at >= at) return false
        }
        drop()
        recent = Recent(text, at, key = key, sensitive = sensitive)
        return true
    }

    /**
     * Whether the copy stamped [copiedAt] was already read, is on offer or its offer ended, so there is
     * nothing to read for it.
     */
    fun knows(copiedAt: Long): Boolean =
        copiedAt != ClipKey.UNKNOWN && (copiedAt == seen || recent?.key?.copiedAt == copiedAt || ended?.copiedAt == copiedAt)

    /** A clip that arrived from the Mac at [at] (may be in the past, for a clip that waited). */
    fun onMacClip(text: String, at: Long) {
        if (text.isEmpty()) return
        drop()
        recent = Recent(text, at, fromMac = true)
    }

    /**
     * A tap on the chip at [now]: says what to do and moves on (paste → Undo chip, undo → gone, a
     * delete's Undo → the deleted text back, and the clip it stood in for is not offered again).
     */
    fun tap(now: Long, selStart: Int = DeleteUndo.UNCHECKED, selEnd: Int = DeleteUndo.UNCHECKED): Tap? {
        if (deleteUndo.text(now) != null) {
            // Put back only where the deletes left the cursor, never at another spot or over a selection.
            if (!deleteUndo.stillAt(selStart, selEnd)) {
                deleteUndo.end()
                return null
            }
            deleteUndo.take(now)?.let {
                if (recent?.undo == false) drop()
                return Tap.Restore(it)
            }
        }
        // A paste (or its Undo) is input too: any run of deletes is over.
        deleteUndo.end()
        val r = current(now) ?: return null
        return if (r.undo) {
            recent = null
            Tap.Undo(r.text)
        } else {
            drop()
            onPasted(r.text, now)
            Tap.Paste(r.text)
        }
    }

    /** [text] went in through the chip at [now]: the chip is its Undo ([tap] makes it so). */
    fun onPasted(text: String, now: Long) {
        recent = Recent(text, now, undo = true)
    }

    /**
     * Clipboard history was turned off: the phone's clip on offer goes with it, as a copy made now would
     * not be offered either ([onLocalCopy]). A Mac clip and a paste's Undo stay.
     */
    fun onHistoryOff() {
        if (recent?.let { !it.fromMac && !it.undo } == true) drop()
    }

    /** A clip with [text] was deleted from history. */
    fun onDeleted(text: String?) {
        if (text != null && recent?.text == text) drop()
    }

    /**
     * Typing or a glide: a run of deletes and a paste's Undo are over. The clip on offer stays: a single
     * character does not end it (Gboard's rec_accent_cursor offers the copy again after an "é" and a
     * cursor move), and the strip offers it again once it is idle.
     */
    fun onInput() {
        if (recent?.undo == true) recent = null
        deleteUndo.end()
    }

    /**
     * A word was committed with a separator (Space, a picked suggestion with its space, punctuation or
     * Enter after it, the next word after a glided one): input like [onInput], and the clip on offer,
     * shown or waiting behind the suggestions, ends for good, a Mac clip too. Gboard shows its toolbar
     * (or a password field's number row) after a typed sentence, not the copy again, also not when a
     * new field opens ([ended]).
     */
    fun onWordCommitted() {
        onInput()
        drop()
    }

    /** A new field: an Undo (of a paste or of deletes) belongs to the old one; the clip stays on offer. */
    fun onNewField() = onInput()

    /** Something other than a delete happened: a delete's Undo is no longer offered. */
    fun endDeleteRun() = deleteUndo.end()

    /** The offer on the chip ends; a system clip's [ClipKey] is kept so it is not offered again ([ended]). */
    private fun drop() {
        recent?.key?.let { ended = it }
        recent = null
    }

    companion object {
        /**
         * One offer per copy, for up to 130 s: Gboard's dark run still offered its copy about 2:00 after
         * it and no longer about 2:20 after it.
         */
        const val CHIP_MS = 130_000L
        /** A clip from the Mac (a Frog extra) waits five minutes, unless a word is committed first. */
        const val MAC_CHIP_MS = 5 * 60_000L
        const val UNDO_CHIP_MS = 8_000L
        const val PREVIEW_CHARS = 160
        const val MASK = "•"
        /** A masked clip shows one dot per character (Gboard: 14 for "Call Anna back"), up to this many. */
        const val MAX_MASK = 24
        /** 2000-01-01 in ms: a clip stamp below it is on the elapsedRealtime clock, not the wall clock. */
        private const val WALL_CLOCK_FLOOR = 946_684_800_000L
        /** A stamp this little ahead of the clock still means "just now" (the clocks are read apart). */
        private const val CLOCK_SLACK_MS = 2_000L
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
         * How long ago a clip stamped [stamp] (ClipDescription.getTimestamp) was copied. Android stamps
         * clips with System.currentTimeMillis() ([wallNow]); a stamp too small for that clock is read on
         * the elapsedRealtime one ([elapsedNow]). Null when there is no stamp or it lies ahead (the clock
         * was changed since), so such a clip is not offered.
         */
        fun ageOf(stamp: Long, wallNow: Long, elapsedNow: Long): Long? {
            if (stamp <= 0L) return null
            val age = if (stamp >= WALL_CLOCK_FLOOR) wallNow - stamp else elapsedNow - stamp
            return when {
                age >= 0L -> age
                age >= -CLOCK_SLACK_MS -> 0L
                else -> null
            }
        }

        /**
         * How many characters an Undo removes: the whole paste while it still sits right before the
         * cursor ([before] is the text before the cursor, as long as the paste), else nothing.
         */
        fun undoLength(pasted: String, before: CharSequence?): Int =
            if (before != null && before.toString() == pasted) pasted.length else 0

        /**
         * Whether a separator typed after [before] (the text before the cursor; only its last character
         * counts) commits a word and so ends the offer ([onWordCommitted]). The service asks this in fields
         * that do not compose words (a password field, a field without suggestions), where no composed
         * word is ever finished.
         */
        fun separatorCommitsWord(before: CharSequence?): Boolean =
            !before.isNullOrEmpty() && TextRules.isWordChar(before[before.length - 1])
    }
}

/**
 * Gboard's Undo after a swipe delete. Consecutive deletes (taps, held repeats, a swipe across the
 * delete key) make one run; any other input ends it ([end]). Only a swipe across Delete offers Undo
 * ([swiped]). Taps never do, however much they took (Gboard's rec_typing: four taps removed "helo", then
 * the next words showed, no Undo), and neither does holding Delete (rec_delete_hold: a 4 s hold took 71
 * characters across several words, then predictions, no Undo). Once the key is up ([released]) and the
 * deleting paused for [SETTLE_MS], the strip offers Undo for [SHOW_MS]; it puts the text back at the
 * cursor. A single character is never worth one.
 *
 * The run also keeps where its deletes left the cursor ([cursor]), counted from the first delete's
 * cursor by the deletes alone. Once the deleting has settled, a selection anywhere else (a tap in the
 * app, a selection, the app clearing the field, typed text the caller did not report) ends the run,
 * so Undo never puts the text back in the wrong place or over a selection ([stillAt], [onSelection]).
 */
class DeleteUndo {
    private val removed = StringBuilder()
    /** A swipe across Delete took part of the run: Undo is offered. */
    private var bulk = false
    private var lastAt = 0L
    private var running = false
    /** The Delete key is down: its Undo waits for the lift. */
    private var pressed = false
    // The run as it was before the latest delete, for [unrecordLast].
    private var lastLength = 0
    private var bulkBefore = false

    /** Where the run's deletes left the cursor; -1 when the first delete's cursor was not known. */
    var cursor = -1
        private set

    /** True while a run of deletes is being tracked. */
    val active: Boolean get() = running

    /**
     * A press of Delete took [deleted] from just before the cursor at [now]; [held]: one of its repeats,
     * not the touch-down. [wordGone]: it reached a word's start (the word being typed went entirely, a
     * word was deleted at once, or a space or the field start precedes what it took). Taps and held
     * repeats only add to the run, so a swipe that follows them gives their text back too; by themselves
     * they offer no Undo, whatever [held] and [wordGone] say. [cursorBefore] is the cursor before this
     * delete; only the run's first delete uses it, later ones move the run's own [cursor] back, so a
     * stale reading mid-run cannot shift it.
     */
    @Suppress("UNUSED_PARAMETER")
    fun record(deleted: CharSequence, now: Long, held: Boolean = false, wordGone: Boolean = false, cursorBefore: Int = -1) {
        if (deleted.isEmpty()) return
        if (!running) {
            removed.setLength(0)
            bulk = false
            running = true
            cursor = if (cursorBefore >= 0) cursorBefore else -1
        }
        if (removed.length + deleted.length > MAX_CHARS) {
            // Too much to give back reliably: this run offers nothing.
            end()
            return
        }
        lastLength = removed.length
        bulkBefore = bulk
        removed.insert(0, deleted)
        lastAt = now
        pressed = true
        if (cursor >= 0) cursor = (cursor - deleted.length).coerceAtLeast(0)
    }

    /** A swipe across the delete key removed [deleted] (one or more words) and ended the press. */
    fun swiped(deleted: CharSequence, now: Long, cursorBefore: Int = -1) {
        record(deleted, now, cursorBefore = cursorBefore)
        if (running && deleted.isNotEmpty()) bulk = true
        pressed = false
    }

    /**
     * The Delete key went up at [now] (or a swipe across it was called off): a bulk delete's Undo shows
     * [SETTLE_MS] later. True when one is due, so the caller wakes the strip for it.
     */
    fun released(now: Long): Boolean {
        if (!running || !pressed) return false
        pressed = false
        lastAt = now
        return offered()
    }

    /** The latest delete was put back (the press turned into a swipe): forgets it. */
    fun unrecordLast(restored: CharSequence) {
        if (!running || removed.length - lastLength != restored.length) return
        for (i in restored.indices) if (removed[i] != restored[i]) return
        removed.delete(0, restored.length)
        bulk = bulkBefore
        lastLength = removed.length
        if (cursor >= 0) cursor += restored.length
    }

    /** Any other input: the run is over and its Undo gone. */
    fun end() {
        running = false
        pressed = false
        removed.setLength(0)
        bulk = false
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

    private fun offered(): Boolean = running && bulk && !pressed && removed.length >= MIN_CHARS

    /**
     * The text the Undo chip puts back while it shows: from [SETTLE_MS] after the deleting paused, for
     * [SHOW_MS]; then the run is over and the clip on offer comes back. Null while there is none.
     */
    fun text(now: Long): String? {
        if (!offered()) return null
        val since = now - lastAt
        if (since < SETTLE_MS) return null
        if (since >= SETTLE_MS + SHOW_MS) {
            end()
            return null
        }
        return removed.toString()
    }

    /** Milliseconds until the Undo chip shows up or goes, or null when it will not change by itself. */
    fun msUntilChange(now: Long): Long? {
        if (!offered()) return null
        val since = now - lastAt
        return when {
            since < SETTLE_MS -> SETTLE_MS - since
            since < SETTLE_MS + SHOW_MS -> SETTLE_MS + SHOW_MS - since
            else -> null
        }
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
        /** How long an unused Undo stays before the clip on offer comes back: as long as a paste's Undo. */
        const val SHOW_MS = ClipChipState.UNDO_CHIP_MS
        /** A single character is never worth an Undo chip. */
        const val MIN_CHARS = 2
        const val MAX_CHARS = 20_000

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
