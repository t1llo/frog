package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/**
 * Inline quick-settings panel that takes the keys' place for fast in-keyboard adjustments:
 * - [Mode.LANGUAGE]: independently pick physical key layout (e.g. QWERTZ + ÄÖÜ) and active word
 *   suggestion languages (e.g. English, or English + Deutsch), plus Switch keyboard.
 * - [Mode.APPEARANCE]: live-switch keyboard theme (Dynamic, Frog, Clean, AMOLED, Sage), height
 *   (Compact / Normal / Tall), bottom spacing (Low / Normal / Raised), and number row / autocorrect.
 */
@SuppressLint("ViewConstructor")
class QuickPanel(
    context: Context,
    private val theme: KeyboardTheme,
    private val listener: Listener,
) : FrameLayout(context) {

    enum class Mode { LANGUAGE, APPEARANCE }

    interface Listener {
        fun onPickKeyLayout(layout: KeyLayout)
        fun onToggleSuggestionLanguage(language: SuggestionLanguage)
        fun onPickThemeStyle(style: KeyboardThemeStyle)
        fun onPickHeight(height: KeyboardHeight)
        fun onPickLift(lift: KeyboardLift)
        fun onToggleNumberRow()
        fun onToggleAutocorrect()
        fun onToggleAutoCapitalize()
        fun onSwitchSystemKeyboard()
        fun onCloseQuickPanel()
    }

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
    private val footer = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setBackgroundColor(theme.background)
        val ph = theme.dp(10f).toInt()
        val pv = theme.dp(6f).toInt()
        setPadding(ph, pv, ph, pv)
    }

    private val abcBtn = pillButton("ABC", active = false) { listener.onCloseQuickPanel() }
    private val switchImeBtn = pillButton("Switch keyboard", active = false) { listener.onSwitchSystemKeyboard() }

    init {
        setBackgroundColor(theme.background)
        val barH = theme.dp(46f).toInt()
        footer.addView(abcBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, theme.dp(34f).toInt()))
        footer.addView(View(context), LinearLayout.LayoutParams(0, 1, 1f))
        footer.addView(switchImeBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, theme.dp(34f).toInt()))

        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT).apply { bottomMargin = barH })
        addView(footer, LayoutParams(LayoutParams.MATCH_PARENT, barH, Gravity.BOTTOM))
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
        switchImeBtn.visibility = VISIBLE
        content.removeAllViews()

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
    }

    fun showAppearance(
        style: KeyboardThemeStyle,
        height: KeyboardHeight,
        lift: KeyboardLift,
        numberRow: Boolean,
        autocorrect: Boolean,
        autoCapitalize: Boolean,
    ) {
        mode = Mode.APPEARANCE
        switchImeBtn.visibility = GONE
        content.removeAllViews()

        content.addView(sectionTitle("Theme", null, topDp = 0f))
        content.addView(
            chipFlow(
                KeyboardThemeStyle.entries.map { s ->
                    chip(s.label, selected = s == style) { listener.onPickThemeStyle(s) }
                },
            ),
        )

        content.addView(sectionTitle("Keyboard height", null, topDp = 8f))
        content.addView(
            segmentedRow(
                KeyboardHeight.entries.map { h ->
                    Triple(h.label, h == height) { listener.onPickHeight(h) }
                },
            ),
        )

        content.addView(sectionTitle("Bottom spacing", null, topDp = 8f))
        content.addView(
            segmentedRow(
                KeyboardLift.entries.map { l ->
                    Triple(l.label, l == lift) { listener.onPickLift(l) }
                },
            ),
        )

        content.addView(sectionTitle("Typing", null, topDp = 8f))
        content.addView(
            chipFlow(
                listOf(
                    chip("Number row", selected = numberRow) { listener.onToggleNumberRow() },
                    chip("Auto-correct", selected = autocorrect) { listener.onToggleAutocorrect() },
                    chip("Auto-caps", selected = autoCapitalize) { listener.onToggleAutoCapitalize() },
                ),
            ),
        )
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

    private fun segmentedRow(items: List<Triple<String, Boolean, () -> Unit>>): View {
        val gap = theme.dp(6f).toInt()
        return LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            items.forEachIndexed { idx, (label, selected, onClick) ->
                val v = TextView(context).apply {
                    text = label
                    gravity = Gravity.CENTER
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
                    typeface = if (selected) theme.keyMediumFace else theme.keyFace
                    setTextColor(if (selected) theme.onSpecialKey else theme.ink)
                    val pv = theme.dp(7f).toInt()
                    setPadding(theme.dp(8f).toInt(), pv, theme.dp(8f).toInt(), pv)
                    val shape = GradientDrawable().apply {
                        cornerRadius = theme.dp(12f)
                        setColor(if (selected) theme.specialKey else theme.card)
                    }
                    background = RippleDrawable(ColorStateList.valueOf(theme.pressedKey), shape, null)
                    isClickable = true
                    setOnClickListener {
                        if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                        onClick()
                    }
                }
                addView(
                    v,
                    LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                        if (idx > 0) marginStart = gap
                    },
                )
            }
        }
    }

    private fun chipFlow(views: List<View>): View {
        val flow = FlowLayout(context, hGap = theme.dp(7f).toInt(), vGap = theme.dp(7f).toInt())
        views.forEach { flow.addView(it) }
        return flow
    }

    private fun pillButton(label: String, active: Boolean, onClick: () -> Unit): TextView = TextView(context).apply {
        text = label
        gravity = Gravity.CENTER
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        setTextColor(if (active) theme.onAccent else theme.onSpecialKey)
        val ph = theme.dp(14f).toInt()
        setPadding(ph, 0, ph, 0)
        val shape = GradientDrawable().apply {
            cornerRadius = theme.dp(17f)
            setColor(if (active) theme.accent else theme.specialKey)
        }
        background = RippleDrawable(ColorStateList.valueOf(theme.pressedKey), shape, null)
        isClickable = true
        setOnClickListener {
            if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
            onClick()
        }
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
}
