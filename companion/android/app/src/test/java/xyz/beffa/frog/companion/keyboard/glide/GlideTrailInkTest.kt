package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.keyboard.GlideTrail
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * The trail's ink as the round-5 recordings count it, for capture.py's rec_glide strokes: trail.py takes
 * the key area of the 1080 x 2412 capture (y 1650 to 2150), every second pixel each way, and counts the
 * pixels whose blue minus red rose by more than 25 from the frame before the glide, times 4.
 *
 * The trail is drawn here as [GlideTrail] draws it: the samples smoothed by [TrailPoints], one round-capped
 * stroke per [TrailPoints.forEachPiece] at [TrailPoints.pieceWidth] and [TrailPoints.pieceAlpha], each
 * replacing what is under it (SRC, anti-aliased by coverage), in the enter key's #B0C6FF, whose blue
 * minus red is 79. Only blue minus red of what is under it matters to the count: 0 on the light keys, 3
 * between them, 6 on and between the dark ones. The same model in Python, over the recorded frames,
 * matched Frog's own recording pixel for pixel across the ribbon (round 5).
 *
 * The strokes come as Gboard got them, one `input motionevent` every 33 ms. Frog's round-5 recording got
 * one every 45 to 60 ms (most likely as the shell waits for the keyboard to finish each event, and
 * buffered dispatch held each move for the next frame), so its words took longer, their older parts had
 * faded more at the peak, and it counted 11 to 22% less ink than Gboard; at the same pace the two match.
 */
class GlideTrailInkTest {
    private val paceMs = 33L
    private val headWidth = 39f // GlideTrail.HEAD_WIDTH_DP on the 1080 px capture (TrailPointsTest)
    private val minStep = 2.625f // GlideTrail's dp(1) and dp(3) at the capture's 420 dpi
    private val subStep = 7.875f

    private enum class Theme(val headAlpha: Float, val keys: Int, val gaps: Int) {
        LIGHT(GlideTrail.HEAD_ALPHA, keys = 0, gaps = 3),
        DARK(GlideTrail.HEAD_ALPHA_DARK, keys = 6, gaps = 6),
    }

    /** capture.py's key centres on the 1080 px capture. */
    private fun key(c: Char): IntArray {
        for ((row, y, x0) in listOf(Triple("qwertyuiop", 1726, 58), Triple("asdfghjkl", 1877, 112), Triple("zxcvbnm", 2033, 218))) {
            val i = row.indexOf(c)
            if (i >= 0) return intArrayOf(x0 + 107 * i, y)
        }
        error("no key $c")
    }

    /** capture.py's glide_path: six MOVEs per pair of letters, the coordinates truncated, then the last key. */
    private fun stroke(word: String): List<IntArray> {
        val out = ArrayList<IntArray>()
        for (k in 0 until word.length - 1) {
            val a = key(word[k])
            val b = key(word[k + 1])
            for (s in 0 until 6) out.add(intArrayOf(a[0] + (b[0] - a[0]) * s / 6, a[1] + (b[1] - a[1]) * s / 6))
        }
        out.add(key(word.last()))
        return out
    }

    private val cols = 540
    private val rows = 250
    private val top = 1650

