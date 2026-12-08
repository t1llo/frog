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

        /** Icons of the comma key's shortcut panel. */
        GEAR, ONE_HANDED,
    }

    /** Gboard's outline icon weight: 2 dp. */
    private const val STROKE = 6f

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

    // Filled arrows are drawn with a 4-unit round stroke around the fill, so corners come out soft.
    private val shiftFilled = Path().apply {
        moveTo(0f, -28f)
        lineTo(30f, 4f); lineTo(15f, 4f); lineTo(15f, 28f)
        lineTo(-15f, 28f); lineTo(-15f, 4f); lineTo(-30f, 4f)
        close()
    }

    private val capsArrow = Path().apply {
        moveTo(0f, -32f)
        lineTo(29.75f, -2f); lineTo(15f, -2f); lineTo(15f, 20f)
        lineTo(-15f, 20f); lineTo(-15f, -2f); lineTo(-29.75f, -2f)
        close()
    }
    private val capsBar = RectF(-17f, 31f, 17f, 39f)

    private val delete = Path().apply {
        moveTo(-38.5f, 0f)
        lineTo(-18f, -29f)
        lineTo(30.5f, -29f)
        quadTo(33.5f, -29f, 33.5f, -26f)
        lineTo(33.5f, 26f)
        quadTo(33.5f, 29f, 30.5f, 29f)
        lineTo(-18f, 29f)
        close()
        moveTo(-5.5f, -10f); lineTo(14.5f, 10f)
        moveTo(14.5f, -10f); lineTo(-5.5f, 10f)
    }

    private val enter = Path().apply {
        moveTo(29f, -17.5f)
        lineTo(29f, -3f)
        quadTo(29f, 0f, 26f, 0f)
        lineTo(-29.5f, 0f)
        moveTo(-12f, -17.5f); lineTo(-29.5f, 0f); lineTo(-12f, 17.5f)
    }

    private val search = Path().apply {
        addCircle(-9.75f, -10f, 20.5f, Path.Direction.CW)
        moveTo(4.75f, 4.5f); lineTo(27.25f, 27f)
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

    private val emojiMouth = Path().apply {
        moveTo(-14.5f, 5.5f)
        lineTo(14.5f, 5.5f)
        arcTo(RectF(-14.5f, -5f, 14.5f, 16f), 0f, 180f, false)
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

    /** Draws [glyph] centred on ([cx], [cy]); [unit] is view pixels per reference pixel. */
    fun draw(canvas: Canvas, glyph: Glyph, cx: Float, cy: Float, unit: Float, color: Int, paint: Paint) {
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
                paint.strokeWidth = 4f
                canvas.drawPath(shiftFilled, paint)
            }
            Glyph.SHIFT_LOCKED -> {
                paint.style = Paint.Style.FILL_AND_STROKE
                paint.strokeWidth = 4f
                canvas.drawPath(capsArrow, paint)
                paint.style = Paint.Style.FILL
                canvas.drawRoundRect(capsBar, 3.5f, 3.5f, paint)
            }
            Glyph.DELETE -> canvas.drawPath(delete, paint)
            Glyph.ENTER -> canvas.drawPath(enter, paint)
            Glyph.SEARCH -> canvas.drawPath(search, paint)
            Glyph.SEND -> {
                paint.strokeWidth = 5f
                canvas.drawPath(send, paint)
            }
            Glyph.NEXT -> canvas.drawPath(next, paint)
            Glyph.DONE -> canvas.drawPath(done, paint)
            Glyph.EMOJI -> {
                paint.strokeWidth = 6.5f
                canvas.drawCircle(0f, 0f, 26.75f, paint)
                paint.style = Paint.Style.FILL
                canvas.drawCircle(-10.5f, -8.5f, 4.5f, paint)
                canvas.drawCircle(10.5f, -8.5f, 4.5f, paint)
                canvas.drawPath(emojiMouth, paint)
            }
            Glyph.GLOBE -> {
                paint.strokeWidth = 5f
                canvas.drawPath(globe, paint)
            }
            Glyph.SPACE -> canvas.drawPath(space, paint)
            Glyph.COMMA -> {
                paint.style = Paint.Style.FILL
                canvas.drawPath(comma, paint)
            }
            Glyph.PERIOD -> {
                paint.style = Paint.Style.FILL
                canvas.drawCircle(-0.15f, 19.2f, 3.6f, paint)
            }
            Glyph.CHECK -> {
                paint.strokeWidth = 4.5f
                paint.strokeJoin = Paint.Join.MITER
                canvas.drawPath(check, paint)
            }
            Glyph.PI -> {
                paint.style = Paint.Style.FILL
                canvas.drawPath(pi, paint)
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
}
