package xyz.beffa.frog.companion.keyboard.glide

import java.util.Locale

/**
 * A finished glide as one line of text, for reproducing on the JVM what the keyboard decoded on a
 * device: the letter keys exactly as the view handed them to glide typing (pitches and centres, in
 * key-area pixels), the stroke's points as recorded, and the words it decoded to. GlideEngine writes
 * it to logcat (tag [TAG]) when that tag is enabled (`adb shell setprop log.tag.FrogGlideStroke DEBUG`),
 * and [parse] turns a logged line back into the keyboard and points, so a device glide becomes a test
 * fixture (GlideDeviceStrokeTest).
 *
 * `v1 kw=<key pitch> rh=<row pitch> keys=<c>:<x>:<y>,... pts=<x>:<y>,... words=<w>,...`
 */
object GlideStrokeLog {
    const val TAG = "FrogGlideStroke"

    /** One logged glide: the keyboard and the stroke, and the words decoded then (best first). */
    class Entry(val keyboard: GlideKeyboard, val xs: FloatArray, val ys: FloatArray, val words: List<String>) {
        val size: Int get() = xs.size
    }

    fun format(keyboard: GlideKeyboard, xs: FloatArray, ys: FloatArray, count: Int, words: List<String>): String = buildString {
        append("v1 kw=").append(num(keyboard.keyWidth)).append(" rh=").append(num(keyboard.rowHeight)).append(" keys=")
        for (i in 0 until keyboard.size) {
            if (i > 0) append(',')
            append(keyboard.chars[i]).append(':').append(num(keyboard.centerX[i])).append(':').append(num(keyboard.centerY[i]))
        }
        append(" pts=")
        for (i in 0 until count) {
            if (i > 0) append(',')
            append(num(xs[i])).append(':').append(num(ys[i]))
        }
        append(" words=").append(words.joinToString(",") { it.replace(',', ' ').replace(' ', '_') })
    }

    /** The glide in [line] (a logged line, anything before "v1 " ignored), or null when it isn't one. */
    fun parse(line: String): Entry? {
        val at = line.indexOf("v1 ")
        if (at < 0) return null
        val fields = HashMap<String, String>()
        for (part in line.substring(at + 3).trim().split(' ')) {
            val eq = part.indexOf('=')
            if (eq > 0) fields[part.substring(0, eq)] = part.substring(eq + 1)
        }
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
        val words = fields["words"].orEmpty().split(',').filter { it.isNotEmpty() }.map { it.replace('_', ' ') }
        return Entry(keyboard, xs, ys, words)
    }

    private fun num(v: Float): String = String.format(Locale.ROOT, "%.1f", v)
}
