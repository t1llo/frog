package xyz.beffa.frog.companion.keyboard

import android.content.Context
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.Build
import androidx.core.content.ContextCompat
import androidx.core.graphics.ColorUtils

enum class KeyboardThemeStyle(val id: String, val label: String) {
    DYNAMIC("dynamic", "Dynamic"),
    FROG("frog", "Frog"),
    CLEAN("clean", "Clean"),
    AMOLED("amoled", "AMOLED"),
    SAGE("sage", "Sage");

    companion object {
        fun byId(id: String?): KeyboardThemeStyle = entries.firstOrNull { it.id == id } ?: DYNAMIC
    }
}

enum class KeyboardHeight(val id: String, val label: String, val rowDp: Float) {
    COMPACT("compact", "Compact", 47f),
    NORMAL("normal", "Normal", 54f),
    TALL("tall", "Tall", 61f);

    companion object {
        fun byId(id: String?): KeyboardHeight = entries.firstOrNull { it.id == id } ?: NORMAL
    }
}

enum class KeyboardLift(val id: String, val label: String, val extraBottomDp: Float) {
    LOW("low", "Low", 0f),
    NORMAL("normal", "Normal", 8f),
    RAISED("raised", "Raised", 22f);

    companion object {
        fun byId(id: String?): KeyboardLift = entries.firstOrNull { it.id == id } ?: NORMAL
    }
}

