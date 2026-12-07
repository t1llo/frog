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
    }

    /** Gboard's outline icon weight: 2 dp. */
    private const val STROKE = 6f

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
        }
        canvas.restore()
        paint.style = Paint.Style.FILL
    }
}
