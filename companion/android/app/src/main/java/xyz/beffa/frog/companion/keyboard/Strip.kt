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
import androidx.core.graphics.ColorUtils
import kotlin.math.round

/**
 * 1:1 Gboard-style top bar:
 * - Left anchor: Gboard 4-square features icon (24dp at 22.3dp) — flips to Back arrow while
 *   revealing the toolbar mid-word, or when a panel is open.
 * - Center: 3 equal Gboard-proportioned suggestion columns (30dp..width-31.6dp) with opaque
 *   1.15dp x 24dp hairlines drawn ONLY between non-empty adjacent slots, a content-sized Gboard
 *   paste pill when a fresh clip waits, or 4 evenly spaced 24dp toolbar icons.
 * - Right anchor: Gboard's circular surface pill (`theme.key`) at `width - 23.2dp` for instant
 *   one-tap Clipboard access with a discreet Mac link indicator dot.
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

    /** Which suggestion replaces the typed word on space; drawn medium-bold with subtle tonal pill. -1 for none. */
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
    private var pressedArea: Area? = null

    private enum class Area { BACK, MENU, CLIP, EMOJI, LANGUAGE, APPEARANCE, GEAR, S0, S1, S2, CHIP }

    private val s get() = theme.widthScale
    private val leftAnchorX get() = theme.dp(22.3f * s)
    private val rightAnchorX get() = width - theme.dp(23.2f * s)
    private val sideHit get() = theme.dp(46f * s)
    // Exact Gboard suggestion column span (width-scaled so 360dp and 411dp screens match Gboard 1:1).
    private val sugLeft get() = theme.dp(30f * s)
    private val sugRight get() = width - theme.dp(31.6f * s)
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
            val w = (sugRight - sugLeft) / 3f
            if (w <= 0f) return null
            val idx = ((x - sugLeft) / w).toInt().coerceIn(0, 2)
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
                if (pressedArea != null && theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                invalidate()
            }
            MotionEvent.ACTION_MOVE -> {
                val now = areaAt(event.x, event.y)
                if (pressedArea != null && now != pressedArea) {
                    pressedArea = null
                    invalidate()
                }
            }
            MotionEvent.ACTION_UP -> {
                val area = areaAt(event.x, event.y)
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
        val w = (sugRight - sugLeft) / 3f
        val sepW = theme.dp(1.15f)
        val sepHalfH = theme.dp(12f)
        for (i in 0 until 3) {
            val left = sugLeft + i * w
            val area = Area.entries[Area.S0.ordinal + i]
            val word = suggestions.getOrNull(i).orEmpty()
            val prevWord = if (i > 0) suggestions.getOrNull(i - 1).orEmpty() else ""

            if (pressedArea == area && word.isNotEmpty()) {
                paint.color = theme.pressedKey
                canvas.drawRoundRect(
                    RectF(round(left + theme.dp(3f)), round(theme.dp(5f)), round(left + w - theme.dp(3f)), round(height - theme.dp(5f))),
                    theme.dp(14f),
                    theme.dp(14f),
                    paint,
                )
            } else if (i == autoIndex && word.isNotEmpty()) {
                paint.color = theme.specialKey
                canvas.drawRoundRect(
                    RectF(round(left + theme.dp(4f)), round(theme.dp(6f)), round(left + w - theme.dp(4f)), round(height - theme.dp(6f))),
                    theme.dp(16f),
                    theme.dp(16f),
                    paint,
                )
            }
            if (word.isNotEmpty()) {
                textPaint.typeface = if (i == autoIndex) theme.keyMediumFace else theme.keyFace
                textPaint.textSize = theme.sp(17.4f)
                textPaint.color = if (i == autoIndex) theme.onSpecialKey else theme.ink
                val shown = TextUtils.ellipsize(word, textPaint, w - theme.dp(14f), TextUtils.TruncateAt.MIDDLE).toString()
                val tw = textPaint.measureText(shown)
                val fm = textPaint.fontMetrics
                canvas.drawText(shown, left + (w - tw) / 2f, cy - (fm.ascent + fm.descent) / 2f, textPaint)
            }
            // Only draw vertical separator when BOTH adjacent slots have words (no dangling dividers).
            if (i > 0 && word.isNotEmpty() && prevWord.isNotEmpty() && i != autoIndex && i - 1 != autoIndex) {
                paint.color = theme.separator
                val sx = round(left)
                canvas.drawRect(sx, round(cy - sepHalfH), sx + sepW, round(cy + sepHalfH), paint)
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
