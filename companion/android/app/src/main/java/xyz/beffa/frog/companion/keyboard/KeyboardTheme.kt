package xyz.beffa.frog.companion.keyboard

import android.content.Context
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF

/** Frog's keyboard colors (docs/design.md tokens, light and dark) and sizes in pixels. */
class KeyboardTheme(context: Context) {
    val dark = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    private val density = context.resources.displayMetrics.density
    private val fontScale = context.resources.configuration.fontScale

    fun dp(v: Float) = v * density
    fun sp(v: Float) = v * density * fontScale

    val background = if (dark) 0xFF131518.toInt() else 0xFFECEFF4.toInt()
    val stripBackground = if (dark) 0xFF181B20.toInt() else 0xFFE5E9F0.toInt()
    val key = if (dark) 0xFF2D3138.toInt() else 0xFFFFFFFF.toInt()
    val keyShadow = if (dark) 0x80000000.toInt() else 0x26000000
    val specialKey = if (dark) 0xFF22252B.toInt() else 0xFFD7DDE7.toInt()
    val pressedKey = if (dark) 0xFF424752.toInt() else 0xFFC5CDD9.toInt()
    val card = if (dark) 0xFF242830.toInt() else 0xFFFFFFFF.toInt()
    val cardBorder = if (dark) 0x1AFFFFFF else 0x14000000
    val ink = if (dark) 0xFFF1F3F5.toInt() else 0xFF1E2025.toInt()
    val muted = if (dark) 0xFF989DA6.toInt() else 0xFF636872.toInt()
    val separator = if (dark) 0x22FFFFFF else 0x14000000
    /** Frog green, the app icon's tile: the Enter key, active states and Mac badges. */
    val accent = 0xFF5E8F5F.toInt()
    val accentSoft = if (dark) 0x335E8F5F else 0x225E8F5F
    val onAccent = 0xFFFFFFFF.toInt()
    val good = if (dark) 0xFF4CC38A.toInt() else 0xFF2B8A57.toInt()
    val warning = if (dark) 0xFFE0A84A.toInt() else 0xFFB7791F.toInt()
    val danger = if (dark) 0xFFE56B6F.toInt() else 0xFFC83E43.toInt()
    val popup = if (dark) 0xFF3A3F49.toInt() else 0xFFFFFFFF.toInt()

    val rowHeight = dp(54f)
    val stripHeight = dp(48f)
    val gapX = dp(3f)
    val gapY = dp(5f)
    val radius = dp(8.5f)
    val shadowOffset = dp(1.25f)
}

/** Keyboard glyphs drawn as strokes in a 24-unit box, so they stay sharp at every size and theme. */
object Icons {
    enum class Kind {
        SHIFT, SHIFT_ON, SHIFT_LOCKED, DELETE, ENTER, SEARCH, SEND, NEXT, DONE,
        CLIPBOARD, GEAR, BACK, EMOJI, GLOBE, PIN, PIN_FILLED, TRASH, EDIT,
    }

    private val path = Path()

