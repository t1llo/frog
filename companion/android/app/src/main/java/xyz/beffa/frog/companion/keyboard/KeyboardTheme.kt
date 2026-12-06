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
    COMPACT("compact", "Compact", 51f),
    NORMAL("normal", "Normal", 58.5f),
    TALL("tall", "Tall", 65f);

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

/**
 * Keyboard design tokens matching Gboard's modern Material 3 flat surfaces, tonal containers,
 * proportions, and corner radii 1:1, with Dynamic wallpaper colors plus curated Frog themes.
 */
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
        val specialKey: Int,
        val enterKey: Int,
        val onEnterKey: Int,
        val pressedKey: Int,
        val card: Int,
        val cardBorder: Int,
        val ink: Int,
        val hintInk: Int,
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
    val keyShadow = 0x00000000
    val specialKey = palette.specialKey
    val enterKey = palette.enterKey
    val onEnterKey = palette.onEnterKey
    val pressedKey = palette.pressedKey
    val card = palette.card
    val cardBorder = palette.cardBorder
    val ink = palette.ink
    val hintInk = palette.hintInk
    val muted = palette.muted
    val separator = palette.separator
    val accent = palette.accent
    val accentSoft = palette.accentSoft
    val onAccent = palette.onAccent
    val popup = palette.popup

    val good = if (dark) 0xFF4CC38A.toInt() else 0xFF2B8A57.toInt()
    val warning = if (dark) 0xFFE0A84A.toInt() else 0xFFB7791F.toInt()
    val danger = if (dark) 0xFFE56B6F.toInt() else 0xFFC83E43.toInt()

    // Exact Gboard geometry measured at 420dpi: 4.5dp outer margin, 5.3dp h-gap, 58.5dp row, 11.6dp v-gap, 7dp radius.
    val rowHeight = dp(heightPreset.rowDp)
    val stripHeight = dp(50f)
    val extraBottomPx = dp(bottomLift.extraBottomDp).toInt()
    val sidePadding = dp(2f)
    val gapX = dp(2.65f)
    val gapY = dp(5.8f)
    val radius = dp(7f)
    val shadowOffset = 0f

    private fun buildPalette(context: Context, style: KeyboardThemeStyle, dark: Boolean): Palette {
        if (style == KeyboardThemeStyle.DYNAMIC && Build.VERSION.SDK_INT >= 31) {
            return dynamicPalette(context, dark)
        }
        return when (style) {
            KeyboardThemeStyle.DYNAMIC, KeyboardThemeStyle.CLEAN -> cleanPalette(dark)
            KeyboardThemeStyle.FROG -> frogPalette(dark)
            KeyboardThemeStyle.AMOLED -> amoledPalette(dark)
            KeyboardThemeStyle.SAGE -> sagePalette(dark)
        }
    }

    /** Matches Gboard's exact Material You Dynamic Light (#EEEDF4 / #FFFFFF / #DCE2F9) & Dark (#1E1F25 / #33343A / #404659). */
    private fun dynamicPalette(context: Context, dark: Boolean): Palette {
        fun sys(res: Int) = ContextCompat.getColor(context, res)
        return if (dark) {
            val n1_900 = sys(android.R.color.system_neutral1_900)
            val n2_800 = sys(android.R.color.system_neutral2_800)
            val n2_700 = sys(android.R.color.system_neutral2_700)
            val bg = ColorUtils.blendARGB(n1_900, n2_800, 0.22f)
            val keyColor = ColorUtils.blendARGB(n2_800, n2_700, 0.12f)
            val special = ColorUtils.blendARGB(sys(android.R.color.system_accent1_800), sys(android.R.color.system_accent2_700), 0.55f)
            val pressed = n2_700
            val inkColor = sys(android.R.color.system_neutral1_100)
            val accentColor = sys(android.R.color.system_accent1_200)
            Palette(
                background = bg,
                stripBackground = bg,
                key = keyColor,
                specialKey = special,
                enterKey = special,
                onEnterKey = inkColor,
                pressedKey = pressed,
                card = keyColor,
                cardBorder = 0x1AFFFFFF,
                ink = inkColor,
                hintInk = ColorUtils.setAlphaComponent(inkColor, 0xCC),
                muted = sys(android.R.color.system_neutral2_300),
                separator = 0x33FFFFFF,
                accent = accentColor,
                accentSoft = ColorUtils.setAlphaComponent(accentColor, 0x33),
                onAccent = sys(android.R.color.system_accent1_900),
                popup = n2_700,
            )
        } else {
            val bg = ColorUtils.blendARGB(
                sys(android.R.color.system_neutral2_50),
                sys(android.R.color.system_neutral2_100),
                0.35f,
            )
            val keyColor = sys(android.R.color.system_neutral1_0)
            val special = sys(android.R.color.system_accent1_100)
            val pressed = sys(android.R.color.system_neutral2_200)
            val inkColor = sys(android.R.color.system_neutral1_900)
            val accentColor = sys(android.R.color.system_accent1_600)
            Palette(
                background = bg,
                stripBackground = bg,
                key = keyColor,
                specialKey = special,
                enterKey = special,
                onEnterKey = inkColor,
                pressedKey = pressed,
                card = keyColor,
                cardBorder = 0x14000000,
                ink = inkColor,
                hintInk = ColorUtils.setAlphaComponent(inkColor, 0xC4),
                muted = sys(android.R.color.system_neutral2_600),
                separator = 0x26000000,
                accent = accentColor,
                accentSoft = ColorUtils.setAlphaComponent(accentColor, 0x22),
                onAccent = keyColor,
                popup = keyColor,
            )
        }
    }

    private fun cleanPalette(dark: Boolean) = if (dark) {
        Palette(
            background = 0xFF1E1F25.toInt(),
            stripBackground = 0xFF1E1F25.toInt(),
            key = 0xFF33343A.toInt(),
            specialKey = 0xFF404659.toInt(),
            enterKey = 0xFF404659.toInt(),
            onEnterKey = 0xFFE2E2E9.toInt(),
            pressedKey = 0xFF4C4E56.toInt(),
            card = 0xFF2B2D33.toInt(),
            cardBorder = 0x1AFFFFFF,
            ink = 0xFFE2E2E9.toInt(),
            hintInk = 0xCCE2E2E9.toInt(),
            muted = 0xFFA1A4AE.toInt(),
            separator = 0x33FFFFFF,
            accent = 0xFFB8C4FF.toInt(),
            accentSoft = 0x33B8C4FF,
            onAccent = 0xFF1E2952.toInt(),
            popup = 0xFF45474F.toInt(),
        )
    } else {
        Palette(
            background = 0xFFEEEDF4.toInt(),
            stripBackground = 0xFFEEEDF4.toInt(),
            key = 0xFFFFFFFF.toInt(),
            specialKey = 0xFFDCE2F9.toInt(),
            enterKey = 0xFFDCE2F9.toInt(),
            onEnterKey = 0xFF1A1B20.toInt(),
            pressedKey = 0xFFD0D4E2.toInt(),
            card = 0xFFFFFFFF.toInt(),
            cardBorder = 0x14000000,
            ink = 0xFF1A1B20.toInt(),
            hintInk = 0xC41A1B20.toInt(),
            muted = 0xFF5F626D.toInt(),
            separator = 0x26000000,
            accent = 0xFF3E5AA9.toInt(),
            accentSoft = 0x223E5AA9,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFFFFFFFF.toInt(),
        )
    }

    private fun frogPalette(dark: Boolean) = if (dark) {
        Palette(
            background = 0xFF1B1E1C.toInt(),
            stripBackground = 0xFF1B1E1C.toInt(),
            key = 0xFF2F3430.toInt(),
            specialKey = 0xFF36493A.toInt(),
            enterKey = 0xFF5E8F5F.toInt(),
            onEnterKey = 0xFFFFFFFF.toInt(),
            pressedKey = 0xFF444C46.toInt(),
            card = 0xFF272C28.toInt(),
            cardBorder = 0x1AFFFFFF,
            ink = 0xFFECEFE9.toInt(),
            hintInk = 0xCCECEFE9.toInt(),
            muted = 0xFF9AA59B.toInt(),
            separator = 0x30FFFFFF,
            accent = 0xFF79B37A.toInt(),
            accentSoft = 0x3379B37A,
            onAccent = 0xFF0E2510.toInt(),
            popup = 0xFF3E453F.toInt(),
        )
    } else {
        Palette(
            background = 0xFFEBF0EC.toInt(),
            stripBackground = 0xFFEBF0EC.toInt(),
            key = 0xFFFFFFFF.toInt(),
            specialKey = 0xFFD5E6D7.toInt(),
            enterKey = 0xFF5E8F5F.toInt(),
            onEnterKey = 0xFFFFFFFF.toInt(),
            pressedKey = 0xFFC5DAC8.toInt(),
            card = 0xFFFFFFFF.toInt(),
            cardBorder = 0x14000000,
            ink = 0xFF1A201B.toInt(),
            hintInk = 0xC41A201B.toInt(),
            muted = 0xFF5B665D.toInt(),
            separator = 0x24000000,
            accent = 0xFF4E8250.toInt(),
            accentSoft = 0x244E8250,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFFFFFFFF.toInt(),
        )
    }

    private fun amoledPalette(dark: Boolean) = if (dark) {
        Palette(
            background = 0xFF000000.toInt(),
            stripBackground = 0xFF000000.toInt(),
            key = 0xFF1C1D20.toInt(),
            specialKey = 0xFF282B33.toInt(),
            enterKey = 0xFF282B33.toInt(),
            onEnterKey = 0xFFF2F3F6.toInt(),
            pressedKey = 0xFF363942.toInt(),
            card = 0xFF151619.toInt(),
            cardBorder = 0x22FFFFFF,
            ink = 0xFFF2F3F6.toInt(),
            hintInk = 0xCCF2F3F6.toInt(),
            muted = 0xFF9095A0.toInt(),
            separator = 0x2EFFFFFF,
            accent = 0xFF8AB4F8.toInt(),
            accentSoft = 0x338AB4F8,
            onAccent = 0xFF0E2447.toInt(),
            popup = 0xFF2D3038.toInt(),
        )
    } else {
        Palette(
            background = 0xFFF4F5F7.toInt(),
            stripBackground = 0xFFF4F5F7.toInt(),
            key = 0xFFFFFFFF.toInt(),
            specialKey = 0xFFE3E6EC.toInt(),
            enterKey = 0xFFE3E6EC.toInt(),
            onEnterKey = 0xFF16181C.toInt(),
            pressedKey = 0xFFD4D8E0.toInt(),
            card = 0xFFFFFFFF.toInt(),
            cardBorder = 0x14000000,
            ink = 0xFF16181C.toInt(),
            hintInk = 0xC416181C.toInt(),
            muted = 0xFF60656F.toInt(),
            separator = 0x22000000,
            accent = 0xFF1F2329.toInt(),
            accentSoft = 0x1C1F2329,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFFFFFFFF.toInt(),
        )
    }

    private fun sagePalette(dark: Boolean) = if (dark) {
        Palette(
            background = 0xFF171D19.toInt(),
            stripBackground = 0xFF171D19.toInt(),
            key = 0xFF2A332D.toInt(),
            specialKey = 0xFF34473A.toInt(),
            enterKey = 0xFF34473A.toInt(),
            onEnterKey = 0xFFE7F0E9.toInt(),
            pressedKey = 0xFF3D4E42.toInt(),
            card = 0xFF222B25.toInt(),
            cardBorder = 0x1EFFFFFF,
            ink = 0xFFE7F0E9.toInt(),
            hintInk = 0xCCE7F0E9.toInt(),
            muted = 0xFF97AA9C.toInt(),
            separator = 0x2EFFFFFF,
            accent = 0xFF95D5A0.toInt(),
            accentSoft = 0x3395D5A0,
            onAccent = 0xFF0E2914.toInt(),
            popup = 0xFF354539.toInt(),
        )
    } else {
        Palette(
            background = 0xFFE8F0EA.toInt(),
            stripBackground = 0xFFE8F0EA.toInt(),
            key = 0xFFFCFEFC.toInt(),
            specialKey = 0xFFD1E4D6.toInt(),
            enterKey = 0xFFD1E4D6.toInt(),
            onEnterKey = 0xFF19241C.toInt(),
            pressedKey = 0xFFC0D8C6.toInt(),
            card = 0xFFFCFEFC.toInt(),
            cardBorder = 0x14000000,
            ink = 0xFF19241C.toInt(),
            hintInk = 0xC419241C.toInt(),
            muted = 0xFF536658.toInt(),
            separator = 0x24000000,
            accent = 0xFF3A7842.toInt(),
            accentSoft = 0x243A7842,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFFFFFFFF.toInt(),
        )
    }
}

