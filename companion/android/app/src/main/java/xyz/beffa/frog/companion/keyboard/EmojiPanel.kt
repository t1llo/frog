package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.widget.FrameLayout
import android.widget.ScrollView
import kotlin.math.abs
import kotlin.math.max

/**
 * The emoji panel that takes the keys' place: recently used first, then each category, in one scrolling
 * grid. The bar at the bottom jumps between categories and has ABC and delete, like Gboard's.
 */
@SuppressLint("ViewConstructor")
class EmojiPanel(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : FrameLayout(context) {

    interface Listener {
        fun onEmoji(emoji: String)
        fun onEmojiClose()
        fun onEmojiSearchStart()
        fun onDelete(repeat: Int)
        fun onDeleteRelease()
        fun onKeyFeedback()
    }

    private class Section(val icon: String, val title: String, val emojis: List<String>)

    private val prefs = KeyboardPrefs(context)
    private val probe = Paint()
    /** Only emoji this phone's font can draw, so no empty boxes. */
    private val available: List<EmojiData.Category> = EmojiData.categories.map { c ->
        c.copy(emojis = c.emojis.filter { runCatching { probe.hasGlyph(it) }.getOrDefault(true) })
    }
    private var sections: List<Section> = emptyList()

    private val grid = Grid()
    private val scroll = ScrollView(context).apply {
        isVerticalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_NEVER
        addView(grid)
        setOnScrollChangeListener { _, _, y, _, _ -> bar.selected = grid.sectionAt(y) }
    }
    private val searchBar = SearchTriggerView()
    private val bar = Bar()

    var fixedHeight = 0
        set(value) { if (field != value) { field = value; requestLayout() } }

    init {
        setBackgroundColor(theme.background)
        val searchHeight = theme.dp(42f).toInt()
        val barHeight = theme.dp(48f).toInt()
        addView(searchBar, LayoutParams(LayoutParams.MATCH_PARENT, searchHeight, android.view.Gravity.TOP))
        addView(
            scroll,
            LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT).apply {
                topMargin = searchHeight
                bottomMargin = barHeight
            },
        )
        addView(bar, LayoutParams(LayoutParams.MATCH_PARENT, barHeight, android.view.Gravity.BOTTOM))
    }

    @SuppressLint("ViewConstructor")
    private inner class SearchTriggerView : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val pill = RectF()
        private var down = false

        override fun onDraw(canvas: Canvas) {
            canvas.drawColor(theme.background)
            val h = theme.dp(34f)
            val cy = height / 2f
            pill.set(theme.dp(10f), cy - h / 2f, width - theme.dp(10f), cy + h / 2f)
            paint.color = if (down) theme.pressedKey else theme.key
            canvas.drawRoundRect(pill, h / 2f, h / 2f, paint)
            Icons.draw(canvas, Icons.Kind.SEARCH, pill.left + theme.dp(18f), cy, theme.dp(17f), theme.muted, iconPaint, theme.dp(1.8f))
            textPaint.color = theme.muted
            textPaint.typeface = theme.keyFace
            textPaint.textSize = theme.sp(14.5f)
            val fm = textPaint.fontMetrics
            canvas.drawText("Search emoji", pill.left + theme.dp(35f), cy - (fm.ascent + fm.descent) / 2f, textPaint)
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> { down = true; invalidate() }
                MotionEvent.ACTION_UP -> {
                    if (down) {
                        if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                        listener.onEmojiSearchStart()
                    }
                    down = false
                    invalidate()
                }
                MotionEvent.ACTION_CANCEL -> { down = false; invalidate() }
            }
            return true
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        super.onMeasure(widthMeasureSpec, if (fixedHeight > 0) MeasureSpec.makeMeasureSpec(fixedHeight, MeasureSpec.EXACTLY) else heightMeasureSpec)
    }

    /** Rebuilds the sections with Gboard-style frequent/recent emojis always first, and scrolls to top. */
    fun open() {
        val recent = prefs.loadEmojiUsage().recentStrip(MAX_RECENT)
        sections = buildList {
            add(Section("🕘", "Recent", recent))
            available.forEach { add(Section(it.icon, it.name, it.emojis)) }
        }
        grid.rebuild()
        bar.invalidate()
        scroll.scrollTo(0, 0)
        bar.selected = 0
    }

    private fun picked(emoji: String) {
        prefs.recordEmoji(emoji)
        listener.onEmoji(emoji)
    }

    // The grid ------------------------------------------------------------------------------------

    @SuppressLint("ViewConstructor")
    private inner class Grid : View(context) {
        private val cell = theme.dp(46f)
        private val header = theme.dp(30f)
        private var columns = 8
        private var cellWidth = 0f
        /** Top of each section's header, in grid coordinates. */
        private var tops = IntArray(0)
        private var total = 0
        private val emojiPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER; textSize = theme.sp(27f) }
        private val headerPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = theme.sp(12f); color = theme.muted }
        private val pressPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = theme.pressedKey }
        private var pressed: Pair<Int, Int>? = null
        private var downX = 0f
        private var downY = 0f
        private val slop = ViewConfiguration.get(context).scaledTouchSlop

        fun rebuild() {
            if (width > 0) layoutSections(width)
            requestLayout()
            invalidate()
        }

        private fun layoutSections(w: Int) {
            columns = max(8, (w / theme.dp(44f)).toInt())
            cellWidth = (w - theme.dp(8f)) / columns
            tops = IntArray(sections.size)
            var y = 0f
            sections.forEachIndexed { i, s ->
                tops[i] = y.toInt()
                y += header + ((s.emojis.size + columns - 1) / columns) * cell
            }
            total = (y + theme.dp(8f)).toInt()
        }

        fun sectionAt(scrollY: Int): Int = tops.indexOfLast { it <= scrollY + theme.dp(8f) }.coerceAtLeast(0)

        fun topOf(section: Int): Int = tops.getOrElse(section) { 0 }

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val w = MeasureSpec.getSize(widthMeasureSpec)
            layoutSections(w)
            setMeasuredDimension(w, total)
        }

        private val clipRect = android.graphics.Rect()

        override fun onDraw(canvas: Canvas) {
            canvas.getClipBounds(clipRect)
            val fm = emojiPaint.fontMetrics
            val hm = headerPaint.fontMetrics
            sections.forEachIndexed { si, s ->
                val top = tops[si].toFloat()
                val bottom = top + header + ((s.emojis.size + columns - 1) / columns) * cell
                if (bottom < clipRect.top || top > clipRect.bottom) return@forEachIndexed
                if (top + header >= clipRect.top && top <= clipRect.bottom) {
                    canvas.drawText(s.title, theme.dp(12f), top + header / 2 - (hm.ascent + hm.descent) / 2 + theme.dp(3f), headerPaint)
                }
                val firstRow = (((clipRect.top - top - header) / cell).toInt()).coerceAtLeast(0)
                val lastRow = (((clipRect.bottom - top - header) / cell).toInt()).coerceAtMost((s.emojis.size - 1) / columns)
                for (row in firstRow..lastRow) {
                    val startIdx = row * columns
                    val endIdx = minOf(s.emojis.size - 1, startIdx + columns - 1)
                    val cy = top + header + (row + 0.5f) * cell
                    for (i in startIdx..endIdx) {
                        val cx = theme.dp(4f) + (i % columns + 0.5f) * cellWidth
                        if (pressed == si to i) canvas.drawCircle(cx, cy, cell * 0.44f, pressPaint)
                        canvas.drawText(s.emojis[i], cx, cy - (fm.ascent + fm.descent) / 2, emojiPaint)
                    }
                }
            }
        }

        private fun hit(x: Float, y: Float): Pair<Int, Int>? {
            val si = tops.indexOfLast { it <= y }.takeIf { it >= 0 } ?: return null
            val inSection = y - tops[si] - header
            if (inSection < 0) return null
            val i = (inSection / cell).toInt() * columns + ((x - theme.dp(4f)) / cellWidth).toInt().coerceIn(0, columns - 1)
            return if (i < sections[si].emojis.size) si to i else null
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.x
                    downY = event.y
                    pressed = hit(event.x, event.y)
                    invalidate()
                }
                MotionEvent.ACTION_MOVE -> if (pressed != null && (abs(event.x - downX) > slop || abs(event.y - downY) > slop)) {
                    pressed = null
                    invalidate()
                }
                MotionEvent.ACTION_UP -> {
                    pressed?.let { (si, i) ->
                        listener.onKeyFeedback()
                        picked(sections[si].emojis[i])
                    }
                    pressed = null
                    invalidate()
                }
                MotionEvent.ACTION_CANCEL -> { pressed = null; invalidate() }
            }
            return true
        }
    }

    // The bar -------------------------------------------------------------------------------------

    @SuppressLint("ViewConstructor")
    private inner class Bar : View(context) {
        var selected = 0
            set(value) { if (field != value) { field = value; invalidate() } }

        private val side = theme.dp(56f)
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
        private val handler = Handler(Looper.getMainLooper())
        private var deleteRepeats = 0
        private var pressedArea = -3
        private val repeat = object : Runnable {
            override fun run() {
                deleteRepeats++
                listener.onDelete(deleteRepeats)
                handler.postDelayed(this, if (deleteRepeats > 12) 90L else 55L)
            }
        }

        private fun slotWidth() = (width - side * 2) / max(1, sections.size)

        /** -1 ABC, -2 delete, or a section index. */
        private fun areaAt(x: Float): Int = when {
            x < side -> -1
            x > width - side -> -2
            else -> ((x - side) / slotWidth()).toInt().coerceIn(0, sections.lastIndex)
        }

        override fun onDraw(canvas: Canvas) {
            canvas.drawColor(theme.background)
            val cy = height / 2f
            // ABC full pill matching Gboard's bottom bar.
            val abcRect = RectF(theme.dp(6f), theme.dp(7f), side - theme.dp(4f), height - theme.dp(7f))
            paint.color = if (pressedArea == -1) theme.pressedSpecialKey else theme.specialKey
            canvas.drawRoundRect(abcRect, abcRect.height() / 2f, abcRect.height() / 2f, paint)
            text.color = theme.onSpecialKey
            text.textSize = theme.sp(14f)
            text.typeface = theme.keyMediumFace
            val fm = text.fontMetrics
            canvas.drawText("ABC", abcRect.centerX(), cy - (fm.ascent + fm.descent) / 2, text)
            // Categories: the current one full strength on a soft fill, the rest faded.
            val w = slotWidth()
            text.typeface = android.graphics.Typeface.DEFAULT
            text.textSize = theme.sp(18f)
            val em = text.fontMetrics
            sections.forEachIndexed { i, s ->
                val cx = side + (i + 0.5f) * w
                if (i == selected) {
                    paint.color = theme.specialKey
                    canvas.drawCircle(cx, cy, theme.dp(17f), paint)
                }
                text.alpha = if (i == selected) 255 else 110
                canvas.drawText(s.icon, cx, cy - (em.ascent + em.descent) / 2, text)
            }
            text.alpha = 255
            // Delete
            if (pressedArea == -2) {
                paint.color = theme.pressedKey
                canvas.drawCircle(width - side / 2, cy, theme.dp(18f), paint)
            }
            Icons.draw(canvas, Icons.Kind.DELETE, width - side / 2, cy, theme.dp(22f), theme.ink, iconPaint)
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    pressedArea = areaAt(event.x)
                    listener.onKeyFeedback()
                    if (pressedArea == -2) {
                        deleteRepeats = 0
                        listener.onDelete(0)
                        handler.postDelayed(repeat, 380L)
                    }
                    invalidate()
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    handler.removeCallbacks(repeat)
                    val area = pressedArea
                    pressedArea = -3
                    if (event.actionMasked == MotionEvent.ACTION_UP) {
                        when {
                            area == -1 -> listener.onEmojiClose()
                            area == -2 -> listener.onDeleteRelease()
                            area >= 0 && area == areaAt(event.x) -> {
                                if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                                scroll.smoothScrollTo(0, grid.topOf(area))
                                selected = area
                            }
                        }
                    }
                    invalidate()
                }
            }
            return true
        }

        override fun onDetachedFromWindow() {
            handler.removeCallbacks(repeat)
            super.onDetachedFromWindow()
        }
    }

    private companion object {
        const val MAX_RECENT = 32
    }
}
