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
import android.view.ViewConfiguration
import androidx.core.graphics.ColorUtils
import kotlin.math.round

/**
 * 1:1 Gboard-style top bar:
 * - Left anchor: Gboard 4-square features icon (24dp at 22.3dp) — flips to Back arrow while
 *   revealing the toolbar mid-word, or when a panel is open.
 * - Center: Gboard's 3 suggestion slots (48.3dp..width-52.5dp, the centre one 36% wide; the typed
 *   word left, the best word centre, bold when Space commits it) with 1dp dividers between filled
 *   slots, a content-sized Gboard paste pill when a fresh clip waits, or 4 evenly spaced 24dp toolbar icons.
 * - Right anchor: Gboard's circular surface pill (`theme.key`) at `width - 23.2dp` for instant
 *   one-tap Clipboard access with a discreet Mac link indicator dot.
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
    }

    enum class ActivePanel { NONE, CLIPBOARD, LANGUAGE, APPEARANCE, EMOJI }
    data class Chip(val text: String, val caption: String)
    enum class Tone { GOOD, WAITING, OFF }

    /** The three suggestion slots (left, centre, right); "" leaves a slot empty. */
    var suggestions: List<String> = emptyList()
        set(value) { if (field != value) { field = value; removing = null; invalidate() } }

    /** Which suggestion replaces the typed word on space; drawn bold like Gboard. -1 for none. */
    var autoIndex = -1
        set(value) { if (field != value) { field = value; invalidate() } }

    /** Up to two emoji shown instead of the right slot's word; ones this phone cannot draw are left out. */
    var emojiSuggestions: List<String> = emptyList()
        set(value) {
            val drawable = value.filter { textPaint.hasGlyph(it) }
            if (field != drawable) { field = drawable; invalidate() }
        }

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
    private var pressedArea: Area? = null

    private enum class Area { BACK, MENU, CLIP, EMOJI, LANGUAGE, APPEARANCE, GEAR, S0, S1, S2, CHIP, E0, E1, REMOVE }

    // Suggestion drawing state, reused so onDraw allocates nothing.
    private val boldFace: Typeface = Typeface.create(theme.keyFace, 700, false)
    private val fontMetrics = Paint.FontMetrics()
    private val slotRect = RectF()
    private val fitSource = arrayOfNulls<String>(3)
    private val fitWidth = FloatArray(3)
    private val fitBold = BooleanArray(3)
    private val fitShown = arrayOfNulls<String>(3)
    private val fitScale = FloatArray(3)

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
    private val leftAnchorX get() = theme.dp(22.3f * s)
    private val rightAnchorX get() = width - theme.dp(23.2f * s)
    private val sideHit get() = theme.dp(46f * s)
    // Gboard's suggestion span (width-scaled so 360dp and 411dp screens match it 1:1): dividers at
    // 391 and 684 px of 1080, outer slot centres at 259 and 813 px, the centre slot 36% of the span.
    private val sugLeft get() = theme.dp(48.3f * s)
    private val sugRight get() = width - theme.dp(52.5f * s)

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
        out.set(cx - w / 2f, (height - h) / 2f, cx + w / 2f, (height + h) / 2f)
    }
    private var topShadowShader: android.graphics.LinearGradient? = null
    private var topShadowWidth = 0

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) =
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), theme.stripHeight.toInt())

    private fun showingSuggestions() = suggestions.isNotEmpty() && !toolbarForced && !panelOpen && !autofillShowing
    private fun showingChip() = chip != null && !showingSuggestions() && !toolbarForced && !panelOpen && !autofillShowing

    /** Even Gboard-matched spacing across all 6 top-bar items (left grid -> 4 middle icons -> right circle). */
    private fun toolbarIconX(middleIndex: Int): Float {
        val t = (middleIndex + 1) / 5f
        return leftAnchorX + (rightAnchorX - leftAnchorX) * t
    }

    private fun chipBounds(): RectF? {
        val c = chip ?: return null
        val h = theme.dp(34f)
        val top = (height - h) / 2f
        val left = sideHit + theme.dp(4f)
        val maxRight = width - sideHit - theme.dp(6f)
        if (maxRight <= left + theme.dp(64f)) return null
        textPaint.typeface = theme.keyFace
        textPaint.textSize = theme.sp(14.5f)
        val oneLine = c.text.replace('\n', ' ').replace(Regex("\\s+"), " ").trim()
        val textW = textPaint.measureText(oneLine)
        val desiredRight = (left + theme.dp(34f) + textW + theme.dp(16f)).coerceAtMost(maxRight)
        return RectF(round(left), round(top), round(desiredRight), round(top + h))
    }

    private fun areaAt(x: Float, y: Float): Area? {
        if (y < -theme.dp(8f) || y > height + theme.dp(8f)) return null
        if (panelOpen) {
            if (x < sideHit) return Area.BACK
            if (x > width - sideHit) return Area.GEAR
            return null
        }
        if (x < sideHit) return Area.MENU
        if (x > width - sideHit) return Area.CLIP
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
            val r = chipBounds()
            return if (r != null && x in r.left..r.right) Area.CHIP else null
        }

        // Nearest middle toolbar icon.
        val centers = floatArrayOf(toolbarIconX(0), toolbarIconX(1), toolbarIconX(2), toolbarIconX(3))
        var best = 0
        var bestDist = kotlin.math.abs(x - centers[0])
        for (i in 1..3) {
            val d = kotlin.math.abs(x - centers[i])
            if (d < bestDist) {
                best = i
                bestDist = d
            }
        }
        return when (best) {
            0 -> Area.EMOJI
            1 -> Area.LANGUAGE
            2 -> Area.APPEARANCE
            else -> Area.GEAR
        }
    }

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
                val now = areaAt(event.x, event.y)
                if (pressedArea != null && now != pressedArea) {
                    removeCallbacks(longPress)
                    pressedArea = null
                    invalidate()
                }
            }
            MotionEvent.ACTION_UP -> {
                removeCallbacks(longPress)
                if (longPressFired) {
                    // The finger that long-pressed lifts; the strip now waits for a tap on "Remove suggestion".
                    longPressFired = false
                    pressedArea = null
                    invalidate()
                    return true
                }
                val area = areaAt(event.x, event.y)
                val offered = removing
                if (offered != null && area != Area.REMOVE) removing = null
                if (area != null && area == pressedArea) {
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
                        Area.E0, Area.E1 -> emojiSuggestions.getOrNull(area.ordinal - Area.E0.ordinal)?.let(listener::onPickEmojiSuggestion)
                        Area.REMOVE -> offered?.let {
                            removing = null
                            listener.onRemoveSuggestion(it)
                        }
                    }
                }
                pressedArea = null
                invalidate()
            }
            MotionEvent.ACTION_CANCEL -> {
                removeCallbacks(longPress)
                longPressFired = false
                pressedArea = null
                invalidate()
            }
        }
        return true
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.stripBackground)
        // Subtle 2.6dp Gboard top-edge shadow in Light mode so the tray separates softly from the app.
        if (!theme.dark) {
            val shadowH = theme.dp(2.6f)
            if (topShadowShader == null || topShadowWidth != width) {
                topShadowWidth = width
                topShadowShader = android.graphics.LinearGradient(
                    0f, 0f, 0f, shadowH,
                    0x12000000, 0x00000000,
                    android.graphics.Shader.TileMode.CLAMP,
                )
            }
            paint.shader = topShadowShader
            canvas.drawRect(0f, 0f, width.toFloat(), shadowH, paint)
            paint.shader = null
        }
        val cy = height / 2f

        if (panelOpen) {
            drawPanelHeader(canvas, cy)
            return
        }

        drawLeftMenuButton(canvas, cy)
        drawRightClipCircle(canvas, cy)

        when {
            autofillShowing -> Unit
            showingSuggestions() -> drawSuggestions(canvas, cy)
            showingChip() -> drawChip(canvas, cy)
            else -> drawToolbarIcons(canvas, cy)
        }
    }

    private fun drawPanelHeader(canvas: Canvas, cy: Float) {
        val bx = leftAnchorX
        paint.color = if (pressedArea == Area.BACK) theme.pressedSpecialKey else theme.specialKey
        canvas.drawCircle(bx, cy, theme.dp(17.5f), paint)
        Icons.draw(canvas, Icons.Kind.BACK, bx, cy, theme.dp(22f), theme.onSpecialKey, iconPaint, theme.dp(2.0f))

        val title = when (activePanel) {
            ActivePanel.CLIPBOARD -> "Clipboard"
            ActivePanel.LANGUAGE -> "Languages & layout"
            ActivePanel.APPEARANCE -> "Theme & size"
            ActivePanel.EMOJI -> "Emoji"
            ActivePanel.NONE -> ""
        }
        textPaint.color = theme.ink
        textPaint.typeface = theme.keyMediumFace
        textPaint.textSize = theme.sp(15.5f)
        drawText(canvas, title, sideHit + theme.dp(4f), cy, width - sideHit * 2f - theme.dp(8f))

        drawIcon(canvas, Area.GEAR, Icons.Kind.GEAR, rightAnchorX, cy, theme.ink)
    }

    private fun drawLeftMenuButton(canvas: Canvas, cy: Float) {
        val cx = leftAnchorX
        if (pressedArea == Area.MENU) {
            paint.color = theme.pressedKey
            canvas.drawCircle(cx, cy, theme.dp(17.5f * s), paint)
        }
        val kind = if (toolbarForced && suggestions.isNotEmpty()) Icons.Kind.BACK else Icons.Kind.GRID
        Icons.draw(canvas, kind, cx, cy, theme.dp(23.5f * s), theme.ink, iconPaint, theme.dp(2.0f * s))
    }

    private fun drawRightClipCircle(canvas: Canvas, cy: Float) {
        // Right-hand paired Mac & clipboard pill: turns green when connected to your Mac so link state is clear at a glance.
        val cx = rightAnchorX
        val connected = linkTone == Tone.GOOD
        val circleColor = when {
            pressedArea == Area.CLIP -> theme.pressedKey
            connected -> ColorUtils.blendARGB(theme.key, theme.good, if (theme.dark) 0.26f else 0.16f)
            else -> theme.key
        }
        val iconColor = if (connected) theme.good else theme.ink
        paint.color = circleColor
        canvas.drawCircle(cx, cy, theme.dp(17f * s), paint)
        Icons.draw(canvas, Icons.Kind.CLIPBOARD, cx, cy, theme.dp(20f * s), iconColor, iconPaint, theme.dp(1.9f * s))

        val dotColor = when {
            chip != null && !autofillShowing -> theme.accent
            connected -> theme.good
            linkTone == Tone.WAITING -> theme.warning
            else -> null
        }
        if (dotColor != null) {
            val dx = cx + theme.dp(12f * s)
            val dy = cy - theme.dp(12f * s)
            paint.color = theme.stripBackground
            canvas.drawCircle(dx, dy, theme.dp(4.1f * s), paint)
            paint.color = dotColor
            canvas.drawCircle(dx, dy, theme.dp(2.8f * s), paint)
        }
    }

    private fun drawToolbarIcons(canvas: Canvas, cy: Float) {
        drawIcon(canvas, Area.EMOJI, Icons.Kind.EMOJI, toolbarIconX(0), cy, theme.ink)
        drawIcon(canvas, Area.LANGUAGE, Icons.Kind.GLOBE, toolbarIconX(1), cy, theme.ink)
        drawIcon(canvas, Area.APPEARANCE, Icons.Kind.PALETTE, toolbarIconX(2), cy, theme.ink)
        drawIcon(canvas, Area.GEAR, Icons.Kind.GEAR, toolbarIconX(3), cy, theme.ink)
    }

    private fun drawIcon(canvas: Canvas, area: Area, kind: Icons.Kind, cx: Float, cy: Float, tint: Int) {
        if (pressedArea == area) {
            paint.color = theme.pressedKey
            canvas.drawCircle(cx, cy, theme.dp(17.5f * s), paint)
        }
        Icons.draw(canvas, kind, cx, cy, theme.dp(23.5f * s), tint, iconPaint, theme.dp(2.0f * s))
    }

    private fun drawChip(canvas: Canvas, cy: Float) {
        val c = chip ?: return
        val r = chipBounds() ?: return
        val rad = r.height() / 2f
        paint.color = if (pressedArea == Area.CHIP) theme.pressedKey else theme.key
        canvas.drawRoundRect(r, rad, rad, paint)

        val iconX = r.left + theme.dp(17f)
        Icons.draw(canvas, Icons.Kind.CLIPBOARD, iconX, cy, theme.dp(16f), theme.accent, iconPaint, theme.dp(1.8f))

        textPaint.typeface = theme.keyFace
        textPaint.textSize = theme.sp(14.5f)
        textPaint.color = theme.ink
        val textX = r.left + theme.dp(32f)
        drawText(canvas, c.text, textX, cy, r.right - theme.dp(14f) - textX)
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
            val shown = fitText(i, word, right - left - theme.dp(12f * s), bold)
            textPaint.textScaleX = fitScale[i]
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
        slotRect.set(round(left + theme.dp(3f)), round(theme.dp(5f)), round(right - theme.dp(3f)), round(height - theme.dp(5f)))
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
        Icons.draw(canvas, Icons.Kind.TRASH, startX + iconSize / 2f, cy, iconSize, theme.ink, iconPaint, theme.dp(1.8f * s))
        textPaint.getFontMetrics(fontMetrics)
        canvas.drawText(REMOVE_LABEL, startX + iconSize + gap, cy - (fontMetrics.ascent + fontMetrics.descent) / 2f, textPaint)
    }

    /**
     * Fits [word] into [avail] px of slot [i]: Gboard condenses a long word down to 70% width first and
     * only then cuts its middle. The result is cached per slot so drawing does not allocate.
     */
    private fun fitText(i: Int, word: String, avail: Float, bold: Boolean): String {
        if (fitSource[i] == word && fitWidth[i] == avail && fitBold[i] == bold) return fitShown[i] ?: word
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
        fitSource[i] = word
        fitWidth[i] = avail
        fitBold[i] = bold
        fitShown[i] = shown
        fitScale[i] = scale
        return shown
    }

    private fun drawText(canvas: Canvas, text: String, x: Float, cy: Float, maxWidth: Float) {
        if (maxWidth <= 0) return
        val oneLine = text.replace('\n', ' ').replace(Regex("\\s+"), " ").trim()
        val shown = TextUtils.ellipsize(oneLine, textPaint, maxWidth, TextUtils.TruncateAt.END).toString()
        val fm = textPaint.fontMetrics
        canvas.drawText(shown, x, cy - (fm.ascent + fm.descent) / 2f, textPaint)
    }

    private companion object {
        /** Gboard's suggestion text size, about 7% above what Frog drew before. */
        const val SUGGESTION_TEXT_DP = 18.6f
        /** Share of the suggestion span the centre slot takes (Gboard: 293 of 815 px). */
        const val CENTRE_SHARE = 0.36f
        /** How far a long word is condensed before its middle is cut. */
        const val MIN_SCALE_X = 0.7f
        const val REMOVE_LABEL = "Remove suggestion"
    }
}
