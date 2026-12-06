package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.text.TextPaint
import android.text.TextUtils
import android.view.MotionEvent
import android.view.View

/**
 * The toolbar above the keys. While you type it shows three suggestions (what you typed, the best
 * guess in bold when it will replace your word, another). Otherwise it shows a Gboard-style paste
 * pill for the newest clip, Mac connection status, and quick buttons for clipboard history & settings.
 */
@SuppressLint("ViewConstructor")
class Strip(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : View(context) {

    interface Listener {
        fun onPick(index: Int, word: String)
        fun onClipboardButton()
        fun onChip()
        fun onStatus()
        fun onSettings()
    }

    data class Chip(val text: String, val caption: String)
    data class Status(val text: String, val tone: Tone)
    enum class Tone { GOOD, WAITING, OFF }

    var suggestions: List<String> = emptyList()
        set(value) { if (field != value) { field = value; invalidate() } }

    /** Which suggestion replaces the typed word on space; drawn bold. -1 for none. */
    var autoIndex = -1
        set(value) { if (field != value) { field = value; invalidate() } }

    var chip: Chip? = null
        set(value) { if (field != value) { field = value; invalidate() } }

    var status = Status("", Tone.OFF)
        set(value) { if (field != value) { field = value; invalidate() } }

    /** True while password-manager chips cover the strip: only the clipboard button is drawn. */
    var autofillShowing = false
        set(value) { if (field != value) { field = value; invalidate() } }

    /** True while the clip panel replaces the keys. */
    var panelOpen = false
        set(value) { if (field != value) { field = value; invalidate() } }

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val textPaint = TextPaint(Paint.ANTI_ALIAS_FLAG)
    private val bold = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    private val shadowRect = RectF()
    private var pressedArea: Area? = null

    private enum class Area { CLIP, S0, S1, S2, CHIP, STATUS, GEAR }

    private val button get() = theme.dp(48f)

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) =
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), theme.stripHeight.toInt())

    private fun showingSuggestions() = suggestions.isNotEmpty() && !panelOpen

    private fun areaAt(x: Float): Area? {
        if (x < button) return Area.CLIP
        if (autofillShowing && !panelOpen) return null
        if (showingSuggestions()) {
            val w = (width - button) / 3f
            return when (((x - button) / w).toInt().coerceIn(0, 2)) {
                0 -> Area.S0
                1 -> Area.S1
                else -> Area.S2
            }
        }
        if (x > width - button) return Area.GEAR
        if (panelOpen) return null
        val chipRight = chipRect()?.right
        return if (chipRight != null && x < chipRight) Area.CHIP else Area.STATUS
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> { pressedArea = areaAt(event.x); invalidate() }
            MotionEvent.ACTION_UP -> {
                val area = areaAt(event.x)
                if (area != null && area == pressedArea) {
                    performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP)
                    when (area) {
                        Area.CLIP -> listener.onClipboardButton()
                        Area.S0, Area.S1, Area.S2 -> {
                            val i = area.ordinal - Area.S0.ordinal
                            suggestions.getOrNull(i)?.takeIf { it.isNotEmpty() }?.let { listener.onPick(i, it) }
                        }
                        Area.CHIP -> listener.onChip()
                        Area.STATUS -> listener.onStatus()
                        Area.GEAR -> listener.onSettings()
                    }
                }
                pressedArea = null
                invalidate()
            }
            MotionEvent.ACTION_CANCEL -> { pressedArea = null; invalidate() }
        }
        return true
    }

    private fun chipRect(): RectF? {
        val c = chip ?: return null
        textPaint.typeface = bold
        textPaint.textSize = theme.sp(11f)
        val captionW = textPaint.measureText(c.caption)
        textPaint.typeface = Typeface.DEFAULT
        textPaint.textSize = theme.sp(13.5f)
        val maxText = (width - button * 2) * 0.60f
        val textW = textPaint.measureText(c.text.replace('\n', ' ').trim()).coerceAtMost(maxText)
        val w = (theme.dp(12f) + captionW + theme.dp(8f) + textW + theme.dp(14f))
            .coerceAtMost(width - button * 2 - theme.dp(8f))
        val h = theme.dp(34f)
        val top = (height - h) / 2
        return RectF(button + theme.dp(2f), top, button + theme.dp(2f) + w, top + h)
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.stripBackground)
        val cy = height / 2f

        // Clipboard button with soft tonal pill.
        if (pressedArea == Area.CLIP || panelOpen) {
            paint.color = if (panelOpen) theme.accentSoft else theme.pressedKey
            canvas.drawCircle(button / 2, cy, theme.dp(18f), paint)
        }
        Icons.draw(
            canvas,
            if (panelOpen) Icons.Kind.BACK else Icons.Kind.CLIPBOARD,
            button / 2,
            cy,
            theme.dp(21f),
            if (panelOpen) theme.accent else theme.ink,
            iconPaint,
        )
        // Small Frog-green indicator dot when a fresh clip is waiting.
        if (chip != null && !panelOpen && !autofillShowing) {
            paint.color = theme.accent
            canvas.drawCircle(button / 2 + theme.dp(9f), cy - theme.dp(8f), theme.dp(3.2f), paint)
        }

        when {
            autofillShowing && !panelOpen -> Unit
            panelOpen -> {
                textPaint.color = theme.ink
                textPaint.typeface = bold
                textPaint.textSize = theme.sp(15f)
                drawText(canvas, "Clipboard", button + theme.dp(4f), cy, width - button * 2 - theme.dp(24f))
                drawStatusDot(canvas, width - button - theme.dp(6f), cy)
                drawGear(canvas)
            }
            showingSuggestions() -> drawSuggestions(canvas, cy)
            else -> {
                val chipRect = chipRect()
                var x = button + theme.dp(4f)
                chip?.let { c ->
                    val r = chipRect!!
                    val rad = r.height() / 2f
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
                    drawText(canvas, c.caption, r.left + theme.dp(12f), cy, capW + 1)
                    textPaint.typeface = Typeface.DEFAULT
                    textPaint.textSize = theme.sp(13.5f)
                    textPaint.color = theme.ink
                    val textX = r.left + theme.dp(20f) + capW
                    drawText(canvas, c.text, textX, cy, r.right - theme.dp(14f) - textX)
                    x = r.right + theme.dp(10f)
                }
                val room = width - button - x
                drawStatusDot(canvas, x + theme.dp(5f), cy)
                if (room > theme.dp(64f)) {
                    textPaint.typeface = Typeface.DEFAULT
                    textPaint.textSize = theme.sp(13f)
                    textPaint.color = theme.muted
                    drawText(canvas, status.text, x + theme.dp(14f), cy, room - theme.dp(18f))
                }
                drawGear(canvas)
            }
        }
    }

    private fun drawSuggestions(canvas: Canvas, cy: Float) {
        val w = (width - button) / 3f
        for (i in 0 until 3) {
            val left = button + i * w
            val area = Area.entries[Area.S0.ordinal + i]
            if (pressedArea == area) {
                paint.color = theme.pressedKey
                canvas.drawRoundRect(
                    RectF(left + theme.dp(3f), theme.dp(6f), left + w - theme.dp(3f), height - theme.dp(6f)),
                    theme.dp(10f),
                    theme.dp(10f),
                    paint,
                )
            }
            val word = suggestions.getOrNull(i).orEmpty()
            if (word.isNotEmpty()) {
                textPaint.typeface = if (i == autoIndex) bold else Typeface.DEFAULT
                textPaint.textSize = theme.sp(15.5f)
                textPaint.color = if (i == 0 && autoIndex > 0) theme.muted else theme.ink
                val shown = TextUtils.ellipsize(word, textPaint, w - theme.dp(14f), TextUtils.TruncateAt.MIDDLE).toString()
                val tw = textPaint.measureText(shown)
                val fm = textPaint.fontMetrics
                canvas.drawText(shown, left + (w - tw) / 2, cy - (fm.ascent + fm.descent) / 2, textPaint)
            }
            if (i > 0) {
                paint.color = theme.separator
                canvas.drawRect(left, theme.dp(14f), left + theme.dp(1f), height - theme.dp(14f), paint)
            }
        }
    }

    private fun drawStatusDot(canvas: Canvas, x: Float, cy: Float) {
        paint.color = when (status.tone) {
            Tone.GOOD -> theme.good
            Tone.WAITING -> theme.warning
            Tone.OFF -> theme.muted
        }
        canvas.drawCircle(x, cy, theme.dp(3.8f), paint)
    }

    private fun drawGear(canvas: Canvas) {
        val gx = width - button / 2
        if (pressedArea == Area.GEAR) {
            paint.color = theme.pressedKey
            canvas.drawCircle(gx, height / 2f, theme.dp(18f), paint)
        }
        Icons.draw(canvas, Icons.Kind.GEAR, gx, height / 2f, theme.dp(19.5f), theme.muted, iconPaint)
    }

    private fun drawText(canvas: Canvas, text: String, x: Float, cy: Float, maxWidth: Float) {
        if (maxWidth <= 0) return
        val oneLine = text.replace('\n', ' ').replace(Regex("\\s+"), " ").trim()
        val shown = TextUtils.ellipsize(oneLine, textPaint, maxWidth, TextUtils.TruncateAt.END).toString()
        val fm = textPaint.fontMetrics
        canvas.drawText(shown, x, cy - (fm.ascent + fm.descent) / 2, textPaint)
    }
}
