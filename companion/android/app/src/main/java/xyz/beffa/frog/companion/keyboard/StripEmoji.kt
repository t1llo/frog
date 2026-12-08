package xyz.beffa.frog.companion.keyboard

import java.util.IdentityHashMap
import java.util.Locale

/**
 * The one emoji Gboard 15 shows in the strip's centre slot for a word: "hello" -> 🤗, "world" -> 🌍,
 * "cat" -> 😺, "pizza" -> 🍕.
 *
 * The candidates are the dictionary's emoji for the word ([Lexicon.emojiFor], not strict) and the word's
 * smiley faces ([Faces]: "grinning cat" for "cat"). Of those the device can draw,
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
     * [pick] for [word] with the shipped data: [lexicon] from the dictionary, its smiley [faces] and the
     * picker order of [catalog]. Both load together ([EmojiData]), so the choice never depends on whether
     * the emoji panel or search has been opened.
     */
    fun forWord(
        word: String,
        lexicon: List<String>,
        faces: Faces?,
        catalog: EmojiCatalog?,
        drawable: (String) -> Boolean,
    ): String? {
        val order = catalog?.let(::orderOf) ?: return null
        return pick(lexicon, faces?.of(word).orEmpty(), order, drawable)
    }

    /**
     * The smiley faces named after a word: emoji CLDR gives the keyword "face" whose English name is one
     * word followed by that word ("grinning cat" 😺 for "cat", "see-no-evil monkey" 🙈 for "monkey").
     * A small table (a few dozen words) read from kw_en.txt when the catalog loads.
     */
    class Faces private constructor(private val byWord: Map<String, List<String>>) {
        /** [word]'s faces in file order (the picker's), or none. */
        fun of(word: String): List<String> = byWord[word.lowercase(Locale.ROOT)].orEmpty()

        companion object {
            val NONE = Faces(emptyMap())

            /** Reads kw_en.txt: emoji TAB name TAB keyword|keyword|... */
            fun parse(keywords: String): Faces {
                val byWord = HashMap<String, MutableList<String>>()
                for (line in keywords.lineSequence()) {
                    if (line.isEmpty() || line.isCommentLine()) continue
                    val parts = line.split('\t')
                    if (parts.size < 3 || FACE !in parts[2].split('|')) continue
                    val name = parts[1].lowercase(Locale.ROOT)
                    val space = name.indexOf(' ')
                    if (space <= 0 || name.indexOf(' ', space + 1) >= 0) continue
                    val word = name.substring(space + 1)
                    if (word.length >= 2) byWord.getOrPut(word) { ArrayList(2) }.add(parts[0])
                }
                return Faces(byWord)
            }

            private const val FACE = "face"
        }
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
