package xyz.beffa.frog.companion.keyboard.glide

import kotlin.math.ln
import kotlin.math.roundToInt

/**
 * The words glide typing can produce. The decoder only needs each word once with how common it is, so
 * any dictionary format plugs in through this one method.
 *
 * [forEachWord] reports a word in its natural spelling ("the", "Haus", "don't") with a frequency on
 * LatinIME's `f=` scale: 0..255, logarithmic, 255 for the most common words. [GlideLexicon.Companion.FREQ_PER_NAT]
 * steps of frequency make a word about e times more common.
 */
fun interface GlideLexicon {
    fun forEachWord(action: (word: String, frequency: Int) -> Unit)

    /** Emoji for [word] ("pizza" -> 🍕), best first; none unless the dictionary has some. Any thread. */
    fun emojiFor(word: String): List<String> = emptyList()

    /**
     * [emojiFor], when [strict] only the emoji the word's CLDR name and keyword data give it, not a
     * dictionary's own chat additions. A lexicon that can't tell gives [emojiFor]. (CLDR alone still
     * gives "hello" 👋 🫂: the strip after a glide also keeps only emoji that depict something,
     * [GlideRules.afterGlideEmoji].)
     */
    fun emojiFor(word: String, strict: Boolean): List<String> = emojiFor(word)

    companion object {
        /** Frequency steps per natural-log unit of word probability (255 spans ranks 1 to ~200k). */
        const val FREQ_PER_NAT = 21f

        /** Zipf estimate of the frequency of the word at 0-based [rank] in a list sorted most common first. */
        fun frequencyForRank(rank: Int): Int = (255f - FREQ_PER_NAT * ln(rank + 1f)).roundToInt().coerceIn(0, 255)
    }
}

/**
 * A plain word list sorted most common first: the frequency comes from the rank. (The app's own
 * dictionary plugs in through [xyz.beffa.frog.companion.keyboard.Lexicon.glideLexicon].)
 */
class RankedWordList(private val words: List<String>) : GlideLexicon {
    override fun forEachWord(action: (word: String, frequency: Int) -> Unit) {
        var rank = 0
        for (raw in words) {
            val w = raw.trim()
            if (w.isEmpty()) continue
            action(w, GlideLexicon.frequencyForRank(rank))
            rank++
        }
    }
}

/** Words the person typed themselves, so they glide too; [counts] maps word to times typed. */
class LearnedLexicon(private val counts: List<Pair<String, Int>>, private val minCount: Int = 2) : GlideLexicon {
    override fun forEachWord(action: (word: String, frequency: Int) -> Unit) {
        for ((word, count) in counts) {
            if (count < minCount) continue
            // Typed twice ranks like a word around #3000; every doubling moves it up the list.
            val rank = (6_000f / count).toInt().coerceAtLeast(40)
            action(word, GlideLexicon.frequencyForRank(rank))
        }
    }
}
