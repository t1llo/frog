package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.graphics.ColorUtils

/**
 * What a long press on the space bar (or the globe) opens, as on Gboard: a small card over the
 * keys listing the enabled languages with the current one checked, then "Language settings" and
 * "Switch keyboard". A tap outside the card closes it.
 */
@SuppressLint("ViewConstructor")
class LanguagePopup(context: Context, private val theme: KeyboardTheme, private val listener: Listener) : FrameLayout(context) {

    interface Listener {
        fun onPopupLanguage(language: SuggestionLanguage)
        fun onPopupLanguageSettings()
        fun onSwitchSystemKeyboard()
        fun onPopupDismissed()
    }

    private val card = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        val p = theme.dp(8f).toInt()
        setPadding(0, p, 0, p)
        background = GradientDrawable().apply {
            cornerRadius = theme.dp(20f)
            setColor(theme.key)
        }
        elevation = theme.dp(6f)
        isClickable = true
    }

    val showing get() = visibility == VISIBLE

    init {
        visibility = GONE
        setBackgroundColor(ColorUtils.setAlphaComponent(theme.background, 0x99))
        addView(card, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER))
    }

    fun show(languages: List<SuggestionLanguage>, current: SuggestionLanguage) {
        card.removeAllViews()
        card.addView(caption("Languages"))
        for (lang in languages) {
            card.addView(row(lang.label, RowIcon.radio(lang == current)) {
                listener.onPopupLanguage(lang)
            })
        }
        card.addView(View(context).apply { setBackgroundColor(theme.separator) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, theme.dp(1f).toInt()).apply {
            topMargin = theme.dp(6f).toInt()
            bottomMargin = theme.dp(6f).toInt()
        })
        card.addView(row("Language settings", RowIcon.Glyph(ToolbarIcons.Kind.GLOBE)) { listener.onPopupLanguageSettings() })
        card.addView(row("Switch keyboard", RowIcon.Glyph(ToolbarIcons.Kind.KEYBOARD)) { listener.onSwitchSystemKeyboard() })
        // Fit the keyboard it covers, which is narrower than the screen when floating or one-handed.
        val room = (parent as? View)?.width?.takeIf { it > 0 } ?: resources.displayMetrics.widthPixels
        val maxW = (room - theme.dp(48f)).toInt()
        card.layoutParams = (card.layoutParams as LayoutParams).apply { width = minOf(theme.dp(280f).toInt(), maxW) }
        visibility = VISIBLE
        alpha = 0f
        animate().alpha(1f).setDuration(120L).start()
    }

    fun dismiss() {
        if (visibility != VISIBLE) return
        animate().cancel()
        visibility = GONE
        listener.onPopupDismissed()
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        // Touches that miss the card land here: close, and swallow them so no key fires underneath.
        if (event.actionMasked == MotionEvent.ACTION_UP) dismiss()
        return true
    }

    private fun caption(text: String) = TextView(context).apply {
        this.text = text
        setTextColor(theme.muted)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
        typeface = theme.keyMediumFace
        val ph = theme.dp(20f).toInt()
        setPadding(ph, theme.dp(6f).toInt(), ph, theme.dp(4f).toInt())
    }

    private sealed interface RowIcon {
        data class Radio(val on: Boolean) : RowIcon
        data class Glyph(val kind: ToolbarIcons.Kind) : RowIcon
        companion object {
            fun radio(on: Boolean) = Radio(on)
        }
    }

    private fun row(label: String, icon: RowIcon, onClick: () -> Unit): View = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        val ph = theme.dp(16f).toInt()
        setPadding(ph, 0, ph, 0)
        minimumHeight = theme.dp(48f).toInt()
        background = RippleDrawable(ColorStateList.valueOf(theme.pressedKey), null, GradientDrawable().apply { setColor(0xFFFFFFFF.toInt()) })
        isClickable = true
        setOnClickListener {
            if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
            onClick()
        }
        addView(IconView(icon), LinearLayout.LayoutParams(theme.dp(24f).toInt(), theme.dp(24f).toInt()).apply {
            marginEnd = theme.dp(16f).toInt()
        })
        addView(TextView(context).apply {
            text = label
            setTextColor(theme.ink)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            typeface = theme.keyFace
            maxLines = 1
        })
    }

    @SuppressLint("ViewConstructor")
    private inner class IconView(private val icon: RowIcon) : View(context) {
        private val p = Paint(Paint.ANTI_ALIAS_FLAG)
        override fun onDraw(canvas: Canvas) {
            val cx = width / 2f
            val cy = height / 2f
            when (icon) {
                is RowIcon.Radio -> {
                    val on = icon.on
                    p.style = Paint.Style.STROKE
                    p.strokeWidth = theme.dp(2f)
                    p.color = if (on) theme.accent else theme.muted
                    canvas.drawCircle(cx, cy, theme.dp(9f), p)
                    if (on) {
                        p.style = Paint.Style.FILL
                        canvas.drawCircle(cx, cy, theme.dp(5f), p)
                    }
                    p.style = Paint.Style.FILL
                }
                is RowIcon.Glyph -> ToolbarIcons.draw(canvas, icon.kind, cx, cy, theme.dp(22f), theme.muted, p)
            }
        }
    }
}
