package xyz.beffa.frog.companion.keyboard

import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import java.util.EnumMap

/**
 * Glyphs for the top bar, the features menu and its panels. Drawn by Frog (no third-party artwork),
 * sized to Gboard's measurements: a toolbar glyph spans 20 of the 24 box units, so a 22.4 dp box
 * gives Gboard's 18.7 dp glyph with a 2 unit (about 1.9 dp) stroke.
 *
 * Each glyph is built once, in 24-unit space, as a fill path and a stroke path; drawing only
 * scales the canvas, so nothing is allocated per frame.
 */
object ToolbarIcons {
    enum class Kind {
        GRID, CLIPBOARD, CLIP_PLAIN, CLIP_LINK, GEAR, PALETTE, ONE_HANDED, TEXT_EDITING, RESIZE, EMOJI,
        UNDO, GLOBE, MAC, BACK, PENCIL, PIN, PIN_FILLED, TRASH, CHECK, CHEVRON_UP, CHEVRON_DOWN,
        CHEVRON_LEFT, CHEVRON_RIGHT, HOME, END, BACKSPACE, EXPAND, COPY, SELECT_ALL, CLOSE, KEYBOARD,
        FLOATING, FLOATING_OFF, PENCIL_FILLED, SEND_TO_MAC, MAC_ADD, OPEN_APP,
    }

    /**
     * [tool]'s glyph. While the floating keyboard is on ([floatingOn]) its tile shows the same glyph
     * crossed out, as Gboard's does: tapping it docks the keyboard again.
     */
    fun forTool(tool: ToolbarTool, floatingOn: Boolean = false): Kind = when (tool) {
        ToolbarTool.ONE_HANDED -> Kind.ONE_HANDED
        ToolbarTool.TEXT_EDITING -> Kind.TEXT_EDITING
        ToolbarTool.FLOATING -> if (floatingOn) Kind.FLOATING_OFF else Kind.FLOATING
        ToolbarTool.RESIZE -> Kind.RESIZE
        ToolbarTool.EMOJI -> Kind.EMOJI
        ToolbarTool.UNDO -> Kind.UNDO
        ToolbarTool.LANGUAGES -> Kind.GLOBE
        ToolbarTool.MAC -> Kind.MAC
        ToolbarTool.CLIPBOARD -> Kind.CLIPBOARD
        ToolbarTool.SETTINGS -> Kind.GEAR
        ToolbarTool.THEME -> Kind.PALETTE
    }

    private class Glyph(val fill: Path?, val stroke: Path?, val strokeUnits: Float)

    private val glyphs = EnumMap<Kind, Glyph>(Kind::class.java)