    fun draw(canvas: Canvas, kind: Kind, cx: Float, cy: Float, size: Float, color: Int, paint: Paint) {
        val s = size / 24f
        canvas.save()
        canvas.translate(cx - size / 2, cy - size / 2)
        canvas.scale(s, s)
        paint.color = color
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = 1.85f
        paint.strokeCap = Paint.Cap.ROUND
        paint.strokeJoin = Paint.Join.ROUND
        path.reset()
        when (kind) {
            Kind.SHIFT, Kind.SHIFT_ON, Kind.SHIFT_LOCKED -> {
                path.moveTo(12f, 4f); path.lineTo(20f, 12.5f); path.lineTo(15.5f, 12.5f); path.lineTo(15.5f, 18f)
                path.lineTo(8.5f, 18f); path.lineTo(8.5f, 12.5f); path.lineTo(4f, 12.5f); path.close()
                if (kind != Kind.SHIFT) paint.style = Paint.Style.FILL_AND_STROKE
                canvas.drawPath(path, paint)
                if (kind == Kind.SHIFT_LOCKED) {
                    paint.style = Paint.Style.STROKE
                    canvas.drawLine(8.5f, 21f, 15.5f, 21f, paint)
                }
            }
            Kind.DELETE -> {
                path.moveTo(8f, 5.5f); path.lineTo(20.5f, 5.5f); path.lineTo(20.5f, 18.5f); path.lineTo(8f, 18.5f)
                path.lineTo(2.5f, 12f); path.close()
                canvas.drawPath(path, paint)
                canvas.drawLine(11f, 9f, 17f, 15f, paint)
                canvas.drawLine(17f, 9f, 11f, 15f, paint)
            }
            Kind.ENTER -> {
                path.moveTo(19f, 5f); path.lineTo(19f, 13f); path.lineTo(5f, 13f)
                path.moveTo(9f, 9f); path.lineTo(5f, 13f); path.lineTo(9f, 17f)
                canvas.drawPath(path, paint)
            }
            Kind.SEARCH -> {
                canvas.drawCircle(10.5f, 10.5f, 5.5f, paint)
                canvas.drawLine(14.5f, 14.5f, 19.5f, 19.5f, paint)
            }
            Kind.SEND -> {
                path.moveTo(4f, 5f); path.lineTo(20f, 12f); path.lineTo(4f, 19f); path.lineTo(6.5f, 12f); path.close()
                path.moveTo(6.5f, 12f); path.lineTo(12f, 12f)
                canvas.drawPath(path, paint)
            }
            Kind.NEXT, Kind.BACK -> {
                if (kind == Kind.BACK) canvas.scale(-1f, 1f, 12f, 12f)
                path.moveTo(5f, 12f); path.lineTo(19f, 12f)
                path.moveTo(13f, 6f); path.lineTo(19f, 12f); path.lineTo(13f, 18f)
                canvas.drawPath(path, paint)
            }
            Kind.DONE -> {
                path.moveTo(5f, 12.5f); path.lineTo(10f, 17.5f); path.lineTo(19.5f, 7f)
                canvas.drawPath(path, paint)
            }
            Kind.EMOJI -> {
                canvas.drawCircle(12f, 12f, 8.5f, paint)
                path.moveTo(8.2f, 13.8f); path.quadTo(12f, 17.6f, 15.8f, 13.8f)
                canvas.drawPath(path, paint)
                paint.style = Paint.Style.FILL
                canvas.drawCircle(9.3f, 10f, 1.1f, paint)
                canvas.drawCircle(14.7f, 10f, 1.1f, paint)
            }
            Kind.GLOBE -> {
                canvas.drawCircle(12f, 12f, 8.5f, paint)
                canvas.drawOval(RectF(8.3f, 3.5f, 15.7f, 20.5f), paint)
                canvas.drawLine(3.8f, 9.2f, 20.2f, 9.2f, paint)
                canvas.drawLine(3.8f, 14.8f, 20.2f, 14.8f, paint)
            }
            Kind.CLIPBOARD -> {
                canvas.drawRoundRect(RectF(5.5f, 5f, 18.5f, 21f), 2f, 2f, paint)
                canvas.drawRoundRect(RectF(9f, 3f, 15f, 7f), 1.2f, 1.2f, paint)
                canvas.drawLine(9f, 12f, 15f, 12f, paint)
                canvas.drawLine(9f, 16f, 13f, 16f, paint)
            }
            Kind.PIN, Kind.PIN_FILLED -> {
                canvas.rotate(45f, 12f, 12f)
                path.moveTo(9f, 4f); path.lineTo(15f, 4f); path.lineTo(14f, 10f); path.lineTo(17f, 13f)
                path.lineTo(7f, 13f); path.lineTo(10f, 10f); path.close()
                if (kind == Kind.PIN_FILLED) paint.style = Paint.Style.FILL_AND_STROKE
                canvas.drawPath(path, paint)
                paint.style = Paint.Style.STROKE
                canvas.drawLine(12f, 13f, 12f, 20.5f, paint)
            }
            Kind.TRASH -> {
                canvas.drawLine(5f, 6.5f, 19f, 6.5f, paint)
                path.moveTo(9f, 6.5f); path.lineTo(9.8f, 4f); path.lineTo(14.2f, 4f); path.lineTo(15f, 6.5f)
                canvas.drawPath(path, paint)
                path.reset()
                path.moveTo(6.8f, 6.5f); path.lineTo(7.8f, 19.5f); path.lineTo(16.2f, 19.5f); path.lineTo(17.2f, 6.5f)
                canvas.drawPath(path, paint)
                canvas.drawLine(10.2f, 10.5f, 10.5f, 16f, paint)
                canvas.drawLine(13.8f, 10.5f, 13.5f, 16f, paint)
            }
            Kind.EDIT -> {
                path.moveTo(15.5f, 4.5f); path.lineTo(19.5f, 8.5f); path.lineTo(8.5f, 19.5f)
                path.lineTo(4.5f, 19.5f); path.lineTo(4.5f, 15.5f); path.close()
                canvas.drawPath(path, paint)
            }
            Kind.GEAR -> {
                // A cog: eight square teeth around a ring, with a hole.
                paint.style = Paint.Style.FILL
                path.fillType = Path.FillType.EVEN_ODD
                val teeth = 8
                for (i in 0 until teeth * 4) {
                    val a = Math.toRadians(i * 360.0 / (teeth * 4) - 90 + 360.0 / (teeth * 8))
                    val r = if ((i / 2) % 2 == 0) 10f else 7.6f
                    val x = 12f + r * Math.cos(a).toFloat()
                    val y = 12f + r * Math.sin(a).toFloat()
                    if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
                }
                path.close()
                path.addCircle(12f, 12f, 3.2f, Path.Direction.CW)
                canvas.drawPath(path, paint)
                path.fillType = Path.FillType.WINDING
            }
        }
        canvas.restore()
        paint.style = Paint.Style.FILL
    }
}
