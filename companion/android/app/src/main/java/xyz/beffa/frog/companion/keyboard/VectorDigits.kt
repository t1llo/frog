package xyz.beffa.frog.companion.keyboard

import kotlin.math.cos
import kotlin.math.sin

/**
 * Frog's own 2, 6, 7 and 9 for the symbols page and the pads, built from primitives: Gboard's digits
 * curve their stems where the key font's (Google Sans Flex, at every weight, width, optical size,
 * roundness and alternate) run straight, and its 2 has a rounder hook over a straighter diagonal.
 * 6 and 9 are an elliptical ring and a quadratic stem leaving it; 7 is a bar and a quadratic stem; 2
 * is an elliptical arc, a quadratic diagonal and a bar. Each is one stroke width, butt ended.
 *
 * Each shape's parameters were fitted by coordinate descent to the coverage of Gboard's glyph on the
 * r04 captures (symbols, rest_number; light, then a heavier outline for dark), the way ✓ and ";"
 * were: a fit of a handful of primitives to the ink, not a tracing of any outline. Coordinates are
 * reference pixels from the key's centre (3 = 1 dp at 360 dp, y down) at the symbols page's 50 px
 * caps; the pads' are drawn [PAD_SCALE] larger, at their 65 px caps. Figures are the judges' IoU of
 * the ink, light / dark, against the key font's before.
 */
object VectorDigits {
    /** A digit's stem: a quadratic from its start (on the ring, bar or arc) via a control point to its end. */
    sealed class Digit(
        val stroke: Float,
        val controlX: Float,
        val controlY: Float,
        val endX: Float,
        val endY: Float,
    )

    /** An elliptical ring centred ([cx], [cy]) with radii [rx], [ry]; the stem leaves it at [angle] degrees (clockwise, y down). */
    class Ring(
        val cx: Float, val cy: Float, val rx: Float, val ry: Float, stroke: Float, val angle: Float,
        controlX: Float, controlY: Float, endX: Float, endY: Float,
    ) : Digit(stroke, controlX, controlY, endX, endY) {
        fun stemStartX(): Float = cx + rx * cos(Math.toRadians(angle.toDouble())).toFloat()
        fun stemStartY(): Float = cy + ry * sin(Math.toRadians(angle.toDouble())).toFloat()
    }

    /** A horizontal bar [left]..[right] centred at [barY]; the stem leaves it at [stemX]. */
    class Bar(
        val left: Float, val right: Float, val barY: Float, val stemX: Float, stroke: Float,
        controlX: Float, controlY: Float, endX: Float, endY: Float,
    ) : Digit(stroke, controlX, controlY, endX, endY)

    /**
     * An arc of the ellipse centred ([cx], [cy]) from [startAngle] to [endAngle] (degrees, clockwise,
     * y down), the stem from its end to the foot, and a bar from the foot right to [barRight].
     */
    class Hook(
        val cx: Float, val cy: Float, val rx: Float, val ry: Float, val startAngle: Float, val endAngle: Float,
        controlX: Float, controlY: Float, endX: Float, endY: Float, val barRight: Float, stroke: Float,
    ) : Digit(stroke, controlX, controlY, endX, endY) {
        /** The bar starts half a stroke left of the foot, under the diagonal's outer edge. */
        val barLeft: Float get() = endX - stroke / 2f
    }

    /** Symbols page: 0.93 / 0.93 (the key font's 0.78 / 0.78). */
    val SYMBOLS_2 = Hook(-0.12f, -10.69f, 12f, 12.88f, 186.38f, 392.44f, 6.97f, 4.72f, -12.75f, 21.62f, 14.88f, 5.46f)

    /** Symbols page: 0.93 / 0.93 (was 0.67 / 0.68). */
    val SYMBOLS_6 = Ring(0.09f, 9.97f, 13.38f, 12.88f, 5.35f, 189.5f, -14.09f, -11.11f, 4.86f, -23.22f)

    /** Symbols page: 0.90 / 0.95 (was 0.62 / 0.68). */
    val SYMBOLS_7 = Bar(-14.5f, 14.88f, -22.25f, 12.97f, 5.47f, -4.5f, 0.22f, -3.52f, 24.41f)

    /** Symbols page: 0.94 / 0.93 (was 0.67 / 0.67). */
    val SYMBOLS_9 = Ring(-0.12f, -10.34f, 13.38f, 12.88f, 5.35f, 18f, 14.25f, 10.31f, -4.75f, 22.75f)

