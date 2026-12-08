package xyz.beffa.frog.companion.keyboard

import kotlin.math.floor
import kotlin.math.min
import kotlin.math.round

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
     *
     * [oneHanded]: [m] is the narrowed one-handed layout ([OneHandedGeometry]). Gboard keeps the full
     * keyboard's side margin there, narrows the gaps between keys like the rows ([OneHandedGeometry.ROW_SCALE])
     * and draws the edges where they fall instead of flooring them, so they are rounded to the nearest pixel.
     */
    fun layout(
        layout: KeyboardLayout,
        widthPx: Int,
        m: KeyboardMetrics,
        referenceWeights: FloatArray? = null,
        oneHanded: Boolean = false,
    ): KeyGrid {
        val weights = rowWeights(layout)
        val refWeights = if (layout.standalonePad) weights else referenceWeights ?: weights
        val base = if (layout.standalonePad) m.padRows else m.keyRows
        val room = m.maxBodyPx - m.stripHeight
        val natural = base.heightFor(refWeights)
        val spec = if (room > 0f && natural > room) base.scaled(room / natural) else base
        val target = if (layout.standalonePad) null else spec.heightFor(refWeights)
        val bands = spec.bands(weights, target)
        val height = floor((target ?: spec.heightFor(weights)) + 0.5f).toInt()

        val sidePad = if (oneHanded) OneHandedGeometry.sidePad(m.density, m.widthDp) else m.sidePad
        val halfGap = (if (layout.units > 10.5f) m.halfGapDense else m.halfGap).let { if (oneHanded) OneHandedGeometry.halfGap(it) else it }
        val usable = (widthPx - sidePad * 2f).coerceAtLeast(1f)
        val unit = usable / layout.units
        val rows = layout.rows.mapIndexed { r, row ->
            val (faceTop, faceBottom) = bands[r]
            val hitTop = if (r == 0) 0f else (bands[r - 1].second + faceTop) / 2f
            val hitBottom = if (r == layout.rows.lastIndex) height.toFloat() else (faceBottom + bands[r + 1].first) / 2f
            val inset = sidePad + layout.indent[r] * unit
            // Docked, every key's cell is a whole number of pixels (cellEdges). One-handed and on the floating
            // card ([KeyboardMetrics.keyArea]) cells fall where they fall: Gboard's floating keys sit on the
            // floored fractional edges (FloatingGeometryTest), not on whole-pixel cells.
            val edges = if (oneHanded || m.keyArea != null) null else cellEdges(row, inset, widthPx - inset)
            var x = inset
            row.mapIndexed { i, key ->
                val left = edges?.get(i) ?: x
                val right = edges?.get(i + 1) ?: (x + key.width * unit)
                val face = if (oneHanded) {
                    PxRect(round(left + halfGap), round(faceTop), round(right - halfGap), round(faceBottom))
                } else {
                    PxRect(snap(left + halfGap), snap(faceTop), snap(right - halfGap), snap(faceBottom))
                }
                // Hit areas reach the screen edges and cover indents, so a touch never falls between keys.
                val hit = PxRect(
                    if (i == 0) 0f else left,
                    hitTop,
                    if (i == row.lastIndex) widthPx.toFloat() else right,
                    hitBottom,
                )
                x = right
                KeyBox(face, hit)
            }
        }
        return KeyGrid(rows, height)
    }

    /**
     * Whole-pixel cell edges (size + 1) for [row] between [from] and [to] (px): the span is shrunk
     * to whole pixels (an indented row's spacers round up), then shared out by key width the way
     * Android's LinearLayout shares weights: each cell takes the floor of its share of what is left,
     * so the leftover pixels go to the cells on the right. Gboard's faces fall exactly on these at
     * 1080 px (r04): row 1 is 106, 106, then eight 107 px cells; the indented second row spans 60-1020
     * with three 106 px cells before six 107s; the bottom row's space bar takes 428 px.
     */
    fun cellEdges(row: List<Key>, from: Float, to: Float): FloatArray {
        val left = kotlin.math.ceil(from - 1e-3f)
        val span = (floor(to + 1e-3f) - left).coerceAtLeast(0f).toInt()
        val edges = FloatArray(row.size + 1)
        edges[0] = left
        var remaining = span
        var weights = row.sumOf { it.width.toDouble() }
        for (i in row.indices) {
            val w = row[i].width.toDouble()
            val share = if (i == row.lastIndex || weights <= 0.0) remaining else floor(remaining * w / weights + 1e-6).toInt()
            remaining -= share
            weights -= w
            edges[i + 1] = edges[i] + share
        }
        return edges
    }

    /** Gboard snaps key edges down to whole pixels (measured: never rounds up). */
    private fun snap(v: Float): Float = floor(v + 1e-3f)
}

