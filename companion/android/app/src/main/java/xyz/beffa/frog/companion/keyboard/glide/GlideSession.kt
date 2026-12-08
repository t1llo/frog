package xyz.beffa.frog.companion.keyboard.glide

import xyz.beffa.frog.companion.keyboard.ShiftState
import xyz.beffa.frog.companion.keyboard.TextRules
import java.util.Locale

/**
 * Text rules of glide typing, the way Gboard (and LatinIME's "phantom space") applies them: a glided
 * word goes in without a trailing space; a space appears in front of the next glided word, or of a
 * letter you tap next, but punctuation that attaches to a word swallows it ("hello," not "hello ,").
 */
object GlideRules {
    /** Whether a glided word typed right after [before] needs a space first. */
    fun needsLeadingSpace(before: CharSequence): Boolean {
        if (before.isEmpty()) return false
        val c = before[before.length - 1]
        return when {
            c.isWhitespace() -> false
            c.isLetterOrDigit() -> true
            // A straight quote after a space (or at the start) opens a quotation: the word hugs it.
            c == '"' || c == '\'' -> before.length >= 2 && !before[before.length - 2].isWhitespace()
            else -> c in CLOSING
        }
    }

    /**
     * Whether [text], typed right after a glided word, gets the pending space in front of it: letters
     * and digits ("hello w") and opening brackets ("hello ("), not attaching punctuation ("hello.").
     */
    fun takesPhantomSpace(text: String): Boolean {
        if (text.isEmpty()) return false
        val c = text[0]
        return c.isLetterOrDigit() || c in OPENING
    }

    /**
     * Whether [text] typed after a glided word keeps its pending space for the word after it:
     * punctuation usually followed by a space, as in LatinIME ("hello" "," then "w" gives "hello, w").
     */
    fun keepsPhantomSpace(text: String): Boolean = text.length == 1 && text[0] in FOLLOWED_BY_SPACE

    /**
     * The glided [word] as Shift was when the glide began: "Hello" with Shift, "HELLO" with caps lock.
     * A word written with a capital inside ("iPhone", "macOS") keeps its spelling under Shift, as on
     * Gboard: "IPhone" is no way to write it.
     */
    fun applyShift(word: String, shift: ShiftState, locale: Locale): String = when (shift) {
        ShiftState.OFF -> word
        ShiftState.ON -> if (hasInnerCapital(word)) word else word.replaceFirstChar { if (it.isLowerCase()) it.titlecase(locale) else it.toString() }
        ShiftState.LOCKED -> word.uppercase(locale)
    }

    /** True for a capital after a small letter: "iPhone", "macOS", "McDonald's". */
    private fun hasInnerCapital(word: String): Boolean {
        for (i in 1 until word.length) if (word[i].isUpperCase() && word[i - 1].isLowerCase()) return true
        return false
    }

    /**
     * The strip while a glide is drawn: Gboard's single guess, centred in regular weight, nothing else
     * (the strip draws no divider next to an empty slot).
     */
    fun liveSlots(guess: String): TextRules.StripSlots = TextRules.StripSlots(listOf("", guess, ""), autoIndex = -1)

    /**
     * The strip once a glided [word] is typed, as Gboard 15 shows it, nothing bold: with the word's
     * [emoji] (one the phone can draw, see [xyz.beffa.frog.companion.keyboard.StripEmoji]), its two best
     * [alternatives] either side of the emoji ("helo | 🤗 | help", "works | 🌍 | worlds"); without, the
     * word centred between them ("help | hello | hey").
     *
     * The decoder finds two alternatives whenever its lexicon has any
     * ([GestureDecoder.decodeWithAlternatives]). With fewer, the emoji keeps the centre beside what there
     * is (Gboard shows a glided "world" with nothing else but its globe), and without an emoji the word
     * shows alone and centred, the strip's shape while the glide was drawn ([liveSlots]).
     */
    fun afterGlideSlots(word: String, alternatives: List<String>, emoji: String?): TextRules.StripSlots {
        val others = alternatives.filter { offers(it, word) }.distinct()
        return when {
            emoji != null -> TextRules.StripSlots(listOf(others.getOrElse(0) { "" }, "", others.getOrElse(1) { "" }), autoIndex = -1, emoji = emoji)
            others.size >= 2 -> TextRules.StripSlots(listOf(others[0], word, others[1]), autoIndex = -1)
            else -> TextRules.StripSlots(listOf("", word, ""), autoIndex = -1)
        }
    }

