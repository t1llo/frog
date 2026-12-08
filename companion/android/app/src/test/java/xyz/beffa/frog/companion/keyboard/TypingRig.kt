package xyz.beffa.frog.companion.keyboard

/**
 * An editor as BaseInputConnection edits it, minus the IPC: each edit is applied at once, and the selection
 * report the app's InputMethodManager would send for it is queued (none inside a batch edit, none when
 * nothing changed) until the test delivers it, as late as it likes.
 */
class FakeEditor(initial: String = "") {
    val text = StringBuilder(initial)
    var selStart = initial.length
        private set
    var selEnd = initial.length
        private set
    var compStart = -1
        private set
    var compEnd = -1
        private set

    /** Reports owed to the keyboard, oldest first: old start, old end, new start, new end, candidates start, end. */
    val reports = ArrayDeque<IntArray>()
    private val last = intArrayOf(selStart, selEnd, -1, -1)
    private var batch = 0

    val composingText: String get() = if (compStart < 0) "" else text.substring(compStart, compEnd)

    fun beginBatchEdit() {
        batch++
    }

    fun endBatchEdit() {
        batch--
        if (batch == 0) changed()
    }

    fun commitText(t: CharSequence) = replace(t, composing = false)

    fun setComposingText(t: CharSequence) = replace(t, composing = true)

    fun finishComposingText() {
        compStart = -1
        compEnd = -1
        changed()
    }

    /** deleteSurroundingText(n, 0): before the selection, or before the composing region when it starts earlier. */
    fun deleteSurroundingText(n: Int) {
        var a = minOf(selStart, selEnd)
        if (compStart in 0 until a) a = compStart
        val from = (a - n).coerceAtLeast(0)
        val gone = a - from
        text.delete(from, a)
        selStart -= gone
        selEnd -= gone
        if (compStart >= a) {
            compStart -= gone
            compEnd -= gone
        }
        changed()
    }

    fun textBeforeCursor(n: Int): String = text.substring((selStart - n).coerceAtLeast(0), selStart)

    /** The person taps at [cursor]: the selection moves, the composing region stays where it was (TextView). */
    fun tap(cursor: Int) {
        selStart = cursor
        selEnd = cursor
        changed()
    }

    private fun replace(t: CharSequence, composing: Boolean) {
        val a = if (compStart >= 0) compStart else minOf(selStart, selEnd)
        val b = if (compStart >= 0) compEnd else maxOf(selStart, selEnd)
        text.replace(a, b, t.toString())
        selStart = a + t.length
        selEnd = selStart
        if (composing && t.isNotEmpty()) {
            compStart = a
            compEnd = a + t.length
        } else {
            compStart = -1
            compEnd = -1
        }
        changed()
    }

    private fun changed() {
        if (batch > 0) return
        if (last[0] == selStart && last[1] == selEnd && last[2] == compStart && last[3] == compEnd) return
        reports.addLast(intArrayOf(last[0], last[1], selStart, selEnd, compStart, compEnd))
        last[0] = selStart
        last[1] = selEnd
        last[2] = compStart
        last[3] = compEnd
    }
}

/**
 * FrogKeyboardService's composing path on a [FakeEditor], call for call: onText for letters and
 * punctuation, onSpace, a Delete tap and onUpdateSelection, with the real [BeforeCursorMirror] and
 * [SelectionReport] deciding (the service itself is an InputMethodService). No autocorrection or strip.
 * [mirrorKeepsReads]: the mirror keeps what the keyboard reads (a word's context, a delete's text), as in
 * the service; false keeps the mirror's text unknown throughout, its cursor still followed.
 */
class TypingRig(val editor: FakeEditor = FakeEditor(), private val mirrorKeepsReads: Boolean = true) {
    /** The rig's clock in milliseconds: it moves only when a test waits ([idle]). */
    var now = 0L
        private set
    val mirror = BeforeCursorMirror { now }
    val composing = StringBuilder()
    var selStart = editor.selStart
        private set
    var selEnd = editor.selEnd
        private set
    var lastCommittedWord: TypingContext? = null
        private set
    private var composingContext: TypingContext? = null
    private var composingAfterSpace = false

    /** Every report delivered so far, as the keyboard classified it. */
    val classified = ArrayList<SelectionReport>()

    init {
        // onStartInputView
        mirror.restart(selStart, selEnd)
    }

    /** suggestionQuery(""): the context the strip predicts the next word in, or null for its toolbar. */
    val nextWordContext: TypingContext? get() = lastCommittedWord?.takeUnless(TextRules::showsToolbarAt)

    fun type(s: String) {
        for (c in s) {
            when {
                c == ' ' -> space()
                TextRules.isWordChar(c) -> letter(c)
                else -> symbol(c.toString())
            }
        }
    }

    /** onText, word branch. */
    fun letter(c: Char) {
        if (composing.isEmpty()) startWord()
        lastCommittedWord = null
        composing.append(c)
        editor.setComposingText(composing)
        mirror.composing(composing.length)
        // contextRead, posted after the key.
        if (composingContext == null) readComposingContext(composing.toString())
    }

