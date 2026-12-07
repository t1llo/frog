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
 * - [Mode.MAC]: Frog's Mac page behind the bar's Mac button: link status, send the clipboard now,
 *   the automatic-send switch and a way into the app.
 * Like Gboard's panels there is no bottom bar; the header's back circle returns to the keys.
 */
@SuppressLint("ViewConstructor")
class QuickPanel(
    context: Context,
    private val theme: KeyboardTheme,
    private val listener: Listener,
) : FrameLayout(context) {

    enum class Mode { LANGUAGE, APPEARANCE, MAC }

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

    /** Frog's Mac page: link status, send the clipboard now, the automatic-send switch, open Frog. */
    fun showMac(state: MacState) {
        mode = Mode.MAC
        content.removeAllViews()
        content.addView(LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(theme.dp(4f).toInt(), theme.dp(6f).toInt(), theme.dp(4f).toInt(), theme.dp(12f).toInt())
            addView(object : View(context) {
                private val p = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
                override fun onDraw(canvas: android.graphics.Canvas) {
                    p.color = if (state.connected) androidx.core.graphics.ColorUtils.blendARGB(theme.key, theme.good, 0.2f) else theme.key
                    canvas.drawCircle(width / 2f, height / 2f, width / 2f, p)
                    ToolbarIcons.draw(canvas, ToolbarIcons.Kind.MAC, width / 2f, height / 2f, theme.dp(24f), if (state.connected) theme.good else theme.ink, p)
                }
            }, LinearLayout.LayoutParams(theme.dp(44f).toInt(), theme.dp(44f).toInt()).apply { marginEnd = theme.dp(12f).toInt() })
            addView(LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                addView(TextView(context).apply {
                    text = if (state.paired) state.name ?: "Your Mac" else "No Mac paired"
                    setTextColor(theme.ink)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
                    typeface = theme.keyMediumFace
                    maxLines = 1
                })
                addView(TextView(context).apply {
                    text = state.status
                    setTextColor(if (state.connected) theme.good else theme.muted)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                    maxLines = 2
                })
            }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        })
        if (state.paired) {
            content.addView(
                chipFlow(
                    listOf(
                        chip("Send clipboard to Mac", selected = false) { listener.onSendClipboardToMac() },
                        chip("Send copies automatically", selected = state.sendCopies) { listener.onToggleSendCopies() },
                        chip("Open Frog", selected = false) { listener.onOpenFrog() },
                    ),
                ),
            )
        } else {
            content.addView(TextView(context).apply {
                text = "Pair your Mac in the Frog app: what you copy here then lands on the Mac, and the Mac's copies wait in this bar."
                setTextColor(theme.muted)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
                setPadding(theme.dp(4f).toInt(), 0, theme.dp(4f).toInt(), theme.dp(10f).toInt())
            })
            content.addView(chipFlow(listOf(chip("Pair a Mac", selected = true) { listener.onOpenFrog() })))
        }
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