    /**
     * Whether the strip offers [alternative] for a glided [word]: not the word itself in another case,
     * and not an all-capitals [alternative] ("HELO") for a word glided in small letters, junk on the
     * strip, as on Gboard, which offers words. With caps lock on everything is in capitals and stays.
     */
    fun offers(alternative: String, word: String): Boolean =
        alternative.isNotEmpty() && !alternative.equals(word, ignoreCase = true) && !isAcronymFor(alternative, word)

    private fun isAcronymFor(alternative: String, word: String): Boolean =
        alternative.count { it.isUpperCase() } >= 2 && alternative.none { it.isLowerCase() } && word.any { it.isLowerCase() }

    /**
     * The live word to show for a glide in progress, from the decoder's [candidates] (best first, from a
     * decode as wide as [LIVE_MARGIN]), or null to keep what is shown. Half a path often fits a rare word
     * best ("wiki" or "Wei" halfway through w-o-r-l-d, "hajj" through h-e-l-l-o), where Gboard shows
     * the common word the stroke is heading for ("would", "work", "hell"). So the guess is the best
     * common word (prior at least [COMMON_PRIOR]) within [LIVE_MARGIN] of the best score whose path
     * the trace resembles (a [GestureDecoder.Candidate.fit] of at least -[LIVE_MIN_FIT]), ranked with
     * [LIVE_PRIOR_WEIGHT] more weight on how common it is, an apostrophe form giving way to its plain
     * twin ("hell", not "he'll"). A rare word is shown only when the path fits it about as well as a
     * finished glide fits its word (a [GestureDecoder.Candidate.fit] of at least -[LIVE_RARE_FIT]) and no
     * common word comes within [LIVE_RARE_MARGIN] of it: the path then surely means it. Otherwise, with
     * no common word close enough, null. The finished glide decides on its own (a rare word the whole
     * path fits is typed).
     */
    fun liveGuess(candidates: List<GestureDecoder.Candidate>): String? {
        val best = candidates.firstOrNull() ?: return null
        var pick: GestureDecoder.Candidate? = null
        var pickScore = -Float.MAX_VALUE
        var bestCommon = -Float.MAX_VALUE
        for (c in candidates) {
            if (c.prior < COMMON_PRIOR) continue
            if (c.score > bestCommon) bestCommon = c.score
            if (best.score - c.score > LIVE_MARGIN || c.fit < -LIVE_MIN_FIT || hasPlainTwin(c.word, candidates)) continue
            val s = c.score + LIVE_PRIOR_WEIGHT * c.prior
            if (s > pickScore) {
                pick = c
                pickScore = s
            }
        }
        if (best.prior < COMMON_PRIOR && best.fit >= -LIVE_RARE_FIT && best.score - bestCommon >= LIVE_RARE_MARGIN) return best.word
        return pick?.word
    }

    /**
     * Whether [word] is an apostrophe form ("he'll", "world's") whose plain twin, the same letters
     * without the apostrophe ("hell", "worlds"), is among [candidates]: the strip offers the plain one.
     */
    fun hasPlainTwin(word: String, candidates: List<GestureDecoder.Candidate>): Boolean {
        if (word.none { it == '\'' || it == '’' }) return false
        for (c in candidates) if (c.word != word && plainTwins(c.word, word)) return true
        return false
    }

    /** True when [plain] has no apostrophe and is [word] without its apostrophes, any case. */
    private fun plainTwins(plain: String, word: String): Boolean {
        if (plain.length != word.length - word.count { it == '\'' || it == '’' }) return false
        var j = 0
        for (ch in word) {
            if (ch == '\'' || ch == '’') continue
            if (!plain[j++].equals(ch, ignoreCase = true)) return false
        }
        return true
    }

    /**
     * Words a glided [word] is an inflection of or inflects to, in small letters, the ones Gboard offers
     * beside it ("world" -> "worlds", "works" -> "work", "working", "worked"): the plural and the
     * -ed / -ing forms of the word and of its stem. Only those the lexicon has count; English rules, but
     * a form another language lacks is simply not found.
     */
    fun inflections(word: String): List<String> {
        if (word.length < 3 || !word.all { it.isLetter() }) return emptyList()
        val w = word.lowercase(Locale.ROOT)
        val out = LinkedHashSet<String>()
        val stems = ArrayList<String>(3)
        when {
            w.endsWith("ies") && w.length > 4 -> stems.add(w.dropLast(3) + "y")
            w.endsWith("es") && w.length > 4 -> { stems.add(w.dropLast(2)); stems.add(w.dropLast(1)) }
            w.endsWith("s") && !w.endsWith("ss") -> stems.add(w.dropLast(1))
            w.endsWith("ed") && w.length > 4 -> { stems.add(w.dropLast(2)); stems.add(w.dropLast(1)) }
            w.endsWith("ing") && w.length > 5 -> { stems.add(w.dropLast(3)); stems.add(w.dropLast(3) + "e") }
        }
        for (base in listOf(w) + stems) {
            if (base != w) out.add(base)
            out.add(base + "s")
            out.add(base + "ed")
            out.add(base + "ing")
            when {
                base.endsWith("e") -> { out.add(base + "d"); out.add(base.dropLast(1) + "ing") }
                base.endsWith("y") -> { out.add(base.dropLast(1) + "ies"); out.add(base.dropLast(1) + "ied") }
                base.endsWith("s") || base.endsWith("x") || base.endsWith("ch") || base.endsWith("sh") -> out.add(base + "es")
            }
        }
        out.remove(w)
        return out.toList()
    }

