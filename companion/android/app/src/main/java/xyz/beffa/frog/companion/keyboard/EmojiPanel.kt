package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.ScrollView
import java.util.Locale
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round
import kotlin.math.sin

/**
 * 1:1 Gboard Material 3 emoji picker:
 * - Single combined top bar (`←`, "Emoji", inline `Search` pill, and scrollable monochrome vector
 *   category icons with a tonal selection circle).
 * - Full-bleed elevated grid surface (white in light mode, dark surface in dark mode) with 9-column
 *   Gboard density and ALL-CAPS section headers (Recent/frequent first).
 * - Clean bottom bar (`ABC`, quick search, active Emoji circle pill, and repeat-enabled Backspace).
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

    private enum class CatIcon {
        RECENT, SMILEY, PEOPLE, NATURE, FOOD, ACTIVITY, TRAVEL, OBJECTS, SYMBOLS, FLAGS
    }

    private class Section(val iconKind: CatIcon, val title: String, val emojis: List<String>)

    private val prefs = KeyboardPrefs(context)
    private val probe = Paint()
    private val s get() = theme.widthScale

    /** Only emoji this phone's font can draw, so no empty tofu boxes appear. */
    private val available: List<EmojiData.Category> = EmojiData.categories.map { c ->
        c.copy(emojis = c.emojis.filter { runCatching { probe.hasGlyph(it) }.getOrDefault(true) })
    }
    private var sections: List<Section> = emptyList()

    private val topBarHeight = round(theme.dp(50f * s)).toInt()
    private val bottomBarHeight = round(theme.dp(48f * s)).toInt()

    private val topBackAndSearch = TopFixedHeader()
    private val categoryStrip = CategoryStrip()
    private val categoryScroller = HorizontalScrollView(context).apply {
        isHorizontalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_NEVER
        addView(categoryStrip, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.MATCH_PARENT))
    }
    private val topRow = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        setBackgroundColor(theme.background)
        addView(topBackAndSearch, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.MATCH_PARENT))
        addView(categoryScroller, LinearLayout.LayoutParams(0, LayoutParams.MATCH_PARENT, 1f))
    }

    private val grid = Grid()
    private val scroll = ScrollView(context).apply {
        setBackgroundColor(if (theme.dark) theme.card else theme.key)
        isVerticalScrollBarEnabled = true
        scrollBarStyle = SCROLLBARS_INSIDE_OVERLAY
        overScrollMode = OVER_SCROLL_NEVER
        addView(grid, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        setOnScrollChangeListener { _, _, y, _, _ ->
            val sec = grid.sectionAt(y)
            if (categoryStrip.selected != sec) {
                categoryStrip.selected = sec
                scrollCategoryIntoView(sec)
            }
        }
    }
    private val bottomBar = BottomBar()

    var fixedHeight = 0
        set(value) { if (field != value) { field = value; requestLayout() } }

    init {
        setBackgroundColor(theme.background)
        addView(topRow, LayoutParams(LayoutParams.MATCH_PARENT, topBarHeight, Gravity.TOP))
        addView(
            scroll,
            LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT).apply {
                topMargin = topBarHeight
                bottomMargin = bottomBarHeight
            },
        )
        addView(bottomBar, LayoutParams(LayoutParams.MATCH_PARENT, bottomBarHeight, Gravity.BOTTOM))
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        super.onMeasure(
            widthMeasureSpec,
            if (fixedHeight > 0) MeasureSpec.makeMeasureSpec(fixedHeight, MeasureSpec.EXACTLY) else heightMeasureSpec,
        )
    }

    /** Rebuilds the sections with Gboard-style frequent/recent emojis always first, and scrolls to top. */
    fun open() {
        val recent = prefs.loadEmojiUsage().recentStrip(MAX_RECENT)
        sections = buildList {
            add(Section(CatIcon.RECENT, "RECENT", recent))
            available.forEach { cat ->
                add(Section(iconForCategory(cat.name), cat.name.uppercase(Locale.ROOT), cat.emojis))
            }
        }
        grid.rebuild()
        categoryStrip.requestLayout()
        categoryStrip.invalidate()
        scroll.scrollTo(0, 0)
        categoryStrip.selected = 0
        categoryScroller.scrollTo(0, 0)
    }

    private fun iconForCategory(name: String): CatIcon = when {
        name.startsWith("Smileys", true) -> CatIcon.SMILEY
        name.startsWith("People", true) -> CatIcon.PEOPLE
        name.startsWith("Animals", true) -> CatIcon.NATURE
        name.startsWith("Food", true) -> CatIcon.FOOD
        name.startsWith("Activities", true) -> CatIcon.ACTIVITY
        name.startsWith("Travel", true) -> CatIcon.TRAVEL
        name.startsWith("Objects", true) -> CatIcon.OBJECTS
        name.startsWith("Symbols", true) -> CatIcon.SYMBOLS
        else -> CatIcon.FLAGS
    }

    private fun scrollCategoryIntoView(index: Int) {
        val cx = categoryStrip.centerXOf(index)
        val target = (cx - categoryScroller.width / 2f).toInt().coerceAtLeast(0)
        categoryScroller.smoothScrollTo(target, 0)
    }

    private fun picked(emoji: String) {
        prefs.recordEmoji(emoji)
        listener.onEmoji(emoji)
    }

    // Top bar: Back circle + "Emoji" + Search pill ------------------------------------------------

    @SuppressLint("ViewConstructor")
    private inner class TopFixedHeader : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val titlePaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val searchPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val searchPill = RectF()
        private var pressed = 0 // 1 = back, 2 = search

        private val backCx get() = theme.dp(25f * s)
        private val backR get() = theme.dp(17f * s)
        private val titleLeft get() = theme.dp(50f * s)
        private val searchLeft get() = theme.dp(106f * s)
        private val searchW get() = theme.dp(98f * s)
        private val totalW get() = round(searchLeft + searchW + theme.dp(6f * s)).toInt()

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            setMeasuredDimension(totalW, MeasureSpec.getSize(heightMeasureSpec))
        }

        override fun onDraw(canvas: Canvas) {
            val cy = height / 2f
            // Left circular surface Back button (exact Gboard white circle in light, key surface in dark).
            paint.color = if (pressed == 1) theme.pressedKey else theme.key
            canvas.drawCircle(backCx, cy, backR, paint)
            Icons.draw(canvas, Icons.Kind.BACK, backCx, cy, theme.dp(20f * s), theme.ink, iconPaint, theme.dp(2.0f * s))

            // "Emoji" title
            titlePaint.color = theme.ink
            titlePaint.typeface = theme.keyMediumFace
            titlePaint.textSize = theme.dp(16.5f * s)
            val tfm = titlePaint.fontMetrics
            canvas.drawText("Emoji", titleLeft, cy - (tfm.ascent + tfm.descent) / 2f, titlePaint)

            // Rounded inline "Search" pill
            val ph = theme.dp(34f * s)
            searchPill.set(round(searchLeft), round(cy - ph / 2f), round(searchLeft + searchW), round(cy + ph / 2f))
            paint.color = if (pressed == 2) theme.pressedKey else theme.key
            canvas.drawRoundRect(searchPill, ph / 2f, ph / 2f, paint)
            Icons.draw(canvas, Icons.Kind.SEARCH, searchPill.left + theme.dp(17f * s), cy, theme.dp(17f * s), theme.ink, iconPaint, theme.dp(1.85f * s))
            searchPaint.color = theme.muted
            searchPaint.typeface = theme.keyFace
            searchPaint.textSize = theme.dp(14.5f * s)
            val sfm = searchPaint.fontMetrics
            canvas.drawText("Search", searchPill.left + theme.dp(32f * s), cy - (sfm.ascent + sfm.descent) / 2f, searchPaint)
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            fun area(x: Float): Int = when {
                x < titleLeft -> 1
                x >= searchLeft - theme.dp(4f * s) -> 2
                else -> 0
            }
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> { pressed = area(event.x); invalidate() }
                MotionEvent.ACTION_UP -> {
                    val a = area(event.x)
                    if (a != 0 && a == pressed) {
                        if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                        if (a == 1) listener.onEmojiClose() else listener.onEmojiSearchStart()
                    }
                    pressed = 0
                    invalidate()
                }
                MotionEvent.ACTION_CANCEL -> { pressed = 0; invalidate() }
            }
            return true
        }
    }

    // Top bar: scrollable monochrome vector category icons ----------------------------------------

    @SuppressLint("ViewConstructor")
    private inner class CategoryStrip : View(context) {
        var selected = 0
            set(value) { if (field != value) { field = value; invalidate() } }

        private val itemW get() = theme.dp(40f * s)
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val path = Path()
        private var downIdx = -1
        private var downX = 0f
        private val slop = ViewConfiguration.get(context).scaledTouchSlop

        fun centerXOf(index: Int): Float = theme.dp(4f * s) + (index + 0.5f) * itemW

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val w = round(theme.dp(10f * s) + max(1, sections.size) * itemW).toInt()
            setMeasuredDimension(w, MeasureSpec.getSize(heightMeasureSpec))
        }

        override fun onDraw(canvas: Canvas) {
            val cy = height / 2f
            val r = theme.dp(16.5f * s)
            val iconSize = theme.dp(19f * s)
            val stroke = theme.dp(1.75f * s)
            sections.forEachIndexed { i, sec ->
                val cx = centerXOf(i)
                if (i == selected) {
                    paint.color = theme.specialKey
                    canvas.drawCircle(cx, cy, r, paint)
                } else if (i == downIdx) {
                    paint.color = theme.pressedKey
                    canvas.drawCircle(cx, cy, r, paint)
                }
                val color = if (i == selected) theme.onSpecialKey else theme.muted
                drawCategoryIcon(canvas, sec.iconKind, cx, cy, iconSize, color, stroke)
            }
        }

        private fun drawCategoryIcon(canvas: Canvas, kind: CatIcon, cx: Float, cy: Float, size: Float, color: Int, stroke: Float) {
            val r = size * 0.42f
            iconPaint.color = color
            iconPaint.style = Paint.Style.STROKE
            iconPaint.strokeWidth = stroke
            iconPaint.strokeCap = Paint.Cap.ROUND
            iconPaint.strokeJoin = Paint.Join.ROUND

            when (kind) {
                CatIcon.RECENT -> {
                    canvas.drawCircle(cx, cy, r, iconPaint)
                    canvas.drawLine(cx, cy - r * 0.52f, cx, cy + r * 0.04f, iconPaint)
                    canvas.drawLine(cx, cy + r * 0.04f, cx + r * 0.42f, cy + r * 0.28f, iconPaint)
                }
                CatIcon.SMILEY -> Icons.draw(canvas, Icons.Kind.EMOJI, cx, cy, size * 1.05f, color, iconPaint, stroke)
                CatIcon.PEOPLE -> {
                    // Person silhouette (head + open arms/body matching Gboard's People tab icon)
                    canvas.drawCircle(cx, cy - r * 0.58f, r * 0.24f, iconPaint)
                    canvas.drawLine(cx - r * 0.65f, cy - r * 0.12f, cx + r * 0.65f, cy - r * 0.12f, iconPaint)
                    canvas.drawLine(cx, cy - r * 0.12f, cx, cy + r * 0.35f, iconPaint)
                    canvas.drawLine(cx, cy + r * 0.35f, cx - r * 0.38f, cy + r * 0.85f, iconPaint)
                    canvas.drawLine(cx, cy + r * 0.35f, cx + r * 0.38f, cy + r * 0.85f, iconPaint)
                }
                CatIcon.NATURE -> {
                    // Paw print (3 toes + pad)
                    iconPaint.style = Paint.Style.FILL
                    canvas.drawCircle(cx - r * 0.52f, cy - r * 0.25f, r * 0.18f, iconPaint)
                    canvas.drawCircle(cx, cy - r * 0.52f, r * 0.19f, iconPaint)
                    canvas.drawCircle(cx + r * 0.52f, cy - r * 0.25f, r * 0.18f, iconPaint)
                    canvas.drawOval(cx - r * 0.46f, cy - r * 0.04f, cx + r * 0.46f, cy + r * 0.68f, iconPaint)
                }
                CatIcon.FOOD -> {
                    // Coffee mug
                    val body = RectF(cx - r * 0.65f, cy - r * 0.45f, cx + r * 0.32f, cy + r * 0.58f)
                    canvas.drawRoundRect(body, r * 0.2f, r * 0.2f, iconPaint)
                    canvas.drawArc(cx + r * 0.22f, cy - r * 0.25f, cx + r * 0.78f, cy + r * 0.28f, -90f, 180f, false, iconPaint)
                    canvas.drawLine(cx - r * 0.68f, cy + r * 0.84f, cx + r * 0.42f, cy + r * 0.84f, iconPaint)
                }
                CatIcon.ACTIVITY -> {
                    // Basketball / ball with curved seams
                    canvas.drawCircle(cx, cy, r, iconPaint)
                    canvas.drawLine(cx - r, cy, cx + r, cy, iconPaint)
                    canvas.drawLine(cx, cy - r, cx, cy + r, iconPaint)
                }
                CatIcon.TRAVEL -> {
                    // Minimal car outline
                    path.reset()
                    path.moveTo(cx - r * 0.8f, cy + r * 0.05f)
                    path.lineTo(cx - r * 0.5f, cy - r * 0.52f)
                    path.lineTo(cx + r * 0.5f, cy - r * 0.52f)
                    path.lineTo(cx + r * 0.8f, cy + r * 0.05f)
                    path.lineTo(cx + r * 0.8f, cy + r * 0.52f)
                    path.lineTo(cx - r * 0.8f, cy + r * 0.52f)
                    path.close()
                    canvas.drawPath(path, iconPaint)
                    iconPaint.style = Paint.Style.FILL
                    canvas.drawCircle(cx - r * 0.45f, cy + r * 0.26f, r * 0.14f, iconPaint)
                    canvas.drawCircle(cx + r * 0.45f, cy + r * 0.26f, r * 0.14f, iconPaint)
                }
                CatIcon.OBJECTS -> {
                    // Lightbulb
                    canvas.drawCircle(cx, cy - r * 0.2f, r * 0.56f, iconPaint)
                    canvas.drawLine(cx - r * 0.3f, cy + r * 0.56f, cx + r * 0.3f, cy + r * 0.56f, iconPaint)
                    canvas.drawLine(cx - r * 0.22f, cy + r * 0.82f, cx + r * 0.22f, cy + r * 0.82f, iconPaint)
                }
                CatIcon.SYMBOLS -> {
                    // Heart outline
                    path.reset()
                    path.moveTo(cx, cy + r * 0.78f)
                    path.cubicTo(cx - r * 1.15f, cy + r * 0.08f, cx - r * 0.9f, cy - r * 0.85f, cx, cy - r * 0.26f)
                    path.cubicTo(cx + r * 0.9f, cy - r * 0.85f, cx + r * 1.15f, cy + r * 0.08f, cx, cy + r * 0.78f)
                    canvas.drawPath(path, iconPaint)
                }
                CatIcon.FLAGS -> {
                    // Flag on pole
                    canvas.drawLine(cx - r * 0.55f, cy - r * 0.8f, cx - r * 0.55f, cy + r * 0.82f, iconPaint)
                    path.reset()
                    path.moveTo(cx - r * 0.55f, cy - r * 0.72f)
                    path.lineTo(cx + r * 0.68f, cy - r * 0.42f)
                    path.lineTo(cx - r * 0.55f, cy + r * 0.06f)
                    canvas.drawPath(path, iconPaint)
                }
            }
        }

        private fun indexAt(x: Float): Int =
            ((x - theme.dp(4f * s)) / itemW).toInt().coerceIn(0, sections.lastIndex.coerceAtLeast(0))

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.x
                    downIdx = indexAt(event.x)
                    invalidate()
                }
                MotionEvent.ACTION_MOVE -> {
                    if (downIdx >= 0 && abs(event.x - downX) > slop) {
                        downIdx = -1
                        invalidate()
                    }
                }
                MotionEvent.ACTION_UP -> {
                    val idx = downIdx
                    downIdx = -1
                    if (idx >= 0 && idx == indexAt(event.x)) {
                        if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                        selected = idx
                        scroll.smoothScrollTo(0, grid.topOf(idx))
                    }
                    invalidate()
                }
                MotionEvent.ACTION_CANCEL -> { downIdx = -1; invalidate() }
            }
            return true
        }
    }

    // 9-column full-bleed Gboard emoji grid -------------------------------------------------------

    @SuppressLint("ViewConstructor")
    private inner class Grid : View(context) {
        private val cell get() = theme.dp(44f * s)
        private val header get() = theme.dp(32f * s)
        private val padX get() = theme.dp(6f * s)
        private var columns = 9
        private var cellWidth = 0f
        private var tops = IntArray(0)
        private var total = 0

        private val emojiPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textAlign = Paint.Align.CENTER
            textSize = theme.dp(27.5f * s)
        }
        private val headerPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = theme.keyMediumFace
            textSize = theme.dp(11.5f * s)
            letterSpacing = 0.06f
            color = theme.muted
        }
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
            columns = if (w < theme.dp(310f)) 8 else 9
            cellWidth = (w - padX * 2f) / columns
            tops = IntArray(sections.size)
            var y = theme.dp(4f * s)
            sections.forEachIndexed { i, sec ->
                tops[i] = y.toInt()
                val rows = (sec.emojis.size + columns - 1) / columns
                y += header + rows * cell + theme.dp(4f * s)
            }
            total = (y + theme.dp(10f * s)).toInt()
        }

        fun sectionAt(scrollY: Int): Int = tops.indexOfLast { it <= scrollY + theme.dp(12f * s) }.coerceAtLeast(0)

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
            val c = cell
            val h = header
            sections.forEachIndexed { si, sec ->
                val top = tops[si].toFloat()
                val rows = (sec.emojis.size + columns - 1) / columns
                val bottom = top + h + rows * c
                if (bottom < clipRect.top || top > clipRect.bottom) return@forEachIndexed
                if (top + h >= clipRect.top && top <= clipRect.bottom) {
                    canvas.drawText(
                        sec.title,
                        theme.dp(14f * s),
                        top + h * 0.56f - (hm.ascent + hm.descent) / 2f,
                        headerPaint,
                    )
                }
                if (sec.emojis.isEmpty()) return@forEachIndexed
                val firstRow = (((clipRect.top - top - h) / c).toInt()).coerceAtLeast(0)
                val lastRow = (((clipRect.bottom - top - h) / c).toInt()).coerceAtMost(rows - 1)
                for (row in firstRow..lastRow) {
                    val startIdx = row * columns
                    val endIdx = min(sec.emojis.lastIndex, startIdx + columns - 1)
                    val cy = top + h + (row + 0.5f) * c
                    for (i in startIdx..endIdx) {
                        val cx = padX + (i % columns + 0.5f) * cellWidth
                        if (pressed == si to i) canvas.drawCircle(cx, cy, min(cellWidth, c) * 0.45f, pressPaint)
                        canvas.drawText(sec.emojis[i], cx, cy - (fm.ascent + fm.descent) / 2f, emojiPaint)
                    }
                }
            }
        }

        private fun hit(x: Float, y: Float): Pair<Int, Int>? {
            val si = tops.indexOfLast { it <= y }.takeIf { it >= 0 } ?: return null
            val inSection = y - tops[si] - header
            if (inSection < 0f) return null
            val row = (inSection / cell).toInt()
            val col = ((x - padX) / cellWidth).toInt().coerceIn(0, columns - 1)
            val i = row * columns + col
            return if (i in sections[si].emojis.indices) si to i else null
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

    // Gboard-style bottom bar: ABC · Search · Active Emoji pill · Backspace -----------------------

    @SuppressLint("ViewConstructor")
    private inner class BottomBar : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
        private val handler = Handler(Looper.getMainLooper())
        private var deleteRepeats = 0
        private var pressedArea = 0 // 1 = ABC, 2 = search, 3 = delete
        private val repeat = object : Runnable {
            override fun run() {
                deleteRepeats++
                listener.onDelete(deleteRepeats)
                handler.postDelayed(this, if (deleteRepeats > 12) 90L else 55L)
            }
        }

        private val abcCx get() = theme.dp(34f * s)
        private val searchCx get() = theme.dp(96f * s)
        private val emojiCx get() = width / 2f
        private val deleteCx get() = width - theme.dp(34f * s)

        private fun areaAt(x: Float): Int = when {
            x < theme.dp(64f * s) -> 1
            x < theme.dp(128f * s) -> 2
            x > width - theme.dp(68f * s) -> 3
            else -> 0
        }

        override fun onDraw(canvas: Canvas) {
            canvas.drawColor(theme.background)
            val cy = height / 2f
            val tapR = theme.dp(19f * s)

            // ABC button (clean flat Gboard lettering)
            if (pressedArea == 1) {
                paint.color = theme.pressedKey
                canvas.drawCircle(abcCx, cy, tapR, paint)
            }
            textPaint.color = theme.ink
            textPaint.typeface = theme.keyMediumFace
            textPaint.textSize = theme.dp(15.5f * s)
            val fm = textPaint.fontMetrics
            canvas.drawText("ABC", abcCx, cy - (fm.ascent + fm.descent) / 2f, textPaint)

            // Search quick icon
            if (pressedArea == 2) {
                paint.color = theme.pressedKey
                canvas.drawCircle(searchCx, cy, tapR, paint)
            }
            Icons.draw(canvas, Icons.Kind.SEARCH, searchCx, cy, theme.dp(20.5f * s), theme.ink, iconPaint, theme.dp(1.9f * s))

            // Center active Emoji filled circle (exact Gboard Material 3 accent pill)
            paint.color = theme.enterKey
            canvas.drawCircle(emojiCx, cy, theme.dp(18.5f * s), paint)
            Icons.draw(canvas, Icons.Kind.EMOJI, emojiCx, cy, theme.dp(21f * s), theme.onEnterKey, iconPaint, theme.dp(1.9f * s))

            // Right Backspace button
            if (pressedArea == 3) {
                paint.color = theme.pressedKey
                canvas.drawCircle(deleteCx, cy, tapR, paint)
            }
            Icons.draw(canvas, Icons.Kind.DELETE, deleteCx, cy, theme.dp(23f * s), theme.ink, iconPaint, theme.dp(1.9f * s))
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    pressedArea = areaAt(event.x)
                    if (pressedArea != 0) listener.onKeyFeedback()
                    if (pressedArea == 3) {
                        deleteRepeats = 0
                        listener.onDelete(0)
                        handler.postDelayed(repeat, 340L)
                    }
                    invalidate()
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    handler.removeCallbacks(repeat)
                    val a = pressedArea
                    pressedArea = 0
                    if (event.actionMasked == MotionEvent.ACTION_UP) {
                        when {
                            a == 1 && areaAt(event.x) == 1 -> listener.onEmojiClose()
                            a == 2 && areaAt(event.x) == 2 -> listener.onEmojiSearchStart()
                            a == 3 -> listener.onDeleteRelease()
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
        const val MAX_RECENT = 36
    }
}
