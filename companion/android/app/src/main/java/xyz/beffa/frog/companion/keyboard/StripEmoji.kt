package xyz.beffa.frog.companion.keyboard

import java.util.IdentityHashMap

/**
 * The one emoji Gboard 15 shows in the strip's centre slot for a word: "hello" -> 🤗, "world" -> 🌍,
 * "cat" -> 😺, "pizza" -> 🍕.
 *
 * The candidates are the dictionary's emoji for the word ([Lexicon.emojiFor], not strict) and the word's
 * smiley faces ([EmojiSearch.facesNamedAfter]: "grinning cat" for "cat"). Of those the device can draw,
 * the strip shows the one Google's emoji picker lists first ([EmojiCatalog]'s order), which is what
 * Gboard shows in every capture: the smileys come before the waving hand, the cat faces before the
 * animals, and the Europe-Africa globe before the others.
 *
 * Pure, so it runs on the JVM in tests; cheap enough for the main thread on each strip update.
 */
object StripEmoji {
    /**
     * The emoji to show for [word], or null: the first in picker [order] of the [lexicon] emoji and
     * [faces] that [drawable] accepts. No [order] (the catalog is still loading) shows none rather than
     * a guess. Emoji the catalog lacks are left out (the catalog only holds emoji the phone can draw).
     */
    fun pick(lexicon: List<String>, faces: List<String>, order: Order?, drawable: (String) -> Boolean): String? {
        if (order == null) return null
        var best: String? = null
        var bestAt = Int.MAX_VALUE
        for (list in arrayOf(lexicon, faces)) {
            for (i in list.indices) {
                val emoji = list[i]
                val at = order.indexOf(emoji)
                if (at in 0 until bestAt && drawable(emoji)) {
                    best = emoji
                    bestAt = at
                }
            }
        }
        return best
    }

    /**
     * [pick] for [word] with the shipped data: [lexicon] from the dictionary, its smiley faces from
     * [search] (none until the emoji search index has loaded) and the picker order of [catalog].
     */
    fun forWord(
        word: String,
        lexicon: List<String>,
        search: EmojiSearch?,
        catalog: EmojiCatalog?,
        drawable: (String) -> Boolean,
    ): String? {
        val order = catalog?.let(::orderOf) ?: return null
        return pick(lexicon, search?.facesNamedAfter(word).orEmpty(), order, drawable)
    }

    /** Google's picker order of a catalog's cells; an emoji's variants share their cell's place. */
    class Order(private val catalog: EmojiCatalog) {
        private val index = IdentityHashMap<EmojiCatalog.Cell, Int>(catalog.size * 2)

        init {
            var i = 0
            for (category in catalog.categories) for (cell in category.cells) index[cell] = i++
        }

        /** Where [emoji] (or the cell it is a variant of) sits in the picker, or -1 when it is not there. */
        fun indexOf(emoji: String): Int = catalog.cellOf(emoji)?.let { index[it] } ?: -1

        internal fun isFor(other: EmojiCatalog): Boolean = other === catalog
    }

    @Volatile private var cached: Order? = null

    /** The [Order] of [catalog], built once per catalog (a pass over its couple of thousand cells). */
    fun orderOf(catalog: EmojiCatalog): Order =
        cached?.takeIf { it.isFor(catalog) } ?: Order(catalog).also { cached = it }
}
