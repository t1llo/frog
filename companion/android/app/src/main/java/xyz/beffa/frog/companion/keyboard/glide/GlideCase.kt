package xyz.beffa.frog.companion.keyboard.glide

/**
 * What a word's spelling says about gliding it. A dictionary of the most common 100k words is a
 * quarter names and acronyms ("Lottie", "Quinn", "WWII", "tRNA"); with a noisy trace their shapes
 * crowd out the everyday words they resemble ("little", "question"). Gboard rarely glides them, so
 * neither does Frog: rare names and acronyms cost extra, and so do words with a capital after a small
 * letter ("McDonald's", "iTunes"), which are left out altogether when rarer than [innerCapitalMax]
 * (chemistry such as "tRNA", "mRNA") or codes more than words ("pH", "kW", "PhD"). Common ones ("Monday", "London", "I'm", "TV")
 * and the brands people type ([CoreWords.isBrand]: "iPhone", "eBay", "Spotify") cost nothing extra.
 *
 * All values are in natural-log units of probability; `nats` is how much less likely a word is than
 * its language's most common word.
 */
class GlideCase(
    /** Most a capitalised word (a name) costs extra, from [nameFull] nats down. */
    private val namePenalty: Float = 2f,
    /** Capitalised words at most this many nats below the most common word cost nothing extra. */
    private val nameFree: Float = 5.5f,
    private val nameFull: Float = 7.5f,
    /** Most an all-capitals word (an acronym) costs extra, from [acronymFull] nats down. */
    private val acronymPenalty: Float = 3f,
    private val acronymFree: Float = 6f,
    private val acronymFull: Float = 7.5f,
    /**
     * Words with a capital after a small letter are glided only up to this many nats below the most
     * common word, as names ("McDonald's" 7.25, "iTunes" 7.0), and only with [INNER_CAPITAL_MIN_LOWER]
     * small letters or more; rarer ones ("tRNA" 8.25) and units ("kW", "pH") never.
     */
    private val innerCapitalMax: Float = 7.3f,
) {
    /**
     * Extra cost for gliding [word], [nats] less likely than the most common word of [language], or
     * null when a glide should never produce it.
     */
    fun demotion(word: String, nats: Float, language: String): Float? {
        if (CoreWords.isBrand(word, language)) return 0f
        var upper = 0
        var lower = 0
        var innerCapital = false
        var afterLower = false
        for (ch in word) {
            when {
                ch.isUpperCase() -> {
                    upper++
                    if (afterLower) innerCapital = true
                    afterLower = false
                }
                ch.isLowerCase() -> {
                    lower++
                    afterLower = true
                }
                else -> afterLower = false
            }
        }
        return when {
            upper == 0 -> 0f
            innerCapital -> if (nats > innerCapitalMax || lower < INNER_CAPITAL_MIN_LOWER) null else namePenalty * ramp(nats, nameFree, nameFull)
            lower == 0 -> if (upper >= 2) acronymPenalty * ramp(nats, acronymFree, acronymFull) else 0f
            language in NOUN_CAPITALISING -> 0f
            else -> namePenalty * ramp(nats, nameFree, nameFull)
        }
    }

    private fun ramp(v: Float, from: Float, to: Float): Float = ((v - from) / (to - from)).coerceIn(0f, 1f)

    companion object {
        val DEFAULT = GlideCase()

        /** Languages that capitalise every noun, where a capital says nothing about names. */
        private val NOUN_CAPITALISING = setOf("de", "lb")

        /** Fewer small letters than this, with a capital among them, make a code, not a word ("kHz"). */
        private const val INNER_CAPITAL_MIN_LOWER = 3
    }
}