/**
 * Gboard's elevation shadow above the keyboard's top edge: black at these alphas (0-255), one per
 * pixel row from the top of the shadow down to the edge, read off the r04 captures at 1080 px
 * (light #EEEDF4 and dark #1E1F25 both). Above the strip it is 11 rows easing in; above a
 * stand-alone number or phone pad (no strip) it is 9 rows, one grey level per row in light. Drawn as
 * whole rows, so no gradient dithering moves a level.
 */
object TopShadow {
    private val LETTERS = intArrayOf(1, 1, 2, 2, 3, 4, 5, 7, 8, 9, 10)
    private val PAD = intArrayOf(1, 2, 3, 4, 5, 6, 7, 9, 10)

    /** Rows at 1080 px (one reference pixel each). */
    const val LETTERS_ROWS = 11

    /**
     * The alpha of every pixel row above the edge, top first, for a [pad] (strip hidden) or not, at
     * [scale] view pixels per reference pixel: the measured rows, resampled when [scale] is not 1.
     */
    fun alphas(pad: Boolean, scale: Float): IntArray {
        val profile = if (pad) PAD else LETTERS
        if (kotlin.math.abs(scale - 1f) < 1e-3f) return profile.copyOf()
        val n = kotlin.math.max(1, Math.round(profile.size * scale))
        return IntArray(n) { i ->
            // The row centre's position in reference rows, interpolated between measured rows.
            val p = ((i + 0.5f) / scale - 0.5f).coerceIn(0f, profile.lastIndex.toFloat())
            val lo = floor(p).toInt()
            val hi = kotlin.math.min(lo + 1, profile.lastIndex)
            Math.round(profile[lo] + (profile[hi] - profile[lo]) * (p - lo))
        }
    }
}

/**
 * Label placement measured on Gboard's key captures at 1080 px. Values are reference pixels (3 per dp
 * at 360 dp), scaled per key by the view's glyph unit like every other label measure.
 */
object KeyLabels {
    /** Bottom-row symbols other than , and . (@ / < >) are drawn at this fraction of the letter size. */
    const val BOTTOM_SYMBOL_SCALE = 0.8f

    /** The email field's bottom-row @ is drawn larger than the other bottom-row symbols (Gboard: 46 x 47 px). */
    const val BOTTOM_AT_SCALE = 0.815f

    /** Size of [label] on the bottom row, as a fraction of the letter size. */
    fun bottomSymbolScale(label: String): Float = if (label == "@") BOTTOM_AT_SCALE else BOTTOM_SYMBOL_SCALE

    /** Corner hint digits' cap height (Gboard's "1" is 23 px tall, its round digits no taller). */
    const val HINT_CAP = 22.5f

    /**
     * How far Gboard's corner hint sits from flush right (reference pixels, negative is further in):
     * its "1", "2" and "5" end short of where the other digits' ink does.
     */
    fun hintDx(hint: String): Float = when (hint) {
        "1" -> -2.75f
        "2" -> -1f
        "5" -> -1.5f
        else -> 0f
    }

    /**
     * Capitals, digits and symbols sit this much above a cap-centred baseline (Gboard's capitals are
     * centred 0.5-1 px above the face centre); lower-case letters keep their x-height rule.
     */
    const val CAP_DY = -1f

    /**
     * How far right of an anchor a glyph is drawn (centre-aligned) so its ink, [left]..[right] from its
     * origin, is centred there: Gboard centres every key glyph's ink, not its advance ([advance]).
     */
    fun inkCentreDx(left: Float, right: Float, advance: Float): Float = advance / 2f - (left + right) / 2f