/** Frog's keyboard colors (Material You Dynamic + curated Frog themes, light and dark) and sizes in pixels. */
class KeyboardTheme(
    context: Context,
    val style: KeyboardThemeStyle = KeyboardThemeStyle.DYNAMIC,
    val heightPreset: KeyboardHeight = KeyboardHeight.NORMAL,
    val bottomLift: KeyboardLift = KeyboardLift.NORMAL,
) {
    val dark = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    private val density = context.resources.displayMetrics.density
    private val fontScale = context.resources.configuration.fontScale

    fun dp(v: Float) = v * density
    fun sp(v: Float) = v * density * fontScale

    private data class Palette(
        val background: Int,
        val stripBackground: Int,
        val key: Int,
        val keyShadow: Int,
        val specialKey: Int,
        val pressedKey: Int,
        val card: Int,
        val cardBorder: Int,
        val ink: Int,
        val muted: Int,
        val separator: Int,
        val accent: Int,
        val accentSoft: Int,
        val onAccent: Int,
        val popup: Int,
    )

    private val palette: Palette = buildPalette(context, style, dark)

    val background = palette.background
    val stripBackground = palette.stripBackground
    val key = palette.key
    val keyShadow = palette.keyShadow
    val specialKey = palette.specialKey
    val pressedKey = palette.pressedKey
    val card = palette.card
    val cardBorder = palette.cardBorder
    val ink = palette.ink
    val muted = palette.muted
    val separator = palette.separator
    val accent = palette.accent
    val accentSoft = palette.accentSoft
    val onAccent = palette.onAccent
    val popup = palette.popup

    val good = if (dark) 0xFF4CC38A.toInt() else 0xFF2B8A57.toInt()
    val warning = if (dark) 0xFFE0A84A.toInt() else 0xFFB7791F.toInt()
    val danger = if (dark) 0xFFE56B6F.toInt() else 0xFFC83E43.toInt()

    val rowHeight = dp(heightPreset.rowDp)
    val stripHeight = dp(46f)
    val extraBottomPx = dp(bottomLift.extraBottomDp).toInt()
    val gapX = dp(3f)
    val gapY = dp(4.5f)
    val radius = dp(8.5f)
    val shadowOffset = dp(1.1f)

    private fun buildPalette(context: Context, style: KeyboardThemeStyle, dark: Boolean): Palette {
        if (style == KeyboardThemeStyle.DYNAMIC && Build.VERSION.SDK_INT >= 31) {
            return dynamicPalette(context, dark)
        }
        return when (style) {
            KeyboardThemeStyle.DYNAMIC, KeyboardThemeStyle.FROG -> frogPalette(dark)
            KeyboardThemeStyle.CLEAN -> cleanPalette(dark)
            KeyboardThemeStyle.AMOLED -> amoledPalette(dark)
            KeyboardThemeStyle.SAGE -> sagePalette(dark)
        }
    }

    private fun dynamicPalette(context: Context, dark: Boolean): Palette {
        fun sys(res: Int) = ContextCompat.getColor(context, res)
        return if (dark) {
            val bg = sys(android.R.color.system_neutral1_900)
            val n2_800 = sys(android.R.color.system_neutral2_800)
            val n2_700 = sys(android.R.color.system_neutral2_700)
            val keyColor = ColorUtils.blendARGB(n2_800, n2_700, 0.42f)
            val special = ColorUtils.blendARGB(bg, sys(android.R.color.system_accent2_800), 0.72f)
            val pressed = sys(android.R.color.system_neutral2_600)
            val accentColor = sys(android.R.color.system_accent1_200)
            val accentBg = ColorUtils.setAlphaComponent(accentColor, 0x38)
            Palette(
                background = bg,
                stripBackground = bg,
                key = keyColor,
                keyShadow = 0x66000000,
                specialKey = special,
                pressedKey = pressed,
                card = n2_800,
                cardBorder = 0x1EFFFFFF,
                ink = sys(android.R.color.system_neutral1_50),
                muted = sys(android.R.color.system_neutral2_300),
                separator = 0x24FFFFFF,
                accent = accentColor,
                accentSoft = accentBg,
                onAccent = sys(android.R.color.system_accent1_900),
                popup = n2_700,
            )
        } else {
            val bg = sys(android.R.color.system_neutral2_100)
            val keyColor = sys(android.R.color.system_neutral1_0)
            val special = sys(android.R.color.system_accent2_100)
            val pressed = sys(android.R.color.system_neutral2_200)
            val accentColor = sys(android.R.color.system_accent1_600)
            val accentBg = ColorUtils.setAlphaComponent(accentColor, 0x24)
            Palette(
                background = bg,
                stripBackground = bg,
                key = keyColor,
                keyShadow = 0x20000000,
                specialKey = special,
                pressedKey = pressed,
                card = keyColor,
                cardBorder = 0x14000000,
                ink = sys(android.R.color.system_neutral1_900),
                muted = sys(android.R.color.system_neutral2_600),
                separator = 0x16000000,
                accent = accentColor,
                accentSoft = accentBg,
                onAccent = sys(android.R.color.system_neutral1_0),
                popup = keyColor,
            )
        }
    }

    private fun frogPalette(dark: Boolean) = if (dark) {
        Palette(
            background = 0xFF141619.toInt(),
            stripBackground = 0xFF141619.toInt(),
            key = 0xFF2D3138.toInt(),
            keyShadow = 0x70000000,
            specialKey = 0xFF22262D.toInt(),
            pressedKey = 0xFF424854.toInt(),
            card = 0xFF23272F.toInt(),
            cardBorder = 0x1CFFFFFF,
            ink = 0xFFF1F3F5.toInt(),
            muted = 0xFF9AA0AA.toInt(),
            separator = 0x22FFFFFF,
            accent = 0xFF69A16A.toInt(),
            accentSoft = 0x3869A16A,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFF3A3F4A.toInt(),
        )
    } else {
        Palette(
            background = 0xFFEDF0F4.toInt(),
            stripBackground = 0xFFEDF0F4.toInt(),
            key = 0xFFFFFFFF.toInt(),
            keyShadow = 0x22000000,
            specialKey = 0xFFD9E0E9.toInt(),
            pressedKey = 0xFFC5CEDB.toInt(),
            card = 0xFFFFFFFF.toInt(),
            cardBorder = 0x14000000,
            ink = 0xFF1C1F24.toInt(),
            muted = 0xFF626873.toInt(),
            separator = 0x16000000,
            accent = 0xFF538654.toInt(),
            accentSoft = 0x24538654,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFFFFFFFF.toInt(),
        )
    }

    private fun cleanPalette(dark: Boolean) = if (dark) {
        Palette(
            background = 0xFF1B1C1E.toInt(),
            stripBackground = 0xFF1B1C1E.toInt(),
            key = 0xFF34363A.toInt(),
            keyShadow = 0x60000000,
            specialKey = 0xFF282A2E.toInt(),
            pressedKey = 0xFF4A4D53.toInt(),
            card = 0xFF282A2E.toInt(),
            cardBorder = 0x1CFFFFFF,
            ink = 0xFFF3F4F6.toInt(),
            muted = 0xFFA1A5AE.toInt(),
            separator = 0x24FFFFFF,
            accent = 0xFF8AB4F8.toInt(),
            accentSoft = 0x338AB4F8,
            onAccent = 0xFF0E2447.toInt(),
            popup = 0xFF42454B.toInt(),
        )
    } else {
        Palette(
            background = 0xFFECEFF4.toInt(),
            stripBackground = 0xFFECEFF4.toInt(),
            key = 0xFFFFFFFF.toInt(),
            keyShadow = 0x1E000000,
            specialKey = 0xFFD6E0EE.toInt(),
            pressedKey = 0xFFC5D0DF.toInt(),
            card = 0xFFFFFFFF.toInt(),
            cardBorder = 0x14000000,
            ink = 0xFF1F2227.toInt(),
            muted = 0xFF5F656F.toInt(),
            separator = 0x16000000,
            accent = 0xFF1A73E8.toInt(),
            accentSoft = 0x221A73E8,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFFFFFFFF.toInt(),
        )
    }

    private fun amoledPalette(dark: Boolean) = if (dark) {
        Palette(
            background = 0xFF000000.toInt(),
            stripBackground = 0xFF000000.toInt(),
            key = 0xFF1B1D21.toInt(),
            keyShadow = 0x00000000,
            specialKey = 0xFF121417.toInt(),
            pressedKey = 0xFF2F333B.toInt(),
            card = 0xFF141619.toInt(),
            cardBorder = 0x22FFFFFF,
            ink = 0xFFF4F5F7.toInt(),
            muted = 0xFF8D939E.toInt(),
            separator = 0x26FFFFFF,
            accent = 0xFF69A16A.toInt(),
            accentSoft = 0x3869A16A,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFF2A2E35.toInt(),
        )
    } else {
        Palette(
            background = 0xFFF7F8FA.toInt(),
            stripBackground = 0xFFF7F8FA.toInt(),
            key = 0xFFFFFFFF.toInt(),
            keyShadow = 0x18000000,
            specialKey = 0xFFE6E9EE.toInt(),
            pressedKey = 0xFFD5DAE2.toInt(),
            card = 0xFFFFFFFF.toInt(),
            cardBorder = 0x14000000,
            ink = 0xFF111317.toInt(),
            muted = 0xFF636872.toInt(),
            separator = 0x14000000,
            accent = 0xFF1F2329.toInt(),
            accentSoft = 0x1C1F2329,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFFFFFFFF.toInt(),
        )
    }

    private fun sagePalette(dark: Boolean) = if (dark) {
        Palette(
            background = 0xFF141A16.toInt(),
            stripBackground = 0xFF141A16.toInt(),
            key = 0xFF27322A.toInt(),
            keyShadow = 0x66000000,
            specialKey = 0xFF1E2720.toInt(),
            pressedKey = 0xFF394A3E.toInt(),
            card = 0xFF202A23.toInt(),
            cardBorder = 0x20FFFFFF,
            ink = 0xFFECF3ED.toInt(),
            muted = 0xFF97AA9B.toInt(),
            separator = 0x24FFFFFF,
            accent = 0xFF81C784.toInt(),
            accentSoft = 0x3681C784,
            onAccent = 0xFF0E2912.toInt(),
            popup = 0xFF324136.toInt(),
        )
    } else {
        Palette(
            background = 0xFFE6EFE8.toInt(),
            stripBackground = 0xFFE6EFE8.toInt(),
            key = 0xFFFBFEFB.toInt(),
            keyShadow = 0x1F000000,
            specialKey = 0xFFD0E2D4.toInt(),
            pressedKey = 0xFFBBD3C1.toInt(),
            card = 0xFFFBFEFB.toInt(),
            cardBorder = 0x16000000,
            ink = 0xFF1A251D.toInt(),
            muted = 0xFF526658.toInt(),
            separator = 0x18000000,
            accent = 0xFF3B7A42.toInt(),
            accentSoft = 0x263B7A42,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFFFFFFFF.toInt(),
        )
    }
}

/** Keyboard glyphs drawn as strokes in a 24-unit box, so they stay sharp at every size and theme. */
object Icons {
    enum class Kind {
        SHIFT, SHIFT_ON, SHIFT_LOCKED, DELETE, ENTER, SEARCH, SEND, NEXT, DONE,
        CLIPBOARD, GEAR, BACK, EMOJI, GLOBE, PIN, PIN_FILLED, TRASH, EDIT, SLIDERS,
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
            Kind.SLIDERS -> {
                canvas.drawLine(4f, 6.5f, 9f, 6.5f, paint)
                canvas.drawLine(14f, 6.5f, 20f, 6.5f, paint)
                canvas.drawCircle(11.5f, 6.5f, 2.2f, paint)

                canvas.drawLine(4f, 12f, 13.5f, 12f, paint)
                canvas.drawLine(18.5f, 12f, 20f, 12f, paint)
                canvas.drawCircle(16f, 12f, 2.2f, paint)

                canvas.drawLine(4f, 17.5f, 6.5f, 17.5f, paint)
                canvas.drawLine(11.5f, 17.5f, 20f, 17.5f, paint)
                canvas.drawCircle(9f, 17.5f, 2.2f, paint)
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
