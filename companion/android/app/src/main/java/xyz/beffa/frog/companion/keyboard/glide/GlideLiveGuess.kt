package xyz.beffa.frog.companion.keyboard.glide

/**
 * The live word of one glide, update by update: [GlideRules.liveGuess] for each update's candidates,
 * except that a word which stays the decoder's best from one update to the next, fitting as well, is
 * shown whatever its frequency ([GlideRules.steadyShows]). So a rare word ("glide", "penguin", a word
 * the person typed, one of a second language) is the live word once the path keeps meaning it, as it
 * does on the way into its last key, and the strip ends on the word the lift types, as Gboard's does;
 * a rare word half the path happens to fit for a moment ("wiki" through w-o-r-l-d) does not show.
 * Until a glide has a live word, any common word near its start will do
 * ([GlideRules.LIVE_FIRST_MIN_FIT]), so one is up at once, as on Gboard.
 *
 * One per keyboard, main thread: [reset] when a glide starts, [next] for each live decode, in order.
 */
class GlideLiveGuess {
    private var lastBest: String? = null
    private var lastFit = 0f
    private var shown = false

    /** A new glide: nothing is known about its path yet. */
    fun reset() {
        lastBest = null
        shown = false
    }

    /** The word to show for the update whose decode gave [candidates] (best first), or null to keep what is shown. */
    fun next(candidates: List<GestureDecoder.Candidate>): String? {
        val best = candidates.firstOrNull()
        if (best == null) {
            lastBest = null
            return null
        }
        val steady = best.word == lastBest && best.fit >= lastFit - GlideRules.LIVE_STEADY_DROP && GlideRules.steadyShows(candidates)
        lastBest = best.word
        lastFit = best.fit
        val guess = if (steady) {
            GlideRules.plainTwin(best.word, candidates) ?: best.word
        } else {
            GlideRules.liveGuess(candidates, if (shown) GlideRules.LIVE_MIN_FIT else GlideRules.LIVE_FIRST_MIN_FIT)
        }
        if (guess != null) shown = true
        return guess
    }
}
