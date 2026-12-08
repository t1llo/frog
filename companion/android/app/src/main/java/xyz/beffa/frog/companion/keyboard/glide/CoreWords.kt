package xyz.beffa.frog.companion.keyboard.glide

import java.util.Locale

/**
 * Everyday words the bundled dictionaries lack but a glide must be able to produce. The shipped
 * English list holds mostly base forms ("be", "say", "type"), so without this "is", "was", "are",
 * "said" or "typing" could never come out of a glide. Each word sits at a rough rank, most common
 * first; a word the dictionary already has keeps its better frequency ([GlideIndex] keeps the best).
 *
 * Written for Frog (no third-party data). Once the dictionary carries inflected forms this only
 * duplicates it and can go.
 */
object CoreWords {
    /**
     * [lexicon] (may be null) with the core words of [lang] added and its brand names spelled as their
     * makers do; null when there is neither.
     */
    fun withCoreWords(lang: String, lexicon: GlideLexicon?): GlideLexicon? {
        val tiers = TIERS[lang] ?: return lexicon
        val brands = BRANDS[lang].orEmpty().split(' ').filter { it.isNotEmpty() }.associateBy { it.lowercase(Locale.ROOT) }
        return object : GlideLexicon {
            override fun forEachWord(action: (word: String, frequency: Int) -> Unit) {
                lexicon?.forEachWord { w, f -> action(brands[w.lowercase(Locale.ROOT)] ?: w, f) }
                for ((rank, words) in tiers) {
                    val frequency = GlideLexicon.frequencyForRank(rank)
                    for (w in words.split(' ')) if (w.isNotEmpty()) action(w, frequency)
                }
            }

            override fun emojiFor(word: String): List<String> = lexicon?.emojiFor(word).orEmpty()

            override fun emojiFor(word: String, strict: Boolean): List<String> = lexicon?.emojiFor(word, strict).orEmpty()
        }
    }

    /** Whether [word] is, exactly so, a brand of [lang] spelled as its maker does ("iPhone"). */
    fun isBrand(word: String, lang: String): Boolean = BRAND_SETS[lang]?.contains(word) == true

    /** Every core word of [lang] (for tests). */
    fun words(lang: String): List<String> = TIERS[lang].orEmpty().flatMap { (_, words) -> words.split(' ').filter { it.isNotEmpty() } }

    /**
     * Names people glide as their makers write them, whatever case the dictionary lists first
     * ("android" is in it lower case, but Gboard glides "Android"). Only words the dictionary has in
     * some case are affected; their frequency stays the dictionary's.
     */
    private val BRANDS: Map<String, String> = mapOf(
        "en" to "Android Google Gmail iPhone iPad YouTube WhatsApp Instagram Facebook Netflix Spotify Bluetooth PayPal LinkedIn " +
            "eBay iTunes iPod PowerPoint JavaScript PlayStation",
    )
    private val BRAND_SETS: Map<String, Set<String>> = BRANDS.mapValues { (_, list) -> list.split(' ').filter { it.isNotEmpty() }.toHashSet() }

    private val TIERS: Map<String, List<Pair<Int, String>>> = mapOf(
        "en" to listOf(
            8 to "is was are",
            25 to "has had were been said",
            60 to "did does am got made going says gets",
            120 to "things years days times went gone came took knew thought told used called asked getting makes goes " +
                "saw seen gave found doing having being making taking coming looking working trying saying thinking " +
                "knows means needs likes loves works takes gives looks",
            250 to "taken comes known looked wanted wants using uses calls asks tried tries tells felt feels seems seemed " +
                "became kept meant ran sat stood wrote written words thinks talking playing waiting feeling putting sitting " +
                "running eating reading writing sleeping watching starting leaving living moving buying paying sending " +
                "helping finished started worked played loved liked needed happened changed moved lived helped turned " +
                "opened showed heard held brought bought built sent spent paid met lost won friends guys kids ones others " +
                "ways men women children minutes hours weeks months questions problems ideas parents lets puts ended " +
                "stopped believed eyes hands girls boys sounds",
            600 to "shown sold understood taught caught fell fallen broke chose chosen drove driven ate eaten drank forgot " +
                "forgotten began begun spoke spoken slept woke grew grown threw thrown drew drawn photos pictures messages " +
                "emails games students bigger smaller older younger newer longer easier happier faster earlier typing " +
                "texting texts tonight checked hoped cars houses books cats dogs nobody somebody sad gonna wanna kinda jumps",
            2500 to "gesture gestures glide glided swipe emoji emojis lol omg",
        ),
    )
}
