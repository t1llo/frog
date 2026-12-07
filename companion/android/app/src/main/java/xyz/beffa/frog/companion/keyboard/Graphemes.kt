package xyz.beffa.frog.companion.keyboard

/**
 * How much text one backspace removes: a whole emoji, however many code points it is built from
 * (👍🏽, ❤️, 🇨🇭, 1️⃣, 👨‍👩‍👧‍👦, 🏳️‍🌈, 🏴󠁧󠁢󠁳󠁣󠁴󠁿), CR+LF as one, and one code point for everything else.
 *
 * This follows what Android's own text fields do on KEYCODE_DEL (and what Gboard does): emoji
 * sequences are deleted as one unit, while letters with combining marks and Indic syllables lose
 * one code point at a time, so a mistyped accent or vowel sign can be fixed without retyping the
 * letter.
 */
object Graphemes {
    private const val ZWJ = 0x200D
    private const val KEYCAP = 0x20E3
    private const val CANCEL_TAG = 0xE007F

    /** UTF-16 length of the unit that ends [text], or 0 when [text] is empty. */
    fun lastLength(text: CharSequence): Int {
        val end = text.length
        if (end == 0) return 0
        // A read cut in the middle of a surrogate pair: drop the dangling low half from the start.
        val start = if (Character.isLowSurrogate(text[0])) 1 else 0
        if (end <= start) return end

        val last = cpBefore(text, end)
        if (last == '\n'.code) {
            return if (end - 2 >= start && text[end - 2] == '\r') 2 else 1
        }
        if (isRegionalIndicator(last)) {
            // Flags pair regional indicators from the start of the run, so an odd run ends in a lone one.
            var count = 0
            var i = end
            while (i > start) {
                val cp = cpBefore(text, i)
                if (!isRegionalIndicator(cp)) break
                count++
                i -= Character.charCount(cp)
            }
            return if (count % 2 == 0) 4 else 2
        }
        if (isTag(last)) {
            // Subdivision flag: black flag + tag letters + cancel tag.
            var i = end
            while (i > start) {
                val cp = cpBefore(text, i)
                if (!isTag(cp)) break
                i -= Character.charCount(cp)
            }
            if (i > start) {
                val base = cpBefore(text, i)
                if (isPictographic(base)) i -= Character.charCount(base)
            }
            return end - i
        }

        // One emoji: trailing modifiers, its base, and any ZWJ-joined emoji before it.
        var i = end
        while (true) {
            var sawExtend = false
            var keycap = false
            while (i > start) {
                val cp = cpBefore(text, i)
                if (!isEmojiExtend(cp)) break
                if (cp == KEYCAP) keycap = true
                sawExtend = true
                i -= Character.charCount(cp)
            }
            if (i == start) return end - i
            val base = cpBefore(text, i)
            val baseJoins = isPictographic(base) || (keycap && isKeycapBase(base))
            if (sawExtend && !baseJoins) {
                // Modifiers after plain text (a stray selector or tone): delete the modifiers alone.
                return end - i
            }
            i -= Character.charCount(base)
            if (!isPictographic(base) || i - 1 < start || text[i - 1].code != ZWJ) return end - i
            // ZWJ: join with the emoji before it, if there is one.
            var j = i - 1
            while (j > start) {
                val cp = cpBefore(text, j)
                if (!isEmojiExtend(cp) || cp == KEYCAP) break
                j -= Character.charCount(cp)
            }
            if (j == start || !isPictographic(cpBefore(text, j))) return end - i
            i -= 1 // the ZWJ; the loop continues with the emoji before it
        }
    }

    private fun cpBefore(text: CharSequence, index: Int): Int = Character.codePointBefore(text, index)

    private fun isRegionalIndicator(cp: Int) = cp in 0x1F1E6..0x1F1FF

    private fun isTag(cp: Int) = cp in 0xE0020..CANCEL_TAG

    private fun isKeycapBase(cp: Int) = cp in '0'.code..'9'.code || cp == '#'.code || cp == '*'.code

    /** Code points that attach to the emoji before them: selectors, skin tones, keycap, ZWJ at the end. */
    private fun isEmojiExtend(cp: Int) =
        cp in 0xFE00..0xFE0F || cp in 0x1F3FB..0x1F3FF || cp == KEYCAP || cp == ZWJ || cp in 0xE0100..0xE01EF

    /** Unicode Extended_Pictographic, compacted to ranges (a superset is harmless here). */
    fun isPictographic(cp: Int): Boolean = when {
        cp < 0xA9 -> false
        cp == 0xA9 || cp == 0xAE -> true
        cp < 0x203C -> false
        cp < 0x3300 -> cp == 0x203C || cp == 0x2049 || cp == 0x2122 || cp == 0x2139 ||
            cp in 0x2194..0x2199 || cp in 0x21A9..0x21AA || cp in 0x231A..0x231B || cp == 0x2328 ||
            cp == 0x2388 || cp == 0x23CF || cp in 0x23E9..0x23F3 || cp in 0x23F8..0x23FA || cp == 0x24C2 ||
            cp in 0x25AA..0x25AB || cp == 0x25B6 || cp == 0x25C0 || cp in 0x25FB..0x25FE ||
            cp in 0x2600..0x27BF || cp in 0x2934..0x2935 || cp in 0x2B05..0x2B07 || cp in 0x2B1B..0x2B1C ||
            cp == 0x2B50 || cp == 0x2B55 || cp == 0x3030 || cp == 0x303D || cp == 0x3297 || cp == 0x3299
        cp < 0x1F000 -> false
        cp in 0x1F1E6..0x1F1FF || cp in 0x1F3FB..0x1F3FF -> false
        cp <= 0x1FAFF -> true
        else -> cp in 0x1FC00..0x1FFFD
    }
}
