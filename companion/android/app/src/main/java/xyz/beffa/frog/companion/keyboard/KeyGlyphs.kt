package xyz.beffa.frog.companion.keyboard

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF

/**
 * Function-key glyphs drawn as Frog's own vector paths, sized and shaped after Gboard's keys.
 *
 * Coordinates are reference pixels of Gboard at 360 dp (1080 px wide, 480 dpi: 3 units = 1 dp) with
 * (0, 0) at the glyph's optical centre, so measurements from screenshots go in unchanged. [draw]
 * scales them by `unit` (view pixels per reference pixel). Paths are built once; drawing allocates
 * nothing.
 */
object KeyGlyphs {
    enum class Glyph {
        SHIFT, SHIFT_ON, SHIFT_LOCKED, DELETE, ENTER, SEARCH, SEND, NEXT, DONE, EMOJI, GLOBE, SPACE,

        /** The bottom row's comma and period, drawn small and low as Gboard's (relative to the key centre). */
        COMMA, PERIOD,

        /** The second symbols page's ✓: a thin check like Gboard's, not the heavy fallback-font mark. */
        CHECK,

        /** The second symbols page's π, which the key font lacks (the fallback face's is narrower than Gboard's). */
        PI,

        /** The second symbols page's ∆, which the key font lacks (the fallback face's is 8 px wider than Gboard's). */
        DELTA,

        /** Icons of the comma key's shortcut panel. */
        GEAR, ONE_HANDED,
    }

    /** Gboard's outline icon weight: 2 dp. */
    private const val STROKE = 6f

    /**
     * Adds a closed polygon through [points] (x, y pairs) whose corners are rounded: each corner is
     * cut [radii] units back along both of its edges and joined by a quadratic through the corner.
     */
    private fun Path.roundedPolygon(points: FloatArray, radii: FloatArray) {
        val n = points.size / 2
        for (i in 0 until n) {
            val cx = points[2 * i]
            val cy = points[2 * i + 1]
            val p = (i + n - 1) % n
            val q = (i + 1) % n
            val r = radii[i]
            val (ax, ay) = towards(cx, cy, points[2 * p], points[2 * p + 1], r)
            val (bx, by) = towards(cx, cy, points[2 * q], points[2 * q + 1], r)
            if (i == 0) moveTo(ax, ay) else lineTo(ax, ay)
            quadTo(cx, cy, bx, by)
        }
        close()
    }

    /** The point [d] units from ([x], [y]) towards ([tx], [ty]). */
    private fun towards(x: Float, y: Float, tx: Float, ty: Float, d: Float): Pair<Float, Float> {
        val len = kotlin.math.hypot(tx - x, ty - y)
        return (x + (tx - x) / len * d) to (y + (ty - y) / len * d)
    }

    /** A slanted, slightly tapering stroke: Gboard's comma, 14 px tall, its top 15.4 px below the key centre. */
    private val comma = Path().apply {
        moveTo(-1.05f, 15.4f)
        lineTo(4.35f, 15.4f)
        lineTo(-0.85f, 28.8f)
        lineTo(-5.15f, 28.8f)
        close()
    }

    /** Fitted to Gboard's ✓ coverage (64 x 51 px ink, 1.5 dp stroke). */
    private val check = Path().apply {
        moveTo(-27f, 2.9f)
        lineTo(-9.9f, 21f)
        lineTo(30.25f, -22.5f)
    }

    /** A bar over a straight left leg and a right leg whose foot flares right: Gboard's π is 44 x 38 px of ink. */
    private val pi = Path().apply {
        addRect(-21.1f, -16.7f, 22.3f, -11.5f, Path.Direction.CW)
        addRect(-13.6f, -11.6f, -8.1f, 19.5f, Path.Direction.CW)
        moveTo(7.85f, -11.6f)
        lineTo(13.35f, -11.6f)
        lineTo(13.35f, 11.6f)
        quadTo(13.65f, 14.6f, 20.25f, 14.6f)
        lineTo(20.25f, 19.5f)
        lineTo(13.15f, 19.5f)
        quadTo(7.85f, 18.5f, 7.85f, 12.6f)
        close()
    }

    /**
     * A triangle outline with a flat, slightly rounded top and rounded feet (filled, even-odd): Gboard's
     * ∆ is 39 x 50 px of ink with 5.7 px sides and a 5.3 px base.
     */
    private val delta = Path().apply {
        roundedPolygon(floatArrayOf(-3.25f, -25.05f, 3.25f, -25.05f, 20.3f, 24.3f, -20.3f, 24.3f), floatArrayOf(1f, 1f, 2f, 2f))
        moveTo(0f, -17f)
        lineTo(12.44f, 19f)
        lineTo(-12.44f, 19f)
        close()
        fillType = Path.FillType.EVEN_ODD
    }