    /**
     * How far right (reference px) a letter is drawn after its ink box is centred: Gboard's glyphs
     * differ from the key font's in shape, so their ink centres sit off the box centre by these
     * (Gboard's "k" has its arms further right, its "G" its bar). Measured on the r04 rest_text and
     * shift captures, both themes, against Frog's own rendering; labels are drawn at whole pixels, so
     * each is the shift that lands the ink centre within half a pixel. "y" splits the difference
     * between its arms (a pixel left of Gboard's) and its longer tail.
     */
    fun letterGlyphDx(label: String): Float = when (label) {
        "r" -> 1.5f
        "k" -> 1.5f
        "c", "e" -> 1f
        "q", "u", "d", "h" -> 0.75f
        "b", "n", "p" -> 0.5f
        "a" -> 0.5f
        "y" -> -0.5f
        "f" -> -0.75f
        "j" -> -1.25f
        "G" -> 2.5f
        "C" -> 1.75f
        "V" -> 1.5f
        "R" -> 1f
        "H", "N" -> 0.75f
        "P", "U" -> -0.75f
        "T" -> -0.5f
        else -> 0f
    }

    /**
     * [letterGlyphDx] for the symbols pages: whole-pixel moves onto Gboard's ink (r04 symbols and
     * symbols2 captures). Not for the letters page's number row, which was never measured. 2, 6, 7
     * and 9 are [VectorDigits], placed by their fit.
     */
    fun symbolsGlyphDx(label: String): Float = when (label) {
        "5", "8", "*", "/", "÷", "\\" -> -1f
        "#", "'", "!", "•", "§", "]", "®" -> 1f
        else -> 0f
    }

    /**
     * [letterGlyphDx] for the number and phone pads, whose digits sit about a pixel right of Gboard's (the
     * pads' own ink centres; "5" lands within half a pixel). 2, 6, 7 and 9 are [VectorDigits], placed by their fit.
     */
    fun padGlyphDx(label: String): Float = when (label) {
        "1", "3", "4", "8", "0" -> -1f
        else -> 0f
    }

    /**
     * How far lower (reference px) a symbols-page glyph is drawn than the cap-centred baseline puts
     * it: whole-pixel moves onto Gboard's ink, measured like [symbolsGlyphDx] (the key font's ¢ sits low).
     */
    fun glyphDy(label: String): Float = when (label) {
        "@", "(", ")", "~", "°", "§", "™" -> 1f
        "®" -> 2f
        "\"" -> -1f
        "¢" -> CENT_DY
        else -> 0f
    }

    /**
     * The shift tables above (and the vector ';') were measured with the bundled Frog Key Sans against
     * Gboard, which draws with Google Sans Text: on a device that has that face ([fittedFace] false)
     * the keys draw Gboard's own glyphs, which need no correcting. Letters take [letterGlyphDx] only on
     * the letters page, symbols [symbolsGlyphDx] only on the two symbols pages ([page] is the layout's
     * name), the pads [padGlyphDx].
     */
    fun glyphShiftDx(label: String, page: String, pad: Boolean, fittedFace: Boolean): Float = when {
        !fittedFace -> 0f
        pad -> padGlyphDx(label)
        page == "symbols" || page == "more" -> symbolsGlyphDx(label)
        page == "letters" -> letterGlyphDx(label)
        else -> 0f
    }

    /** [glyphDy] where it was measured: the symbols pages, drawn with the bundled face. */
    fun glyphShiftDy(label: String, page: String, fittedFace: Boolean): Float =
        if (fittedFace && (page == "symbols" || page == "more")) glyphDy(label) else 0f

    /** Whether ';' is drawn as [KeyGlyphs.Glyph.SEMICOLON], only in place of the bundled face's curled one. */
    fun vectorSemicolon(pad: Boolean, fittedFace: Boolean): Boolean = fittedFace && !pad

    /** Gboard's bottom-row @ / < > sit this much left of the key centre (their advance is centred there). */
    const val BOTTOM_SYMBOL_DX = -1.25f

    /** Gboard's bottom-row < and > sit this much lower than a cap-centred glyph would. */
    const val ANGLE_BRACKET_DY = 2.5f