    /** Draws [kind] centred on ([cx], [cy]) in a [boxPx] square, tinted [color]. */
    fun draw(canvas: Canvas, kind: Kind, cx: Float, cy: Float, boxPx: Float, color: Int, paint: Paint) {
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
        val fill = Path()
        val stroke = Path()
        var units = 2f
        val r = RectF()
        fun rr(l: Float, t: Float, rt: Float, b: Float, rad: Float, p: Path = stroke) {
            r.set(l, t, rt, b)
            p.addRoundRect(r, rad, rad, Path.Direction.CW)
        }
        fun line(vararg pts: Float, p: Path = stroke) {
            p.moveTo(pts[0], pts[1])
            var i = 2
            while (i < pts.size) {
                p.lineTo(pts[i], pts[i + 1])
                i += 2
            }
        }
        when (kind) {
            Kind.GRID -> {
                // Four outlined rounded squares 17.1 units across: on Gboard's 34 dp disc a 48 px
                // glyph at 3x, each square 21 px with a 5 px outline and 6 px between them.
                val half = GRID_STROKE / 2f
                val a = 3.43f + half
                val b = 10.93f - half
                val c = 13.07f + half
                val d = 20.57f - half
                rr(a, a, b, b, GRID_RADIUS); rr(c, a, d, b, GRID_RADIUS)
                rr(a, c, b, d, GRID_RADIUS); rr(c, c, d, d, GRID_RADIUS)
                units = GRID_STROKE
            }
            Kind.CLIPBOARD -> {
                // Gboard's board is 48 x 56 px at 3x: a 1.75 unit outline, the clasp on top and three
                // square-ended lines, the last one short.
                rr(4.68f, 5.02f, 19.32f, 20.88f, 1.3f)
                units = 1.75f
                rr(8.25f, 4.6f, 15.85f, 8.05f, 0.5f, fill)
                fill.addCircle(12f, 4.4f, 2.35f, Path.Direction.CW)
                rr(8.25f, 10.38f, 15.85f, 11.98f, 0f, fill)
                rr(8.25f, 13.45f, 15.85f, 15.05f, 0f, fill)
                rr(8.25f, 16.62f, 13.75f, 18.22f, 0f, fill)
            }
            Kind.CLIP_PLAIN -> {
                // The plain clipboard of Gboard's second clipboard tip, fitted to it at the tips' 14 dp
                // (32 x 39 px at 3x): a 2 unit board, a tab hanging from its top edge and a ring on
                // top with a hole through it.
                val body = Path()
                r.set(4f - 1.015f, 2.98f - 1.015f, 20f + 1.015f, 21.02f + 1.015f)
                body.addRoundRect(r, 2.515f, 2.515f, Path.Direction.CW)
                val inside = Path()
                r.set(4f + 1.015f, 2.98f + 1.015f, 20f - 1.015f, 21.02f - 1.015f)
                inside.addRoundRect(r, 0.485f, 0.485f, Path.Direction.CW)
                body.op(inside, Path.Op.DIFFERENCE)
                val clasp = Path()
                r.set(6.98f, 2f, 17.02f, 7.05f)
                clasp.addRoundRect(r, 0.5f, 0.5f, Path.Direction.CW)
                clasp.addCircle(12f, 2.8f, 2.5f, Path.Direction.CW)
                body.op(clasp, Path.Op.UNION)
                body.op(Path().apply { addCircle(12f, 2.75f, 0.8f, Path.Direction.CW) }, Path.Op.DIFFERENCE)
                return Glyph(body, null, units)
            }
            Kind.CLIP_LINK -> {
                line(8.4f, 21f, 5.2f, 21f, 4f, 19.8f, 4f, 5.6f, 5.2f, 4.4f, 18.8f, 4.4f, 20f, 5.6f, 20f, 10.6f)
                clipTab(fill, r)
                rr(9.4f, 13.6f, 16.2f, 18.8f, 2.6f)
                rr(13.8f, 13.6f, 20.6f, 18.8f, 2.6f)
                units = 1.8f
            }
            Kind.GEAR -> {
                // Six short rounded teeth around a disc with a round hole, 48 x 50 px at 3x like
                // Gboard's cog.
                val body = Path().apply { addCircle(12f, 12f, 6.95f, Path.Direction.CW) }
                val tooth = Path()
                val m = Matrix()
                for (i in 0 until 6) {
                    tooth.reset()
                    r.set(9.5f, 3.07f, 14.5f, 7.5f)
                    tooth.addRoundRect(r, 1f, 1f, Path.Direction.CW)
                    m.setRotate(i * 60f, 12f, 12f)
                    tooth.transform(m)
                    body.op(tooth, Path.Op.UNION)
                }
                val hole = Path().apply { addCircle(12f, 12f, 3.5f, Path.Direction.CW) }
                body.op(hole, Path.Op.DIFFERENCE)
                fill.set(body)
                return Glyph(fill, null, units)
            }
            Kind.PALETTE -> {
                // A disc 50 px across at 3x (Gboard's palette size) with a bite and four wells.
                val body = Path().apply { addCircle(12f, 12f, 8.93f, Path.Direction.CW) }
                val notch = Path().apply { addCircle(18.6f, 17.9f, 4.1f, Path.Direction.CW) }
                body.op(notch, Path.Op.DIFFERENCE)
                val wells = Path().apply {
                    addCircle(7.62f, 11.91f, 1.5f, Path.Direction.CW)
                    addCircle(9.77f, 7.8f, 1.5f, Path.Direction.CW)
                    addCircle(14.59f, 7.8f, 1.5f, Path.Direction.CW)
                    addCircle(16.91f, 11.64f, 1.5f, Path.Direction.CW)
                }
                body.op(wells, Path.Op.DIFFERENCE)
                fill.set(body)
                return Glyph(fill, null, units)
            }
            Kind.ONE_HANDED -> {
                // A screen held in a right hand whose thumb reaches across it: a heavy frame, open at
                // the bottom right where the hand wraps round it. Fitted to Gboard's One-handed tile
                // glyph (50 x 50 px at 3x on the menu's 20 dp box), drawn as one filled shape.
                val frame = Path()
                r.set(2.27f, 2.09f, 19.6f, 20.8f)
                frame.addRoundRect(r, 1.32f, 1.32f, Path.Direction.CW)
                val inside = Path()
                r.set(4.18f, 4f, 17.52f, 18.89f)
                inside.addRoundRect(r, 0.6f, 0.6f, Path.Direction.CW)
                frame.op(inside, Path.Op.DIFFERENCE)
                // The frame's bottom edge stops short of the hand, with a rounded end.
                frame.op(Path().apply { addRect(10.4f, 17.6f, 24f, 24f, Path.Direction.CW) }, Path.Op.DIFFERENCE)
                val end = Path()
                r.set(8f, 18.89f, 12.52f, 20.8f)
                end.addRoundRect(r, 0.96f, 0.96f, Path.Direction.CW)
                frame.op(end, Path.Op.UNION)
                val hand = Path().apply {
                    moveTo(19.6f, 2.56f)
                    lineTo(21.64f, 12f)
                    lineTo(21.68f, 20.64f)
                    quadTo(21.68f, 21.92f, 20.4f, 21.92f)
                    lineTo(16.8f, 21.92f)
                    cubicTo(15f, 21.84f, 13.48f, 19.8f, 13.4f, 17.2f)
                    // The thumb, its tip at the upper left.
                    lineTo(9.16f, 12.24f)
                    cubicTo(8.55f, 11.4f, 8.55f, 9.3f, 9.75f, 9.1f)
                    quadTo(10f, 9.1f, 10.24f, 9.3f)
                    lineTo(15.36f, 13.12f)
                    quadTo(16.24f, 13.68f, 16.8f, 12.48f)
                    quadTo(17.52f, 11.28f, 17.52f, 10f)
                    lineTo(17.52f, 2.09f)
                    lineTo(18.4f, 2.09f)
                    close()
                }
                frame.op(hand, Path.Op.UNION)
                return Glyph(frame, null, units)
            }
            Kind.TEXT_EDITING -> {
                line(12f, 4f, 12f, 20f)
                line(9.2f, 4f, 14.8f, 4f)
                line(9.2f, 20f, 14.8f, 20f)
                fill.moveTo(2.2f, 12f); fill.lineTo(6.2f, 8.4f); fill.lineTo(6.2f, 15.6f); fill.close()
                fill.moveTo(21.8f, 12f); fill.lineTo(17.8f, 8.4f); fill.lineTo(17.8f, 15.6f); fill.close()
            }
            Kind.RESIZE -> {
                // A wide rounded frame with L marks in two opposite corners: the keyboard's edges
                // moving. 60 x 50 px on the menu's 20 dp tile at 3x, like Gboard's Resize tile.
                rr(1f, 3f, 23f, 21f, 1.4f)
                fill.addRect(4.6f, 6.6f, 10f, 8.6f, Path.Direction.CW)
                fill.addRect(4.6f, 8.6f, 6.6f, 12f, Path.Direction.CW)
                fill.addRect(14f, 15.4f, 19.4f, 17.4f, Path.Direction.CW)
                fill.addRect(17.4f, 12f, 19.4f, 15.4f, Path.Direction.CW)
            }
            Kind.SELECT_ALL -> {
                corners(stroke)
                fill.addCircle(12f, 4f, 1.1f, Path.Direction.CW)
                fill.addCircle(12f, 20f, 1.1f, Path.Direction.CW)
                fill.addCircle(4f, 12f, 1.1f, Path.Direction.CW)
                fill.addCircle(20f, 12f, 1.1f, Path.Direction.CW)
                rr(8.5f, 8.5f, 15.5f, 15.5f, 0.8f, fill)
            }
            Kind.EMOJI -> {
                stroke.addCircle(12f, 12f, 9.4f, Path.Direction.CW)
                fill.addCircle(8.9f, 9.8f, 1.45f, Path.Direction.CW)
                fill.addCircle(15.1f, 9.8f, 1.45f, Path.Direction.CW)
                r.set(7.4f, 9.4f, 16.6f, 17.4f)
                stroke.arcTo(r, 25f, 130f, true)
            }
            Kind.UNDO -> {
                line(8.6f, 5.8f, 4.6f, 9.8f, 8.6f, 13.8f)
                stroke.moveTo(5f, 9.8f)
                stroke.lineTo(14.6f, 9.8f)
                stroke.cubicTo(17.9f, 9.8f, 20.4f, 12.3f, 20.4f, 15.1f)
                stroke.cubicTo(20.4f, 17.9f, 17.9f, 20.2f, 14.6f, 20.2f)
                stroke.lineTo(9f, 20.2f)
            }
            Kind.GLOBE -> {
                stroke.addCircle(12f, 12f, 9.4f, Path.Direction.CW)
                r.set(8f, 2.6f, 16f, 21.4f)
                stroke.addOval(r, Path.Direction.CW)
                line(3f, 9f, 21f, 9f)
                line(3f, 15f, 21f, 15f)
                units = 1.8f
            }
            Kind.MAC -> {
                rr(4.6f, 5f, 19.4f, 15.8f, 1.6f)
                line(2.2f, 19.2f, 21.8f, 19.2f)
            }
            Kind.SEND_TO_MAC -> {
                // The Mac with an arrow rising on its screen.
                rr(4.6f, 5f, 19.4f, 15.8f, 1.6f)
                line(2.2f, 19.2f, 21.8f, 19.2f)
                line(12f, 13f, 12f, 8.2f)
                line(9.7f, 10.3f, 12f, 8f, 14.3f, 10.3f)
                units = 1.8f
            }
            Kind.MAC_ADD -> {
                // The Mac with a plus on its screen: pair one.
                rr(4.6f, 5f, 19.4f, 15.8f, 1.6f)
                line(2.2f, 19.2f, 21.8f, 19.2f)
                line(12f, 7.8f, 12f, 13f)
                line(9.4f, 10.4f, 14.6f, 10.4f)
                units = 1.8f
            }
            Kind.OPEN_APP -> {
                // A window with an arrow leaving through its top right corner.
                line(10.8f, 4.4f, 4.4f, 4.4f, 4.4f, 19.6f, 19.6f, 19.6f, 19.6f, 13.2f)
                line(13.6f, 4.4f, 19.6f, 4.4f, 19.6f, 10.4f)
                line(19.2f, 4.8f, 11.4f, 12.6f)
            }
            Kind.BACK -> {
                // Gboard's header arrow is 48 px square at 3x in a 67 px box: a 2.2 unit stroke and a
                // head 15 units tall.
                line(19.6f, 12f, 4.8f, 12f)
                line(12.1f, 4.5f, 4.6f, 12f, 12.1f, 19.5f)
                units = 2.2f
            }
            Kind.PENCIL -> {
                line(4f, 20f, 4f, 16.4f, 15.6f, 4.8f, 19.2f, 8.4f, 7.6f, 20f)
                stroke.close()
                line(13.2f, 7.2f, 16.8f, 10.8f)
            }
            Kind.PENCIL_FILLED -> {
                // A solid pencil on the diagonal, its point at the lower left and a rounded cap past a
                // gap at the upper right. Drawn along the x axis around the centre, then turned 45°.
                val hw = 2.82f
                val body = Path()
                body.moveTo(-13.6f, 0f)
                body.lineTo(-13.6f + hw, -hw)
                body.lineTo(6f, -hw)
                body.lineTo(6f, hw)
                body.lineTo(-13.6f + hw, hw)
                body.close()
                r.set(7.7f, -hw, 11.4f, hw)
                body.addRoundRect(r, 0.9f, 0.9f, Path.Direction.CW)
                val m = Matrix()
                m.setRotate(-45f)
                m.postTranslate(12f, 12f)
                body.transform(m)
                fill.set(body)
                return Glyph(fill, null, units)
            }
            Kind.PIN, Kind.PIN_FILLED -> {
                val target = if (kind == Kind.PIN_FILLED) fill else stroke
                target.moveTo(9.4f, 4f)
                target.lineTo(14.6f, 4f)
                target.lineTo(14.6f, 10.2f)
                target.lineTo(17.2f, 13.6f)
                target.lineTo(6.8f, 13.6f)
                target.lineTo(9.4f, 10.2f)
                target.close()
                if (kind == Kind.PIN_FILLED) {
                    // Keep the outline too so filled and empty pins have the same footprint.
                    stroke.addPath(fill)
                }
                line(7.6f, 4f, 16.4f, 4f)
                line(12f, 13.6f, 12f, 20.6f)
            }
            Kind.TRASH -> {
                line(4.4f, 6.4f, 19.6f, 6.4f)
                line(9.4f, 6.4f, 9.4f, 3.8f, 14.6f, 3.8f, 14.6f, 6.4f)
                line(6.4f, 6.4f, 7.4f, 20.2f, 16.6f, 20.2f, 17.6f, 6.4f)
                line(10.2f, 10.2f, 10.2f, 16.4f)
                line(13.8f, 10.2f, 13.8f, 16.4f)
            }
            Kind.CHECK -> line(4.8f, 12.6f, 9.6f, 17.4f, 19.4f, 7.2f)
            Kind.CLOSE -> {
                line(6f, 6f, 18f, 18f)
                line(18f, 6f, 6f, 18f)
            }
            Kind.CHEVRON_UP -> line(5.6f, 15f, 12f, 8.6f, 18.4f, 15f)
            Kind.CHEVRON_DOWN -> line(5.6f, 9f, 12f, 15.4f, 18.4f, 9f)
            Kind.CHEVRON_LEFT -> line(15f, 5.6f, 8.6f, 12f, 15f, 18.4f)
            Kind.CHEVRON_RIGHT -> line(9f, 5.6f, 15.4f, 12f, 9f, 18.4f)
            Kind.HOME -> {
                line(5.6f, 5.6f, 5.6f, 18.4f)
                line(17.4f, 5.6f, 11f, 12f, 17.4f, 18.4f)
            }
            Kind.END -> {
                line(18.4f, 5.6f, 18.4f, 18.4f)
                line(6.6f, 5.6f, 13f, 12f, 6.6f, 18.4f)
            }
            Kind.BACKSPACE -> {
                line(8f, 5f, 19.2f, 5f)
                stroke.quadTo(21.2f, 5f, 21.2f, 7f)
                stroke.lineTo(21.2f, 17f)
                stroke.quadTo(21.2f, 19f, 19.2f, 19f)
                stroke.lineTo(8f, 19f)
                stroke.lineTo(2.6f, 12f)
                stroke.close()
                line(11.4f, 9f, 16.6f, 15f)
                line(16.6f, 9f, 11.4f, 15f)
            }
            Kind.EXPAND -> {
                line(14f, 4f, 20f, 4f, 20f, 10f)
                line(19.6f, 4.4f, 13.6f, 10.4f)
                line(10f, 20f, 4f, 20f, 4f, 14f)
                line(4.4f, 19.6f, 10.4f, 13.6f)
            }
            Kind.COPY -> {
                rr(8.4f, 3.4f, 19.6f, 16.6f, 1.6f)
                line(15.6f, 20.6f, 6f, 20.6f, 4.4f, 19f, 4.4f, 7.4f)
            }
            Kind.KEYBOARD -> {
                rr(2.6f, 5.4f, 21.4f, 18.6f, 2f)
                for (row in 0 until 2) {
                    for (col in 0 until 5) {
                        fill.addCircle(6.2f + col * 2.9f, 9f + row * 2.9f, 0.95f, Path.Direction.CW)
                    }
                }
                line(8.4f, 15.4f, 15.6f, 15.4f)
                units = 1.8f
            }
            Kind.FLOATING -> return Glyph(floatingBody(r), null, units)
            Kind.FLOATING_OFF -> {
                // Material's "off" form: a 2 unit slash from the top left to the bottom right, with a
                // 1.5 unit gap cut out of the glyph along its lower left side.
                val body = floatingBody(r)
                val m = Matrix()
                val length = Math.hypot((OFF_X1 - OFF_X0).toDouble(), (OFF_Y1 - OFF_Y0).toDouble()).toFloat()
                val angle = Math.toDegrees(kotlin.math.atan2((OFF_Y1 - OFF_Y0).toDouble(), (OFF_X1 - OFF_X0).toDouble())).toFloat()
                val shift = (1f + OFF_GAP / 2f) / kotlin.math.sqrt(2f)
                val gap = Path()
                r.set(-length / 2f, -OFF_GAP / 2f, length / 2f, OFF_GAP / 2f)
                gap.addRect(r, Path.Direction.CW)
                m.setRotate(angle)
                m.postTranslate((OFF_X0 + OFF_X1) / 2f - shift, (OFF_Y0 + OFF_Y1) / 2f + shift)
                gap.transform(m)
                body.op(gap, Path.Op.DIFFERENCE)
                val slash = Path()
                r.set(-length / 2f - 1f, -1f, length / 2f + 1f, 1f)
                slash.addRoundRect(r, 1f, 1f, Path.Direction.CW)
                m.setRotate(angle)
                m.postTranslate((OFF_X0 + OFF_X1) / 2f, (OFF_Y0 + OFF_Y1) / 2f)
                slash.transform(m)
                body.op(slash, Path.Op.UNION)
                return Glyph(body, null, units)
            }
        }
        return Glyph(fill.takeUnless { it.isEmpty }, stroke.takeUnless { it.isEmpty }, units)
    }