/** Keyboard glyphs drawn as crisp Material-style strokes/fills in a 24-unit box. */
object Icons {
    enum class Kind {
        SHIFT, SHIFT_ON, SHIFT_LOCKED, DELETE, ENTER, SEARCH, SEND, NEXT, DONE,
        CLIPBOARD, GEAR, BACK, EMOJI, GLOBE, PIN, PIN_FILLED, TRASH, EDIT, GRID, PALETTE,
    }

    private val path = Path()

    fun draw(canvas: Canvas, kind: Kind, cx: Float, cy: Float, size: Float, color: Int, paint: Paint) {
        val s = size / 24f
        canvas.save()
        canvas.translate(cx - size / 2, cy - size / 2)
        canvas.scale(s, s)
        paint.color = color
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = 1.9f
        paint.strokeCap = Paint.Cap.ROUND
        paint.strokeJoin = Paint.Join.ROUND
        path.reset()
        when (kind) {
            Kind.SHIFT, Kind.SHIFT_ON, Kind.SHIFT_LOCKED -> {
                path.moveTo(12f, 4.5f); path.lineTo(19.5f, 12.5f); path.lineTo(15.2f, 12.5f); path.lineTo(15.2f, 18f)
                path.lineTo(8.8f, 18f); path.lineTo(8.8f, 12.5f); path.lineTo(4.5f, 12.5f); path.close()
                if (kind != Kind.SHIFT) paint.style = Paint.Style.FILL_AND_STROKE
                canvas.drawPath(path, paint)
                if (kind == Kind.SHIFT_LOCKED) {
                    paint.style = Paint.Style.STROKE
                    canvas.drawLine(8.5f, 21f, 15.5f, 21f, paint)
                }
            }
            Kind.DELETE -> {
                path.moveTo(8f, 5.5f); path.lineTo(20.5f, 5.5f); path.lineTo(20.5f, 18.5f); path.lineTo(8f, 18.5f)
                path.lineTo(2.8f, 12f); path.close()
                canvas.drawPath(path, paint)
                canvas.drawLine(11.2f, 9.2f, 16.8f, 14.8f, paint)
                canvas.drawLine(16.8f, 9.2f, 11.2f, 14.8f, paint)
            }
            Kind.ENTER -> {
                path.moveTo(19f, 5.5f); path.lineTo(19f, 13f); path.lineTo(5.5f, 13f)
                path.moveTo(9.5f, 9f); path.lineTo(5.5f, 13f); path.lineTo(9.5f, 17f)
                canvas.drawPath(path, paint)
            }
            Kind.SEARCH -> {
                canvas.drawCircle(10.5f, 10.5f, 5.8f, paint)
                canvas.drawLine(14.8f, 14.8f, 19.5f, 19.5f, paint)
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
                canvas.drawCircle(12f, 12f, 8.8f, paint)
                path.moveTo(8.2f, 13.8f); path.quadTo(12f, 17.6f, 15.8f, 13.8f)
                canvas.drawPath(path, paint)
                paint.style = Paint.Style.FILL
                canvas.drawCircle(9.2f, 9.8f, 1.25f, paint)
                canvas.drawCircle(14.8f, 9.8f, 1.25f, paint)
            }
            Kind.GLOBE -> {
                canvas.drawCircle(12f, 12f, 8.8f, paint)
                canvas.drawOval(RectF(8.3f, 3.3f, 15.7f, 20.7f), paint)
                canvas.drawLine(3.6f, 9.2f, 20.4f, 9.2f, paint)
                canvas.drawLine(3.6f, 14.8f, 20.4f, 14.8f, paint)
            }
            Kind.GRID -> {
                // Gboard's signature 4 rounded-square features menu icon.
                paint.style = Paint.Style.FILL
                val r = 2.1f
                canvas.drawRoundRect(RectF(3.5f, 3.5f, 10.7f, 10.7f), r, r, paint)
                canvas.drawRoundRect(RectF(13.3f, 3.5f, 20.5f, 10.7f), r, r, paint)
                canvas.drawRoundRect(RectF(3.5f, 13.3f, 10.7f, 20.5f), r, r, paint)
                canvas.drawRoundRect(RectF(13.3f, 13.3f, 20.5f, 20.5f), r, r, paint)
            }
            Kind.PALETTE -> {
                // Gboard's painter's palette icon (filled silhouette with 4 paint dots cut out).
                paint.style = Paint.Style.FILL
                path.fillType = Path.FillType.EVEN_ODD
                path.addArc(RectF(3f, 3f, 21f, 21f), 90f, 270f)
                path.quadTo(21f, 15.2f, 17.2f, 15.2f)
                path.quadTo(15f, 15.2f, 15.2f, 17.6f)
                path.quadTo(15.4f, 21f, 12f, 21f)
                path.close()
                path.addCircle(7.6f, 12.2f, 1.45f, Path.Direction.CW)
                path.addCircle(9.8f, 7.8f, 1.45f, Path.Direction.CW)
                path.addCircle(14.5f, 7.8f, 1.45f, Path.Direction.CW)
                path.addCircle(16.8f, 11.4f, 1.45f, Path.Direction.CW)
                canvas.drawPath(path, paint)
                path.fillType = Path.FillType.WINDING
            }
            Kind.CLIPBOARD -> {
                canvas.drawRoundRect(RectF(5.5f, 5f, 18.5f, 21f), 2f, 2f, paint)
                canvas.drawRoundRect(RectF(9f, 3f, 15f, 7f), 1.2f, 1.2f, paint)
                canvas.drawLine(9f, 12f, 15f, 12f, paint)
                canvas.drawLine(9f, 16f, 13.5f, 16f, paint)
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
                // Gboard's crisp filled 8-tooth settings cog.
                paint.style = Paint.Style.FILL
                path.fillType = Path.FillType.EVEN_ODD
                val teeth = 8
                for (i in 0 until teeth * 4) {
                    val a = Math.toRadians(i * 360.0 / (teeth * 4) - 90 + 360.0 / (teeth * 8))
                    val r = if ((i / 2) % 2 == 0) 9.8f else 7.4f
                    val x = 12f + r * Math.cos(a).toFloat()
                    val y = 12f + r * Math.sin(a).toFloat()
                    if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
                }
                path.close()
                path.addCircle(12f, 12f, 3.3f, Path.Direction.CW)
                canvas.drawPath(path, paint)
                path.fillType = Path.FillType.WINDING
            }
        }
        canvas.restore()
        paint.style = Paint.Style.FILL
    }
}