    /** © is drawn at the size and height of the font's raised ® (Gboard: 33 px tall, top at cap height). */
    const val COPYRIGHT_MIN_SCALE = 0.5f

    /** ...and this much larger than ® (Gboard draws both 34 px tall at the r04 captures' size). */
    const val COPYRIGHT_GROW = 1f

    /**
     * Where © is drawn, below the key's (or preview bubble's) centre: the cap-centred baseline moved by
     * [rise] (a fraction of [letterSize], the face's measured shift). The bundled face's © sits above
     * cap height, so the preview uses this too, at its own scale, instead of the plain cap rule.
     */
    fun copyrightBaseline(letterCap: Float, letterSize: Float, rise: Float): Float = letterCap / 2f + rise * letterSize

    /**
     * How much wider (reference px) the vector glyphs that stand in for font glyphs are outlined:
     * Gboard draws ",", "✓", "π" and "∆" as text, which renders heavier light on dark than a path
     * does (at one weight, Frog's dark ✓ had 0.88x the ink of Gboard's, its light one 0.95x).
     */
    fun textGlyphWeight(glyph: KeyGlyphs.Glyph, dark: Boolean): Float = when (glyph) {
        KeyGlyphs.Glyph.COMMA -> if (dark) 0.4f else 0.15f
        KeyGlyphs.Glyph.PAD_COMMA -> if (dark) 0.35f else 0f
        KeyGlyphs.Glyph.UNDERSCORE -> if (dark) 0.2f else 0f
        KeyGlyphs.Glyph.PAD_DASH -> if (dark) 0.3f else 0f
        KeyGlyphs.Glyph.CHECK -> if (dark) 0.45f else 0.2f
        KeyGlyphs.Glyph.SEMICOLON -> if (dark) 0.3f else 0f
        KeyGlyphs.Glyph.PI -> if (dark) 0.3f else 0f
        KeyGlyphs.Glyph.DELTA -> if (dark) 0.2f else 0f
        KeyGlyphs.Glyph.DIGIT_2 -> if (dark) 0.4f else 0f
        KeyGlyphs.Glyph.DIGIT_6, KeyGlyphs.Glyph.DIGIT_7, KeyGlyphs.Glyph.DIGIT_9 -> if (dark) 0.35f else 0f
        // The pads' at their 1.3x: 0.3, 0.2, 0.35 and 0.3 px fitted at 50 px caps.
        KeyGlyphs.Glyph.PAD_DIGIT_2 -> if (dark) 0.39f else 0f
        KeyGlyphs.Glyph.PAD_DIGIT_6 -> if (dark) 0.26f else 0f
        KeyGlyphs.Glyph.PAD_DIGIT_7 -> if (dark) 0.455f else 0f
        KeyGlyphs.Glyph.PAD_DIGIT_9 -> if (dark) 0.39f else 0f
        else -> 0f
    }

    /** The key font's ¢ sits lower than Gboard's: raised this much more than [CAP_DY]. */
    const val CENT_DY = -0.5f

    /** Phone pad: the digit's ink centre left of the face centre ("1" too, though it has no letters). */
    const val PAD_DIGIT_DX = -22.5f

    /** Phone pad "0", wider than the other digits, sits further left to make room for its "+". */
    const val PAD_ZERO_DX = -26f

    /** Phone pad: centre of the letter group right of the face centre. */
    const val PAD_CAPTION_DX = 63.3f

    /** Phone pad letter groups' cap height (a little under the 29 px "Pause"/"Wait" captions). */
    const val PAD_CAPTION_CAP = 28f

    /** Phone pad letter groups are tracked out (em) and sit 1 px above a cap-centred baseline. */
    const val PAD_CAPTION_SPACING = 0.03f
    const val PAD_CAPTION_DY = -1f

    /**
     * The "+" beside the phone pad's 0, in the digit's colour: 25 x 25 px of ink (its outline's
     * height), its centre 4.5 px below the face centre.
     */
    const val PAD_PLUS_HEIGHT = 25.5f
    const val PAD_PLUS_DY = 4.5f

    /** Where a phone-pad digit's ink is centred, for a face centred at [faceCenterX]. */
    fun padDigitX(faceCenterX: Float, digit: String, unit: Float): Float =
        faceCenterX + (if (digit == "0") PAD_ZERO_DX else PAD_DIGIT_DX) * unit

