package xyz.beffa.frog.companion.keyboard

/**
 * The text right before the cursor as the keyboard last read it, kept up to date across the keyboard's
 * own edits, so the key path needs no blocking editor read: a Delete tap removes a whole emoji
 * ([Graphemes]), a new word takes the words before it as its context, punctuation finds the space it
 * replaces. Like LatinIME's RichInputConnection it is filled from reads the keyboard makes anyway (the
 * next-word context after a commit, the previous delete) and follows each commit and composing change.
 *
 * While a word is being composed the mirror holds the text before that word; the editor's cursor is
 * then [composingLength] further. Each own edit leaves the cursor at a position the editor will report
 * in onUpdateSelection, possibly late: [onSelection] keeps the mirror for those reports and drops it for
 * anything else (a tap elsewhere, an edit by the app).
 */
class BeforeCursorMirror {
    private var text: String? = null
    private var end = -1
    /** The read reached the start of the field, so a short [text] is still all there is. */
    private var complete = false
    /** Length of the word being composed after [text]; the editor's cursor is at [end] + this. */
    private var composingLength = 0
    /** Cursor positions of own edits the editor has not reported yet, oldest first. */
    private val pending = IntArray(MAX_PENDING)
    private var pendingCount = 0

    /** [read] is what the editor returned for [requested] chars before a cursor at [cursor]. */
    fun remember(read: CharSequence?, requested: Int, cursor: Int) {
        if (read == null || cursor < 0) {
            clear()
            return
        }
        text = read.toString()
        end = cursor
        complete = read.length < requested
        composingLength = 0
        pendingCount = 0
    }

    /**
     * The text before a collapsed cursor at [selStart]..[selEnd], or null when the mirror doesn't know
     * it (another position, a selection, a word being composed, or too little left to hold a whole emoji
     * sequence).
     */
    fun at(selStart: Int, selEnd: Int): CharSequence? {
        val t = text ?: return null
        if (selStart != selEnd || selStart != end || composingLength != 0) return null
        if (!complete && t.length < MIN_KNOWN) return null
        return t
    }

    /**
     * The text before the cursor, or before the word being composed, as the keyboard's own edits left it,
     * even before the editor has reported them. Null when unknown.
     */
    fun known(): CharSequence? {
        val t = text ?: return null
        if (!complete && t.length < MIN_KNOWN) return null
        return t
    }

    /** [count] chars before the cursor were deleted from [before] (the text the delete used). */
    fun deleted(before: CharSequence, count: Int, cursor: Int, complete: Boolean) {
        if (count > before.length || cursor - count < 0) {
            clear()
            return
        }
        text = before.subSequence(0, before.length - count).toString()
        end = cursor - count
        this.complete = complete
        composingLength = 0
        expect(end)
    }

    /** The word being composed is now [length] chars long (setComposingText with the cursor after it). */
    fun composing(length: Int) {
        if (text == null) return
        composingLength = length
        expect(end + length)
    }

    /**
     * The keyboard committed [committed] at the cursor, in place of the word being composed if any, after
     * deleting [deletedBefore] chars before it (". " in place of a space).
     */
    fun committed(committed: CharSequence, deletedBefore: Int = 0) {
        val t = text ?: return
        if (deletedBefore > t.length) {
            clear()
            return
        }
        end -= deletedBefore
        val joined = t.substring(0, t.length - deletedBefore) + committed
        text = if (joined.length > MAX_TEXT) joined.substring(joined.length - MAX_TEXT) else joined
        if (joined.length > MAX_TEXT) complete = false
        end += committed.length
        composingLength = 0
        expect(end)
    }

    /**
     * The keyboard replaced [old], right before the cursor, with [new] ("the " back to "teh " on an undone
     * correction, ". " back to two spaces). The cursor may end where it was, so the editor's report alone
     * would not show the change: without this the mirror would keep the old text. Dropped when the mirror
     * does not end in [old] (it no longer matches the editor) or a word is being composed.
     */
    fun replaced(old: CharSequence, new: CharSequence) {
        val t = text ?: return
        if (composingLength != 0 || !t.endsWith(old)) {
            clear()
            return
        }
        committed(new, deletedBefore = old.length)
    }

    /** The last [length] chars before the cursor became the word being composed (setComposingRegion). */
    fun recomposed(length: Int) {
        val t = text ?: return
        if (composingLength != 0 || length > t.length) {
            clear()
            return
        }
        text = t.substring(0, t.length - length)
        end -= length
        composingLength = length
    }

    /**
     * The editor reported a selection. Returns true when it is where one of the keyboard's own edits left
     * the cursor, now or late; anywhere else the mirror is dropped (the text may have changed) and this
     * returns false, as it does while the mirror knows nothing.
     */
    fun onSelection(selStart: Int, selEnd: Int): Boolean {
        if (text == null) return false
        if (selStart == selEnd) {
            if (selStart == end + composingLength) {
                pendingCount = 0
                return true
            }
            for (i in 0 until pendingCount) {
                if (pending[i] == selStart) {
                    // A late report: the edits up to this one are confirmed.
                    System.arraycopy(pending, i + 1, pending, 0, pendingCount - i - 1)
                    pendingCount -= i + 1
                    return true
                }
            }
        }
        clear()
        return false
    }

    fun clear() {
        text = null
        end = -1
        complete = false
        composingLength = 0
        pendingCount = 0
    }

    private fun expect(cursor: Int) {
        if (pendingCount == MAX_PENDING) {
            System.arraycopy(pending, 1, pending, 0, MAX_PENDING - 1)
            pendingCount--
        }
        pending[pendingCount++] = cursor
    }

    private companion object {
        /** The longest emoji sequences (tag flags, families) are under 32 UTF-16 units. */
        const val MIN_KNOWN = 32
        /** Own edits that may be reported late: a burst of fast typing. */
        const val MAX_PENDING = 16
        /** Text kept before the cursor: enough for a few words of context. */
        const val MAX_TEXT = 256
    }
}
