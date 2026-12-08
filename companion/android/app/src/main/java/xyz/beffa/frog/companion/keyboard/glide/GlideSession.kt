package xyz.beffa.frog.companion.keyboard.glide

import xyz.beffa.frog.companion.keyboard.EmojiCatalog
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
     * The strip once a glided [word] is typed, as Gboard shows it, nothing bold: with emoji for the word,
     * its two best [alternatives] then up to two emoji ("would | works | 🌎 🌍"); without, the word
     * centred between them ("help | hello | hey"). [emoji] must already be ones the phone can draw.
     *
     * A word slot is never left blank beside a filled one. The decoder finds two alternatives whenever
     * its lexicon has any ([GestureDecoder.decodeWithAlternatives]); with only one, the word takes the
     * second word slot beside its emoji ("would | world | 🌎 🌍"); with too few to fill the strip, the
     * word shows alone and centred, the strip's shape while the glide was drawn ([liveSlots]).
     */
    fun afterGlideSlots(word: String, alternatives: List<String>, emoji: List<String>): TextRules.StripSlots {
        val others = alternatives.filter { offers(it, word) }.distinct()
        val shown = emoji.take(MAX_EMOJI)
        return when {
            shown.isNotEmpty() && others.size >= 2 -> TextRules.StripSlots(listOf(others[0], others[1], ""), autoIndex = -1, emoji = shown)
            shown.isNotEmpty() && others.size == 1 -> TextRules.StripSlots(listOf(others[0], word, ""), autoIndex = -1, emoji = shown)
            others.size >= 2 -> TextRules.StripSlots(listOf(others[0], word, others[1]), autoIndex = -1)
            else -> TextRules.StripSlots(listOf("", word, ""), autoIndex = -1)
        }
    }

    /**
     * The emoji the strip offers after a glide, from [emoji] (the word's, best first): only those that
     * depict something, things, animals, food, places, activities, symbols and flags, not the faces,
     * hands and hearts ([EmojiCatalog.Group.SMILEYS], which holds them all) that react to a word. So
     * "world" gets its globes and "hello" (👋 🤗) keeps the word slot, as on Gboard after a glide
     * ("help | hello | hey" but "would | works | 🌎 🌍"). Nothing while [catalog] is still loading.
     */
    fun afterGlideEmoji(emoji: List<String>, catalog: EmojiCatalog?): List<String> {
        if (emoji.isEmpty() || catalog == null) return emptyList()
        return emoji.filter { e -> groupOf(catalog, e).let { it != null && it != EmojiCatalog.Group.SMILEYS } }
    }

    /**
     * The emoji the strip offers after gliding a word whose dictionary gives [strict] (the emoji the word
     * itself names, `emojiFor(word, strict = true)`) and [shown] (those typing it shows): the strict ones
     * typing would show too, then [afterGlideEmoji]. The strict list is cut after the faces are dropped,
     * so on its own it can reach a weak tie ("sad" -> 💧) that typing never offers.
     */
    fun afterGlideEmoji(strict: List<String>, shown: List<String>, catalog: EmojiCatalog?): List<String> =
        afterGlideEmoji(strict.filter { it in shown }, catalog)

    /** The panel group of [emoji] (a scan of a couple of thousand cells, for a couple of emoji per glide). */
    private fun groupOf(catalog: EmojiCatalog, emoji: String): EmojiCatalog.Group? {
        val cell = catalog.cellOf(emoji) ?: return null
        for (category in catalog.categories) for (c in category.cells) if (c === cell) return category.group
        return null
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
     * The live word to show for a glide in progress, from the decoder's [candidates] (best first), or
     * null to keep what is shown. Half a word often fits a rare name best ("Weldon" halfway through
     * w-o-r-l-d, "Wii" or "WWII" for w-i): a word with capitals and a prior below [RARE_NAME_PRIOR]
     * is shown only when it beats the best other candidate by [LIVE_NAME_MARGIN], as a mid-stroke
     * guess should be the common word the stroke is heading for. With nothing else to show, null.
     * The finished glide decides on its own (a name the whole path fits is typed).
     */
    fun liveGuess(candidates: List<GestureDecoder.Candidate>): String? {
        val best = candidates.firstOrNull() ?: return null
        if (!isRareName(best)) return best.word
        val common = candidates.firstOrNull { !isRareName(it) } ?: return null
        return if (best.score - common.score >= LIVE_NAME_MARGIN) best.word else common.word
    }

    private fun isRareName(c: GestureDecoder.Candidate): Boolean = c.prior < RARE_NAME_PRIOR && c.word.any { it.isUpperCase() }

    /** Prior (natural log, 0 for the most common word) below which a capitalised word is a rare name: about rank 3000. */
    const val RARE_NAME_PRIOR = -8f

    /**
     * How far (in nats, about 400 times likelier) a rare name must beat the best common word to be the
     * live guess. Half a trace fits poorly, so names it happens to fit come out a few nats ahead
     * ("Wei" by 5 over "wiki" for w-i) while the common word the stroke heads for is still behind.
     */
    const val LIVE_NAME_MARGIN = 6f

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

    private const val MAX_EMOJI = 2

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
