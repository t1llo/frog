package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.text.TextPaint
import android.text.TextUtils
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View

/**
 * 1:1 Gboard-style top bar:
 * - Left anchor: Gboard 4-square features icon (toggles toolbar while typing, or opens quick settings
 *   when idle; turns into a circular Back button while a panel is open).
 * - Center: 3 hairline-separated word suggestions while typing, a floating Gboard-style paste pill
 *   when a fresh clip arrives, or 4 crisp toolbar icons (Emoji, Languages, Palette/Size, Settings).
 * - Right anchor: Gboard's circular surface pill (`theme.key`) for instant one-tap Clipboard access
 *   with a discreet Mac link indicator dot.
 */
@SuppressLint("ViewConstructor")
class Strip(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {

    interface Listener {
        fun onPick(index: Int, word: String)
        fun onMenuButton()
        fun onClipboardButton()
        fun onEmojiButton()
        fun onLanguageButton()
        fun onAppearanceButton()
        fun onChip()
        fun onSettings()
        fun onBackFromPanel()
    }

    enum class ActivePanel { NONE, CLIPBOARD, LANGUAGE, APPEARANCE, EMOJI }
    data class Chip(val text: String, val caption: String)
    enum class Tone { GOOD, WAITING, OFF }

    var suggestions: List<String> = emptyList()
        set(value) { if (field != value) { field = value; invalidate() } }

    /** Which suggestion replaces the typed word on space; drawn medium-bold. -1 for none. */
    var autoIndex = -1
        set(value) { if (field != value) { field = value; invalidate() } }

    var chip: Chip? = null
        set(value) { if (field != value) { field = value; invalidate() } }

    var linkTone: Tone = Tone.OFF
        set(value) { if (field != value) { field = value; invalidate() } }

    /** True while password-manager chips cover the center of the strip. */
    var autofillShowing = false
        set(value) { if (field != value) { field = value; invalidate() } }

    /** True when the user tapped the 4-square icon while typing to reveal the toolbar. */
    var toolbarForced = false
        set(value) { if (field != value) { field = value; invalidate() } }

    var activePanel: ActivePanel = ActivePanel.NONE
        set(value) { if (field != value) { field = value; invalidate() } }

    val panelOpen: Boolean get() = activePanel != ActivePanel.NONE

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val textPaint = TextPaint(Paint.ANTI_ALIAS_FLAG)
    private val medium = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    private var pressedArea: Area? = null

    private enum class Area { BACK, MENU, CLIP, EMOJI, LANGUAGE, APPEARANCE, GEAR, S0, S1, S2, CHIP }

    /** Left & right anchor slot width (aligns icons cleanly over the outer keys). */
    private val sideSlot get() = theme.dp(50f)

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) =
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), theme.stripHeight.toInt())

    private fun showingSuggestions() = suggestions.isNotEmpty() && !toolbarForced && !panelOpen && !autofillShowing
    private fun showingChip() = chip != null && !showingSuggestions() && !toolbarForced && !panelOpen && !autofillShowing

    private fun middleSlotX(index: Int): Float {
        val left = sideSlot
        val span = (width - sideSlot * 2f).coerceAtLeast(1f)
        return left + span * (index + 0.5f) / 4f
    }

    private fun areaAt(x: Float): Area? {
        if (panelOpen) {
            if (x < sideSlot) return Area.BACK
            if (x > width - sideSlot) return Area.GEAR
            return null
        }
        if (x < sideSlot) return Area.MENU
        if (x > width - sideSlot) return Area.CLIP
        if (autofillShowing) return null
        if (showingSuggestions()) {
            val w = (width - sideSlot * 2f) / 3f
            return when (((x - sideSlot) / w).toInt().coerceIn(0, 2)) {
                0 -> Area.S0
                1 -> Area.S1
                else -> Area.S2
            }
        }
        if (showingChip()) return Area.CHIP

        val span = (width - sideSlot * 2f).coerceAtLeast(1f)
        val slot = (((x - sideSlot) / span) * 4f).toInt().coerceIn(0, 3)
        return when (slot) {
            0 -> Area.EMOJI
            1 -> Area.LANGUAGE
            2 -> Area.APPEARANCE
            else -> Area.GEAR
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> { pressedArea = areaAt(event.x); invalidate() }
            MotionEvent.ACTION_UP -> {
                val area = areaAt(event.x)
                if (area != null && area == pressedArea) {
                    performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                    when (area) {
                        Area.BACK -> listener.onBackFromPanel()
                        Area.MENU -> {
                            if (suggestions.isNotEmpty()) {
                                toolbarForced = !toolbarForced
                            } else {
                                listener.onMenuButton()
                            }
                        }
                        Area.CLIP -> listener.onClipboardButton()
                        Area.EMOJI -> listener.onEmojiButton()
                        Area.LANGUAGE -> listener.onLanguageButton()
                        Area.APPEARANCE -> listener.onAppearanceButton()
                        Area.GEAR -> listener.onSettings()
                        Area.CHIP -> listener.onChip()
                        Area.S0, Area.S1, Area.S2 -> {
                            val i = area.ordinal - Area.S0.ordinal
                            suggestions.getOrNull(i)?.takeIf { it.isNotEmpty() }?.let { listener.onPick(i, it) }
                        }
                    }
                }
                pressedArea = null
                invalidate()
            }
            MotionEvent.ACTION_CANCEL -> { pressedArea = null; invalidate() }
        }
        return true
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.stripBackground)
        val cy = height / 2f

        if (panelOpen) {
            drawPanelHeader(canvas, cy)
            return
        }

        // Left anchor: Gboard 4-square features icon.
        drawLeftGridButton(canvas, cy)

        // Right anchor: Gboard circular surface pill for instant Clipboard access.
        drawRightClipCircle(canvas, cy)

        when {
            autofillShowing -> Unit
            showingSuggestions() -> drawSuggestions(canvas, cy)
            showingChip() -> drawChip(canvas, cy)
            else -> drawToolbarIcons(canvas, cy)
        }
    }

    private fun drawPanelHeader(canvas: Canvas, cy: Float) {
        val bx = theme.dp(24f)
        paint.color = if (pressedArea == Area.BACK) theme.pressedKey else theme.specialKey
        canvas.drawCircle(bx, cy, theme.dp(17f), paint)
        Icons.draw(canvas, Icons.Kind.BACK, bx, cy, theme.dp(19.5f), theme.ink, iconPaint)

        val title = when (activePanel) {
            ActivePanel.CLIPBOARD -> "Clipboard"
            ActivePanel.LANGUAGE -> "Languages & layout"
            ActivePanel.APPEARANCE -> "Theme & size"
            ActivePanel.EMOJI -> "Emoji"
            ActivePanel.NONE -> ""
        }
        textPaint.color = theme.ink
        textPaint.typeface = medium
        textPaint.textSize = theme.sp(15f)
        drawText(canvas, title, sideSlot + theme.dp(4f), cy, width - sideSlot * 2f - theme.dp(8f))

        drawIcon(canvas, Area.GEAR, Icons.Kind.GEAR, width - theme.dp(24f), cy, theme.ink)
    }

    private fun drawLeftGridButton(canvas: Canvas, cy: Float) {
        val cx = theme.dp(24f)
        if (pressedArea == Area.MENU || toolbarForced) {
            paint.color = if (pressedArea == Area.MENU) theme.pressedKey else theme.specialKey
            canvas.drawCircle(cx, cy, theme.dp(17f), paint)
        }
        Icons.draw(canvas, Icons.Kind.GRID, cx, cy, theme.dp(19.5f), theme.ink, iconPaint)
    }

    private fun drawRightClipCircle(canvas: Canvas, cy: Float) {
        // Exact Gboard right-hand circular surface button aligned flush with right keys.
        val cx = width - theme.dp(22f)
        paint.color = if (pressedArea == Area.CLIP) theme.pressedKey else theme.key
        canvas.drawCircle(cx, cy, theme.dp(17f), paint)
        Icons.draw(canvas, Icons.Kind.CLIPBOARD, cx, cy, theme.dp(18.5f), theme.ink, iconPaint)

        val dotColor = when {
            chip != null && !autofillShowing -> theme.accent
            linkTone == Tone.GOOD -> theme.good
            linkTone == Tone.WAITING -> theme.warning
            else -> null
        }
        if (dotColor != null) {
            val dx = cx + theme.dp(11.5f)
            val dy = cy - theme.dp(11.5f)
            paint.color = theme.stripBackground
            canvas.drawCircle(dx, dy, theme.dp(4.1f), paint)
            paint.color = dotColor
            canvas.drawCircle(dx, dy, theme.dp(2.8f), paint)
        }
    }

    private fun drawToolbarIcons(canvas: Canvas, cy: Float) {
        drawIcon(canvas, Area.EMOJI, Icons.Kind.EMOJI, middleSlotX(0), cy, theme.ink)
        drawIcon(canvas, Area.LANGUAGE, Icons.Kind.GLOBE, middleSlotX(1), cy, theme.ink)
        drawIcon(canvas, Area.APPEARANCE, Icons.Kind.PALETTE, middleSlotX(2), cy, theme.ink)
        drawIcon(canvas, Area.GEAR, Icons.Kind.GEAR, middleSlotX(3), cy, theme.ink)
    }

    private fun drawIcon(canvas: Canvas, area: Area, kind: Icons.Kind, cx: Float, cy: Float, tint: Int) {
        if (pressedArea == area) {
            paint.color = theme.pressedKey
            canvas.drawCircle(cx, cy, theme.dp(17f), paint)
        }
        val size = when (kind) {
            Icons.Kind.GEAR -> theme.dp(20.5f)
            Icons.Kind.PALETTE -> theme.dp(21f)
            else -> theme.dp(20.5f)
        }
        Icons.draw(canvas, kind, cx, cy, size, tint, iconPaint)
    }

    private fun drawChip(canvas: Canvas, cy: Float) {
        val c = chip ?: return
        val h = theme.dp(34f)
        val top = (height - h) / 2f
        val left = sideSlot + theme.dp(4f)
        val right = width - sideSlot - theme.dp(4f)
        if (right <= left + theme.dp(48f)) return
        val r = RectF(left, top, right, top + h)
        val rad = h / 2f
        paint.color = if (pressedArea == Area.CHIP) theme.pressedKey else theme.key
        canvas.drawRoundRect(r, rad, rad, paint)

        val iconX = r.left + theme.dp(17f)
        Icons.draw(canvas, Icons.Kind.CLIPBOARD, iconX, cy, theme.dp(15f), theme.accent, iconPaint)

        textPaint.typeface = Typeface.DEFAULT
        textPaint.textSize = theme.sp(14f)
        textPaint.color = theme.ink
        val textX = r.left + theme.dp(30f)
        drawText(canvas, c.text, textX, cy, r.right - theme.dp(14f) - textX)
    }

    private fun drawSuggestions(canvas: Canvas, cy: Float) {
        val w = (width - sideSlot * 2f) / 3f
        for (i in 0 until 3) {
            val left = sideSlot + i * w
            val area = Area.entries[Area.S0.ordinal + i]
            if (pressedArea == area) {
                paint.color = theme.pressedKey
                canvas.drawRoundRect(
                    RectF(left + theme.dp(2f), theme.dp(6f), left + w - theme.dp(2f), height - theme.dp(6f)),
                    theme.dp(8f),
                    theme.dp(8f),
                    paint,
                )
            }
            val word = suggestions.getOrNull(i).orEmpty()
            if (word.isNotEmpty()) {
                textPaint.typeface = if (i == autoIndex) medium else Typeface.DEFAULT
                textPaint.textSize = theme.sp(16.5f)
                textPaint.color = theme.ink
                val shown = TextUtils.ellipsize(word, textPaint, w - theme.dp(14f), TextUtils.TruncateAt.MIDDLE).toString()
                val tw = textPaint.measureText(shown)
                val fm = textPaint.fontMetrics
                canvas.drawText(shown, left + (w - tw) / 2f, cy - (fm.ascent + fm.descent) / 2f, textPaint)
            }
            if (i > 0) {
                paint.color = theme.separator
                canvas.drawRect(left, theme.dp(14f), left + theme.dp(1f), height - theme.dp(14f), paint)
            }
        }
    }

    private fun drawText(canvas: Canvas, text: String, x: Float, cy: Float, maxWidth: Float) {
        if (maxWidth <= 0) return
        val oneLine = text.replace('\n', ' ').replace(Regex("\\s+"), " ").trim()
        val shown = TextUtils.ellipsize(oneLine, textPaint, maxWidth, TextUtils.TruncateAt.END).toString()
        val fm = textPaint.fontMetrics
        canvas.drawText(shown, x, cy - (fm.ascent + fm.descent) / 2f, textPaint)
    }
}