    /**
     * Prior (natural log, 0 for the most common word; about -ln of its rank) from which a word is common:
     * about the 1800 most common words. Rarer ones ("wiki", "hajj", "whorl", "halo") are not offered
     * while a glide is drawn, nor beside a glided word, unless the path fits them clearly best.
     */
    const val COMMON_PRIOR = -7.5f

    /** How far (nats) below the best fit a common word may be to be the live guess. */
    const val LIVE_MARGIN = 6f

    /** Extra weight on the prior when ranking the live guess (common words lead a half-drawn path). */
    const val LIVE_PRIOR_WEIGHT = 0.5f

    /**
     * How far a rare word must beat every common one to be the live guess; the live decode looks this
     * far below its best word.
     */
    const val LIVE_RARE_MARGIN = 8f

    /**
     * How poorly (nats below a perfect fit) the path may fit a common word for it to be the live guess:
     * between two keys a half-drawn path fits no word, and the last guess stays ("hey" until "hell").
     */
    const val LIVE_MIN_FIT = 8f

    /** How well (nats below a perfect fit) the path must fit a rare word for it to be the live guess. */
    const val LIVE_RARE_FIT = 1.5f

    /**
     * The decoder's bonus for the words the suggestion engine predicts after the previous word, best
     * first: [CONTEXT_BONUS] nats for the likeliest, less for each one after it, so the n-gram's
     * ranking carries over (the engine hands over its order, not its probabilities). Null without any.
     */
    fun contextOf(predictions: List<String>): GestureDecoder.Context? =
        if (predictions.isEmpty()) null else PredictionContext(predictions)

    /** [contextOf]'s context, which keeps the [predictions] it was made from (for [GlideStrokeLog]). */
    class PredictionContext(val predictions: List<String>) : GestureDecoder.Context {
        private val bonus = HashMap<String, Float>(predictions.size * 2)

        init {
            var b = CONTEXT_BONUS
            for (w in predictions) {
                bonus.putIfAbsent(w.lowercase(Locale.ROOT), b)
                b *= CONTEXT_DECAY
            }
        }

        override fun bonus(word: String): Float = bonus[word.lowercase(Locale.ROOT)] ?: 0f
    }

    /** Log-likelihood bonus for the likeliest next word... */
    const val CONTEXT_BONUS = 2f

    /** ...and the factor for each one after it (2, 1.4, 1). */
    const val CONTEXT_DECAY = 0.7f

    private const val CLOSING = ".,!?:;)]}”’»…%&"
    private const val OPENING = "([{“«¿¡&"
    private const val FOLLOWED_BY_SPACE = ".,!?;:…"
}

/** The editor as glide typing uses it; the service adapts its InputConnection, tests a string. */
interface GlideEditor {
    /** Up to [n] characters before the cursor, or null when the editor can't tell. */
    fun textBeforeCursor(n: Int): CharSequence?

    /** Inserts [text] at the cursor, as finished text (no composing span). */
    fun commit(text: String)

    /** Deletes [n] characters before the cursor. */
    fun deleteBeforeCursor(n: Int)
}

/**
 * What the keyboard remembers about the last glide: the word (typed as finished text, as Gboard does,
 * so no composing underline stays behind), its alternatives, and the pending "phantom" space after it.
 * Like LatinIME, the space stays pending through punctuation that is usually followed by a space
 * ("hello" "," "w" gives "hello, w"). A pick from the strip replaces the word and one backspace takes
 * it, both only while it is still right before the cursor. The service asks it what to do with the
 * next input and tells it what happened.
 */
class GlideSession {
    /** The glided word right before the cursor, or null (none, or punctuation has followed it). */
    var word: String? = null
        private set

