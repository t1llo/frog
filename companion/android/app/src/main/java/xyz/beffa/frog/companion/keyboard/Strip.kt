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
 * Clean Gboard-style toolbar above the keys:
 * - While typing (or predicting the next word): 3 crisp suggestion slots plus the Clipboard button.
 * - When a fresh clip arrives: an elevated paste pill between Clipboard and Settings.
 * - Otherwise: 5 evenly spaced minimalist icon buttons (Clipboard with subtle link dot, Emoji,
 *   Language & Layout, Theme & Size, Settings) — never cluttering the strip with big device names.
 */
@SuppressLint("ViewConstructor")
class Strip(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {

    interface Listener {
        fun onPick(index: Int, word: String)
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

    /** Which suggestion replaces the typed word on space; drawn bold. -1 for none. */
    var autoIndex = -1
        set(value) { if (field != value) { field = value; invalidate() } }

    var chip: Chip? = null
        set(value) { if (field != value) { field = value; invalidate() } }

    var linkTone: Tone = Tone.OFF
        set(value) { if (field != value) { field = value; invalidate() } }

    /** True while password-manager chips cover the strip: only the clipboard button is drawn. */
    var autofillShowing = false
        set(value) { if (field != value) { field = value; invalidate() } }

    var activePanel: ActivePanel = ActivePanel.NONE
        set(value) { if (field != value) { field = value; invalidate() } }

    val panelOpen: Boolean get() = activePanel != ActivePanel.NONE

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val textPaint = TextPaint(Paint.ANTI_ALIAS_FLAG)
    private val bold = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    private val shadowRect = RectF()
    private var pressedArea: Area? = null

    private enum class Area { BACK, CLIP, EMOJI, LANGUAGE, APPEARANCE, GEAR, S0, S1, S2, CHIP }

    private val button get() = theme.dp(48f)

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) =
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), theme.stripHeight.toInt())

    private fun showingSuggestions() = suggestions.isNotEmpty() && !panelOpen && !autofillShowing
    private fun showingChip() = chip != null && !showingSuggestions() && !panelOpen && !autofillShowing

    private fun toolbarSlotX(index: Int): Float {
        // 5 evenly distributed icon centers with slight outer padding so edges feel balanced.
        val pad = theme.dp(12f)
        val span = (width - pad * 2).coerceAtLeast(1f)
        return pad + span * (index + 0.5f) / 5f
    }

    private fun areaAt(x: Float): Area? {
        if (panelOpen) {
            if (x < button) return Area.BACK
            if (x > width - button) return Area.GEAR
            return null
        }
        if (autofillShowing) {
            return if (x < button) Area.CLIP else null
        }
        if (showingSuggestions()) {
            if (x < button) return Area.CLIP
            val w = (width - button) / 3f
            return when (((x - button) / w).toInt().coerceIn(0, 2)) {
                0 -> Area.S0
                1 -> Area.S1
                else -> Area.S2
            }
        }
        if (showingChip()) {
            if (x < button) return Area.CLIP
            if (x > width - button) return Area.GEAR
            return Area.CHIP
        }
        // Minimalist 5-icon Gboard toolbar.
        val pad = theme.dp(12f)
        val span = (width - pad * 2).coerceAtLeast(1f)
        val slot = (((x - pad) / span) * 5f).toInt().coerceIn(0, 4)
        return when (slot) {
            0 -> Area.CLIP
            1 -> Area.EMOJI
            2 -> Area.LANGUAGE
            3 -> Area.APPEARANCE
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

        when {
            panelOpen -> drawPanelHeader(canvas, cy)
            autofillShowing -> drawClipButton(canvas, button / 2f, cy)
            showingSuggestions() -> {
                drawClipButton(canvas, button / 2f, cy)
                drawSuggestions(canvas, cy)
            }
            showingChip() -> {
                drawClipButton(canvas, button / 2f, cy)
                drawChip(canvas, cy)
                drawToolbarIcon(canvas, Area.GEAR, Icons.Kind.GEAR, width - button / 2f, cy, theme.muted)
            }
            else -> drawIdleToolbar(canvas, cy)
        }
    }

    private fun drawPanelHeader(canvas: Canvas, cy: Float) {
        val bx = button / 2f
        paint.color = if (pressedArea == Area.BACK) theme.pressedKey else theme.accentSoft
        canvas.drawCircle(bx, cy, theme.dp(17f), paint)
        Icons.draw(canvas, Icons.Kind.BACK, bx, cy, theme.dp(19.5f), theme.accent, iconPaint)

        val title = when (activePanel) {
            ActivePanel.CLIPBOARD -> "Clipboard"
            ActivePanel.LANGUAGE -> "Languages & layout"
            ActivePanel.APPEARANCE -> "Theme & size"
            ActivePanel.EMOJI -> "Emoji"
            ActivePanel.NONE -> ""
        }
        textPaint.color = theme.ink
        textPaint.typeface = bold
        textPaint.textSize = theme.sp(14.5f)
        drawText(canvas, title, button + theme.dp(6f), cy, width - button * 2 - theme.dp(12f))

        drawToolbarIcon(canvas, Area.GEAR, Icons.Kind.GEAR, width - button / 2f, cy, theme.muted)
    }

    private fun drawIdleToolbar(canvas: Canvas, cy: Float) {
        drawClipButton(canvas, toolbarSlotX(0), cy)
        drawToolbarIcon(canvas, Area.EMOJI, Icons.Kind.EMOJI, toolbarSlotX(1), cy, theme.muted)
        drawToolbarIcon(canvas, Area.LANGUAGE, Icons.Kind.GLOBE, toolbarSlotX(2), cy, theme.muted)
        drawToolbarIcon(canvas, Area.APPEARANCE, Icons.Kind.SLIDERS, toolbarSlotX(3), cy, theme.muted)
        drawToolbarIcon(canvas, Area.GEAR, Icons.Kind.GEAR, toolbarSlotX(4), cy, theme.muted)
    }

    private fun drawToolbarIcon(canvas: Canvas, area: Area, kind: Icons.Kind, cx: Float, cy: Float, tint: Int) {
        if (pressedArea == area) {
            paint.color = theme.pressedKey
            canvas.drawCircle(cx, cy, theme.dp(18f), paint)
        }
        val size = if (kind == Icons.Kind.GEAR) theme.dp(19f) else theme.dp(20.5f)
        Icons.draw(canvas, kind, cx, cy, size, tint, iconPaint)
    }

    private fun drawClipButton(canvas: Canvas, cx: Float, cy: Float) {
        if (pressedArea == Area.CLIP) {
            paint.color = theme.pressedKey
            canvas.drawCircle(cx, cy, theme.dp(18f), paint)
        }
        Icons.draw(canvas, Icons.Kind.CLIPBOARD, cx, cy, theme.dp(20.5f), theme.ink, iconPaint)
        // Tiny discreet dot in top-right corner for Mac link / waiting clip — never text clutter.
        val dotColor = when {
            chip != null && !autofillShowing -> theme.accent
            linkTone == Tone.GOOD -> theme.good
            linkTone == Tone.WAITING -> theme.warning
            else -> null
        }
        if (dotColor != null) {
            paint.color = theme.stripBackground
            canvas.drawCircle(cx + theme.dp(8.5f), cy - theme.dp(7.5f), theme.dp(4.2f), paint)
            paint.color = dotColor
            canvas.drawCircle(cx + theme.dp(8.5f), cy - theme.dp(7.5f), theme.dp(2.9f), paint)
        }
    }

    private fun drawChip(canvas: Canvas, cy: Float) {
        val c = chip ?: return
        val h = theme.dp(34f)
        val top = (height - h) / 2f
        val left = button + theme.dp(4f)
        val right = width - button - theme.dp(4f)
        if (right <= left + theme.dp(48f)) return
        val r = RectF(left, top, right, top + h)
        val rad = h / 2f
        if (pressedArea != Area.CHIP) {
            shadowRect.set(r.left, r.top + theme.dp(1f), r.right, r.bottom + theme.dp(1f))
            paint.color = theme.keyShadow
            canvas.drawRoundRect(shadowRect, rad, rad, paint)
        }
        paint.color = if (pressedArea == Area.CHIP) theme.pressedKey else theme.card
        canvas.drawRoundRect(r, rad, rad, paint)

        textPaint.typeface = bold
        textPaint.textSize = theme.sp(11f)
        textPaint.color = theme.accent
        val capW = textPaint.measureText(c.caption)
        drawText(canvas, c.caption, r.left + theme.dp(12f), cy, capW + 1f)

        textPaint.typeface = Typeface.DEFAULT
        textPaint.textSize = theme.sp(13.5f)
        textPaint.color = theme.ink
        val textX = r.left + theme.dp(20f) + capW
        drawText(canvas, c.text, textX, cy, r.right - theme.dp(12f) - textX)
    }

    private fun drawSuggestions(canvas: Canvas, cy: Float) {
        val w = (width - button) / 3f
        for (i in 0 until 3) {
            val left = button + i * w
            val area = Area.entries[Area.S0.ordinal + i]
            if (pressedArea == area) {
                paint.color = theme.pressedKey
                canvas.drawRoundRect(
                    RectF(left + theme.dp(3f), theme.dp(5f), left + w - theme.dp(3f), height - theme.dp(5f)),
                    theme.dp(10f),
                    theme.dp(10f),
                    paint,
                )
            } else if (i == autoIndex) {
                paint.color = theme.accentSoft
                canvas.drawRoundRect(
                    RectF(left + theme.dp(4f), theme.dp(6f), left + w - theme.dp(4f), height - theme.dp(6f)),
                    theme.dp(10f),
                    theme.dp(10f),
                    paint,
                )
            }
            val word = suggestions.getOrNull(i).orEmpty()
            if (word.isNotEmpty()) {
                textPaint.typeface = if (i == autoIndex) bold else Typeface.DEFAULT
                textPaint.textSize = theme.sp(15.5f)
                textPaint.color = when {
                    i == autoIndex -> theme.ink
                    i == 0 && autoIndex > 0 -> theme.muted
                    else -> theme.ink
                }
                val shown = TextUtils.ellipsize(word, textPaint, w - theme.dp(14f), TextUtils.TruncateAt.MIDDLE).toString()
                val tw = textPaint.measureText(shown)
                val fm = textPaint.fontMetrics
                canvas.drawText(shown, left + (w - tw) / 2f, cy - (fm.ascent + fm.descent) / 2f, textPaint)
            }
            if (i > 0 && i != autoIndex && i - 1 != autoIndex) {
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
