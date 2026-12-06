package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.content.res.ColorStateList
import android.text.TextUtils
import android.text.format.DateUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import xyz.beffa.frog.companion.data.DeliveryState
import xyz.beffa.frog.companion.data.Direction
import xyz.beffa.frog.companion.data.HistoryItem
import xyz.beffa.frog.companion.protocol.ClipKind

/**
 * The clipboard panel that takes the keys' place: recent clips in both directions, newest first. Tap one
 * to type it into the field you're in. It has the keys' height so the field doesn't jump.
 */
@SuppressLint("ViewConstructor")
class ClipPanel(context: Context, private val theme: KeyboardTheme, private val onPick: (HistoryItem) -> Unit) : FrameLayout(context) {
    private val list = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        val p = theme.dp(8f).toInt()
        setPadding(p, p, p, p)
    }
    private val empty = TextView(context).apply {
        gravity = Gravity.CENTER
        setTextColor(theme.muted)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
        val p = theme.dp(24f).toInt()
        setPadding(p, p, p, p)
    }

    var fixedHeight = 0
        set(value) { if (field != value) { field = value; requestLayout() } }

    init {
        setBackgroundColor(theme.background)
        addView(ScrollView(context).apply { addView(list); isVerticalScrollBarEnabled = false }, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        addView(empty, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        super.onMeasure(widthMeasureSpec, if (fixedHeight > 0) MeasureSpec.makeMeasureSpec(fixedHeight, MeasureSpec.EXACTLY) else heightMeasureSpec)
    }

    fun show(items: List<HistoryItem>, paired: Boolean, macName: String?) {
        list.removeAllViews()
        val usable = items.filter { it.kind == ClipKind.TEXT && !it.text.isNullOrEmpty() || it.kind == ClipKind.IMAGE && it.uri != null }
        empty.visibility = if (usable.isEmpty()) VISIBLE else GONE
        empty.text = when {
            !paired -> "Pair Frog Companion with your Mac to share your clipboard. Open the app to start."
            else -> "Copy something here or on ${macName ?: "your Mac"}. It shows up here, ready to paste."
        }
        val now = System.currentTimeMillis()
        for (item in usable.take(MAX_ROWS)) list.addView(row(item, now, macName))
    }

    private fun row(item: HistoryItem, now: Long, macName: String?): ViewGroup {
        val box = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            val ph = theme.dp(14f).toInt()
            val pv = theme.dp(10f).toInt()
            setPadding(ph, pv, ph, pv)
            val shape = GradientDrawable().apply { cornerRadius = theme.dp(12f); setColor(theme.key) }
            background = RippleDrawable(ColorStateList.valueOf(theme.pressedKey), shape, null)
            isClickable = true
            setOnClickListener {
                performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP)
                onPick(item)
            }
        }
        box.addView(TextView(context).apply {
            text = if (item.kind == ClipKind.IMAGE) "🖼  ${item.name ?: "Image"}" else item.text!!.trim()
            setTextColor(theme.ink)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            maxLines = 3
            ellipsize = TextUtils.TruncateAt.END
        })
        val where = macName ?: "Mac"
        val origin = when {
            item.direction == Direction.RECEIVED -> "From $where"
            item.state == DeliveryState.DELIVERED -> "Copied here · on $where"
            else -> "Copied here · waiting for $where"
        }
        box.addView(TextView(context).apply {
            text = "$origin · ${DateUtils.getRelativeTimeSpanString(item.timeMillis, now, DateUtils.MINUTE_IN_MILLIS, DateUtils.FORMAT_ABBREV_RELATIVE)}"
            setTextColor(if (item.direction == Direction.RECEIVED) theme.accent else theme.muted)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setPadding(0, theme.dp(3f).toInt(), 0, 0)
        })
        box.layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = theme.dp(6f).toInt()
        }
        return box
    }

    private companion object {
        const val MAX_ROWS = 40
    }
}