    /** Other candidates for [word], best first; the strip offers them. */
    var alternatives: List<String> = emptyList()
        private set

    /**
     * What the editor should have right before the cursor for the pending space to still apply: the
     * glided word, then that word plus the punctuation typed after it. Empty when nothing is pending.
     */
    var tail: String = ""
        private set

    /** True while a glided word, or the space pending after it, waits for the next input. */
    val active: Boolean get() = tail.isNotEmpty()

    /**
     * Where the cursor sits right after [tail], as the editor reported it, or [AWAITING] until the
     * editor reports the edit that typed it. The glided word is finished text, so no composing span
     * tells the keyboard the cursor left it: this does ([selectionChanged]).
     */
    private var cursor = AWAITING

    /** A glide typed [word] (with [alternatives], best first, it included or not). */
    fun glided(word: String, alternatives: List<String>) {
        this.word = word
        this.alternatives = alternatives
        tail = word
        cursor = AWAITING
    }

    /**
     * The editor reported the selection [start]..[end] (no composing text). The first report after
     * the glide (or after an edit of [tail]) is where the cursor now belongs; any later report
     * elsewhere, or a selection, means the cursor moved away: the session ends and this returns true
     * (the strip should drop the glide's alternatives). Without this a backspace or a strip pick could
     * act on the same word typed earlier, wherever the cursor was put next to it.
     */
    fun selectionChanged(start: Int, end: Int): Boolean {
        if (!active) return false
        if (start == end && (cursor == AWAITING || cursor == start)) {
            cursor = start
            return false
        }
        clear()
        return true
    }

    /** Types the glided [word] into [editor] as finished text and remembers it. */
    fun commit(editor: GlideEditor, word: String, alternatives: List<String>) {
        editor.commit(word)
        glided(word, alternatives)
    }

    /** An alternative from the strip replaced the glided word; it is still glided for the space rules. */
    fun replaced(word: String) {
        if (this.word == null) return
        this.word = word
        tail = word
    }

    /**
     * A strip pick of [replacement] right after the glide: swaps the glided word for it in [editor]
     * when the word is still right before the cursor. Returns false (and forgets the glide) when it
     * isn't, so the pick does nothing to text the person has moved away from.
     */
    fun pick(editor: GlideEditor, replacement: String): Boolean {
        val current = word ?: return false
        if (editor.textBeforeCursor(current.length)?.toString() != current) {
            clear()
            return false
        }
        if (replacement != current) {
            editor.deleteBeforeCursor(current.length)
            editor.commit(replacement)
        }
        replaced(replacement)
        // A replacement of another length moves the cursor; one of the same length may not be reported.
        if (replacement.length != current.length) cursor = AWAITING
        return true
    }

    /**
     * Backspace: when it is the first press right after a glide and the glided word is still right
     * before the cursor, deletes the whole word from [editor] (its leading space stays) and returns
     * true. Ends the session either way.
     */
    fun deleteWord(editor: GlideEditor, repeat: Int): Boolean {
        val current = word
        if (!deletesWholeWord(repeat) || current == null) return false
        if (editor.textBeforeCursor(current.length)?.toString() != current) return false
        editor.deleteBeforeCursor(current.length)
        return true
    }

    /**
     * [text] is about to be typed after the glided word (empty for Space or Enter). Returns true when
     * the pending space goes in first. That ends the session, as does anything else except punctuation
     * usually followed by a space: the glided word is then finished, but the space stays pending for
     * the next word and [text] joins [tail].
     */
    fun beforeTyping(text: String): Boolean {
        if (!active) return false
        if (GlideRules.takesPhantomSpace(text)) {
            clear()
            return true
        }
        if (GlideRules.keepsPhantomSpace(text)) {
            word = null
            alternatives = emptyList()
            tail += text
            cursor = AWAITING
            return false
        }
        clear()
        return false
    }

    /**
     * An emoji is about to go in after the glided word (a strip pick such as the word's own 🌎): it
     * takes the pending space, as on Gboard ("world 🌎"), and ends the session. True when the space
     * goes in first.
     */
    fun beforeEmoji(): Boolean {
        if (!active) return false
        clear()
        return true
    }

    /** Backspace: true when it should take the whole glided word (the first press right after a glide). */
    fun deletesWholeWord(repeat: Int): Boolean {
        val whole = word != null && repeat == 0
        clear()
        return whole
    }

    /** Space, Enter, cursor moves and anything else that ends the word without the phantom space. */
    fun clear() {
        word = null
        alternatives = emptyList()
        tail = ""
        cursor = AWAITING
    }

    private companion object {
        const val AWAITING = -1
    }
}
