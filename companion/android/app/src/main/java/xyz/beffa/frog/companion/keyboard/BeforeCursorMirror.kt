package xyz.beffa.frog.companion.keyboard

/**
 * The text right before the cursor as the keyboard last read it, so a Delete tap can remove a whole
 * emoji ([Graphemes]) without a blocking editor read on the key path. It is filled from reads the
 * keyboard makes anyway (the next-word context after a commit, the previous delete) and is only used
 * while the cursor is still where that text ends; anything else falls back to a read.
 */
class BeforeCursorMirror {
    private var text: CharSequence? = null
    private var end = -1
    /** The read reached the start of the field, so a short [text] is still all there is. */
    private var complete = false

    /** [read] is what the editor returned for [requested] chars before a cursor at [cursor]. */
    fun remember(read: CharSequence?, requested: Int, cursor: Int) {
        if (read == null || cursor < 0) {
            clear()
            return
        }
        text = read.toString()
        end = cursor
        complete = read.length < requested
    }

    /**
     * The text before a collapsed cursor at [selStart]..[selEnd], or null when the mirror doesn't know
     * it (another position, a selection, or too little left to hold a whole emoji sequence).
     */
    fun at(selStart: Int, selEnd: Int): CharSequence? {
        val t = text ?: return null
        if (selStart != selEnd || selStart != end) return null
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
    }

    /**
     * The editor reported a selection. Anywhere but where the mirror ends, the mirror is dropped: the
     * text may change while the cursor is elsewhere, so it is only kept across the keyboard's own edits.
     */
    fun onSelection(selStart: Int, selEnd: Int) {
        if (selStart != selEnd || selStart != end) clear()
    }

    fun clear() {
        text = null
        end = -1
        complete = false
    }

    private companion object {
        /** The longest emoji sequences (tag flags, families) are under 32 UTF-16 units. */
        const val MIN_KNOWN = 32
    }
}