    /** Where a phone-pad letter group is centred, for a face centred at [faceCenterX]. */
    fun padCaptionX(faceCenterX: Float, unit: Float): Float = faceCenterX + PAD_CAPTION_DX * unit

    /**
     * Gboard's ink box for a page-switch label, or null when this label is not one Gboard draws (a
     * "123" or another script's letters keep the plain modifier size). [bottomRow]: the key sits on the
     * bottom row (?123 is drawn tighter and higher there than in the third row of symbols page 2);
     * [darkModeKey]: a dark theme with Gboard's own mode-key colours (see the function of that name),
     * where Gboard's bottom-row ?123 is drawn larger.
     */
    fun modifierBox(type: KeyType, label: String, bottomRow: Boolean, darkModeKey: Boolean = false): LabelBox? = when {
        type == KeyType.TO_SYMBOLS && label == "?123" -> when {
            !bottomRow -> SYMBOLS_KEY_ROW3
            darkModeKey -> SYMBOLS_KEY_DARK
            else -> SYMBOLS_KEY
        }
        type == KeyType.TO_LETTERS && label == "ABC" -> LETTERS_KEY
        type == KeyType.TO_MORE_SYMBOLS && label == "=\\<" -> MORE_SYMBOLS_KEY
        else -> null
    }

    /**
     * Whether ?123 takes [SYMBOLS_KEY_DARK]: a [dark] theme whose ?123 has a mode-key fill of its own
     * ([modeKey] unlike [specialKey]: Clean and Dynamic Color, Gboard's #151B2C on #C0C6DC). Other dark
     * themes draw ?123 in light ink on their function key, which keeps the measured light box.
     */
    fun darkModeKey(dark: Boolean, modeKey: Int, specialKey: Int): Boolean = dark && modeKey != specialKey

    /*
     * Boxes below are what the fitter is asked for. Where that differs from Gboard's measured ink, the
     * glyphs drawn at key size (hinted, with their anti-aliased fringe) come out that much smaller:
     * measured on Robolectric's native renderer, which matched the r02 device captures pixel for pixel.
     */

    /**
     * ?123 on the bottom row: Gboard's is 86 x 33 px of ink (#151B2C on the #C0C6DC key), its centre
     * 0.5 px right of and 1.5 px below the key centre's pixel; drawn 86 x 33, 2.5% more ink.
     */
    val SYMBOLS_KEY = LabelBox(86f, 33f, dx = 0.25f, dy = -0.5f)

    /**
     * ?123 on the bottom row on dark surfaces: on the same #C0C6DC key Gboard draws it 90 x 34 px
     * (9% more ink than on light), one pixel higher; drawn 90 x 34 with the same ink.
     */
    val SYMBOLS_KEY_DARK = LabelBox(90.5f, 34f, dx = 0.25f, dy = -1f)

    /** ?123 in the third row of symbols page 2: Gboard's is 96 px wide and heavier (ink 1.18x the bottom row's). */
    val SYMBOLS_KEY_ROW3 = LabelBox(97f, 34f, stroke = 0.85f, dx = -0.5f, dy = -0.5f)

    /** ABC on the bottom row: Gboard's is 88 x 34 px on the #C0C6DC key (drawn 88 x 34), a little heavier than the face. */
    val LETTERS_KEY = LabelBox(89f, 34.5f, stroke = 0.3f, dx = -1f, dy = -1.25f)

    /**
     * =\< is drawn larger than the other page keys: 73 x 37 px, a pixel right of and 2 px above the key
     * centre (Gboard sets its "=" and "<" higher than a centred box puts them; best unaligned IoU).
     */
    val MORE_SYMBOLS_KEY = LabelBox(73f, 37f, dx = 1f, dy = -2f)

    /** The 12/34 key's two lines, their digits spaced apart (Gboard: 51 x 69 px of ink in all). */
    val NUM_KEY_TOP = LabelBox(50f, 29f, stroke = 1f, dx = 0.5f, dy = -19.5f)
    val NUM_KEY_BOTTOM = LabelBox(51f, 30f, stroke = 1f, dy = 20f)

