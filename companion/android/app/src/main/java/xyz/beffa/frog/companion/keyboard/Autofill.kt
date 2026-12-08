package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Typeface
import android.graphics.drawable.Icon
import android.os.Build
import android.util.Size
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.InlineSuggestion
import android.view.inputmethod.InlineSuggestionsRequest
import android.widget.FrameLayout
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
import kotlin.math.roundToInt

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
            // Keep the size the autofill service rendered the chip at (set on the inflated view): an
            // InlineContentView measured as WRAP_CONTENT fills the whole row and draws its chip in the
            // top left corner instead of the middle.
            val rendered = v.layoutParams
            row.addView(
                v,
                LinearLayout.LayoutParams(
                    rendered?.width?.takeIf { it > 0 } ?: ViewGroup.LayoutParams.WRAP_CONTENT,
                    rendered?.height?.takeIf { it > 0 } ?: theme.dp(StripGeometry.CHIP_HEIGHT_DP).roundToInt(),
                ).apply {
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
         * Where the row sits in the strip box: one chip tall, centred on the strip's content row like
         * the clip chip (Gboard's slot: y 1533 to 1628 at 1080 px), between the side buttons. One-handed
         * the row drops like the bar's round buttons ([OneHandedGeometry.barRowCenter]).
         */
        fun layoutParams(theme: KeyboardTheme): FrameLayout.LayoutParams {
            val chipH = theme.dp(StripGeometry.CHIP_HEIGHT_DP).roundToInt()
            val rowCenter = OneHandedGeometry.barRowCenter(theme.stripRowCenter, theme.widthDpOverride != null)
            return FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, chipH).apply {
                topMargin = AutofillLayout.chipTop(rowCenter, chipH)
                marginStart = theme.dp(SIDE_DP).toInt()
                marginEnd = theme.dp(SIDE_DP).toInt()
            }
        }

        /**
         * What we ask autofill services for: up to six chips in Frog's style, as tall as the clip chip
         * (32 dp, 8 dp corners, key fill, regular text in ink) and at most as wide as the row between
         * the side buttons.
         */
        @RequiresApi(Build.VERSION_CODES.R)
        fun request(context: Context, theme: KeyboardTheme): InlineSuggestionsRequest {
            val pad = theme.dp(12f).toInt()
            // The shape is white; the tint makes it the key colour of whatever theme is on.
            fun background() = Icon.createWithResource(context, R.drawable.keyboard_chip).setTint(theme.key)
            val chip = ViewStyle.Builder()
                .setBackground(background())
                .setPadding(pad, 0, pad, 0)
                .build()
            val style = InlineSuggestionUi.newStyleBuilder()
                .setSingleIconChipStyle(
                    ViewStyle.Builder()
                        .setBackground(background())
                        .setPadding(0, 0, 0, 0)
                        .build(),
                )
                .setChipStyle(chip)
                .setStartIconStyle(ImageViewStyle.Builder().setLayoutMargin(0, 0, theme.dp(6f).toInt(), 0).build())
                .setTitleStyle(
                    TextViewStyle.Builder().setTextColor(theme.ink).setTextSize(TITLE_SP)
                        .setTypeface(chipFamily, Typeface.NORMAL).build(),
                )
                .setSubtitleStyle(
                    TextViewStyle.Builder().setLayoutMargin(theme.dp(6f).toInt(), 0, 0, 0)
                        .setTextColor(theme.muted).setTextSize(12f).setTypeface(chipFamily, Typeface.NORMAL).build(),
                )
                .build()
            val styles = UiVersions.newStylesBuilder().addStyle(style).build()
            val height = theme.dp(StripGeometry.CHIP_HEIGHT_DP).toInt()
            val rowWidth = context.resources.displayMetrics.widthPixels - 2 * theme.dp(SIDE_DP).toInt()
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
        /** The row's inset from each side: clear of the strip's side buttons. */
        private const val SIDE_DP = 46f
        /** The clip chip's text size (Gboard's 14.9 sp chip text). */
        private const val TITLE_SP = 14.9f

        /**
         * The font family the autofill service draws the chip text in: the clip chip's face when the
         * phone has it as a system font (Pixel's Google Sans Text), else the system sans. The service
         * cannot see Frog's bundled fallback face.
         */
        private val chipFamily: String by lazy {
            if (Typeface.create("google-sans-text", Typeface.NORMAL) != Typeface.DEFAULT) "google-sans-text" else "sans-serif"
        }
        /** Space between two chips. */
        private const val CHIP_GAP_DP = 8f
    }
}

/** The password-manager row's placement, pure so it is tested on the JVM. */
object AutofillLayout {
    /** Top of a [chipHeight] chip centred on a row centre [rowCenter] px below the strip top. */
    fun chipTop(rowCenter: Float, chipHeight: Int): Int = Math.round(rowCenter - chipHeight / 2f)
}
