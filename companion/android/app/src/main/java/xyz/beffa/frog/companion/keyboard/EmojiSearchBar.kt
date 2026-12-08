package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.text.TextPaint
import android.text.TextUtils
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import androidx.core.graphics.ColorUtils
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.round

/**
 * Gboard's emoji search, laid out over the keyboard's top edge by [KeyboardFrame.searchView] while
 * the letters (and the suggestion strip) stay where they are when typing, the app dimmed above:
 * - a header: ← in a 34 dp circle, back to the emoji panel, and "Search emoji",
 * - a card holding two rows of matching emoji (recently used while the query is empty) that scroll
 *   sideways and update per keystroke (tap one to insert it), a divider, and the search field with
 *   the query, a blinking caret and the clear button.
 *
 * Positions come from [EmojiSearchLayout]; a tap on the scrim ends the search ([KeyboardFrame.Scrim]).
 */
@SuppressLint("ViewConstructor")
class EmojiSearchBar(
    context: Context,
    private val theme: KeyboardTheme,
    private val listener: Listener,
) : FrameLayout(context), KeyboardFrame.Scrim {

    interface Listener {
        fun onPickSearchEmoji(emoji: String)
        fun onClearEmojiSearch()
        fun onCloseEmojiSearch()
    }

    private var query: String = ""
    private var results: Array<String> = emptyArray()

    /** The best match, which the search key inserts; null when nothing shows. */
    val topResult: String? get() = results.firstOrNull()

    private val density = theme.density
    private val metrics = Paint.FontMetrics()

    private fun dp(v: Float) = theme.dp(v)

    private fun baseline(paint: Paint, cy: Float): Float {
        paint.getFontMetrics(metrics)
        return cy - (metrics.ascent + metrics.descent) / 2f
    }

    /** Reference pixels (Gboard at 1080 px) to view pixels, for [EmojiGlyphs]. */
    private val glyphUnit = density / 3f
    private val cardLeft = EmojiSearchLayout.cardLeft(density)
    private val cardTop = EmojiSearchLayout.cardTop(density)
    private val pressedRadius = dp(EmojiPanelLayout.PRESSED_RADIUS_DP)
    /** A pressed result or button: Gboard's state layer, a quarter of the ink over the card. */
    private val pressedTone = ColorUtils.blendARGB(theme.key, theme.ink, EmojiPanelLayout.PRESSED_INK)

    private val chrome = Chrome()
    private val resultsView = Results()
    private val scroller = HorizontalScrollView(context).apply {
        isHorizontalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_IF_CONTENT_SCROLLS
        // The results scroll under the card's rounded top corners; the field row below stays square.
        outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) {
                val r = dp(EmojiSearchLayout.CARD_RADIUS_DP)
                outline.setRoundRect(0, 0, view.width, view.height + r.toInt() + 1, r)
            }
        }
        clipToOutline = true
        addView(resultsView, ViewGroup.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    init {
        setBackgroundColor(theme.background)
        addView(chrome, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        addView(
            scroller,
            LayoutParams(LayoutParams.MATCH_PARENT, round(dp(EmojiSearchLayout.RESULTS_DP)).toInt()).apply {
                leftMargin = round(cardLeft).toInt()
                rightMargin = round(cardLeft).toInt()
                topMargin = round(cardTop).toInt()
            },
        )
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val h = round(dp(EmojiSearchLayout.HEIGHT_DP)).toInt()
        super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY))
    }

    override fun onScrimTap() = listener.onCloseEmojiSearch()

    fun update(newQuery: String, emojis: List<String>) {
        val sameResults = emojis.size == results.size && emojis.indices.all { emojis[it] == results[it] }
        val queryChanged = newQuery != query
        query = newQuery
        if (!sameResults) {
            results = emojis.toTypedArray()
            resultsView.requestLayout()
            scroller.scrollTo(0, 0)
        }
        // "No emoji found" follows the query even when the (empty) results stay the same.
        if (!sameResults || (queryChanged && results.isEmpty())) resultsView.invalidate()
        chrome.showCaret()
    }

    private fun haptic() {
        if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
    }

    /** The matching emoji in two rows, filled column by column, in a strip that scrolls sideways. */
    @SuppressLint("ViewConstructor")
    private inner class Results : View(context) {
        private val emojiPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textAlign = Paint.Align.CENTER
            textSize = run {
                // The text size at which the emoji font draws a 32 dp emoji, as the panel's grid.
                val p = Paint().apply { textSize = 100f }
                val r = Rect()
                p.getTextBounds("😀", 0, 2, r)
                val h = r.height().toFloat()
                if (h in 60f..160f) dp(32f) * 100f / h else dp(32f) / 1.17f
            }
        }
        private val hintPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = theme.keyFace
            textSize = theme.sp(14f)
            color = theme.muted
        }
        private val pressPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = pressedTone }
        private val pitch = dp(EmojiSearchLayout.RESULT_PITCH_DP)
        private val rowH = dp(EmojiSearchLayout.RESULT_ROW_DP)
        private var pressed = -1
        private var downX = 0f
        private var downY = 0f
        private val slop = ViewConfiguration.get(context).scaledTouchSlop

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val w = round(EmojiSearchLayout.contentWidth(results.size, density)).toInt()
            setMeasuredDimension(max(w, (parent as? View)?.width ?: 0), MeasureSpec.getSize(heightMeasureSpec))
        }

        override fun onDraw(canvas: Canvas) {
            if (results.isEmpty()) {
                if (query.isNotBlank()) canvas.drawText("No emoji found", dp(16f), baseline(hintPaint, height / 2f), hintPaint)
                return
            }
            val dy = baseline(emojiPaint, 0f)
            for (i in results.indices) {
                val cx = EmojiSearchLayout.resultCenterX(i, density)
                val cy = EmojiSearchLayout.resultCenterY(i, density)
                if (i == pressed) {
                    canvas.drawRoundRect(
                        cx - pitch / 2f, cy - rowH / 2f, cx + pitch / 2f, cy + rowH / 2f,
                        pressedRadius, pressedRadius, pressPaint,
                    )
                }
                canvas.drawText(results[i], cx, cy + dy, emojiPaint)
            }
        }

        private fun indexAt(x: Float, y: Float) = EmojiSearchLayout.resultAt(x, y, results.size, density)

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.x
                    downY = event.y
                    pressed = indexAt(event.x, event.y)
                    if (pressed >= 0) haptic()
                    invalidate()
                }
                MotionEvent.ACTION_MOVE -> if (pressed >= 0 && (abs(event.x - downX) > slop || abs(event.y - downY) > slop)) {
                    pressed = -1
                    invalidate()
                }
                MotionEvent.ACTION_UP -> {
                    val i = pressed
                    pressed = -1
                    invalidate()
                    if (i >= 0 && i == indexAt(event.x, event.y)) listener.onPickSearchEmoji(results[i])
                }
                MotionEvent.ACTION_CANCEL -> { pressed = -1; invalidate() }
            }
            return true
        }
    }

    /** The header, the card under the results, the divider and the search field. */
    @SuppressLint("ViewConstructor")
    private inner class Chrome : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val titlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = theme.keyMediumFace
            textSize = theme.sp(20f)
            textScaleX = EmojiGlyphs.mediumWidth(EmojiGlyphs.SEARCH_TITLE_WIDTH)
            color = theme.ink
        }
        private val textPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = theme.keyFace
            textSize = theme.sp(16f)
            color = theme.ink
        }
        private val caretPaint = Paint().apply { color = theme.accent }
        private val card = RectF()
        private val backCx = dp(EmojiSearchLayout.BACK_CX_DP)
        private val backCy = dp(EmojiSearchLayout.HEADER_DP) / 2f
        private val backR = dp(EmojiSearchLayout.BACK_RADIUS_DP)
        private val fieldCy = EmojiSearchLayout.fieldCenterY(density)
        private val textX = cardLeft + dp(EmojiSearchLayout.QUERY_X_DP)
        private val clearR = dp(EmojiSearchLayout.CLEAR_RADIUS_DP)
        private var pressed = NONE
        private var caretOn = true
        private var shownQuery: String? = null
        private var shownWidth = -1f
        private var shownText: String = ""
        private var shownAdvance = 0f
        private val blink = object : Runnable {
            override fun run() {
                caretOn = !caretOn
                invalidate()
                postDelayed(this, BLINK_MS)
            }
        }

        private fun clearCx() = width - cardLeft - dp(EmojiSearchLayout.CLEAR_CX_FROM_RIGHT_DP)

        fun showCaret() {
            caretOn = true
            removeCallbacks(blink)
            if (isAttachedToWindow && isShown) postDelayed(blink, BLINK_MS)
            invalidate()
        }

        override fun onDetachedFromWindow() {
            removeCallbacks(blink)
            super.onDetachedFromWindow()
        }

        override fun onVisibilityAggregated(isVisible: Boolean) {
            super.onVisibilityAggregated(isVisible)
            removeCallbacks(blink)
            caretOn = true
            if (isVisible) postDelayed(blink, BLINK_MS)
        }

        override fun onDraw(canvas: Canvas) {
            val w = width.toFloat()
            // Header: ← and the title.
            paint.color = if (pressed == BACK) theme.pressedKey else theme.key
            canvas.drawCircle(backCx, backCy, backR, paint)
            EmojiGlyphs.drawBack(canvas, backCx, backCy, glyphUnit, theme.ink, iconPaint)
            canvas.drawText(
                "Search emoji",
                dp(EmojiSearchLayout.TITLE_X_DP),
                dp(EmojiSearchLayout.TITLE_BASELINE_DP),
                titlePaint,
            )

            // The card, with the divider between the results and the field.
            val r = dp(EmojiSearchLayout.CARD_RADIUS_DP)
            card.set(cardLeft, cardTop, EmojiSearchLayout.cardRight(w, density), EmojiSearchLayout.cardBottom(density))
            paint.color = theme.key
            canvas.drawRoundRect(card, r, r, paint)
            paint.color = theme.separator
            val divider = EmojiSearchLayout.dividerTop(density)
            canvas.drawRect(card.left, divider, card.right, divider + dp(EmojiSearchLayout.DIVIDER_DP), paint)

            // The field: magnifier, query, caret, clear.
            EmojiGlyphs.drawMagnifier(
                canvas, cardLeft + dp(EmojiSearchLayout.MAGNIFIER_CX_DP), fieldCy - glyphUnit, glyphUnit, theme.ink, iconPaint,
            )
            val clearCx = clearCx()
            val room = (clearCx - clearR - dp(8f) - textX).coerceAtLeast(0f)
            if (shownQuery != query || shownWidth != room) {
                shownQuery = query
                shownWidth = room
                shownText = if (query.isEmpty()) "" else TextUtils.ellipsize(query, textPaint, room, TextUtils.TruncateAt.START).toString()
                shownAdvance = textPaint.measureText(shownText)
            }
            val baseline = fieldCy + dp(EmojiSearchLayout.QUERY_BASELINE_DP)
            if (shownText.isNotEmpty()) canvas.drawText(shownText, textX, baseline, textPaint)
            if (caretOn) {
                val x = textX + shownAdvance + dp(1f)
                val half = dp(EmojiSearchLayout.CARET_HEIGHT_DP) / 2f
                canvas.drawRect(x, fieldCy - half, x + dp(EmojiSearchLayout.CARET_WIDTH_DP), fieldCy + half, caretPaint)
            }
            if (query.isNotEmpty()) {
                if (pressed == CLEAR) {
                    paint.color = pressedTone
                    canvas.drawCircle(clearCx, fieldCy, dp(18f), paint)
                }
                EmojiGlyphs.drawClear(canvas, clearCx, fieldCy, glyphUnit, theme.ink, theme.key, iconPaint)
            }
        }

        private fun targetAt(x: Float, y: Float): Int = when {
            y < dp(EmojiSearchLayout.HEADER_DP) && x < backCx + backR + dp(8f) -> BACK
            query.isNotEmpty() && y > EmojiSearchLayout.dividerTop(density) && y < EmojiSearchLayout.cardBottom(density) &&
                x > clearCx() - dp(24f) -> CLEAR
            else -> NONE
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    pressed = targetAt(event.x, event.y)
                    if (pressed != NONE) invalidate()
                }
                MotionEvent.ACTION_UP -> {
                    val target = pressed
                    pressed = NONE
                    invalidate()
                    if (target != NONE && target == targetAt(event.x, event.y)) {
                        haptic()
                        if (target == BACK) listener.onCloseEmojiSearch() else listener.onClearEmojiSearch()
                    }
                }
                MotionEvent.ACTION_CANCEL -> { pressed = NONE; invalidate() }
            }
            return true
        }
    }

    private companion object {
        const val BLINK_MS = 500L
        const val NONE = 0
        const val BACK = 1
        const val CLEAR = 2
    }
}
