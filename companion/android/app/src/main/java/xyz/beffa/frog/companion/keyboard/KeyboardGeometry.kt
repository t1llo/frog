package xyz.beffa.frog.companion.keyboard

import kotlin.math.floor
import kotlin.math.min

/** A rectangle in view pixels. Plain Kotlin so the geometry can be unit-tested on the JVM. */
data class PxRect(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    val width: Float get() = right - left
    val height: Float get() = bottom - top
    val centerX: Float get() = (left + right) / 2f
    val centerY: Float get() = (top + bottom) / 2f
}

/** One laid-out key: [face] is what gets drawn (pixel-snapped), [hit] the touch area (gap-free). */
data class KeyBox(val face: PxRect, val hit: PxRect)

/** All key rects of one layout plus the height the key view must have to show them. */
data class KeyGrid(val rows: List<List<KeyBox>>, val height: Int)

/**
 * Gboard's key-area geometry, measured on Gboard at 360 dp (1080 x 2412 px at 480 dpi) and expressed
 * in dp at that width. Every length scales with the screen width ([KeyboardMetrics.scale]), so a
 * 1080 px wide phone gets the same pixels at 360 dp (density 3) and at 411 dp (density 2.625), as
 * Gboard does. Vertical lengths are additionally capped on short or landscape windows so the
 * keyboard never covers more than [KeyboardMetrics.maxBodyFraction] of the window.
 *
 * Reference pixels at 1080 px: strip 156 tall, letter rows 121 tall with 30 px gaps (151.33 px
 * pitch), bottom row 4 px taller, 18 px below it; side margin 13 px, 14 px between keys; numpad keys
 * 131 tall with 18 px gaps, 24 px above the first row.
 */
object KeyboardGeometry {
    const val REF_WIDTH_DP = 360f
    const val MIN_WIDTH_DP = 320f
    const val MAX_WIDTH_DP = 440f

    const val STRIP_DP = 52f
    /** Centre of the strip's icon/suggestion row below the strip top (65.5 of 156 px at 1080 px). */
    const val STRIP_ROW_CENTER_DP = 65.5f / 3f

    // Letter, symbol and in-keyboard numpad rows.
    const val KEY_FACE_DP = 121.3333f / 3f
    const val KEY_GAP_DP = 10f
    const val KEY_TOP_PAD_DP = 0f
    const val KEY_BOTTOM_EXTRA_DP = 4f / 3f
    const val KEY_BOTTOM_PAD_DP = 6f

    // Stand-alone numpad / phone pad (no strip).
    const val PAD_FACE_DP = 131f / 3f
    const val PAD_GAP_DP = 6f
    const val PAD_TOP_PAD_DP = 8f
    const val PAD_BOTTOM_EXTRA_DP = 1f / 3f
    const val PAD_BOTTOM_PAD_DP = 6f

    /** Outer margin left and right of the key faces is SIDE_PAD + HALF_GAP (13 px at 1080 px). */
    const val SIDE_PAD_DP = 2f
    const val HALF_GAP_DP = 7f / 3f
    /** Rows with 11 keys (QWERTZ with umlauts) keep a little more face width. */
    const val HALF_GAP_DENSE_DP = 1.75f

    /** Corner radius of square keys: 18 px at 1080 px, fitted to Gboard's letter, Shift and Delete corners. */
    const val KEY_RADIUS_DP = 6f

    /** The number row is shorter than a letter row. */
    const val NUMBER_ROW_WEIGHT = 0.8f

    /** Elevation shadow drawn above the keyboard's top edge (11 px at 1080 px). */
    const val TOP_SHADOW_DP = 11f / 3f

    /** Room above the keyboard for key previews and long-press panels on the top row. */
    const val OVERLAY_HEADROOM_DP = 96f

    /** Strip + key area may use at most this fraction of the window height. */
    const val MAX_BODY_FRACTION_PORTRAIT = 0.5f
    const val MAX_BODY_FRACTION_LANDSCAPE = 0.55f

    /** Physical row pitch factors of the user's keyboard-height preset (rows only, not the strip). */
    fun presetFactor(height: KeyboardHeight): Float = height.rowDp / KeyboardHeight.NORMAL.rowDp

    /** Rows of a layout, weighted by how tall each one is relative to a letter row. */
    fun rowWeights(layout: KeyboardLayout): FloatArray = FloatArray(layout.rows.size) { r ->
        if (r == 0 && layout.hasNumberRow) NUMBER_ROW_WEIGHT else 1f
    }

    /**
     * Row weights that [page] must fill: the letters page's ([letters], the current field's letters
     * layout) for letter, symbol and in-keyboard number pages, so switching pages never changes the
     * keyboard height; null for stand-alone pads, which use their own geometry.
     */
    fun referenceWeights(page: KeyboardLayout, letters: KeyboardLayout?): FloatArray? = when {
        page.standalonePad -> null
        letters != null && !letters.standalonePad -> rowWeights(letters)
        else -> rowWeights(page)
    }

