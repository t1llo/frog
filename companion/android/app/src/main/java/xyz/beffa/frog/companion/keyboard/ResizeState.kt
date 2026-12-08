package xyz.beffa.frog.companion.keyboard

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.min

/**
 * Gboard's Resize mode as a pure model: the live keyboard under a scrim, framed, with a tab on its top
 * edge (the key rows' height), one on its bottom edge (the lift above the navigation bar, the top
 * staying put) and Reset, Move and Done buttons. Move drags the whole keyboard up or down, its height
 * kept. Floating, the bottom tab gives way to tabs on the side edges (the card's width) and Move
 * drags the card itself, which [FloatingState] handles.
 *
 * Drags are measured from where they began; [scale] (a [KeyboardResize] factor) and [liftDp] change
 * live and are kept by [save] whatever ends the mode (Done, hiding the keyboard).
 */
class ResizeState(
    val floating: Boolean,
    scale: Float,
    liftDp: Float,
    /** px per dp, to turn drags into the lift's dp. */
    private val density: Float,
    /** Floating only: the card's width as a fraction of the window ([FloatingState.widthFraction]). */
    widthFraction: Float = Float.NaN,
) {
    enum class Handle { NONE, TOP, BOTTOM, LEFT, RIGHT, MOVE }

    /**
     * Where Resize mode keeps what it changes. The floating card keeps a height of its own, as Gboard
     * does: resizing one never resizes the other.
     */
    interface Store {
        var heightScale: Float
        var floatingHeightScale: Float
        var resizeLiftDp: Float

        /** The height Resize starts from and keeps, docked or [floating]. */
        fun scale(floating: Boolean): Float = if (floating) floatingHeightScale else heightScale
    }

    var scale: Float = KeyboardResize.clamp(scale)
        private set
    var liftDp: Float = if (floating) 0f else clampLift(liftDp)
        private set
    var widthFraction: Float = if (floating) FloatingState.clampWidth(widthFraction) else Float.NaN
        private set

    private val openScale = this.scale
    private val openLift = this.liftDp

    /** True when the height or the lift differs from when Resize opened (the width is kept as it changes). */
    val changed: Boolean get() = scale != openScale || liftDp != openLift

    var handle = Handle.NONE
        private set
    private var startScale = 1f
    private var startLift = 0f
    private var startWidth = 1f
    private var startRows = 0

    /**
     * A drag on [h] begins with the key rows [rowsPx] tall (at [scale]). A handle this mode does not
     * have (the bottom tab floating, the side tabs docked) starts nothing.
     */
    fun begin(h: Handle, rowsPx: Int) {
        handle = when (h) {
            Handle.BOTTOM -> if (floating) Handle.NONE else h
            Handle.LEFT, Handle.RIGHT -> if (floating) h else Handle.NONE
            else -> h
        }
        startScale = scale
        startLift = liftDp
        startWidth = widthFraction
        startRows = rowsPx
    }

    /**
     * The finger moved [dxPx] right and [upPx] up since the drag began, in a window [rootWidth] px
     * wide. True when the height or the lift changed (the width is read from [widthFraction]).
     */
    fun drag(dxPx: Float, upPx: Float, rootWidth: Int = 0): Boolean {
        val before = scale
        val beforeLift = liftDp
        when (handle) {
            Handle.TOP -> scale = KeyboardResize.scaleForDrag(startScale, startRows, upPx)
            Handle.BOTTOM -> dragBottom(upPx)
            Handle.MOVE -> if (!floating) liftDp = clampLift(startLift + upPx / density)
            Handle.LEFT -> widthFraction = FloatingState.widthForDrag(startWidth, -dxPx, rootWidth)
            Handle.RIGHT -> widthFraction = FloatingState.widthForDrag(startWidth, dxPx, rootWidth)
            Handle.NONE -> Unit
        }
        return scale != before || liftDp != beforeLift
    }

    /**
     * The bottom edge follows the finger with the top kept: the rows lose what the lift gains, within
     * both ranges (snapping to the normal height like the top tab).
     */
    private fun dragBottom(upPx: Float) {
        if (startRows <= 0 || density <= 0f) return
        var s = KeyboardResize.scaleForDrag(startScale, startRows, -upPx)
        val risePx = startRows - startRows * s / startScale
        val lift = clampLift(startLift + risePx / density)
        if (lift != startLift + risePx / density) {
            // The lift ran out of room: the rows only give up what it could take.
            s = KeyboardResize.clamp(startScale * (startRows - (lift - startLift) * density) / startRows)
        }
        scale = s
        liftDp = lift
    }

    /** The drag ended (lifted or cancelled); what it set stays. */
    fun end() {
        handle = Handle.NONE
    }

    /** Back to Gboard's normal height and lift (and width, floating). True when anything changed. */
    fun reset(): Boolean {
        val was = scale != KeyboardResize.DEFAULT_SCALE || liftDp != 0f ||
            (floating && widthFraction != FloatingState.DEFAULT_WIDTH)
        handle = Handle.NONE
        scale = KeyboardResize.DEFAULT_SCALE
        liftDp = 0f
        if (floating) widthFraction = FloatingState.DEFAULT_WIDTH
        return was
    }

    /**
     * Keeps the height (the docked or the floating one) and the lift in [store]; true when they differ
     * from when Resize opened.
     */
    fun save(store: Store): Boolean {
        if (store.scale(floating) != scale) {
            if (floating) store.floatingHeightScale = scale else store.heightScale = scale
        }
        if (!floating && store.resizeLiftDp != liftDp) store.resizeLiftDp = liftDp
        return changed
    }

    companion object {
        /** Highest lift above the navigation bar the bottom tab and Move reach. */
        const val MAX_LIFT_DP = 120f

        fun clampLift(dp: Float): Float = if (dp.isNaN()) 0f else dp.coerceIn(0f, MAX_LIFT_DP)
    }
}

