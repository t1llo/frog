package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.graphics.ColorUtils
import kotlin.math.roundToInt

/**
 * Inline quick-settings panel that takes the keys' place for fast in-keyboard adjustments:
 * - [Mode.LANGUAGE]: independently pick physical key layout (e.g. QWERTZ + ÄÖÜ) and active word
 *   suggestion languages (e.g. English, or English + Deutsch), plus Switch keyboard.
 * - [Mode.MAC]: Frog's Mac page behind the bar's Mac button, in the clipboard panel's language: the
 *   link in a small "RECENT"-style label, then clipboard-style tiles to send the clipboard now and to
 *   open Frog (or one to pair a Mac). The automatic-send switch sits in the strip's header ([Strip]).
 * Like Gboard's panels there is no bottom bar; the header's back circle returns to the keys.
 * Themes live on the app's full-screen Theme page and sizes in Settings > Layout, as on Gboard.
 */
@SuppressLint("ViewConstructor")
class QuickPanel(
    context: Context,
    private val theme: KeyboardTheme,
    private val listener: Listener,
) : FrameLayout(context) {

    enum class Mode { LANGUAGE, MAC }

    interface Listener {
        fun onPickKeyLayout(layout: KeyLayout)
        fun onToggleSuggestionLanguage(language: SuggestionLanguage)
        fun onSwitchSystemKeyboard()
        fun onCloseQuickPanel()
        /** Mac page: send what is on the phone's clipboard now. */
        fun onSendClipboardToMac() {}
        /** Mac page: the "Send copies to Mac" switch. */
        fun onToggleSendCopies() {}
        /** Mac page: open the Frog app (pairing, history, settings). */
        fun onOpenFrog() {}
    }

    /** What the Mac page shows. */
    data class MacState(
        val paired: Boolean,
        val name: String?,
        val status: String,
        val connected: Boolean,
        val sendCopies: Boolean,
    )

    var fixedHeight = 0
        set(value) { if (field != value) { field = value; requestLayout() } }

    private var mode: Mode = Mode.LANGUAGE

    private val content = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        val ph = theme.dp(12f).toInt()
        setPadding(ph, theme.dp(4f).toInt(), ph, theme.dp(8f).toInt())
    }
    private val scroll = ScrollView(context).apply {
        isVerticalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_NEVER
        addView(content, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
    }
    init {
        // Gboard's panels have no bottom bar: the back circle in the header returns to the keys.
        setBackgroundColor(theme.background)
        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        // Never grow taller than the keyboard so the host app doesn't jump or reflow on open/close.
        super.onMeasure(
            widthMeasureSpec,
            if (fixedHeight > 0) MeasureSpec.makeMeasureSpec(fixedHeight, MeasureSpec.EXACTLY) else heightMeasureSpec,
        )
    }

    fun showLanguage(currentLayout: KeyLayout, activeLanguages: List<SuggestionLanguage>) {
        mode = Mode.LANGUAGE
        content.removeAllViews()
        val ph = theme.dp(12f).toInt()
        content.setPadding(ph, theme.dp(4f).toInt(), ph, theme.dp(8f).toInt())

        content.addView(sectionTitle("Key layout", "Independent of suggestion languages", topDp = 0f))
        content.addView(
            chipFlow(
                KeyLayout.entries.map { l ->
                    chip(l.label, selected = l == currentLayout) { listener.onPickKeyLayout(l) }
                },
            ),
        )

        content.addView(sectionTitle("Word suggestions", "Pick one or more languages", topDp = 10f))
        content.addView(
            chipFlow(
                SuggestionLanguage.entries.map { lang ->
                    val on = lang in activeLanguages
                    val label = if (on && activeLanguages.size > 1 && activeLanguages.first() == lang) {
                        "${lang.label} • 1st"
                    } else {
                        lang.label
                    }
                    chip(label, selected = on) { listener.onToggleSuggestionLanguage(lang) }
                },
            ),
        )

        content.addView(sectionTitle("Other keyboards", null, topDp = 10f))
        content.addView(chipFlow(listOf(chip("Switch keyboard", selected = false) { listener.onSwitchSystemKeyboard() })))
    }

    /**
     * Frog's Mac page, in Gboard's clipboard panel language: a "RECENT"-style label with the Mac and
     * its link (green while connected), then clipboard tiles: send the clipboard now and open Frog, or
     * pair a Mac. The "Send copies automatically" switch is in the strip's header, where the clipboard
     * has its on/off switch.
     */
    fun showMac(state: MacState) {
        mode = Mode.MAC
        content.removeAllViews()
        content.setPadding(0, 0, 0, theme.dp(8f).toInt())
        val label = if (state.paired) "${state.name ?: "Your Mac"} · ${state.status}" else state.status
        val macLabel = MacLabel(label.uppercase())
        content.addView(macLabel)
        val tiles = if (state.paired) {
            listOf(
                MacTile("Send clipboard to Mac", ToolbarIcons.Kind.SEND_TO_MAC) { listener.onSendClipboardToMac() },
                MacTile("Open Frog", ToolbarIcons.Kind.OPEN_APP) { listener.onOpenFrog() },
            )
        } else {
            listOf(MacTile("Pair a Mac", ToolbarIcons.Kind.MAC_ADD) { listener.onOpenFrog() })
        }
        content.addView(
            TileRow().apply { tiles.forEach(::addView) },
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                // Under a label Gboard's cards start 29 px (9.7 dp) below its baseline.
                topMargin = theme.dp(29f / 3f).roundToInt() - macLabel.descent
            },
        )
    }

    /**
     * The clipboard panel's section label ("RECENT"): 12 sp, wide letters, its baseline 9 dp down, or
     * lower when a large font scale makes the capitals taller than that.
     */
    @SuppressLint("ViewConstructor")
    private inner class MacLabel(private val text: String) : View(context) {
        private val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = theme.keyFace
            textSize = theme.sp(12f)
            letterSpacing = 0.1f
            color = ColorUtils.blendARGB(theme.muted, theme.background, 0.15f)
        }
        private var shown = text
        private var baseline = theme.dp(LABEL_BASELINE_DP)
        /** Room under the baseline, in px. */
        val descent: Int = kotlin.math.ceil(paint.descent()).toInt()

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val w = MeasureSpec.getSize(widthMeasureSpec)
            shown = TextUtils.ellipsize(text, paint, (w - 2 * theme.dp(10f)).coerceAtLeast(0f), TextUtils.TruncateAt.END).toString()
            val ink = Rect()
            paint.getTextBounds(shown, 0, shown.length, ink)
            baseline = maxOf(theme.dp(LABEL_BASELINE_DP), (-ink.top + 1).toFloat())
            // Tall enough for a descender (a "Q" or "," in the Mac's name), which the tiles' margin absorbs.
            setMeasuredDimension(w, baseline.roundToInt() + descent)
        }

        override fun onDraw(canvas: Canvas) {
            canvas.drawText(shown, theme.dp(10f), baseline, paint)
        }
    }

    /**
     * A clipboard-panel tile: Gboard's key-coloured card (8 dp corners, at least 45.3 dp tall) with
     * Frog's own glyph in a tonal circle and 14 sp text, which wraps to a second line like Gboard's
     * clip tiles ("Send clipboard to Mac" on a 360 dp phone) and grows the tile when it must.
     */
    @SuppressLint("ViewConstructor")
    private inner class MacTile(
        private val text: String,
        private val icon: ToolbarIcons.Kind,
        private val onTap: () -> Unit,
    ) : View(context) {
        private val textPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = theme.keyFace
            textSize = theme.sp(14f)
            color = theme.ink
        }
        private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
        private var label: StaticLayout? = null
        private var labelWidth = -1

        init {
            val shape = GradientDrawable().apply {
                cornerRadius = theme.dp(8f)
                setColor(theme.key)
            }
            background = RippleDrawable(ColorStateList.valueOf(theme.pressedKey), shape, null)
            isClickable = true
            contentDescription = text
            setOnClickListener {
                if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                onTap()
            }
        }

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val w = MeasureSpec.getSize(widthMeasureSpec)
            val avail = (w - theme.dp(TILE_TEXT_DP + 12f)).roundToInt().coerceAtLeast(1)
            val layout = label?.takeIf { avail == labelWidth } ?: tileLabel(avail).also {
                label = it
                labelWidth = avail
            }
            val natural = maxOf(theme.dp(TILE_HEIGHT_DP).roundToInt(), layout.height + 2 * theme.dp(8f).roundToInt())
            // TileRow gives both tiles of a row the taller one's height.
            val h = if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.EXACTLY) MeasureSpec.getSize(heightMeasureSpec) else natural
            setMeasuredDimension(w, h)
        }

        private fun tileLabel(width: Int): StaticLayout =
            StaticLayout.Builder.obtain(text, 0, text.length, textPaint, width)
                .setAlignment(Layout.Alignment.ALIGN_NORMAL)
                .setIncludePad(false)
                .setMaxLines(TILE_MAX_LINES)
                .setEllipsize(TextUtils.TruncateAt.END)
                .build()

        override fun onDraw(canvas: Canvas) {
            val cx = theme.dp(12f + 11f)
            val cy = height / 2f
            fill.color = theme.specialKey
            canvas.drawCircle(cx, cy, theme.dp(11f), fill)
            ToolbarIcons.draw(canvas, icon, cx, cy, theme.dp(16f), ColorUtils.blendARGB(theme.accent, theme.ink, 0.35f), fill)
            val layout = label ?: return
            canvas.save()
            canvas.translate(theme.dp(TILE_TEXT_DP), (height - layout.height) / 2f)
            layout.draw(canvas)
            canvas.restore()
        }
    }

    /** Gboard's two clipboard columns: 6.7 dp side margins and a 9.3 dp gutter; tiles fill them in order. */
    private inner class TileRow : ViewGroup(context) {
        private val margin get() = theme.dp(20f / 3f)
        private val gutter get() = theme.dp(28f / 3f)
        private val gap get() = theme.dp(8f).roundToInt()

        private fun columnWidth(w: Int) = ((w - 2 * margin - gutter) / 2f).toInt().coerceAtLeast(0)

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val w = MeasureSpec.getSize(widthMeasureSpec)
            val childW = MeasureSpec.makeMeasureSpec(columnWidth(w), MeasureSpec.EXACTLY)
            val childH = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
            var h = 0
            var i = 0
            while (i < childCount) {
                val a = getChildAt(i)
                val b = if (i + 1 < childCount) getChildAt(i + 1) else null
                a.measure(childW, childH)
                b?.measure(childW, childH)
                // A row's tiles share the taller one's height (a label that wrapped).
                val rowH = maxOf(a.measuredHeight, b?.measuredHeight ?: 0)
                val exact = MeasureSpec.makeMeasureSpec(rowH, MeasureSpec.EXACTLY)
                if (a.measuredHeight != rowH) a.measure(childW, exact)
                if (b != null && b.measuredHeight != rowH) b.measure(childW, exact)
                h += (if (i > 0) gap else 0) + rowH
                i += 2
            }
            setMeasuredDimension(w, h)
        }

        override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
            val w = r - l
            val colW = columnWidth(w)
            val leftX = margin.roundToInt()
            val rightX = (w - margin).roundToInt() - colW
            var top = 0
            for (i in 0 until childCount) {
                val c = getChildAt(i)
                val x = if (i % 2 == 0) leftX else rightX
                c.layout(x, top, x + c.measuredWidth, top + c.measuredHeight)
                if (i % 2 == 1) top += c.measuredHeight + gap
            }
        }
    }

    private fun sectionTitle(title: String, caption: String?, topDp: Float = 2f): View = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(theme.dp(2f).toInt(), theme.dp(topDp).toInt(), theme.dp(2f).toInt(), theme.dp(5f).toInt())
        addView(TextView(context).apply {
            text = title
            setTextColor(theme.ink)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        })
        if (caption != null) {
            addView(TextView(context).apply {
                text = " · $caption"
                setTextColor(theme.muted)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            })
        }
    }

    private fun chip(label: String, selected: Boolean, onClick: () -> Unit): View = TextView(context).apply {
        text = label
        gravity = Gravity.CENTER
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
        typeface = if (selected) theme.keyMediumFace else theme.keyFace
        setTextColor(if (selected) theme.onSpecialKey else theme.ink)
        val ph = theme.dp(11.5f).toInt()
        val pv = theme.dp(6f).toInt()
        setPadding(ph, pv, ph, pv)
        val shape = GradientDrawable().apply {
            cornerRadius = theme.dp(16f)
            setColor(if (selected) theme.specialKey else theme.card)
        }
        background = RippleDrawable(ColorStateList.valueOf(theme.pressedKey), shape, null)
        isClickable = true
        setOnClickListener {
            if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
            onClick()
        }
    }

    private fun chipFlow(views: List<View>): View {
        val flow = FlowLayout(context, hGap = theme.dp(7f).toInt(), vGap = theme.dp(7f).toInt())
        views.forEach { flow.addView(it) }
        return flow
    }

    /** Lightweight wrapping row layout so chips wrap cleanly at any phone width. */
    private class FlowLayout(
        context: Context,
        private val hGap: Int,
        private val vGap: Int,
    ) : ViewGroup(context) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val maxW = MeasureSpec.getSize(widthMeasureSpec)
            val childSpecW = MeasureSpec.makeMeasureSpec(maxW, MeasureSpec.AT_MOST)
            val childSpecH = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
            var x = 0
            var y = 0
            var rowH = 0
            for (i in 0 until childCount) {
                val c = getChildAt(i)
                c.measure(childSpecW, childSpecH)
                val cw = c.measuredWidth
                val ch = c.measuredHeight
                if (x > 0 && x + cw > maxW) {
                    x = 0
                    y += rowH + vGap
                    rowH = 0
                }
                x += cw + hGap
                if (ch > rowH) rowH = ch
            }
            setMeasuredDimension(maxW, y + rowH)
        }

        override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
            val maxW = r - l
            var x = 0
            var y = 0
            var rowH = 0
            for (i in 0 until childCount) {
                val c = getChildAt(i)
                val cw = c.measuredWidth
                val ch = c.measuredHeight
                if (x > 0 && x + cw > maxW) {
                    x = 0
                    y += rowH + vGap
                    rowH = 0
                }
                c.layout(x, y, x + cw, y + ch)
                x += cw + hGap
                if (ch > rowH) rowH = ch
            }
        }
    }

    private companion object {
        /** The clipboard panel's first label baseline, under the panel top. */
        const val LABEL_BASELINE_DP = 9f
        /** A one-line clipboard tile: 136 px at 3x. */
        const val TILE_HEIGHT_DP = 136f / 3f
        /** Tile text start: past the 22 dp glyph circle 12 dp in, and 10 dp of air. */
        const val TILE_TEXT_DP = 44f
        /** A tile's label wraps once, then ends in an ellipsis. */
        const val TILE_MAX_LINES = 2
    }
}