    /**
     * Lays out [layout] in a view [widthPx] wide. Letter/symbol layouts fill the height of a layout with
     * [referenceWeights] rows (the letters page of the current field, see [referenceWeights]), so
     * switching pages never changes the keyboard height. Stand-alone pads use their own, taller-key
     * geometry. Rows shrink further when strip + rows would exceed [KeyboardMetrics.maxBodyPx] (a
     * number row on a landscape or short window).
     */
    fun layout(layout: KeyboardLayout, widthPx: Int, m: KeyboardMetrics, referenceWeights: FloatArray? = null): KeyGrid {
        val weights = rowWeights(layout)
        val refWeights = if (layout.standalonePad) weights else referenceWeights ?: weights
        val base = if (layout.standalonePad) m.padRows else m.keyRows
        val room = m.maxBodyPx - m.stripHeight
        val natural = base.heightFor(refWeights)
        val spec = if (room > 0f && natural > room) base.scaled(room / natural) else base
        val target = if (layout.standalonePad) null else spec.heightFor(refWeights)
        val bands = spec.bands(weights, target)
        val height = floor((target ?: spec.heightFor(weights)) + 0.5f).toInt()

        val halfGap = if (layout.units > 10.5f) m.halfGapDense else m.halfGap
        val usable = (widthPx - m.sidePad * 2f).coerceAtLeast(1f)
        val unit = usable / layout.units
        val rows = layout.rows.mapIndexed { r, row ->
            val (faceTop, faceBottom) = bands[r]
            val hitTop = if (r == 0) 0f else (bands[r - 1].second + faceTop) / 2f
            val hitBottom = if (r == layout.rows.lastIndex) height.toFloat() else (faceBottom + bands[r + 1].first) / 2f
            var x = m.sidePad + layout.indent[r] * unit
            row.mapIndexed { i, key ->
                val w = key.width * unit
                val face = PxRect(snap(x + halfGap), snap(faceTop), snap(x + w - halfGap), snap(faceBottom))
                // Hit areas reach the screen edges and cover indents, so a touch never falls between keys.
                val hit = PxRect(
                    if (i == 0) 0f else x,
                    hitTop,
                    if (i == row.lastIndex) widthPx.toFloat() else x + w,
                    hitBottom,
                )
                x += w
                KeyBox(face, hit)
            }
        }
        return KeyGrid(rows, height)
    }

    /** Gboard snaps key edges down to whole pixels (measured: never rounds up). */
    private fun snap(v: Float): Float = floor(v + 1e-3f)
}

/**
 * Label placement measured on Gboard's key captures at 1080 px. Values are reference pixels (3 per dp
 * at 360 dp), scaled per key by the view's glyph unit like every other label measure.
 */
object KeyLabels {
    /** Bottom-row symbols other than , and . (@ / < >) are drawn at this fraction of the letter size. */
    const val BOTTOM_SYMBOL_SCALE = 0.8f

    /** Gboard's bottom-row < and > sit this much lower than a cap-centred glyph would. */
    const val ANGLE_BRACKET_DY = 2.5f

    /** © is drawn at the size and height of the font's raised ® (Gboard: 33 px tall, top at cap height). */
    const val COPYRIGHT_MIN_SCALE = 0.5f

    /** The key font's ¢ sits lower than Gboard's (its bar starts 3 px under Gboard's): raised this much. */
    const val CENT_DY = -1.5f

    /** Phone pad: the digit's ink centre left of the face centre ("1" too, though it has no letters). */
    const val PAD_DIGIT_DX = -22.5f

    /** Phone pad "0", wider than the other digits, sits further left to make room for its "+". */
    const val PAD_ZERO_DX = -26f

    /** Phone pad: centre of the letter group right of the face centre. */
    const val PAD_CAPTION_DX = 63.3f

    /** Phone pad letter groups' cap height (a little under the 29 px "Pause"/"Wait" captions). */
    const val PAD_CAPTION_CAP = 28f

    /** The "+" beside the phone pad's 0: 24 px tall, its centre 4.5 px below the face centre. */
    const val PAD_PLUS_HEIGHT = 24f
    const val PAD_PLUS_DY = 4.5f

    /** Where a phone-pad digit's ink is centred, for a face centred at [faceCenterX]. */
    fun padDigitX(faceCenterX: Float, digit: String, unit: Float): Float =
        faceCenterX + (if (digit == "0") PAD_ZERO_DX else PAD_DIGIT_DX) * unit

    /** Where a phone-pad letter group is centred, for a face centred at [faceCenterX]. */
    fun padCaptionX(faceCenterX: Float, unit: Float): Float = faceCenterX + PAD_CAPTION_DX * unit
}

