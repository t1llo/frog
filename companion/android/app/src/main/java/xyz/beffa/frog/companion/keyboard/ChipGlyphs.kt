package xyz.beffa.frog.companion.keyboard

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import java.util.EnumMap

/**
 * Glyphs of the strip's chip and the clipboard panel, drawn by Frog (no third-party artwork) to
 * Gboard's measured sizes. Each is built once in a 24-unit box as a fill path and a stroke path; a
 * chip draws them in an 18 dp box, where a 2-unit stroke is Gboard's 1.5 dp line and the board is
 * 45 px square at 3x.
 *
 * - [Kind.CLIP]: a clipboard with three lines of text (two long, one short) under its clasp.
 * - [Kind.LINK]: the same board with its lower right corner given over to a chain link, for URLs.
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
                // The board's top edge stops under the clasp, so the clasp's ring stays open.
                stroke.moveTo(14.4f, 3f)
                stroke.lineTo(19.2f, 3f)
                r.set(17.4f, 3f, 21f, 6.6f)
                stroke.arcTo(r, 270f, 90f, false)
                stroke.lineTo(21f, 19.2f)
                r.set(17.4f, 17.4f, 21f, 21f)
                stroke.arcTo(r, 0f, 90f, false)
                stroke.lineTo(4.8f, 21f)
                r.set(3f, 17.4f, 6.6f, 21f)
                stroke.arcTo(r, 90f, 90f, false)
                stroke.lineTo(3f, 4.8f)
                r.set(3f, 3f, 6.6f, 6.6f)
                stroke.arcTo(r, 180f, 90f, false)
                stroke.lineTo(9.6f, 3f)
                clasp(fill, r)
                stroke.moveTo(7.6f, 7.6f); stroke.lineTo(16.4f, 7.6f)
                stroke.moveTo(7.6f, 12f); stroke.lineTo(16.4f, 12f)
                stroke.moveTo(7.6f, 16.4f); stroke.lineTo(13.2f, 16.4f)
            }
            Kind.LINK -> {
                // The board, open at its lower right where the link sits.
                stroke.moveTo(7f, 21f)
                stroke.lineTo(4.8f, 21f)
                r.set(3f, 17.4f, 6.6f, 21f)
                stroke.arcTo(r, 90f, 90f, false)
                stroke.lineTo(3f, 4.8f)
                r.set(3f, 3f, 6.6f, 6.6f)
                stroke.arcTo(r, 180f, 90f, false)
                stroke.lineTo(9.6f, 3f)
                stroke.moveTo(14.4f, 3f)
                stroke.lineTo(19.2f, 3f)
                r.set(17.4f, 3f, 21f, 6.6f)
                stroke.arcTo(r, 270f, 90f, false)
                stroke.lineTo(21f, 11f)
                clasp(fill, r)
                // Two open loops and the bar between them.
                stroke.moveTo(14.4f, 14.8f)
                stroke.lineTo(12.4f, 14.8f)
                r.set(9.6f, 14.8f, 15.2f, 20.4f)
                stroke.arcTo(r, 270f, -180f, false)
                stroke.lineTo(14.4f, 20.4f)
                stroke.moveTo(17.6f, 14.8f)
                stroke.lineTo(19.6f, 14.8f)
                r.set(16.8f, 14.8f, 22.4f, 20.4f)
                stroke.arcTo(r, 270f, 180f, false)
                stroke.lineTo(17.6f, 20.4f)
                stroke.moveTo(14.2f, 17.6f); stroke.lineTo(17.8f, 17.6f)
                return Glyph(fill, stroke, 1.8f)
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

    /** The clasp on the board's top edge: a rounded tab with a punched ring. */
    private fun clasp(fill: Path, r: RectF) {
        r.set(8.8f, 0.9f, 15.2f, 4.6f)
        fill.addRoundRect(r, 1.4f, 1.4f, Path.Direction.CW)
        fill.addCircle(12f, 2.5f, 0.8f, Path.Direction.CW)
    }

    private const val MAC_SCALE = 1.16f
}