    /** The pads' digits are drawn this much larger (65 px caps over 50); their shapes are fitted there. */
    const val PAD_SCALE = 1.3f

    /** Number pad: 0.93 / 0.91; phone pad 0.91 / 0.89 (was 0.79 / 0.77; 0.79 / 0.77). */
    val PAD_2 = Hook(-0.9f, -10.31f, 12.12f, 12.88f, 184.97f, 390.22f, 6.83f, 4.53f, -13.5f, 22.12f, 14.19f, 5.46f)

    /** Number pad: 0.94 / 0.93; phone pad 0.90 / 0.90 (was 0.68 / 0.69; 0.66 / 0.67). */
    val PAD_6 = Ring(0.09f, 10.44f, 13.36f, 12.88f, 5.47f, 188.5f, -14.28f, -11.11f, 4.8f, -22.81f)

    /** Number pad: 0.96 / 0.94; phone pad 0.93 / 0.92 (was 0.65 / 0.65; 0.66 / 0.66). */
    val PAD_7 = Bar(-15.06f, 14.51f, -21.73f, 12.71f, 5.47f, -5.34f, 0.65f, -3.88f, 25.06f)

    /** Number pad: 0.95 / 0.95; phone pad 0.90 / 0.90 (was 0.66 / 0.68; 0.66 / 0.68). */
    val PAD_9 = Ring(-0.24f, -10f, 13.3f, 12.93f, 5.35f, 0.25f, 15.41f, 9.94f, -4.73f, 23.38f)

    /** Cap height (reference px) each set was fitted at: the label's actual cap over this scales it. */
    const val SYMBOLS_CAP = 50f
    const val PAD_CAP = 65f

    /**
     * The vector standing in for [label], or null to draw it as text: only 2, 6, 7 and 9, only on the
     * symbols page and the pads where they were fitted, and only in place of the bundled key font
     * ([fittedFace]; Gboard's own Google Sans Text draws them right).
     */
    fun glyphFor(label: String, page: String, pad: Boolean, fittedFace: Boolean): KeyGlyphs.Glyph? {
        if (!fittedFace || (!pad && page != "symbols")) return null
        return when (label) {
            "2" -> if (pad) KeyGlyphs.Glyph.PAD_DIGIT_2 else KeyGlyphs.Glyph.DIGIT_2
            "6" -> if (pad) KeyGlyphs.Glyph.PAD_DIGIT_6 else KeyGlyphs.Glyph.DIGIT_6
            "7" -> if (pad) KeyGlyphs.Glyph.PAD_DIGIT_7 else KeyGlyphs.Glyph.DIGIT_7
            "9" -> if (pad) KeyGlyphs.Glyph.PAD_DIGIT_9 else KeyGlyphs.Glyph.DIGIT_9
            else -> null
        }
    }

    /** [glyph]'s shape, or null for a glyph that is not a vector digit. */
    fun shapeOf(glyph: KeyGlyphs.Glyph): Digit? = when (glyph) {
        KeyGlyphs.Glyph.DIGIT_2 -> SYMBOLS_2
        KeyGlyphs.Glyph.DIGIT_6 -> SYMBOLS_6
        KeyGlyphs.Glyph.DIGIT_7 -> SYMBOLS_7
        KeyGlyphs.Glyph.DIGIT_9 -> SYMBOLS_9
        KeyGlyphs.Glyph.PAD_DIGIT_2 -> PAD_2
        KeyGlyphs.Glyph.PAD_DIGIT_6 -> PAD_6
        KeyGlyphs.Glyph.PAD_DIGIT_7 -> PAD_7
        KeyGlyphs.Glyph.PAD_DIGIT_9 -> PAD_9
        else -> null
    }

    /** How much larger than its fitted coordinates [glyph] is drawn ([PAD_SCALE] for the pads'). */
    fun scaleOf(glyph: KeyGlyphs.Glyph): Float = when (glyph) {
        KeyGlyphs.Glyph.PAD_DIGIT_2, KeyGlyphs.Glyph.PAD_DIGIT_6, KeyGlyphs.Glyph.PAD_DIGIT_7, KeyGlyphs.Glyph.PAD_DIGIT_9 -> PAD_SCALE
        else -> 1f
    }

    /** The stroke width [glyph] is drawn with, in reference px (the pads' scaled). */
    fun stroke(glyph: KeyGlyphs.Glyph): Float = (shapeOf(glyph)?.stroke ?: 0f) * scaleOf(glyph)
}
