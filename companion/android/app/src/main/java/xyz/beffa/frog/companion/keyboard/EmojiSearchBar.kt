package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.round

/**
 * Gboard-style live emoji search bar that replaces the top strip while keeping Frog Keyboard's
 * letter keys open underneath:
 * - Top row: Back button + rounded search pill showing the live query (with clear X).
 * - Second row: horizontally scrollable matching emojis (or recents when empty); tapping any emoji
 *   inserts it straight into the app's text field.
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
    private var results: List<String> = emptyList()

    private val header = HeaderView()
    private val rowContainer = LinearLayout(context).apply {
        orientation = HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        val p = theme.dp(8f).toInt()
        setPadding(p, 0, p, 0)
    }
    private val scroller = HorizontalScrollView(context).apply {
        isHorizontalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_NEVER
        addView(rowContainer, LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    init {
        orientation = VERTICAL
        setBackgroundColor(theme.stripBackground)
        addView(header, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, theme.dp(46f).toInt()))
        addView(scroller, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, theme.dp(44f).toInt()))
    }

    fun update(newQuery: String, emojis: List<String>) {
        query = newQuery
        results = emojis
        header.invalidate()
        renderResults()
    }

    private fun renderResults() {
        rowContainer.removeAllViews()
        if (results.isEmpty()) {
            rowContainer.addView(TextView(context).apply {
                text = if (query.isEmpty()) "Type to search emojis (e.g. heart, frog, party)" else "No emoji for \"$query\""
                setTextColor(theme.muted)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
                typeface = theme.keyFace
                gravity = Gravity.CENTER_VERTICAL
                setPadding(theme.dp(8f).toInt(), 0, theme.dp(8f).toInt(), 0)
            })
            return
        }
        val cellW = theme.dp(44f).toInt()
        val cellH = theme.dp(40f).toInt()
        for (emoji in results) {
            rowContainer.addView(
                TextView(context).apply {
                    text = emoji
                    gravity = Gravity.CENTER
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 25f)
                    isClickable = true
                    setOnClickListener {
                        if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                        listener.onPickSearchEmoji(emoji)
                    }
                },
                LayoutParams(cellW, cellH),
            )
        }
        scroller.scrollTo(0, 0)
    }

    @SuppressLint("ViewConstructor")
    private inner class HeaderView : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val textPaint = android.text.TextPaint(Paint.ANTI_ALIAS_FLAG)
        private val pillRect = RectF()
        private var pressed = 0 // 1 = back, 2 = clear

        override fun onDraw(canvas: Canvas) {
            canvas.drawColor(theme.stripBackground)
            val cy = height / 2f
            val backX = theme.dp(24f)
            paint.color = if (pressed == 1) theme.pressedSpecialKey else theme.specialKey
            canvas.drawCircle(backX, cy, theme.dp(17f), paint)
            Icons.draw(canvas, Icons.Kind.BACK, backX, cy, theme.dp(20f), theme.onSpecialKey, iconPaint, theme.dp(2f))

            val pillH = theme.dp(34f)
            pillRect.set(
                round(theme.dp(48f)),
                round(cy - pillH / 2f),
                round(width - theme.dp(12f)),
                round(cy + pillH / 2f),
            )
            paint.color = theme.key
            canvas.drawRoundRect(pillRect, pillH / 2f, pillH / 2f, paint)

            Icons.draw(canvas, Icons.Kind.SEARCH, pillRect.left + theme.dp(18f), cy, theme.dp(17f), theme.muted, iconPaint, theme.dp(1.8f))

            textPaint.typeface = theme.keyFace
            textPaint.textSize = theme.sp(15f)
            val display = if (query.isEmpty()) "Search emoji" else "$query|"
            textPaint.color = if (query.isEmpty()) theme.muted else theme.ink
            val textLeft = pillRect.left + theme.dp(34f)
            val rightLimit = if (query.isNotEmpty()) pillRect.right - theme.dp(36f) else pillRect.right - theme.dp(14f)
            val shown = TextUtils.ellipsize(display, textPaint, (rightLimit - textLeft).coerceAtLeast(0f), TextUtils.TruncateAt.START).toString()
            val fm = textPaint.fontMetrics
            canvas.drawText(shown, textLeft, cy - (fm.ascent + fm.descent) / 2f, textPaint)

            if (query.isNotEmpty()) {
                val cx = pillRect.right - theme.dp(18f)
                if (pressed == 2) {
                    paint.color = theme.pressedKey
                    canvas.drawCircle(cx, cy, theme.dp(13f), paint)
                }
                iconPaint.color = theme.muted
                iconPaint.style = Paint.Style.STROKE
                iconPaint.strokeWidth = theme.dp(1.8f)
                iconPaint.strokeCap = Paint.Cap.ROUND
                val d = theme.dp(4.8f)
                canvas.drawLine(cx - d, cy - d, cx + d, cy + d, iconPaint)
                canvas.drawLine(cx + d, cy - d, cx - d, cy + d, iconPaint)
            }
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            fun area(x: Float): Int = when {
                x < theme.dp(48f) -> 1
                query.isNotEmpty() && x > pillRect.right - theme.dp(38f) -> 2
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
}
