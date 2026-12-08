package xyz.beffa.frog.companion.keyboard.glide

import java.util.Locale

/**
 * A finished glide as one line of text, for reproducing on the JVM what the keyboard decoded on a
 * device: everything the decode depended on (the languages whose words were indexed, the next-word
 * predictions the context bonus came from, the person's learned words, the letter keys exactly as
 * the view handed them to glide typing, and the stroke's points) and the words it decoded to.
 * Debug builds write it to logcat (tag [TAG]) when that tag is enabled (`adb shell setprop
 * log.tag.FrogGlideStroke DEBUG`; release builds never log it, it holds what the person typed), and
 * [parse] turns a logged line back into the decode's inputs, so a device glide becomes a test fixture
 * (GlideDeviceStrokeTest).
 *
 * `v1 kw=<key pitch> rh=<row pitch> langs=<l>,... ctx=<w>,... learned=<w>:<count>,... keys=<c>:<x>:<y>,... pts=<x>:<y>,... words=<w>,...`
 *
 * A logcat entry holds about 4 KB, so a long glide's line is logged in [chunks] and put back together
 * with [join]; the words come last, so a line cut short anyway is refused by [parse].
 */
object GlideStrokeLog {
    const val TAG = "FrogGlideStroke"

    /** Longest piece logged at once, well inside logcat's entry size. */
    const val CHUNK = 3000

    /** One logged glide: what it was decoded with, and the words decoded then (best first). */
    class Entry(
        val keyboard: GlideKeyboard,
        val xs: FloatArray,
        val ys: FloatArray,
        val words: List<String>,
        val languages: List<String>,
        val predictions: List<String>,
        val learned: List<Pair<String, Int>>,
    ) {
        val size: Int get() = xs.size
    }

    fun format(
        keyboard: GlideKeyboard,
        xs: FloatArray,
        ys: FloatArray,
        count: Int,
        words: List<String>,
        languages: List<String> = emptyList(),
        predictions: List<String> = emptyList(),
        learned: List<Pair<String, Int>> = emptyList(),
    ): String = buildString {
        append("v1 kw=").append(num(keyboard.keyWidth)).append(" rh=").append(num(keyboard.rowHeight))
        append(" langs=").append(languages.joinToString(",") { field(it) })
        append(" ctx=").append(predictions.joinToString(",") { field(it) })
        append(" learned=").append(learned.joinToString(",") { (w, c) -> field(w).replace(':', '_') + ":" + c })
        append(" keys=")
        for (i in 0 until keyboard.size) {
            if (i > 0) append(',')
            append(keyboard.chars[i]).append(':').append(num(keyboard.centerX[i])).append(':').append(num(keyboard.centerY[i]))
        }
        append(" pts=")
        for (i in 0 until count) {
            if (i > 0) append(',')
            append(num(xs[i])).append(':').append(num(ys[i]))
        }
        append(" words=").append(words.joinToString(",") { field(it) })
    }

    /**
     * [line] in pieces of at most [max] characters to log one by one: the line itself when it fits,
     * else `v1part <k>/<n> <piece>` for k = 1..n.
     */
    fun chunks(line: String, max: Int = CHUNK): List<String> {
        if (line.length <= max) return listOf(line)
        val n = (line.length + max - 1) / max
        return List(n) { k -> "v1part ${k + 1}/$n " + line.substring(k * max, minOf(line.length, (k + 1) * max)) }
    }

    /**
     * The line [chunks] split, from the logged lines [logged] (anything before "v1part " ignored, other
     * lines skipped), or null when a piece is missing.
     */
    fun join(logged: List<String>): String? {
        val pieces = HashMap<Int, String>()
        var total = -1
        for (l in logged) {
            val at = l.indexOf("v1part ")
            if (at < 0) continue
            val rest = l.substring(at + 7)
            val space = rest.indexOf(' ')
            val slash = rest.indexOf('/')
            if (space < 0 || slash !in 1 until space) return null
            val k = rest.substring(0, slash).toIntOrNull() ?: return null
            val n = rest.substring(slash + 1, space).toIntOrNull() ?: return null
            if (total >= 0 && n != total) return null
            total = n
            pieces[k] = rest.substring(space + 1)
        }
        if (total < 1 || (1..total).any { it !in pieces }) return null
        return (1..total).joinToString("") { pieces.getValue(it) }
    }

    /** The glide in [line] (a logged line, anything before "v1 " ignored), or null when it isn't a whole one. */
    fun parse(line: String): Entry? {
        val at = line.indexOf("v1 ")
        if (at < 0) return null
        val fields = HashMap<String, String>()
        for (part in line.substring(at + 3).trim().split(' ')) {
            val eq = part.indexOf('=')
            if (eq > 0) fields[part.substring(0, eq)] = part.substring(eq + 1)
        }
        // The words come last: a line cut short (logcat truncates long entries) has none.
        val words = fields["words"]?.let(::list) ?: return null
        val kw = fields["kw"]?.toFloatOrNull() ?: return null
        val rh = fields["rh"]?.toFloatOrNull() ?: return null
        val builder = GlideKeyboard.Builder()
        for (key in fields["keys"].orEmpty().split(',')) {
            val p = key.split(':')
            if (p.size != 3 || p[0].length != 1) return null
            builder.add(p[0][0], p[1].toFloatOrNull() ?: return null, p[2].toFloatOrNull() ?: return null)
        }
        val keyboard = builder.build(kw, rh) ?: return null
        val pts = fields["pts"].orEmpty().split(',').filter { it.isNotEmpty() }
        val xs = FloatArray(pts.size)
        val ys = FloatArray(pts.size)
        pts.forEachIndexed { i, pt ->
            val p = pt.split(':')
            if (p.size != 2) return null
            xs[i] = p[0].toFloatOrNull() ?: return null
            ys[i] = p[1].toFloatOrNull() ?: return null
        }
        val learned = ArrayList<Pair<String, Int>>()
        for (item in list(fields["learned"].orEmpty())) {
            val colon = item.lastIndexOf(':')
            if (colon <= 0) return null
            learned.add(item.substring(0, colon) to (item.substring(colon + 1).toIntOrNull() ?: return null))
        }
        return Entry(keyboard, xs, ys, words, list(fields["langs"].orEmpty()), list(fields["ctx"].orEmpty()), learned)
    }

    /** A word as one comma- and space-free field (a space becomes '_', a comma ' '). */
    private fun field(word: String): String = word.replace(',', ' ').replace(' ', '_')

    private fun list(value: String): List<String> = value.split(',').filter { it.isNotEmpty() }.map { it.replace('_', ' ') }

    private fun num(v: Float): String = String.format(Locale.ROOT, "%.1f", v)
}
