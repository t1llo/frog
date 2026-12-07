package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.os.SystemClock
import android.text.TextPaint
import android.text.TextUtils
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import androidx.core.graphics.ColorUtils
import kotlin.math.round

/**
 * 1:1 Gboard-style top bar:
 * - Left anchor: Gboard's ⊞ apps grid (18.7 dp glyph centred 22.8 dp from the edge). It opens the
 *   expanded features menu, also while typing, and never turns into a back arrow.
 * - Middle, idle: the pinned [tools] on Gboard's 7-slot pitch, a centred recent-clip chip, or the
 *   password manager's chips.
 * - Middle, typing: Gboard's 3 suggestion slots (48.3dp..width-52.5dp, the centre one 36% wide; the
 *   typed word left, the best word centre, bold when Space commits it, up to two emoji right) with
 *   1dp dividers between filled slots; long-press a word to offer "Remove suggestion".
 * - Everything sits on Gboard's content row, [KeyboardTheme.stripRowCenter] below the strip top.
 * - Right anchor: a 34 dp round tonal button where Gboard has its mic. In Frog it is the Mac button,
 *   green while a Mac is connected, and it stays in place while typing.
 * - With a panel open: back circle, title and the panel's own header actions.
 */
@SuppressLint("ViewConstructor")
class Strip(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {

    interface Listener {
        fun onPick(index: Int, word: String)
        /** An emoji suggested for the word being typed (the right slot) was tapped. */
        fun onPickEmojiSuggestion(emoji: String)
        /** The person long-pressed [word] and confirmed "Remove suggestion". */
        fun onRemoveSuggestion(word: String)
        fun onMenuButton()
        fun onClipboardButton()
        fun onEmojiButton()
        fun onLanguageButton()
        fun onAppearanceButton()
        fun onChip()
        fun onSettings()
        fun onBackFromPanel()
        /** A pinned tool in the idle bar was tapped. */
        fun onTool(tool: ToolbarTool)
        /** The round Mac button at the right end was tapped. */
        fun onMacButton()
        /** One of the clipboard panel's header actions was tapped. */
        fun onClipboardHeader(action: ClipHeaderAction)
    }

    enum class ActivePanel { NONE, CLIPBOARD, LANGUAGE, APPEARANCE, EMOJI, MENU, TEXT_EDIT, RESIZE, MAC }
    enum class ClipHeaderAction { TOGGLE, EDIT, PIN, DELETE }

    /** What the centred chip offers: a clip (plain, link or from the Mac) or Undo after pasting it. */
    enum class ChipKind { CLIP, LINK, MAC, UNDO }

    /**
     * Like Gboard's, the chip is a kind glyph and the text, no caption: a Mac clip is marked by the
     * green Mac glyph, an Undo chip reads "Undo".
     */
    data class Chip(val text: String, val kind: ChipKind = ChipKind.CLIP, val masked: Boolean = false)
    enum class Tone { GOOD, WAITING, OFF }

    /** The three suggestion slots (left, centre, right); "" leaves a slot empty. */
    var suggestions: List<String> = emptyList()
        set(value) { if (field != value) { field = value; removing = null; invalidate() } }

    /** Which suggestion replaces the typed word on space; drawn bold like Gboard. -1 for none. */
    var autoIndex = -1
        set(value) { if (field != value) { field = value; invalidate() } }

    /** Up to two emoji shown instead of the right slot's word (the service leaves out ones it cannot draw). */
    var emojiSuggestions: List<String> = emptyList()
        set(value) { if (field != value) { field = value; invalidate() } }

    var chip: Chip? = null
        set(value) { if (field != value) { field = value; invalidate() } }

    var linkTone: Tone = Tone.OFF
        set(value) { if (field != value) { field = value; invalidate() } }

    /** True while password-manager chips cover the center of the strip. */
    var autofillShowing = false
        set(value) { if (field != value) { field = value; removing = null; invalidate() } }

    /** Kept for callers that reset it; the bar no longer has a separate "reveal toolbar" mode. */
    var toolbarForced = false
        set(value) { if (field != value) { field = value; removing = null; invalidate() } }

    var activePanel: ActivePanel = ActivePanel.NONE
        set(value) { if (field != value) { field = value; removing = null; invalidate() } }

    /** The pinned tools the idle bar shows, already filtered for the field. */
    var tools: List<ToolbarTool> = ToolbarConfig.DEFAULT.pinned
        set(value) { if (field != value) { field = value; invalidate() } }

    /** Clipboard header state: Gboard's on/off switch, edit (multi-select) mode and its count. */
    var clipboardEnabled = true
        set(value) { if (field != value) { field = value; invalidate() } }
    var clipEditing = false
        set(value) { if (field != value) { field = value; invalidate() } }
    var clipSelectedCount = 0
        set(value) { if (field != value) { field = value; invalidate() } }

    val panelOpen: Boolean get() = activePanel != ActivePanel.NONE

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val textPaint = TextPaint(Paint.ANTI_ALIAS_FLAG)
    private val rect = RectF()
    private var pressedArea: Area? = null
    private var pressedTool = -1

    private enum class Area { BACK, MENU, MAC, TOOL, S0, S1, S2, CHIP, GEAR, CLIP_TOGGLE, CLIP_EDIT, CLIP_PIN, CLIP_DELETE, E0, E1, REMOVE }

    // Suggestion drawing state, reused so onDraw allocates nothing.
    private val boldFace: Typeface = Typeface.create(theme.keyFace, 700, false)
    private val slotRect = RectF()
    private val sugFitSource = arrayOfNulls<String>(3)
    private val sugFitWidth = FloatArray(3)
    private val sugFitBold = BooleanArray(3)
    private val sugFitShown = arrayOfNulls<String>(3)
    private val sugFitScale = FloatArray(3)

    /** A suggestion the person long-pressed: the strip offers "Remove suggestion" for it. */
    private var removing: String? = null
        set(value) { if (field != value) { field = value; invalidate() } }
    private var longPressSlot = -1
    private var longPressFired = false
    private val longPress = Runnable {
        val word = suggestions.getOrNull(longPressSlot)?.takeIf { it.isNotEmpty() } ?: return@Runnable
        longPressFired = true
        pressedArea = null
        removing = word
        if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
    }

    private val s get() = theme.widthScale
    // Gboard's measured anchors (360 dp screen): the grid and the right button sit 22.8 / 23.2 dp in.
    private val leftAnchorX get() = theme.dp(22.83f)
    private val rightAnchorX get() = width - theme.dp(23.17f)
    private val sideHit get() = theme.dp(46f * s)
    // Gboard's suggestion span (width-scaled so 360dp and 411dp screens match it 1:1): dividers at
    // 391 and 684 px of 1080, outer slot centres at 259 and 813 px, the centre slot 36% of the span.
    private val sugLeft get() = theme.dp(48.3f * s)
    private val sugRight get() = width - theme.dp(52.5f * s)
    private val iconBox get() = theme.dp(22.4f)

    /** Left edge of suggestion slot [i] (0..2); [i] = 3 gives the right edge of the last slot. */
    private fun slotEdge(i: Int): Float {
        val span = sugRight - sugLeft
        val side = span * (1f - CENTRE_SHARE) / 2f
        return when (i) {
            0 -> sugLeft
            1 -> sugLeft + side
            2 -> sugRight - side
            else -> sugRight
        }
    }

    /** Where the "Remove suggestion" pill sits: centred over the suggestion span. */
    private fun removeBounds(out: RectF) {
        val h = theme.dp(34f * s)
        val w = minOf(theme.dp(220f * s), sugRight - sugLeft)
        val cx = (sugLeft + sugRight) / 2f
        val cy = theme.stripRowCenter
        out.set(cx - w / 2f, cy - h / 2f, cx + w / 2f, cy + h / 2f)
    }

    // Crossfade between toolbar, chip and suggestions (Gboard fades the bar's content ~120 ms).
    private var drawnMode = -1
    private var fadeStart = 0L

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) =
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), theme.stripHeight.toInt())

    private fun showingSuggestions() = suggestions.isNotEmpty() && !panelOpen && !autofillShowing
    private fun showingChip() = chip != null && !showingSuggestions() && !panelOpen && !autofillShowing

    /** Centre of idle tool [i]: Gboard spaces grid, tools and right button evenly edge to edge. */
    private fun toolX(i: Int): Float {
        val slots = tools.size + 1
        return leftAnchorX + (rightAnchorX - leftAnchorX) * (i + 1) / slots
    }

    private fun chipBounds(out: RectF): Boolean {
        val c = chip ?: return false
        val h = theme.dp(32f)
        val top = theme.stripRowCenter - h / 2f
        val maxW = theme.dp(130f)
        val minLeft = sideHit + theme.dp(4f)
        val maxRight = width - sideHit - theme.dp(4f)
        if (maxRight - minLeft < theme.dp(64f)) return false
        chipTextPaint(c)
        val textW = textPaint.measureText(chipLabel(c))
        val w = (theme.dp(28.7f) + textW + theme.dp(16f)).coerceIn(theme.dp(64f), minOf(maxW, maxRight - minLeft))
        val left = (width - w) / 2f
        out.set(round(left), round(top), round(left + w), round(top + h))
        return true
    }

    private fun chipLabel(c: Chip): String = when {
        c.kind == ChipKind.UNDO -> "Undo"
        c.masked -> MASK
        else -> c.text
    }

    private fun chipTextPaint(c: Chip) {
        textPaint.typeface = if (c.kind == ChipKind.UNDO) theme.keyMediumFace else theme.keyFace
        textPaint.textSize = theme.sp(15f)
    }

    private fun areaAt(x: Float, y: Float): Area? {
        if (y < -theme.dp(8f) || y > height + theme.dp(8f)) return null
        pressedTool = -1
        if (panelOpen) return headerAreaAt(x)
        if (x < sideHit) return Area.MENU
        if (x > width - sideHit) return Area.MAC
        if (autofillShowing) return null
        if (showingSuggestions()) {
            if (removing != null) {
                removeBounds(slotRect)
                return if (x >= slotRect.left && x <= slotRect.right) Area.REMOVE else null
            }
            if (sugRight <= sugLeft) return null
            val idx = when {
                x < slotEdge(1) -> 0
                x < slotEdge(2) -> 1
                else -> 2
            }
            if (idx == 2 && emojiSuggestions.isNotEmpty()) {
                val mid = (slotEdge(2) + slotEdge(3)) / 2f
                return if (emojiSuggestions.size > 1 && x >= mid) Area.E1 else Area.E0
            }
            if (suggestions.getOrNull(idx).isNullOrEmpty()) return null
            return when (idx) {
                0 -> Area.S0
                1 -> Area.S1
                else -> Area.S2
            }
        }
        if (showingChip()) {
            return if (chipBounds(rect) && x in rect.left - theme.dp(6f)..rect.right + theme.dp(6f)) Area.CHIP else null
        }
        if (tools.isEmpty()) return null
        var best = 0
        var bestDist = Float.MAX_VALUE
        for (i in tools.indices) {
            val d = kotlin.math.abs(x - toolX(i))
            if (d < bestDist) {
                best = i
                bestDist = d
            }
        }
        pressedTool = best
        return Area.TOOL
    }

    private fun headerAreaAt(x: Float): Area? {
        if (x < sideHit) return Area.BACK
        val half = theme.dp(22f)
        return when (activePanel) {
            ActivePanel.CLIPBOARD -> when {
                clipEditing && kotlin.math.abs(x - rightAnchorX) < half -> Area.CLIP_DELETE
                clipEditing && kotlin.math.abs(x - secondActionX()) < half -> Area.CLIP_PIN
                !clipEditing && clipboardEnabled && kotlin.math.abs(x - rightAnchorX) < half -> Area.CLIP_EDIT
                !clipEditing && kotlin.math.abs(x - toggleCenterX()) < theme.dp(30f) -> Area.CLIP_TOGGLE
                else -> null
            }
            ActivePanel.LANGUAGE, ActivePanel.APPEARANCE, ActivePanel.MAC ->
                if (x > width - sideHit) Area.GEAR else null
            else -> null
        }
    }

    private fun secondActionX() = rightAnchorX - theme.dp(46f)
    private fun toggleCenterX() = if (clipboardEnabled) rightAnchorX - theme.dp(50f) else rightAnchorX - theme.dp(4f)

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                pressedArea = areaAt(event.x, event.y)
                longPressFired = false
                longPressSlot = when (pressedArea) {
                    Area.S0 -> 0
                    Area.S1 -> 1
                    Area.S2 -> 2
                    else -> -1
                }
                if (longPressSlot >= 0) postDelayed(longPress, ViewConfiguration.getLongPressTimeout().toLong())
                if (pressedArea != null && theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                invalidate()
            }
            MotionEvent.ACTION_MOVE -> {
                val tool = pressedTool
                val now = areaAt(event.x, event.y)
                if (pressedArea != null && (now != pressedArea || pressedTool != tool)) {
                    removeCallbacks(longPress)
                    pressedArea = null
                    invalidate()
                }
                pressedTool = tool
            }
            MotionEvent.ACTION_UP -> {
                removeCallbacks(longPress)
                if (longPressFired) {
                    // The finger that long-pressed lifts; the strip now waits for a tap on "Remove suggestion".
                    longPressFired = false
                    pressedArea = null
                    pressedTool = -1
                    invalidate()
                    return true
                }
                val tool = pressedTool
                val area = areaAt(event.x, event.y)
                val offered = removing
                if (offered != null && area != Area.REMOVE) removing = null
                if (area != null && area == pressedArea && (area != Area.TOOL || pressedTool == tool)) {
                    when (area) {
                        Area.BACK -> listener.onBackFromPanel()
                        Area.MENU -> listener.onMenuButton()
                        Area.MAC -> listener.onMacButton()
                        Area.TOOL -> tools.getOrNull(tool)?.let(listener::onTool)
                        Area.GEAR -> listener.onSettings()
                        Area.CHIP -> listener.onChip()
                        Area.CLIP_TOGGLE -> listener.onClipboardHeader(ClipHeaderAction.TOGGLE)
                        Area.CLIP_EDIT -> listener.onClipboardHeader(ClipHeaderAction.EDIT)
                        Area.CLIP_PIN -> if (clipSelectedCount > 0) listener.onClipboardHeader(ClipHeaderAction.PIN)
                        Area.CLIP_DELETE -> if (clipSelectedCount > 0) listener.onClipboardHeader(ClipHeaderAction.DELETE)
                        Area.S0, Area.S1, Area.S2 -> {
                            val i = area.ordinal - Area.S0.ordinal
                            suggestions.getOrNull(i)?.takeIf { it.isNotEmpty() }?.let { listener.onPick(i, it) }
                        }
                        Area.E0, Area.E1 -> emojiSuggestions.getOrNull(area.ordinal - Area.E0.ordinal)?.let(listener::onPickEmojiSuggestion)
                        Area.REMOVE -> offered?.let {
                            removing = null
                            listener.onRemoveSuggestion(it)
                        }
                    }
                }
                pressedArea = null
                pressedTool = -1
                invalidate()
            }
            MotionEvent.ACTION_CANCEL -> {
                removeCallbacks(longPress)
                longPressFired = false
                pressedArea = null
                pressedTool = -1
                invalidate()
            }
        }
        return true
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.stripBackground)
        // Gboard's top-edge shadow is drawn above the keyboard by KeyboardFrame, not inside the strip.
        // Gboard's strip content sits above the strip's middle (65.5 of 156 px), leaving more air
        // between the icons and the first key row.
        val cy = theme.stripRowCenter

        if (panelOpen) {
            drawPanelHeader(canvas, cy)
            return
        }

        drawLeftMenuButton(canvas, cy)
        drawMacButton(canvas, cy)

        val mode = when {
            autofillShowing -> MODE_AUTOFILL
            showingSuggestions() -> MODE_SUGGESTIONS
            showingChip() -> MODE_CHIP
            else -> MODE_TOOLS
        }
        val now = SystemClock.uptimeMillis()
        if (mode != drawnMode) {
            // No fade on the very first frame or into the password manager's own chips.
            fadeStart = if (drawnMode == -1 || mode == MODE_AUTOFILL) 0L else now
            drawnMode = mode
        }
        val progress = if (fadeStart == 0L) 1f else ((now - fadeStart) / FADE_MS.toFloat()).coerceIn(0f, 1f)
        val layered = progress < 1f
        if (layered) {
            canvas.saveLayerAlpha(sideHit, 0f, width - sideHit, height.toFloat(), (progress * 255).toInt())
        }
        when (mode) {
            MODE_SUGGESTIONS -> drawSuggestions(canvas, cy)
            MODE_CHIP -> drawChip(canvas, cy)
            MODE_TOOLS -> drawToolbarIcons(canvas, cy)
        }
        if (layered) {
            canvas.restore()
            postInvalidateOnAnimation()
        } else {
            fadeStart = 0L
        }
    }

    private fun drawPanelHeader(canvas: Canvas, cy: Float) {
        val bx = leftAnchorX
        paint.color = if (pressedArea == Area.BACK) theme.pressedSpecialKey else theme.specialKey
        canvas.drawCircle(bx, cy, theme.dp(17f), paint)
        ToolbarIcons.draw(canvas, ToolbarIcons.Kind.BACK, bx, cy, iconBox, theme.onSpecialKey, iconPaint)

        val clipEdit = activePanel == ActivePanel.CLIPBOARD && clipEditing
        val title = when (activePanel) {
            ActivePanel.CLIPBOARD -> when {
                !clipEditing -> "Clipboard"
                clipSelectedCount == 0 -> "Select items"
                else -> "$clipSelectedCount selected"
            }
            ActivePanel.LANGUAGE -> "Languages"
            ActivePanel.APPEARANCE -> "Theme & size"
            ActivePanel.EMOJI -> "Emoji"
            ActivePanel.MENU -> ""
            ActivePanel.TEXT_EDIT -> "Text editing"
            ActivePanel.RESIZE -> "Resize"
            ActivePanel.MAC -> "Mac"
            ActivePanel.NONE -> ""
        }
        textPaint.color = theme.ink
        textPaint.typeface = theme.keyMediumFace
        textPaint.textSize = theme.sp(16f)
        val titleX = bx + theme.dp(17f) + theme.dp(14f)
        val actionsLeft = when (activePanel) {
            ActivePanel.CLIPBOARD -> if (clipEdit) secondActionX() - theme.dp(22f) else toggleCenterX() - theme.dp(30f)
            ActivePanel.LANGUAGE, ActivePanel.APPEARANCE, ActivePanel.MAC -> width - sideHit
            else -> width - theme.dp(12f)
        }
        drawText(canvas, title, titleX, cy, actionsLeft - titleX - theme.dp(8f))

        when (activePanel) {
            ActivePanel.CLIPBOARD -> if (clipEdit) {
                val tint = if (clipSelectedCount > 0) theme.ink else ColorUtils.setAlphaComponent(theme.ink, 0x61)
                drawIcon(canvas, Area.CLIP_PIN, ToolbarIcons.Kind.PIN, secondActionX(), cy, tint)
                drawIcon(canvas, Area.CLIP_DELETE, ToolbarIcons.Kind.TRASH, rightAnchorX, cy, tint)
            } else {
                drawSwitch(canvas, toggleCenterX(), cy, clipboardEnabled)
                if (clipboardEnabled) drawIcon(canvas, Area.CLIP_EDIT, ToolbarIcons.Kind.PENCIL, rightAnchorX, cy, theme.ink)
            }
            ActivePanel.LANGUAGE, ActivePanel.APPEARANCE, ActivePanel.MAC ->
                drawIcon(canvas, Area.GEAR, ToolbarIcons.Kind.GEAR, rightAnchorX, cy, theme.ink)
            else -> Unit
        }
    }

    /** A Material 3 switch, sized down to the bar (40 x 24 dp). */
    private fun drawSwitch(canvas: Canvas, cx: Float, cy: Float, on: Boolean) {
        val w = theme.dp(40f)
        val h = theme.dp(24f)
        rect.set(cx - w / 2f, cy - h / 2f, cx + w / 2f, cy + h / 2f)
        val pressed = pressedArea == Area.CLIP_TOGGLE
        if (on) {
            paint.color = if (pressed) ColorUtils.blendARGB(theme.accent, theme.ink, 0.12f) else theme.accent
            canvas.drawRoundRect(rect, h / 2f, h / 2f, paint)
            paint.color = theme.onAccent
            canvas.drawCircle(rect.right - h / 2f, cy, theme.dp(8f), paint)
        } else {
            paint.color = if (pressed) theme.pressedKey else theme.key
            canvas.drawRoundRect(rect, h / 2f, h / 2f, paint)
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = theme.dp(1.5f)
            paint.color = theme.muted
            rect.inset(theme.dp(0.75f), theme.dp(0.75f))
            canvas.drawRoundRect(rect, h / 2f, h / 2f, paint)
            paint.style = Paint.Style.FILL
            canvas.drawCircle(rect.left + h / 2f - theme.dp(0.75f), cy, theme.dp(6f), paint)
        }
    }

    private fun drawLeftMenuButton(canvas: Canvas, cy: Float) {
        val cx = leftAnchorX
        if (pressedArea == Area.MENU) {
            paint.color = theme.pressedKey
            canvas.drawCircle(cx, cy, theme.dp(18f), paint)
        }
        ToolbarIcons.draw(canvas, ToolbarIcons.Kind.GRID, cx, cy, iconBox, theme.ink, iconPaint)
    }

    private fun drawMacButton(canvas: Canvas, cy: Float) {
        // Where Gboard has its mic: Frog's Mac button, green while the paired Mac is connected.
        val cx = rightAnchorX
        val connected = linkTone == Tone.GOOD
        paint.color = when {
            pressedArea == Area.MAC -> theme.pressedKey
            connected -> ColorUtils.blendARGB(theme.key, theme.good, if (theme.dark) 0.26f else 0.16f)
            else -> theme.key
        }
        canvas.drawCircle(cx, cy, theme.dp(17f), paint)
        ToolbarIcons.draw(canvas, ToolbarIcons.Kind.MAC, cx, cy, theme.dp(21f), if (connected) theme.good else theme.ink, iconPaint)
        if (linkTone == Tone.WAITING) {
            val dx = cx + theme.dp(11.5f)
            val dy = cy - theme.dp(11.5f)
            paint.color = theme.stripBackground
            canvas.drawCircle(dx, dy, theme.dp(4.4f), paint)
            paint.color = theme.warning
            canvas.drawCircle(dx, dy, theme.dp(3f), paint)
        }
    }

    private fun drawToolbarIcons(canvas: Canvas, cy: Float) {
        for (i in tools.indices) {
            val x = toolX(i)
            if (pressedArea == Area.TOOL && pressedTool == i) {
                paint.color = theme.pressedKey
                canvas.drawCircle(x, cy, theme.dp(18f), paint)
            }
            ToolbarIcons.draw(canvas, ToolbarIcons.forTool(tools[i]), x, cy, iconBox, theme.ink, iconPaint)
        }
    }

    private fun drawIcon(canvas: Canvas, area: Area, kind: ToolbarIcons.Kind, cx: Float, cy: Float, tint: Int) {
        if (pressedArea == area) {
            paint.color = theme.pressedKey
            canvas.drawCircle(cx, cy, theme.dp(18f), paint)
        }
        ToolbarIcons.draw(canvas, kind, cx, cy, iconBox, tint, iconPaint)
    }

    private fun drawChip(canvas: Canvas, cy: Float) {
        val c = chip ?: return
        if (!chipBounds(rect)) return
        val rad = theme.dp(8f)
        paint.color = if (pressedArea == Area.CHIP) theme.pressedKey else theme.key
        canvas.drawRoundRect(rect, rad, rad, paint)

        val icon = when (c.kind) {
            ChipKind.CLIP -> ToolbarIcons.Kind.CLIP_PLAIN
            ChipKind.LINK -> ToolbarIcons.Kind.CLIP_LINK
            ChipKind.MAC -> ToolbarIcons.Kind.MAC
            ChipKind.UNDO -> ToolbarIcons.Kind.UNDO
        }
        val iconTint = if (c.kind == ChipKind.MAC) theme.good else theme.ink
        ToolbarIcons.draw(canvas, icon, rect.left + theme.dp(14.3f), cy, theme.dp(20.4f), iconTint, iconPaint)

        chipTextPaint(c)
        textPaint.color = theme.ink
        val textX = rect.left + theme.dp(28.7f)
        drawText(canvas, chipLabel(c), textX, cy, rect.right - theme.dp(12f) - textX)
    }

    private fun drawSuggestions(canvas: Canvas, cy: Float) {
        if (removing != null) {
            drawRemoveOffer(canvas, cy)
            return
        }
        val sepW = theme.dp(1.1f * s)
        val sepHalfH = theme.dp(13.7f * s)
        val showEmoji = emojiSuggestions.isNotEmpty()
        textPaint.textSize = theme.dp(SUGGESTION_TEXT_DP * s)
        textPaint.color = theme.ink
        for (i in 0 until 3) {
            val left = slotEdge(i)
            val right = slotEdge(i + 1)
            val word = suggestions.getOrNull(i).orEmpty()
            val filled = word.isNotEmpty() || (i == 2 && showEmoji)
            // Gboard draws a 1dp divider between every two slots that both hold something.
            if (i > 0 && filled && suggestions.getOrNull(i - 1)?.isNotEmpty() == true) {
                paint.color = theme.separator
                canvas.drawRect(round(left - sepW / 2f), round(cy - sepHalfH), round(left + sepW / 2f), round(cy + sepHalfH), paint)
            }
            if (i == 2 && showEmoji) {
                drawEmojiSuggestions(canvas, left, right, cy, sepW, sepHalfH)
                continue
            }
            if (word.isEmpty()) continue
            if (pressedArea == Area.entries[Area.S0.ordinal + i]) drawPressed(canvas, left, right)
            val bold = i == autoIndex
            textPaint.typeface = if (bold) boldFace else theme.keyFace
            val shown = fitSuggestion(i, word, right - left - theme.dp(12f * s), bold)
            textPaint.textScaleX = sugFitScale[i]
            val tw = textPaint.measureText(shown)
            textPaint.getFontMetrics(fontMetrics)
            canvas.drawText(shown, (left + right - tw) / 2f, cy - (fontMetrics.ascent + fontMetrics.descent) / 2f, textPaint)
            textPaint.textScaleX = 1f
        }
        textPaint.typeface = theme.keyFace
    }

    /** One or two emoji in the right slot, each in half of it with a divider between, like Gboard. */
    private fun drawEmojiSuggestions(canvas: Canvas, left: Float, right: Float, cy: Float, sepW: Float, sepHalfH: Float) {
        val count = emojiSuggestions.size
        val w = (right - left) / count
        textPaint.typeface = theme.keyFace
        textPaint.getFontMetrics(fontMetrics)
        val baseline = cy - (fontMetrics.ascent + fontMetrics.descent) / 2f
        for (k in 0 until count) {
            val l = left + k * w
            if (k > 0) {
                paint.color = theme.separator
                canvas.drawRect(round(l - sepW / 2f), round(cy - sepHalfH), round(l + sepW / 2f), round(cy + sepHalfH), paint)
            }
            if (pressedArea == Area.entries[Area.E0.ordinal + k]) drawPressed(canvas, l, l + w)
            val emoji = emojiSuggestions[k]
            canvas.drawText(emoji, l + (w - textPaint.measureText(emoji)) / 2f, baseline, textPaint)
        }
    }

    private fun drawPressed(canvas: Canvas, left: Float, right: Float) {
        paint.color = theme.pressedKey
        slotRect.set(round(left + theme.dp(3f)), round(theme.dp(5f)), round(right - theme.dp(3f)), round(theme.stripRowCenter * 2f - theme.dp(5f)))
        canvas.drawRoundRect(slotRect, theme.dp(14f), theme.dp(14f), paint)
    }

    /** The pill a long-press offers: tap it to stop suggesting the word, anywhere else to keep it. */
    private fun drawRemoveOffer(canvas: Canvas, cy: Float) {
        removeBounds(slotRect)
        val r = slotRect.height() / 2f
        paint.color = if (pressedArea == Area.REMOVE) theme.pressedKey else theme.key
        canvas.drawRoundRect(slotRect, r, r, paint)
        textPaint.typeface = theme.keyFace
        textPaint.textSize = theme.dp(15f * s)
        textPaint.color = theme.ink
        val iconSize = theme.dp(18f * s)
        val gap = theme.dp(8f * s)
        val tw = textPaint.measureText(REMOVE_LABEL)
        val startX = slotRect.centerX() - (iconSize + gap + tw) / 2f
        ToolbarIcons.draw(canvas, ToolbarIcons.Kind.TRASH, startX + iconSize / 2f, cy, iconSize, theme.ink, iconPaint)
        textPaint.getFontMetrics(fontMetrics)
        canvas.drawText(REMOVE_LABEL, startX + iconSize + gap, cy - (fontMetrics.ascent + fontMetrics.descent) / 2f, textPaint)
    }

    /**
     * Fits [word] into [avail] px of slot [i]: Gboard condenses a long word down to 70% width first and
     * only then cuts its middle. The result is cached per slot so drawing does not allocate.
     */
    private fun fitSuggestion(i: Int, word: String, avail: Float, bold: Boolean): String {
        if (sugFitSource[i] == word && sugFitWidth[i] == avail && sugFitBold[i] == bold) return sugFitShown[i] ?: word
        val full = textPaint.measureText(word)
        var shown = word
        var scale = 1f
        if (full > avail && avail > 0f) {
            scale = maxOf(MIN_SCALE_X, avail / full)
            if (full * scale > avail) {
                textPaint.textScaleX = scale
                shown = TextUtils.ellipsize(word, textPaint, avail, TextUtils.TruncateAt.MIDDLE).toString()
                textPaint.textScaleX = 1f
            }
        }
        sugFitSource[i] = word
        sugFitWidth[i] = avail
        sugFitBold[i] = bold
        sugFitShown[i] = shown
        sugFitScale[i] = scale
        return shown
    }

    // One-entry cache so a steady header title or chip is not re-ellipsized (and re-allocated) per frame.
    private var fitSource: String? = null
    private var fitWidth = 0f
    private var fitSize = 0f
    private var fitFace: android.graphics.Typeface? = null
    private var fitText = ""

    private fun drawText(canvas: Canvas, text: String, x: Float, cy: Float, maxWidth: Float) {
        if (maxWidth <= 0) return
        if (text != fitSource || maxWidth != fitWidth || textPaint.textSize != fitSize || textPaint.typeface != fitFace) {
            val oneLine = WHITESPACE.replace(text, " ").trim()
            fitText = TextUtils.ellipsize(oneLine, textPaint, maxWidth, TextUtils.TruncateAt.END).toString()
            fitSource = text
            fitWidth = maxWidth
            fitSize = textPaint.textSize
            fitFace = textPaint.typeface
        }
        textPaint.getFontMetrics(fontMetrics)
        canvas.drawText(fitText, x, cy - (fontMetrics.ascent + fontMetrics.descent) / 2f, textPaint)
    }

    private val fontMetrics = Paint.FontMetrics()

    private companion object {
        const val MODE_TOOLS = 0
        const val MODE_SUGGESTIONS = 1
        const val MODE_CHIP = 2
        const val MODE_AUTOFILL = 3
        const val FADE_MS = 120L
        const val MASK = "••••••••"
        /** Gboard's suggestion text size, about 7% above what Frog drew before. */
        const val SUGGESTION_TEXT_DP = 18.6f
        /** Share of the suggestion span the centre slot takes (Gboard: 293 of 815 px). */
        const val CENTRE_SHARE = 0.36f
        /** How far a long word is condensed before its middle is cut. */
        const val MIN_SCALE_X = 0.7f
        const val REMOVE_LABEL = "Remove suggestion"
        val WHITESPACE = Regex("\\s+")
    }
}