    /** An eight-tooth cog with a round hole (filled, even-odd). */
    private val gear = Path().apply {
        val teeth = 8
        val outer = 26f
        val inner = 19.5f
        for (k in 0 until teeth) {
            val a = Math.toRadians(k * 360.0 / teeth)
            val points = doubleArrayOf(-14.0, -8.0, 8.0, 14.0)
            for (j in points.indices) {
                val r = if (j == 0 || j == 3) inner else outer
                val t = a + Math.toRadians(points[j])
                val x = (r * kotlin.math.sin(t)).toFloat()
                val y = (-r * kotlin.math.cos(t)).toFloat()
                if (k == 0 && j == 0) moveTo(x, y) else lineTo(x, y)
            }
        }
        close()
        addCircle(0f, 0f, 8f, Path.Direction.CCW)
        fillType = Path.FillType.EVEN_ODD
    }

    /** A phone outline with its keyboard pushed to the right edge. */
    private val phone = RectF(-22f, -28f, 22f, 28f)
    private val sideKeyboard = RectF(-4f, 4f, 16f, 20f)

    private val shiftOutline = Path().apply {
        moveTo(0f, -30f)
        lineTo(31f, 3.5f); lineTo(16.5f, 3.5f); lineTo(16.5f, 29f)
        lineTo(-16.5f, 29f); lineTo(-16.5f, 3.5f); lineTo(-31f, 3.5f)
        close()
    }

    // Filled arrows are drawn with a round stroke around the fill, so corners come out soft. Shift on:
    // 64 x 58 px of ink (4.2 unit stroke).
    private val shiftFilled = Path().apply {
        moveTo(0f, -26.93f)
        lineTo(30.26f, 2.72f); lineTo(14.84f, 2.72f); lineTo(14.84f, 27.2f)
        lineTo(-14.84f, 27.2f); lineTo(-14.84f, 2.72f); lineTo(-30.26f, 2.72f)
        close()
    }

    private val capsArrow = Path().apply {
        moveTo(0f, -32f)
        lineTo(29.75f, -2f); lineTo(15f, -2f); lineTo(15f, 20f)
        lineTo(-15f, 20f); lineTo(-15f, -2f); lineTo(-29.75f, -2f)
        close()
    }
    private val capsBar = RectF(-17f, 31f, 17f, 39f)

    /**
     * Gboard's backspace: a rounded chevron point (its tip reaches further left than the body does to
     * the right) and a cross, 76 x 62 px of ink with a 6.65 unit stroke.
     */
    private val delete = Path().apply {
        roundedPolygon(
            floatArrayOf(-38.59f, 0f, -17.56f, -27.88f, 32.49f, -27.88f, 32.49f, 27.88f, -17.56f, 27.88f),
            floatArrayOf(3.41f, 2.57f, 4.99f, 4.99f, 2.57f),
        )
        moveTo(-6.34f, -10.55f); lineTo(14.84f, 10.55f)
        moveTo(14.84f, -10.55f); lineTo(-6.34f, 10.55f)
    }

    private val enter = Path().apply {
        moveTo(29f, -17.5f)
        lineTo(29f, -3f)
        quadTo(29f, 0f, 26f, 0f)
        lineTo(-29.5f, 0f)
        moveTo(-12f, -17.5f); lineTo(-29.5f, 0f); lineTo(-12f, 17.5f)
    }

    /** 65 x 65 px of ink with a 6.35 unit stroke. */
    private val search = Path().apply {
        addCircle(-9.96f, -10.01f, 20.52f, Path.Direction.CW)
        moveTo(4.32f, 4.31f); lineTo(28.15f, 27.97f)
    }

    private val send = Path().apply {
        moveTo(-25f, -22.5f); lineTo(27.5f, 0f); lineTo(-25f, 22.5f); lineTo(-25f, 5f); lineTo(10f, 0f); lineTo(-25f, -5f)
        close()
    }

    private val next = Path().apply {
        moveTo(-24f, 0f); lineTo(24f, 0f)
        moveTo(5f, -19f); lineTo(24f, 0f); lineTo(5f, 19f)
    }

    private val done = Path().apply {
        moveTo(-26.5f, 0f); lineTo(-9.5f, 17.5f); lineTo(25.5f, -18.5f)
    }

    /** The smile: the lower half of an ellipse, 28 px wide and 10.3 px deep. */
    private val emojiMouth = Path().apply {
        moveTo(-13.93f, 6.05f)
        lineTo(13.93f, 6.05f)
        arcTo(RectF(-13.93f, 6.05f - 10.31f, 13.93f, 6.05f + 10.31f), 0f, 180f, false)
        close()
    }