    /**
     * Outline of the ⊞ grid's squares (4.8 px at 3x in the 22.4 dp box, which gives Gboard's ink for
     * its 5 px outline once anti-aliased) and their corner radius.
     */
    private const val GRID_STROKE = 1.72f
    private const val GRID_RADIUS = 0.95f

    /** The "off" slash's ends and the gap beside it, in box units. */
    private const val OFF_X0 = 2.4f
    private const val OFF_Y0 = 2f
    private const val OFF_X1 = 21.8f
    private const val OFF_Y1 = 21.4f
    private const val OFF_GAP = 1.5f

    /**
     * The Floating tile's glyph as one filled shape, fitted to Gboard's (54 x 54 px at 3x on the menu's
     * 20 dp box): a keyboard outlined with a 2 unit stroke, two rows of four square keys and a space
     * bar inside, and under it a bar nearly as wide as the keyboard, the dock it lifts off.
     */
    private fun floatingBody(r: RectF): Path {
        val body = Path()
        r.set(1.43f, 1.81f, 22.57f, 18.69f)
        body.addRoundRect(r, 3.51f, 3.51f, Path.Direction.CW)
        val inside = Path()
        r.set(3.45f, 3.83f, 20.55f, 16.67f)
        inside.addRoundRect(r, 1.49f, 1.49f, Path.Direction.CW)
        body.op(inside, Path.Op.DIFFERENCE)
        for (x in FLOAT_KEY_X) {
            for (y in FLOAT_KEY_Y) {
                r.set(x - 0.97f, y - 0.97f, x + 0.97f, y + 0.97f)
                body.addRoundRect(r, 0.15f, 0.15f, Path.Direction.CW)
            }
        }
        body.addRect(8.36f, 13.98f, 15.64f, 15.22f, Path.Direction.CW)
        body.addRect(3.82f, 21.4f, 20.18f, 22.92f, Path.Direction.CW)
        return body
    }

    private val FLOAT_KEY_X = floatArrayOf(6.66f, 10.22f, 13.78f, 17.34f)
    private val FLOAT_KEY_Y = floatArrayOf(8.4f, 11.32f)

    /** Gboard's clipboard clasp: a filled tab with a ring on top. */
    private fun clipTab(fill: Path, r: RectF) {
        r.set(8.2f, 2.8f, 15.8f, 6.6f)
        fill.addRoundRect(r, 1.2f, 1.2f, Path.Direction.CW)
        fill.addCircle(12f, 2.4f, 1.5f, Path.Direction.CW)
    }

    /** The four corner brackets of a dashed selection frame. */
    private fun corners(p: Path) {
        p.moveTo(4f, 8f); p.lineTo(4f, 4f); p.lineTo(8f, 4f)
        p.moveTo(16f, 4f); p.lineTo(20f, 4f); p.lineTo(20f, 8f)
        p.moveTo(20f, 16f); p.lineTo(20f, 20f); p.lineTo(16f, 20f)
        p.moveTo(8f, 20f); p.lineTo(4f, 20f); p.lineTo(4f, 16f)
    }
}
