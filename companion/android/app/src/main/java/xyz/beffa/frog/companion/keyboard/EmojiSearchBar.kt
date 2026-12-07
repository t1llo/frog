package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.text.TextUtils
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.round

/**
 * Gboard's emoji search, shown above the letter keys while searching:
 * - a row of matching emoji (recently used while the query is empty) that updates per keystroke;
 *   tap one to insert it,
 * - the search field: ← back to the emoji panel, the query with a blinking caret, and ✕ to clear.
 */
@SuppressLint("ViewConstructor")
class EmojiSearchBar(
    context: Context,
    private val theme: KeyboardTheme,
    private val listener: Listener,
) : LinearLayout(context) {

    interface Listener {
        fun onPickSearchEmoji(emoji: String)
        fun onClearEmojiSearch()
        fun onCloseEmojiSearch()
    }

    private var query: String = ""
    private var results: Array<String> = emptyArray()
    private val metrics = Paint.FontMetrics()

    private fun dp(v: Float) = theme.dp(v)

    private fun baseline(paint: Paint, cy: Float): Float {
        paint.getFontMetrics(metrics)
        return cy - (metrics.ascent + metrics.descent) / 2f
    }

    private val resultsRow = ResultsRow()
    private val scroller = HorizontalScrollView(context).apply {
        isHorizontalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_IF_CONTENT_SCROLLS
        addView(resultsRow, LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }
    private val field = Field()

    init {
        orientation = VERTICAL
        setBackgroundColor(theme.stripBackground)
        addView(scroller, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, round(dp(48f)).toInt()))
        addView(field, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, round(dp(46f)).toInt()))
    }

    fun update(newQuery: String, emojis: List<String>) {
        val sameResults = emojis.size == results.size && emojis.indices.all { emojis[it] == results[it] }
        query = newQuery
        if (!sameResults) {
            results = emojis.toTypedArray()
            resultsRow.requestLayout()
            resultsRow.invalidate()
            scroller.scrollTo(0, 0)
        }
        field.showCaret()
    }

    /** Matching emoji, drawn in one horizontally scrolling row. */
    @SuppressLint("ViewConstructor")
    private inner class ResultsRow : View(context) {
        private val pitch = dp(46f)
        private val padX = dp(6f)
        private val emojiPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textAlign = Paint.Align.CENTER
            textSize = run {
                val p = Paint().apply { textSize = 100f }
                val r = Rect()
                p.getTextBounds("😀", 0, 2, r)
                val h = r.height().toFloat()
                if (h in 60f..160f) dp(30f) * 100f / h else dp(30f) / 1.17f
            }
        }
        private val hintPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = theme.keyFace
            textSize = theme.sp(14f)
            color = theme.muted
        }
        private val pressPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = theme.pressedKey }
        private var pressed = -1
        private var downX = 0f
        private val slop = ViewConfiguration.get(context).scaledTouchSlop

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val w = round(padX * 2 + results.size * pitch).toInt()
            setMeasuredDimension(max(w, (parent as? View)?.width ?: 0), MeasureSpec.getSize(heightMeasureSpec))
        }

        override fun onDraw(canvas: Canvas) {
            val cy = height / 2f
            if (results.isEmpty()) {
                if (query.isNotBlank()) canvas.drawText("No emoji found", dp(16f), baseline(hintPaint, cy), hintPaint)
                return
            }
            val dy = baseline(emojiPaint, 0f)
            for (i in results.indices) {
                val cx = padX + (i + 0.5f) * pitch
                if (i == pressed) canvas.drawCircle(cx, cy, dp(21f), pressPaint)
                canvas.drawText(results[i], cx, cy + dy, emojiPaint)
            }
        }

        private fun indexAt(x: Float): Int {
            val i = ((x - padX) / pitch).toInt()
            return if (x >= padX && i in results.indices) i else -1
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.x
                    pressed = indexAt(event.x)
                    if (pressed >= 0 && theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                    invalidate()
                }
                MotionEvent.ACTION_MOVE -> if (pressed >= 0 && abs(event.x - downX) > slop) {
                    pressed = -1
                    invalidate()
                }
                MotionEvent.ACTION_UP -> {
                    val i = pressed
                    pressed = -1
                    invalidate()
                    if (i >= 0 && i == indexAt(event.x)) listener.onPickSearchEmoji(results[i])
                }
                MotionEvent.ACTION_CANCEL -> { pressed = -1; invalidate() }
            }
            return true
        }
    }

    /** ← and the search field with the query, a blinking caret, and ✕. */
    @SuppressLint("ViewConstructor")
    private inner class Field : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val textPaint = android.text.TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = theme.keyFace
            textSize = theme.sp(16f)
        }
        private val caretPaint = Paint().apply { color = theme.accent }
        private val pillRect = RectF()
        private var pressed = 0 // 1 = back, 2 = clear
        private var caretOn = true
        private var shownQuery: String? = null
        private var shownText: String = ""
        private val blink = object : Runnable {
            override fun run() {
                caretOn = !caretOn
                invalidate()
                postDelayed(this, BLINK_MS)
            }
        }

        private val backCx get() = dp(27f)
        private val pillH get() = dp(36f)

        fun showCaret() {
            caretOn = true
            removeCallbacks(blink)
            if (isAttachedToWindow && visibility == VISIBLE) postDelayed(blink, BLINK_MS)
            invalidate()
        }

        override fun onAttachedToWindow() {
            super.onAttachedToWindow()
            showCaret()
        }

        override fun onDetachedFromWindow() {
            removeCallbacks(blink)
            super.onDetachedFromWindow()
        }

        override fun onVisibilityAggregated(isVisible: Boolean) {
            super.onVisibilityAggregated(isVisible)
            removeCallbacks(blink)
            if (isVisible) postDelayed(blink, BLINK_MS)
        }

        override fun onDraw(canvas: Canvas) {
            val cy = height / 2f
            paint.color = if (pressed == 1) theme.pressedKey else theme.key
            canvas.drawCircle(backCx, cy, dp(17f), paint)
            Icons.draw(canvas, Icons.Kind.BACK, backCx, cy, dp(26.7f), theme.ink, iconPaint, dp(2f))

            pillRect.set(round(dp(52f)), round(cy - pillH / 2f), round(width - dp(10f)), round(cy + pillH / 2f))
            paint.color = theme.key
            canvas.drawRoundRect(pillRect, pillH / 2f, pillH / 2f, paint)
            Icons.draw(canvas, Icons.Kind.SEARCH, pillRect.left + dp(18f), cy, dp(24f), theme.hintInk, iconPaint, dp(2.1f))

            val textLeft = pillRect.left + dp(38f)
            val rightLimit = pillRect.right - if (query.isNotEmpty()) dp(40f) else dp(14f)
            if (query.isEmpty()) {
                textPaint.color = theme.hintInk
                canvas.drawText("Search emoji", textLeft, baseline(textPaint, cy), textPaint)
            } else {
                if (shownQuery != query) {
                    shownQuery = query
                    shownText = TextUtils.ellipsize(query, textPaint, (rightLimit - textLeft).coerceAtLeast(0f), TextUtils.TruncateAt.START).toString()
                }
                textPaint.color = theme.ink
                canvas.drawText(shownText, textLeft, baseline(textPaint, cy), textPaint)
            }
            if (caretOn) {
                val x = textLeft + (if (query.isEmpty()) 0f else textPaint.measureText(shownText)) + dp(1f)
                canvas.drawRect(x, cy - dp(10f), x + dp(2f), cy + dp(10f), caretPaint)
            }

            if (query.isNotEmpty()) {
                val cx = pillRect.right - dp(20f)
                if (pressed == 2) {
                    paint.color = theme.pressedKey
                    canvas.drawCircle(cx, cy, dp(14f), paint)
                }
                iconPaint.color = theme.hintInk
                iconPaint.style = Paint.Style.STROKE
                iconPaint.strokeWidth = dp(2f)
                iconPaint.strokeCap = Paint.Cap.ROUND
                val d = dp(5f)
                canvas.drawLine(cx - d, cy - d, cx + d, cy + d, iconPaint)
                canvas.drawLine(cx + d, cy - d, cx - d, cy + d, iconPaint)
            }
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            fun area(x: Float): Int = when {
                x < dp(48f) -> 1
                query.isNotEmpty() && x > pillRect.right - dp(42f) -> 2
                else -> 0
            }
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> { pressed = area(event.x); invalidate() }
                MotionEvent.ACTION_UP -> {
                    val a = area(event.x)
                    if (a != 0 && a == pressed) {
                        if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                        if (a == 1) listener.onCloseEmojiSearch() else listener.onClearEmojiSearch()
                    }
                    pressed = 0
                    invalidate()
                }
                MotionEvent.ACTION_CANCEL -> { pressed = 0; invalidate() }
            }
            return true
        }
    }

    private companion object {
        const val BLINK_MS = 500L
    }
}