/**
 * Gboard's long-press panel surface: the key colour, no shadow, a corner radius of 81 px at 1080 px
 * (capped to half the panel height, so a one-row panel is a pill) and a selection drawn as a circle
 * as wide as a cell. Lengths are dp at Gboard's 360 dp reference width, scaled like key glyphs.
 */
object MoreKeysStyle {
    const val PANEL_RADIUS_DP = 27f

    /** Cell glyphs: 47 px caps (Gboard's accents are a little smaller than the key's own 50 px letter). */
    const val GLYPH_CAP_DP = 47f / 3f

    /** Multi-character choices (".com") use a smaller size. */
    const val TEXT_CHOICE_SCALE = 0.68f

    fun panelRadius(panelHeight: Float, m: KeyboardMetrics): Float = min(m.glyph(PANEL_RADIUS_DP), panelHeight / 2f)

    /** The selection circle's diameter: the cell pitch, so neighbouring selections would touch. */
    fun highlightDiameter(cellWidth: Float, cellHeight: Float): Float = min(cellWidth, cellHeight)

    /**
     * Glyphs of the wide punctuation panel (34 dp cells) are drawn this much smaller than the accent
     * panel's (Gboard's period panel: "&" 43 px tall, "?" 42, "'" 13, against 49, 48 and 16 at full size).
     */
    const val WIDE_GLYPH_SCALE = 0.875f

    /**
     * The selected cell's glyph is drawn this much larger (Gboard: a selected "3" or "é" is 37 x 62 px of
     * ink against 29 x 49 unselected).
     */
    const val SELECTED_GLYPH_SCALE = 1.27f

    /** Glyph scale for a cell of a panel whose cells are [wide] (more than five columns). */
    fun glyphScale(wide: Boolean): Float = if (wide) WIDE_GLYPH_SCALE else 1f

    /**
     * Whether cell [i] is drawn enlarged while [selected] is the selection. Gboard keeps the default
     * cell (0) in its selected look once the finger moves on: enlarged, in the on-accent colour, only
     * without its circle, so on the light theme it vanishes into the panel ("è _ é" with é selected).
     * With nothing selected ([selected] -1: the finger is past the slide allowance and lifting types
     * nothing) every cell is plain, so the default stays visible.
     */
    fun isEnlarged(i: Int, selected: Int): Boolean = i == selected || (i == 0 && selected > 0)

    /**
     * Whether cell [i] draws its glyph in the on-accent colour (else the ink colour) while [selected]
     * is the selection, as Gboard does: only the default cell, and only while some cell is selected.
     */
    fun usesAccentInk(i: Int, selected: Int): Boolean = i == 0 && selected >= 0

    /** The panel pops in from [POP_IN_FROM_SCALE] and [POP_IN_FROM_ALPHA] to full over this long. */
    const val POP_IN_MS = 75L
    const val POP_IN_FROM_SCALE = 0.35f
    const val POP_IN_FROM_ALPHA = 0.4f

    /** The panel's pop-in clock before its first frame is drawn. */
    const val POP_IN_NOT_DRAWN = -1L

    /**
     * When the pop-in started, drawing at [now] with the clock at [shownAt]: the first drawn frame
     * starts it, so that frame shows [POP_IN_FROM_SCALE] however late it comes after the long-press.
     */
    fun popInStart(shownAt: Long, now: Long): Long = if (shownAt == POP_IN_NOT_DRAWN) now else shownAt

    /** Decelerating progress 0..1 of the pop-in, [elapsed] ms after the panel opened. */
    fun popInProgress(elapsed: Long): Float {
        val t = (elapsed.toFloat() / POP_IN_MS).coerceIn(0f, 1f)
        return 1f - (1f - t) * (1f - t)
    }

    /**
     * Scale of the panel about its bottom centre, [elapsed] ms after it opened (Gboard's "e" panel:
     * about 0.35, 0.65, 0.97 and 1 at 0, 20, 58 and 75 ms). It closes at once, with no animation.
     */
    fun popInScale(elapsed: Long): Float = POP_IN_FROM_SCALE + (1f - POP_IN_FROM_SCALE) * popInProgress(elapsed)

    fun popInAlpha(elapsed: Long): Float = POP_IN_FROM_ALPHA + (1f - POP_IN_FROM_ALPHA) * popInProgress(elapsed)
}

/** Vertical row metrics in px. */
data class RowSpec(val topPad: Float, val face: Float, val gap: Float, val bottomExtra: Float, val bottomPad: Float) {
    val pitch: Float get() = face + gap

    fun scaled(f: Float) = RowSpec(topPad * f, face * f, gap * f, bottomExtra * f, bottomPad * f)

    /** Natural height of rows with these weights. */
    fun heightFor(weights: FloatArray): Float = topPad + pitch * weights.sum() - gap + bottomExtra + bottomPad