    /** The phone pad's "* #" key: Gboard's is 75 x 41 px (drawn 76 x 40-42), a little heavier than the face. */
    val PAD_SYMBOLS_KEY = LabelBox(77f, 42f, stroke = 0.2f, dy = -0.5f)
}

/**
 * A label's ink box to reach, in reference pixels: [width] x [height] with its centre [dx], [dy] from
 * the key centre; [stroke] outlines the glyphs (reference pixels wide) for labels Gboard draws
 * heavier than the face.
 */
class LabelBox(val width: Float, val height: Float, val stroke: Float = 0f, val dx: Float = 0f, val dy: Float = 0f)

/**
 * How to draw a label so its ink fills a [LabelBox]: [textSize] gives the height, [letterSpacing] (em)
 * then the width, [stroke] (px, 0 = fill only) the weight, and the label is drawn at (key centre x +
 * [dx], key centre y + [baselineDy]) so its ink, not its advance, lands in place.
 */
class LabelFit(val textSize: Float, val letterSpacing: Float, val dx: Float, val baselineDy: Float, val stroke: Float = 0f)

/**
 * Fits labels to measured ink boxes (pure maths; the view measures the bounds with Paint).
 *
 * Android's letter spacing adds `letterSpacing * textSize` to every glyph's advance, half before and
 * half after it, so the ink grows by one spacing per gap and its centre keeps its offset from the
 * centre of the advance. An outline w wide grows the ink by w, half on each side.
 */
object LabelFitter {
    /**
     * [left]..[bottom]: the label's ink bounds relative to its origin (baseline, y down) and [advance]
     * its width, measured at [refSize] with no letter spacing; [glyphs] is its character count.
     * [targetWidth] and [targetHeight] are the ink box to reach. Ink that cannot be measured (blank
     * label) keeps [refSize].
     */
    fun fit(
        left: Float, top: Float, right: Float, bottom: Float, advance: Float, refSize: Float,
        glyphs: Int, targetWidth: Float, targetHeight: Float,
    ): LabelFit {
        val h = bottom - top
        if (h <= 0f || right <= left || refSize <= 0f) return LabelFit(refSize, 0f, 0f, 0f)
        val k = targetHeight / h
        val size = refSize * k
        val width = (right - left) * k
        val gaps = glyphs - 1
        val spacing = if (gaps > 0) (targetWidth - width) / gaps / size else 0f
        val dx = -((left + right) / 2f - advance / 2f) * k
        val baselineDy = -(top + bottom) / 2f * k
        return LabelFit(size, spacing, dx, baselineDy)
    }

    /**
     * Whole pixels by which a label's measured bounds (every touched pixel) exceed the ink box the
     * judges threshold: the anti-aliased fringe, half a pixel on each side.
     */
    const val EDGE_FRINGE = 1f

    /**
     * [fit] with its letter spacing corrected so the label's ink, measured at the drawn size as
     * [measuredWidth] bounds (fill only, every touched pixel), reaches [box]'s width.
     */
    fun respace(fit: LabelFit, measuredWidth: Float, box: LabelBox, unit: Float, glyphs: Int): LabelFit {
        val gaps = glyphs - 1
        if (gaps <= 0 || fit.textSize <= 0f || measuredWidth <= 0f) return fit
        val target = box.width * unit - fit.stroke + EDGE_FRINGE
        val spacing = fit.letterSpacing + (target - measuredWidth) / gaps / fit.textSize
        return LabelFit(fit.textSize, spacing, fit.dx, fit.baselineDy, fit.stroke)
    }

    /** [fit] to [box], whose reference pixels are [unit] view pixels each. */
    fun fit(
        left: Float, top: Float, right: Float, bottom: Float, advance: Float, refSize: Float,
        glyphs: Int, box: LabelBox, unit: Float,
    ): LabelFit {
        val stroke = box.stroke * unit
        val f = fit(left, top, right, bottom, advance, refSize, glyphs, box.width * unit - stroke, box.height * unit - stroke)
        return LabelFit(f.textSize, f.letterSpacing, f.dx + box.dx * unit, f.baselineDy + box.dy * unit, stroke)
    }
}

