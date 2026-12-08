package xyz.beffa.frog.companion.keyboard

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import java.util.EnumMap

/**
 * Glyphs of the strip's chip and the clipboard panel, drawn by Frog (no third-party artwork) to
 * Gboard's measured sizes. Each is built once in a 24-unit box as a fill path and a stroke path; a
 * chip draws them in an 18 dp box (54 px at 3x, 2.25 px per unit), where a 2-unit stroke is Gboard's
 * 1.5 dp line.
 *
 * - [Kind.CLIP]: a clipboard with three lines of text (two long, one short) under a domed clip with a
 *   punched hole ([ClipBoardShape]).
 * - [Kind.LINK]: the same board and clip with its lower right corner given over to a chain link, for URLs.
 * - [Kind.UNDO]: a U-turn arrow pointing back to the left.
 * - [Kind.TOGGLE_OFF] / [Kind.TOGGLE_ON]: the clipboard's on/off switch, a capsule with its knob left or right.
 * - [Kind.MAC]: Frog's Mac glyph (from [ToolbarIcons]).
 */
object ChipGlyphs {
    enum class Kind { CLIP, LINK, UNDO, TOGGLE_OFF, TOGGLE_ON, MAC }

    private class Glyph(val fill: Path?, val stroke: Path?, val strokeUnits: Float)

    private val glyphs = EnumMap<Kind, Glyph>(Kind::class.java)

    fun forChip(kind: Strip.ChipKind): Kind = when (kind) {
        Strip.ChipKind.CLIP -> Kind.CLIP
        Strip.ChipKind.LINK -> Kind.LINK
        Strip.ChipKind.MAC -> Kind.MAC
        Strip.ChipKind.UNDO -> Kind.UNDO
    }

    /** Draws [kind] centred on ([cx], [cy]) in a [boxPx] square, tinted [color]. Allocates nothing once built. */
    fun draw(canvas: Canvas, kind: Kind, cx: Float, cy: Float, boxPx: Float, color: Int, paint: Paint) {
        if (kind == Kind.MAC) {
            // The Mac glyph's laptop fills less of its box than the boards do of theirs.
            ToolbarIcons.draw(canvas, ToolbarIcons.Kind.MAC, cx, cy, boxPx * MAC_SCALE, color, paint)
            return
        }
        val g = glyphs.getOrPut(kind) { build(kind) }
        val s = boxPx / 24f
        canvas.save()
        canvas.translate(cx - boxPx / 2f, cy - boxPx / 2f)
        canvas.scale(s, s)
        paint.color = color
        paint.strokeCap = Paint.Cap.ROUND
        paint.strokeJoin = Paint.Join.ROUND
        if (g.fill != null) {
            paint.style = Paint.Style.FILL
            canvas.drawPath(g.fill, paint)
        }
        if (g.stroke != null) {
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = g.strokeUnits
            canvas.drawPath(g.stroke, paint)
        }
        canvas.restore()
        paint.style = Paint.Style.FILL
    }

    private fun build(kind: Kind): Glyph {
        val fill = Path().apply { fillType = Path.FillType.EVEN_ODD }
        val stroke = Path()
        val r = RectF()
        when (kind) {
            Kind.CLIP -> {
                val c = ClipBoardShape
                board(stroke, r, openLowerRight = false)
                val shape = clip(r)
                // The lines are square-ended bars, not strokes.
                for (i in 0 until 3) {
                    val right = if (i == 2) c.SHORT_LINE_RIGHT else c.LINE_RIGHT
                    val top = c.LINE_TOP + i * c.LINE_PITCH
                    r.set(u(c.LINE_LEFT), u(top), u(right), u(top + c.LINE_HEIGHT))
                    shape.addRect(r, Path.Direction.CW)
                }
                return Glyph(shape, stroke, u(c.STROKE))
            }
            Kind.LINK -> {
                // The board, open at its lower right where the link sits.
                board(stroke, r, openLowerRight = true)
                val shape = clip(r)
                // Two open loops and the bar between them, in the board's lower right.
                val dy = LINK_DY
                stroke.moveTo(14.4f, 14.8f + dy)
                stroke.lineTo(12.4f, 14.8f + dy)
                r.set(9.6f, 14.8f + dy, 15.2f, 20.4f + dy)
                stroke.arcTo(r, 270f, -180f, false)
                stroke.lineTo(14.4f, 20.4f + dy)
                stroke.moveTo(17.6f, 14.8f + dy)
                stroke.lineTo(19.6f, 14.8f + dy)
                r.set(16.8f, 14.8f + dy, 22.4f, 20.4f + dy)
                stroke.arcTo(r, 270f, 180f, false)
                stroke.lineTo(17.6f, 20.4f + dy)
                stroke.moveTo(14.2f, 17.6f + dy); stroke.lineTo(17.8f, 17.6f + dy)
                return Glyph(shape, stroke, 1.8f)
            }
            Kind.UNDO -> {
                stroke.moveTo(8.9f, 4.4f)
                stroke.lineTo(4.2f, 9.1f)
                stroke.lineTo(8.9f, 13.8f)
                stroke.moveTo(4.6f, 9.1f)
                stroke.lineTo(15f, 9.1f)
                r.set(10.1f, 9.1f, 19.9f, 18.9f)
                stroke.arcTo(r, 270f, 180f, false)
                stroke.lineTo(7.2f, 18.9f)
            }
            Kind.TOGGLE_OFF, Kind.TOGGLE_ON -> {
                r.set(2f, 7f, 22f, 17f)
                stroke.addRoundRect(r, 5f, 5f, Path.Direction.CW)
                fill.addCircle(if (kind == Kind.TOGGLE_ON) 17f else 7f, 12f, 2.85f, Path.Direction.CW)
            }
            Kind.MAC -> Unit
        }
        return Glyph(fill.takeUnless { it.isEmpty }, stroke.takeUnless { it.isEmpty }, 2f)
    }