    private val globe = Path().apply {
        addCircle(0f, 0f, 26.5f, Path.Direction.CW)
        addOval(RectF(-11.5f, -26.5f, 11.5f, 26.5f), Path.Direction.CW)
        moveTo(-25f, -9f); lineTo(25f, -9f)
        moveTo(-25f, 9f); lineTo(25f, 9f)
    }

    private val space = Path().apply {
        moveTo(-21f, -6.5f); lineTo(-21f, 5.5f); lineTo(21f, 5.5f); lineTo(21f, -6.5f)
    }

    /**
     * Draws [glyph] centred on ([cx], [cy]); [unit] is view pixels per reference pixel. [heavier]
     * (reference pixels) outlines the shapes that stand in for font glyphs (comma, check, pi, delta)
     * that much wider, see [KeyLabels.textGlyphWeight].
     */
    fun draw(canvas: Canvas, glyph: Glyph, cx: Float, cy: Float, unit: Float, color: Int, paint: Paint, heavier: Float = 0f) {
        canvas.save()
        canvas.translate(cx, cy)
        canvas.scale(unit, unit)
        paint.color = color
        paint.strokeCap = Paint.Cap.ROUND
        paint.strokeJoin = Paint.Join.ROUND
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = STROKE
        when (glyph) {
            Glyph.SHIFT -> canvas.drawPath(shiftOutline, paint)
            Glyph.SHIFT_ON -> {
                paint.style = Paint.Style.FILL_AND_STROKE
                paint.strokeWidth = 4.18f
                canvas.drawPath(shiftFilled, paint)
            }
            Glyph.SHIFT_LOCKED -> {
                paint.style = Paint.Style.FILL_AND_STROKE
                paint.strokeWidth = 4f
                canvas.drawPath(capsArrow, paint)
                paint.style = Paint.Style.FILL
                canvas.drawRoundRect(capsBar, 3.5f, 3.5f, paint)
            }
            Glyph.DELETE -> {
                paint.strokeWidth = 6.65f
                canvas.drawPath(delete, paint)
            }
            Glyph.ENTER -> canvas.drawPath(enter, paint)
            Glyph.SEARCH -> {
                paint.strokeWidth = 6.35f
                canvas.drawPath(search, paint)
            }
            Glyph.SEND -> {
                paint.strokeWidth = 5f
                canvas.drawPath(send, paint)
            }
            Glyph.NEXT -> canvas.drawPath(next, paint)
            Glyph.DONE -> canvas.drawPath(done, paint)
            Glyph.EMOJI -> {
                // Gboard's: 60 x 60 px of ink, a 6 unit ring, 9 px eyes.
                paint.strokeWidth = 5.98f
                canvas.drawCircle(0f, 0f, 26.96f, paint)
                paint.style = Paint.Style.FILL
                canvas.drawCircle(-10.51f, -7.53f, 4.5f, paint)
                canvas.drawCircle(10.51f, -7.53f, 4.5f, paint)
                canvas.drawPath(emojiMouth, paint)
            }
            Glyph.GLOBE -> {
                paint.strokeWidth = 5f
                canvas.drawPath(globe, paint)
            }
            Glyph.SPACE -> canvas.drawPath(space, paint)
            Glyph.COMMA -> {
                drawFilled(canvas, comma, paint, heavier)
            }
            Glyph.PERIOD -> {
                paint.style = Paint.Style.FILL
                canvas.drawCircle(-0.15f, 19.2f, 3.6f, paint)
            }
            Glyph.CHECK -> {
                paint.strokeWidth = 4.5f + heavier
                paint.strokeJoin = Paint.Join.MITER
                canvas.drawPath(check, paint)
            }
            Glyph.PI -> {
                drawFilled(canvas, pi, paint, heavier)
            }
            Glyph.DELTA -> {
                drawFilled(canvas, delta, paint, heavier)
            }
            Glyph.GEAR -> {
                paint.style = Paint.Style.FILL_AND_STROKE
                paint.strokeWidth = 2f
                canvas.drawPath(gear, paint)
            }
            Glyph.ONE_HANDED -> {
                paint.strokeWidth = 5f
                canvas.drawRoundRect(phone, 7f, 7f, paint)
                paint.style = Paint.Style.FILL
                canvas.drawRoundRect(sideKeyboard, 3f, 3f, paint)
            }
        }
        canvas.restore()
        paint.style = Paint.Style.FILL
    }

    /**
     * Fills [path], then outlines it [heavier] reference pixels wide when it is drawn heavier (a
     * separate stroke: FILL_AND_STROKE fills an even-odd path's hole).
     */
    private fun drawFilled(canvas: Canvas, path: Path, paint: Paint, heavier: Float) {
        paint.style = Paint.Style.FILL
        canvas.drawPath(path, paint)
        if (heavier > 0f) {
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = heavier
            canvas.drawPath(path, paint)
        }
    }
}