/**
 * Gboard's long-press panel surface: the key colour, a corner radius of 81 px at 1080 px
 * (capped to half the panel height, so a one-row panel is a pill) and a selection drawn as a circle
 * as wide as a cell (its shadow and colours: [OverlayStyle]). Lengths are dp at Gboard's 360 dp
 * reference width, scaled like key glyphs.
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
     * cell (0) in its selected look once the finger moves on: enlarged, in the selection ink, only
     * without its circle ("è 3 é" with é selected, the "3" navy; [OverlayStyle.cellInk]).
     * With nothing selected ([selected] -1: the finger is past the slide allowance and lifting types
     * nothing) every cell is plain, so the default stays visible.
     */
    fun isEnlarged(i: Int, selected: Int): Boolean = i == selected || (i == 0 && selected > 0)

    /**
     * Whether cell [i] draws its glyph in the selection ink (else the panel ink) while [selected]
     * is the selection, as Gboard does: only the default cell, and only while some cell is selected.
     */
    fun usesAccentInk(i: Int, selected: Int): Boolean = i == 0 && selected >= 0

    /** The panel pops in from [POP_IN_FROM_SCALE] and [POP_IN_FROM_ALPHA] to full over this long. */
    const val POP_IN_MS = 55L
    const val POP_IN_FROM_SCALE = 0.4f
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
     * Scale of the panel about its bottom centre, [elapsed] ms after its first frame was drawn.
     * Gboard's "e" panel (r03 rec_accent_cursor) shows about 0.43, 0.62, 0.96 and 1 in the frames 0,
     * 34, 55 and 77 ms after its first; Frog's frames after the first reach the screen about 20 ms
     * later than their clock (r03: 0.57, 0.77, 0.91 at 32, 53, 67 ms with a 75 ms curve), so this
     * curve runs that much ahead. That is display latency, not a stall: the second frame was drawn one
     * vsync after the first (its clock had moved 14 ms) but reached the screen 33 ms after it, as the
     * first frame after an idle screen goes out a vsync sooner than the steady frames behind it. The
     * same pipeline shows Gboard's frames, so the curves are matched as they reach the screen.
     * A typed choice keeps it [OverlayStyle.CLOSE_LINGER_MS] more.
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
    /** The window width these metrics were made for, before [scale]'s clamp. */
    val widthDp: Float,
    heightDp: Float,
    heightFactor: Float = 1f,
    /** The floating card's own key area ([FloatingGeometry.metrics]); null for the docked keyboard's. */
    val keyArea: KeyAreaSpec? = null,
    /** Whether the screen is landscape; the floating card passes its real screen's, its [heightDp] being scaled. */
    val landscape: Boolean = widthDp > heightDp,
) {
    val scale: Float = widthDp.coerceIn(KeyboardGeometry.MIN_WIDTH_DP, KeyboardGeometry.MAX_WIDTH_DP) / KeyboardGeometry.REF_WIDTH_DP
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
    val sidePad: Float = keyArea?.sidePad ?: px(KeyboardGeometry.SIDE_PAD_DP, scale)
    val halfGap: Float = keyArea?.halfGap ?: px(KeyboardGeometry.HALF_GAP_DP, scale)
    val halfGapDense: Float = keyArea?.let { it.halfGap * KeyboardGeometry.HALF_GAP_DENSE_DP / KeyboardGeometry.HALF_GAP_DP }
        ?: px(KeyboardGeometry.HALF_GAP_DENSE_DP, scale)
    val radius: Float = px(KeyboardGeometry.KEY_RADIUS_DP, min(scale, rowScale))
    val topShadow: Float = px(KeyboardGeometry.TOP_SHADOW_DP, 1f)

    val keyRows = RowSpec(
        topPad = px(KeyboardGeometry.KEY_TOP_PAD_DP, rowScale),
        face = px(KeyboardGeometry.KEY_FACE_DP, rowScale),
        gap = px(KeyboardGeometry.KEY_GAP_DP, rowScale) * (keyArea?.rowGapFactor ?: 1f),
        bottomExtra = if (keyArea?.bottomRowExtra == false) 0f else px(KeyboardGeometry.KEY_BOTTOM_EXTRA_DP, rowScale),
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