    /** [ClipBoardShape]'s px (at 3x, from the 54 px box's corner) in the glyph's 24-unit box. */
    private fun u(px: Float): Float = px / ClipBoardShape.PX_PER_UNIT

    /**
     * The board's outline as a stroke centre line, round-cornered. Its top edge stops under the clip's
     * bar on both sides of the hole (the bar covers the gap); [openLowerRight] leaves the lower right
     * corner open for the link.
     */
    private fun board(stroke: Path, r: RectF, openLowerRight: Boolean) {
        val c = ClipBoardShape
        val left = u(c.BOARD_LEFT)
        val top = u(c.BOARD_TOP)
        val right = u(c.BOARD_RIGHT)
        val bottom = u(c.BOARD_BOTTOM)
        val d = 2f * u(c.BOARD_RADIUS)
        stroke.moveTo(u(c.TOP_GAP_RIGHT), top)
        stroke.lineTo(right - d / 2f, top)
        r.set(right - d, top, right, top + d)
        stroke.arcTo(r, 270f, 90f, false)
        if (openLowerRight) {
            stroke.lineTo(right, top + LINK_RIGHT_SIDE)
            stroke.moveTo(left + LINK_BOTTOM_SIDE, bottom)
        } else {
            stroke.lineTo(right, bottom - d / 2f)
            r.set(right - d, bottom - d, right, bottom)
            stroke.arcTo(r, 0f, 90f, false)
        }
        stroke.lineTo(left + d / 2f, bottom)
        r.set(left, bottom - d, left + d, bottom)
        stroke.arcTo(r, 90f, 90f, false)
        stroke.lineTo(left, top + d / 2f)
        r.set(left, top, left + d, top + d)
        stroke.arcTo(r, 180f, 90f, false)
        stroke.lineTo(u(c.TOP_GAP_LEFT), top)
    }

    /** The clip on the board's top edge: a dome over a square-cornered bar, a round hole through both. */
    private fun clip(r: RectF): Path {
        val c = ClipBoardShape
        val shape = Path()
        shape.addCircle(u(c.CLIP_X), u(c.DOME_Y), u(c.DOME_RADIUS), Path.Direction.CW)
        val bar = Path()
        r.set(u(c.BAR_LEFT), u(c.BAR_TOP), u(c.BAR_RIGHT), u(c.BAR_BOTTOM))
        bar.addRect(r, Path.Direction.CW)
        shape.op(bar, Path.Op.UNION)
        val hole = Path()
        hole.addCircle(u(c.CLIP_X), u(c.HOLE_Y), u(c.HOLE_RADIUS), Path.Direction.CW)
        shape.op(hole, Path.Op.DIFFERENCE)
        return shape
    }

    private const val MAC_SCALE = 1.16f
    /** The link glyph's chain sits this much lower than it did on the former, shorter board. */
    private const val LINK_DY = 1.1f
    /**
     * How far the link glyph's board runs down its right side and along its bottom (units): its ends
     * stay 2 and 0.8 units clear of the chain, as on the former board.
     */
    private const val LINK_RIGHT_SIDE = 8f
    private const val LINK_BOTTOM_SIDE = 3.2f
}

/**
 * Frog's clipboard for the clip chip, drawn to the measurements of Gboard's chip glyph in clip_strip
 * (3x captures; the docked chip at x 345..733): in px from the corner of the 54 px box the chip draws
 * glyphs in (centred 41.5 px into the chip and on its middle, so at x 359.5, y 1554), and in
 * [ChipGlyphs]' 24-unit box divided by [PX_PER_UNIT]. Gboard's board outline spans x 365.75..408.25,
 * y 1561..1606 with a 4.5 px line and 6 px outer corners; its clip is a dome (x 380..394, up to y
 * 1556) over a 20 x 10 px bar (x 377..397, down to y 1571) with a 4.9 px hole; three 4.25 px lines
 * start at x 377, 20, 20 and 14 px long, 8 px apart from y 1576.75.
 */
object ClipBoardShape {
    const val PX_PER_UNIT = 54f / 24f

    /** The board outline's centre line and line width. */
    const val BOARD_LEFT = 8.5f
    const val BOARD_TOP = 9.25f
    const val BOARD_RIGHT = 46.5f
    const val BOARD_BOTTOM = 49.75f
    const val BOARD_RADIUS = 3.75f
    const val STROKE = 4.5f

    /** Where the top edge stops under the clip's bar, either side of the hole. */
    const val TOP_GAP_LEFT = 20.25f
    const val TOP_GAP_RIGHT = 34.65f

    /** The clip: its dome and hole centred on [CLIP_X], the bar from the board's top edge down. */
    const val CLIP_X = 27.5f
    const val DOME_Y = 9.6f
    const val DOME_RADIUS = 7.55f
    const val BAR_LEFT = 17.5f
    const val BAR_TOP = 7f
    const val BAR_RIGHT = 37.5f
    const val BAR_BOTTOM = 17f
    const val HOLE_Y = 9.5f
    const val HOLE_RADIUS = 2.45f

    /** The three lines of text. */
    const val LINE_LEFT = 17.5f
    const val LINE_RIGHT = 37.5f
    const val SHORT_LINE_RIGHT = 31.5f
    const val LINE_TOP = 22.75f
    const val LINE_PITCH = 8f
    const val LINE_HEIGHT = 4.25f
}