    /** Face top/bottom per row; rows stretch (gaps stay fixed) when [targetHeight] is taller than natural. */
    fun bands(weights: FloatArray, targetHeight: Float?): List<Pair<Float, Float>> {
        val sum = weights.sum().coerceAtLeast(1e-3f)
        val p = if (targetHeight == null) pitch else (targetHeight - topPad - bottomExtra - bottomPad + gap) / sum
        var y = topPad
        return weights.mapIndexed { r, w ->
            val top = y
            y += w * p
            val bottom = y - gap + if (r == weights.lastIndex) bottomExtra else 0f
            top to bottom
        }
    }
}

/**
 * Pixel metrics for one window. [scale] is the width scale against Gboard's 360 dp reference;
 * [rowScale] is what the key rows actually use after the height preset and the window-height cap.
 */
class KeyboardMetrics(
    val density: Float,
    widthDp: Float,
    heightDp: Float,
    heightFactor: Float = 1f,
) {
    val scale: Float = widthDp.coerceIn(KeyboardGeometry.MIN_WIDTH_DP, KeyboardGeometry.MAX_WIDTH_DP) / KeyboardGeometry.REF_WIDTH_DP
    val landscape: Boolean = widthDp > heightDp
    val maxBodyFraction: Float =
        if (landscape) KeyboardGeometry.MAX_BODY_FRACTION_LANDSCAPE else KeyboardGeometry.MAX_BODY_FRACTION_PORTRAIT

    /**
     * Shrink applied to everything vertical (strip, rows, labels) when strip + four letter rows would be
     * too tall. Taller layouts (number row) are shrunk further, rows only, by [KeyboardGeometry.layout].
     */
    val capFactor: Float
    val rowScale: Float
    val stripScale: Float

    init {
        val g = KeyboardGeometry
        val rowsDp = (g.KEY_TOP_PAD_DP + 4 * (g.KEY_FACE_DP + g.KEY_GAP_DP) - g.KEY_GAP_DP + g.KEY_BOTTOM_EXTRA_DP + g.KEY_BOTTOM_PAD_DP)
        val bodyDp = g.STRIP_DP * scale + rowsDp * scale * heightFactor
        val maxDp = heightDp * maxBodyFraction
        capFactor = if (heightDp > 0f && bodyDp > maxDp) maxDp / bodyDp else 1f
        rowScale = scale * heightFactor * capFactor
        stripScale = scale * capFactor
    }

    /** Scale for glyphs and labels: follows the width, shrinks with the cap, ignores the height preset. */
    val labelScale: Float get() = scale * capFactor

    private fun px(dp: Float, s: Float) = dp * density * s

    val stripHeight: Float = px(KeyboardGeometry.STRIP_DP, stripScale)
    val stripRowCenter: Float = px(KeyboardGeometry.STRIP_ROW_CENTER_DP, stripScale)

    /** Most px strip + key rows may take; unlimited when the window height is unknown. */
    val maxBodyPx: Float = if (heightDp > 0f) heightDp * maxBodyFraction * density else Float.MAX_VALUE
    val sidePad: Float = px(KeyboardGeometry.SIDE_PAD_DP, scale)
    val halfGap: Float = px(KeyboardGeometry.HALF_GAP_DP, scale)
    val halfGapDense: Float = px(KeyboardGeometry.HALF_GAP_DENSE_DP, scale)
    val radius: Float = px(KeyboardGeometry.KEY_RADIUS_DP, min(scale, rowScale))
    val topShadow: Float = px(KeyboardGeometry.TOP_SHADOW_DP, 1f)

    val keyRows = RowSpec(
        topPad = px(KeyboardGeometry.KEY_TOP_PAD_DP, rowScale),
        face = px(KeyboardGeometry.KEY_FACE_DP, rowScale),
        gap = px(KeyboardGeometry.KEY_GAP_DP, rowScale),
        bottomExtra = px(KeyboardGeometry.KEY_BOTTOM_EXTRA_DP, rowScale),
        bottomPad = px(KeyboardGeometry.KEY_BOTTOM_PAD_DP, rowScale),
    )

    val padRows = RowSpec(
        topPad = px(KeyboardGeometry.PAD_TOP_PAD_DP, rowScale),
        face = px(KeyboardGeometry.PAD_FACE_DP, rowScale),
        gap = px(KeyboardGeometry.PAD_GAP_DP, rowScale),
        bottomExtra = px(KeyboardGeometry.PAD_BOTTOM_EXTRA_DP, rowScale),
        bottomPad = px(KeyboardGeometry.PAD_BOTTOM_PAD_DP, rowScale),
    )

    /** dp scaled for key-area glyphs (Gboard keeps key text in dp, ignoring the system font scale). */
    fun glyph(dp: Float): Float = px(dp, labelScale)
}