/**
 * Where Resize mode draws, for a frame [width] x [height] px over the keyboard (docked: the keyboard
 * above its navigation band; floating: the card), [unit] px per Gboard reference px (1080 px wide).
 *
 * Measured on Gboard docked (panel_resize, frame x 0-1079, y 1515-2266): a 6 px stroke with 45 px
 * outer corners, its straight top and bottom runs between x 96 and 983 drawn twice; 36 px half-disc
 * tabs centred 4.5 px inside the top and bottom edges; three buttons on the frame's middle, 222 px
 * apart: Reset and Done 156 px rounded squares (60 px corners), Move a 144 px circle.
 */
class ResizeLayout(val width: Float, val height: Float, val unit: Float, val floating: Boolean, cornerPx: Float = Float.NaN) {
    enum class Target { NONE, RESET, MOVE, DONE, TOP, BOTTOM, LEFT, RIGHT }

    val stroke = STROKE_REF * unit

    /** The stroke's outer corner radius: the card's corners floating. */
    val outerCorner = if (cornerPx.isNaN()) CORNER_REF * unit else cornerPx

    /** The straight top and bottom runs drawn a second time, from [doubleLeft] to [doubleRight]. */
    val doubleLeft = DOUBLE_INSET_REF * unit
    val doubleRight = width - DOUBLE_INSET_REF * unit

    val tabRadius = TAB_RADIUS_REF * unit
    val tabInset = TAB_INSET_REF * unit
    val centerX = width / 2f
    val centerY = height / 2f

    /** The buttons' spacing: Gboard's 222 px, closer on a narrow card so Reset and Done clear the side tabs. */
    val spacing = min(SPACING_REF * unit, centerX - (SQUARE_REF / 2f + TAB_RADIUS_REF + 18f) * unit)
        .coerceAtLeast(((SQUARE_REF + MOVE_REF) / 2f + 6f) * unit)
    val resetX = centerX - spacing
    val doneX = centerX + spacing
    val square = SQUARE_REF * unit
    val squareCorner = SQUARE_CORNER_REF * unit
    val moveRadius = MOVE_REF * unit / 2f

    private val slop = SLOP_REF * unit
    private val edge = EDGE_REF * unit

    /** What a touch at ([x], [y]) in the frame grabs: a button first, then an edge (tab) zone. */
    fun hit(x: Float, y: Float): Target {
        val half = square / 2f + slop
        if (abs(y - centerY) <= half) {
            if (abs(x - resetX) <= half) return Target.RESET
            if (abs(x - doneX) <= half) return Target.DONE
        }
        if (hypot(x - centerX, y - centerY) <= moveRadius + slop) return Target.MOVE
        return when {
            y < edge -> Target.TOP
            !floating && y > height - edge -> Target.BOTTOM
            floating && x < edge -> Target.LEFT
            floating && x > width - edge -> Target.RIGHT
            else -> Target.NONE
        }
    }

    companion object {
        const val STROKE_REF = 6f
        const val CORNER_REF = 45f
        const val DOUBLE_INSET_REF = 96f
        const val TAB_RADIUS_REF = 36f
        const val TAB_INSET_REF = 4.5f
        const val SPACING_REF = 222f
        const val SQUARE_REF = 156f
        const val SQUARE_CORNER_REF = 60f
        const val MOVE_REF = 144f
        const val SLOP_REF = 8f

        /** How far in from an edge a touch still grabs it: a tab's depth and then some. */
        const val EDGE_REF = 54f
    }
}

/**
 * Resize mode's colours, from the Material roles Gboard uses: the scrim is surface bright at about
 * 80%, the frame and tabs primary (the frame at 80%), Reset and Done primary container with
 * on-primary-container glyphs, Move surface container highest (light) or surface container (dark)
 * with on-surface. [fallback] holds Gboard's baseline values, measured on panel_resize.
 */
data class ResizeColors(
    val scrim: Int,
    val primary: Int,
    val container: Int,
    val onContainer: Int,
    val moveFill: Int,
    val moveGlyph: Int,
) {
    companion object {
        /** The frame stroke's alpha over the scrim (#475D92 reads #6B7BA8, twice #4E6397). */
        const val STROKE_ALPHA = 0xCC

        /** The scrim's alpha: the keyboard shows through at a fifth (#EEEDF4 reads #F8F6FD). */
        fun scrimAlpha(dark: Boolean): Int = if (dark) 0xCF else 0xCC

        fun fallback(dark: Boolean): ResizeColors = if (dark) {
            ResizeColors(
                scrim = 0xFF38393F.toInt(),
                primary = 0xFFB0C6FF.toInt(),
                container = 0xFF2F4578.toInt(),
                onContainer = 0xFFD9E2FF.toInt(),
                moveFill = 0xFF1E1F25.toInt(),
                moveGlyph = 0xFFE2E2E9.toInt(),
            )
        } else {
            ResizeColors(
                scrim = 0xFFFAF8FF.toInt(),
                primary = 0xFF475D92.toInt(),
                container = 0xFFD9E2FF.toInt(),
                onContainer = 0xFF2F4578.toInt(),
                moveFill = 0xFFE2E2E9.toInt(),
                moveGlyph = 0xFF1A1B20.toInt(),
            )
        }
    }
}
