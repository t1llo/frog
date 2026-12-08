package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.drawable.Icon
import android.os.Build
import android.util.Size
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.InlineSuggestion
import android.view.inputmethod.InlineSuggestionsRequest
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.inline.InlineContentView
import android.widget.inline.InlinePresentationSpec
import androidx.annotation.RequiresApi
import androidx.autofill.inline.UiVersions
import androidx.autofill.inline.common.ImageViewStyle
import androidx.autofill.inline.common.TextViewStyle
import androidx.autofill.inline.common.ViewStyle
import androidx.autofill.inline.v1.InlineSuggestionUi
import xyz.beffa.frog.companion.R

/**
 * Password managers (Bitwarden, 1Password, Google Password Manager…) in the strip, as on Gboard. On
 * Android 11+ the autofill service hands its suggestions to the keyboard, which shows them as chips
 * above the keys; tapping one fills the login. The chips are drawn by the autofill service in our
 * style, so the keyboard never sees the passwords.
 */
@SuppressLint("ViewConstructor")
class AutofillRow(context: Context, private val theme: KeyboardTheme) : HorizontalScrollView(context) {
    private val row = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        // Gboard centres the logins on the strip's row.
        gravity = Gravity.CENTER
    }

    init {
        isHorizontalScrollBarEnabled = false
        isFillViewport = true
        overScrollMode = OVER_SCROLL_NEVER
        addView(row, LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.MATCH_PARENT))
        visibility = GONE
    }

    val showing get() = visibility == VISIBLE

    /** Shows [views] in order, pinned ones (a service's own button, such as "open vault") last. */
    fun show(views: List<View>) {
        row.removeAllViews()
        for (v in views) {
            row.addView(
                v,
                LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                    marginStart = theme.dp(CHIP_GAP_DP / 2f).toInt()
                    marginEnd = theme.dp(CHIP_GAP_DP / 2f).toInt()
                },
            )
        }
        visibility = if (views.isEmpty()) GONE else VISIBLE
        scrollTo(0, 0)
    }

    fun clear() = show(emptyList())

    companion object {
        /**
         * What we ask autofill services for: up to six chips in Frog's style, as tall as the clip chip
         * (32 dp, 8 dp corners, key fill) and at most as wide as the row between the side buttons.
         */
        @RequiresApi(Build.VERSION_CODES.R)
        fun request(context: Context, theme: KeyboardTheme): InlineSuggestionsRequest {
            val pad = theme.dp(12f).toInt()
            val chip = ViewStyle.Builder()
                .setBackground(Icon.createWithResource(context, R.drawable.keyboard_chip))
                .setPadding(pad, 0, pad, 0)
                .build()
            val style = InlineSuggestionUi.newStyleBuilder()
                .setSingleIconChipStyle(
                    ViewStyle.Builder()
                        .setBackground(Icon.createWithResource(context, R.drawable.keyboard_chip))
                        .setPadding(0, 0, 0, 0)
                        .build(),
                )
                .setChipStyle(chip)
                .setStartIconStyle(ImageViewStyle.Builder().setLayoutMargin(0, 0, theme.dp(6f).toInt(), 0).build())
                .setTitleStyle(TextViewStyle.Builder().setTextColor(theme.ink).setTextSize(14f).build())
                .setSubtitleStyle(
                    TextViewStyle.Builder().setLayoutMargin(theme.dp(6f).toInt(), 0, 0, 0)
                        .setTextColor(theme.muted).setTextSize(12f).build(),
                )
                .build()
            val styles = UiVersions.newStylesBuilder().addStyle(style).build()
            val height = theme.dp(StripGeometry.CHIP_HEIGHT_DP).toInt()
            val rowWidth = context.resources.displayMetrics.widthPixels - 2 * theme.dp(46f).toInt()
            val maxWidth = rowWidth.coerceIn(theme.dp(48f).toInt(), theme.dp(320f).toInt())
            val spec = InlinePresentationSpec.Builder(Size(theme.dp(48f).toInt(), height), Size(maxWidth, height))
                .setStyle(styles)
                .build()
            return InlineSuggestionsRequest.Builder(listOf(spec)).setMaxSuggestionCount(MAX).build()
        }

        /** Inflates every suggestion, then calls [done] on the main thread with the views in strip order. */
        @RequiresApi(Build.VERSION_CODES.R)
        fun inflate(context: Context, suggestions: List<InlineSuggestion>, done: (List<View>) -> Unit) {
            if (suggestions.isEmpty()) {
                done(emptyList())
                return
            }
            val ordered = suggestions.sortedBy { it.info.isPinned }
            val views = arrayOfNulls<InlineContentView>(ordered.size)
            var left = ordered.size
            ordered.forEachIndexed { i, s ->
                val size = Size(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                runCatching {
                    s.inflate(context, size, context.mainExecutor) { view ->
                        views[i] = view
                        if (--left == 0) done(views.filterNotNull())
                    }
                }.onFailure {
                    if (--left == 0) done(views.filterNotNull())
                }
            }
        }

        private const val MAX = 6
        /** Space between two chips. */
        private const val CHIP_GAP_DP = 8f
    }
}