    private inner class Glide(word: String, private val theme: Theme) {
        private val path = stroke(word)
        val up = path.size * paceMs
        private val under = IntArray(cols * rows) { i ->
            val x = (i % cols) * 2 + 0.5f
            val y = top + (i / cols) * 2 + 0.5f
            if (onKey(x, y)) theme.keys else theme.gaps
        }
        private val layer = FloatArray(cols * rows)
        private var liftBase = 0f

        private fun onKey(x: Float, y: Float): Boolean {
            if (abs(y - 1731f) <= 60f) return (x - 15f).mod(107f) <= 86f && x < 1070f
            if (abs(y - 1882f) <= 60f) return (x - 69f).mod(107f) <= 86f && x >= 69f && x < 1030f
            return false
        }

        /** Draws the trail as it is [now] ms after the down into [layer]; false when nothing is drawn. */
        fun draw(now: Long): Boolean {
            layer.fill(0f)
            val points = TrailPoints(GlideTrail.CAPACITY)
            for ((k, p) in path.withIndex()) {
                val t = k * paceMs
                if (t <= now) points.add(p[0].toFloat(), p[1].toFloat(), t, minStep, subStep)
            }
            val lifted = now >= up
            if (lifted) points.finish(subStep)
            val agedAt = if (lifted) up else now
            val sinceLift = if (lifted) now - up else -1L
            val widthFade = if (lifted) TrailPoints.liftWidth(sinceLift) else 1f
            val n = points.drawnSize
            // GlideTrail.lift: the head's opacity at the lift, what every part loses over the fade.
            liftBase = if (n == 0) 0f else TrailPoints.alphaAt(TrailPoints.heldAge(agedAt - points.pointTime(n - 1), GlideTrail.LIFETIME_MS), GlideTrail.LIFETIME_MS, theme.headAlpha)
            if (n == 0 || widthFade <= 0f || (lifted && TrailPoints.liftedAlpha(liftBase, liftBase, sinceLift) <= 0f)) return false
            if (n == 1) {
                val age = agedAt - points.pointTime(0)
                stroke(points.pointX(0), points.pointY(0), points.pointX(0), points.pointY(0), age, age, widthFade, sinceLift)
            } else {
                points.forEachPiece { x0, y0, t0, x1, y1, t1 -> stroke(x0, y0, x1, y1, agedAt - t0, agedAt - t1, widthFade, sinceLift) }
            }
            return true
        }

        private fun stroke(x0: Float, y0: Float, x1: Float, y1: Float, olderAge: Long, newerAge: Long, widthFade: Float, sinceLift: Long) {
            val w = TrailPoints.pieceWidth(olderAge, newerAge, GlideTrail.LIFETIME_MS, headWidth) * widthFade
            if (w <= 0f) return
            val a = (TrailPoints.pieceAlpha(newerAge, GlideTrail.LIFETIME_MS, theme.headAlpha, sinceLift, liftBase) * 255f).toInt().coerceIn(0, 255) / 255f
            val r = w / 2f
            val dx = x1 - x0
            val dy = y1 - y0
            val len2 = dx * dx + dy * dy
            val c0 = max(0, ((min(x0, x1) - r - 1.5f) / 2f).toInt())
            val c1 = min(cols - 1, ((max(x0, x1) + r + 1.5f) / 2f).toInt())
            val r0 = max(0, ((min(y0, y1) - r - 1.5f - top) / 2f).toInt())
            val r1 = min(rows - 1, ((max(y0, y1) + r + 1.5f - top) / 2f).toInt())
            for (row in r0..r1) {
                val py = top + row * 2 + 0.5f
                for (col in c0..c1) {
                    val px = col * 2 + 0.5f
                    val t = if (len2 > 0f) (((px - x0) * dx + (py - y0) * dy) / len2).coerceIn(0f, 1f) else 0f
                    val ex = px - (x0 + t * dx)
                    val ey = py - (y0 + t * dy)
                    val cover = (r - sqrt(ex * ex + ey * ey) + 0.5f).coerceIn(0f, 1f)
                    if (cover > 0f) {
                        val i = row * cols + col
                        layer[i] += cover * (a - layer[i])
                    }
                }
            }
        }

        /** trail.py's count for the trail as it is [now] ms after the down. */
        fun ink(now: Long): Int {
            if (!draw(now)) return 0
            var n = 0
            for (i in layer.indices) if (layer[i] * (79 - under[i]) > 25f) n++
            return n * 4
        }
    }

    @Test fun atGboardsPaceThePeakInkIsGboards() {
        // trail.py's largest count while 'world' is drawn on rec_glide (the finger reaching 'd').
        for ((theme, gboard) in listOf(Theme.LIGHT to 46_208, Theme.DARK to 48_178)) {
            val glide = Glide("world", theme)
            var peak = 0
            for (now in 0L..glide.up step 4) peak = max(peak, glide.ink(now))
            println("peak ink $theme: $peak, Gboard $gboard (${"%+.1f".format((peak / gboard.toFloat() - 1f) * 100)}%)")
            assertEquals("$theme peak ink", 1f, peak / gboard.toFloat(), 0.05f)
        }
    }

    /**
     * Gboard's ink every 100 ms after the lift, as a share of the ink in the frame before it starts to
     * fade (trail.py on rec_glide; the lift halfway between that frame and the next).
     */
    private val gboardAfterLift = mapOf(
        (Theme.LIGHT to "world") to floatArrayOf(0.619f, 0.430f, 0.268f, 0.132f, 0.018f, 0f),
        (Theme.LIGHT to "hello") to floatArrayOf(0.393f, 0.229f, 0.181f, 0.126f, 0.047f, 0.001f),
        (Theme.DARK to "world") to floatArrayOf(0.689f, 0.413f, 0.280f, 0.165f, 0.031f, 0f),
        (Theme.DARK to "hello") to floatArrayOf(0.498f, 0.230f, 0.180f, 0.130f, 0.045f, 0.003f),
    )

    @Test fun afterTheLiftTheInkFollowsGboardsAndIsGoneBy600ms() {
        for ((case, gboard) in gboardAfterLift) {
            val (theme, word) = case
            val glide = Glide(word, theme)
            val atLift = glide.ink(glide.up).toFloat()
            val shares = (1..6).map { glide.ink(glide.up + it * 100L) / atLift }
            println("after the lift $theme $word: ${shares.joinToString(" ") { "%.2f".format(it) }}  Gboard ${gboard.joinToString(" ") { "%.2f".format(it) }}")
            for (k in 0 until 6) assertEquals("$theme $word at +${(k + 1) * 100} ms", gboard[k], shares[k], 0.10f)
            // None left by 600 ms, never growing back, and nothing drawn from the fade's end.
            var last = atLift.toInt()
            for (t in 0L..600L step 10) {
                val ink = glide.ink(glide.up + t)
                assertTrue("$theme $word grows back at +$t ms", ink <= last)
                last = ink
            }
            assertEquals(0, last)
            assertTrue(glide.draw(glide.up + TrailPoints.LIFT_FADE_MS.toLong() - 10))
            assertTrue(!glide.draw(glide.up + TrailPoints.LIFT_FADE_MS.toLong()))
        }
    }
}