    /** onText, other branch (no pick's space to take). */
    fun symbol(text: String) {
        if (composing.isEmpty()) mirror.notComposing()
        editor.beginBatchEdit()
        if (composing.isNotEmpty()) finishWord(separator = "")
        editor.commitText(text)
        mirror.committed(text)
        editor.endBatchEdit()
        lastCommittedWord = null
    }

    /** onSpace (no double-space period). */
    fun space() {
        editor.beginBatchEdit()
        if (composing.isNotEmpty()) {
            finishWord(separator = " ")
        } else {
            mirror.notComposing()
            val before = mirror.known() ?: editor.textBeforeCursor(64).also { if (mirrorKeepsReads) mirror.remember(it, 64, mirror.expectedStart) }
            lastCommittedWord = TextRules.typingContext("$before ")
            editor.commitText(" ")
            mirror.committed(" ")
        }
        editor.endBatchEdit()
    }

    /** onDelete(0): the composing word's last letter, or one grapheme before the cursor. */
    fun delete() {
        if (mirror.tracking) {
            selStart = mirror.expectedStart
            selEnd = mirror.expectedEnd
        }
        lastCommittedWord = null
        if (composing.isNotEmpty()) {
            composing.setLength(composing.length - Graphemes.lastLength(composing))
            editor.setComposingText(composing)
            mirror.composing(composing.length)
            if (composing.isEmpty()) {
                val head = mirror.known()
                lastCommittedWord = if (head != null) BeforeCursorMirror.nextWordContext(head) else composingContext?.takeIf { composingAfterSpace }
            }
            return
        }
        mirror.notComposing()
        val mirrored = mirror.at(selStart, selEnd)
        val before = mirrored ?: editor.textBeforeCursor(64)
        val count = Graphemes.lastLength(before)
        if (count == 0) return
        editor.deleteSurroundingText(count)
        if (mirrored != null || !mirrorKeepsReads) mirror.deleted(count) else mirror.deleted(before, count, 64)
    }

    /** The person stops typing for [ms]. */
    fun idle(ms: Long) {
        now += ms
    }

    /** Delivers the oldest [n] reports the editor owes. */
    fun deliver(n: Int = 1) {
        repeat(n) {
            val r = editor.reports.removeFirst()
            onUpdateSelection(r[0], r[1], r[2], r[3], r[4], r[5])
        }
    }

    fun deliverAll() = deliver(editor.reports.size)

    /** The editor lost the reports in between (coalesced): only the latest one comes. */
    fun deliverLatestOnly() {
        while (editor.reports.size > 1) editor.reports.removeFirst()
        deliverAll()
    }

    fun onUpdateSelection(oldSelStart: Int, oldSelEnd: Int, newSelStart: Int, newSelEnd: Int, candidatesStart: Int, candidatesEnd: Int) {
        val report = mirror.onSelection(newSelStart, newSelEnd, candidatesStart, candidatesEnd)
        classified.add(report)
        if (report == SelectionReport.BELATED) {
            selStart = mirror.expectedStart
            selEnd = mirror.expectedEnd
            return
        }
        selStart = newSelStart
        selEnd = newSelEnd
        if (report.endsComposing(composing.isNotEmpty(), newSelStart, newSelEnd, candidatesStart, candidatesEnd)) {
            editor.finishComposingText()
            mirror.composingFinished()
            composing.clear()
            lastCommittedWord = null
        } else if (report == SelectionReport.FOREIGN && (newSelStart != oldSelStart || newSelEnd != oldSelEnd)) {
            // recheckNextWordContext
            if (composing.isEmpty() && lastCommittedWord != null) {
                val before = mirror.at(newSelStart, newSelEnd) ?: editor.textBeforeCursor(64).also { if (mirrorKeepsReads) mirror.remember(it, 64, newSelStart) }
                lastCommittedWord = BeforeCursorMirror.nextWordContext(before)
            }
        }
    }

    private fun startWord() {
        mirror.notComposing()
        val head = if (lastCommittedWord == null) mirror.known() else null
        composingContext = lastCommittedWord ?: head?.let(TextRules::typingContext)
        composingAfterSpace = lastCommittedWord != null || (head != null && BeforeCursorMirror.startsWord(head))
    }

    private fun readComposingContext(typed: String) {
        val read = editor.textBeforeCursor(64)
        if (mirrorKeepsReads) mirror.readBeforeComposing(read, typed, 64)
        val head = mirror.known() ?: if (read.endsWith(typed)) read.substring(0, read.length - typed.length) else read
        composingAfterSpace = BeforeCursorMirror.startsWord(head)
        composingContext = TextRules.typingContext(head)
    }

    private fun finishWord(separator: String) {
        val typed = composing.toString()
        composing.clear()
        editor.commitText(typed + separator)
        mirror.committed(typed + separator)
        lastCommittedWord = if (separator == " ") (composingContext ?: TypingContext.NONE).then(typed) else null
    }
}
