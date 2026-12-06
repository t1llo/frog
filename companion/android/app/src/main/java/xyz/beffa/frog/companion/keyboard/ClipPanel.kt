package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.net.Uri
import android.text.TextUtils
import android.text.format.DateUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/**
 * Gboard-style clipboard panel that takes the keys' place: 2-column cards with Pinned and Recent
 * sections, one-tap paste, one-tap pin/unpin, Manage/Delete mode, and Clear recent. Works for local
 * phone copies even when unpaired, and merges clips from the paired Mac with a Frog-green badge.
 */
@SuppressLint("ViewConstructor")
class ClipPanel(
    context: Context,
    private val theme: KeyboardTheme,
    private val listener: Listener,
) : FrameLayout(context) {

    interface Listener {
        fun onPickClip(entry: ClipEntry)
        fun onTogglePin(entry: ClipEntry)
        fun onDeleteClip(entry: ClipEntry)
        fun onClearUnpinned()
        fun onCloseClipPanel()
    }

    private var entries: List<ClipEntry> = emptyList()
    private var macName: String? = null
    private var manageMode = false

    private val content = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        val p = theme.dp(10f).toInt()
        setPadding(p, theme.dp(6f).toInt(), p, theme.dp(10f).toInt())
    }
    private val scroll = ScrollView(context).apply {
        isVerticalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_NEVER
        addView(content, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
    }
    private val empty = TextView(context).apply {
        gravity = Gravity.CENTER
        setTextColor(theme.muted)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
        val p = theme.dp(28f).toInt()
        setPadding(p, p, p, p)
        text = "Copy anything and it shows up here, ready to paste or pin."
    }
    private val footer = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setBackgroundColor(theme.background)
        val ph = theme.dp(10f).toInt()
        val pv = theme.dp(6f).toInt()
        setPadding(ph, pv, ph, pv)
    }

    private val abcBtn = pillTextButton("ABC", accent = false) { listener.onCloseClipPanel() }
    private val manageBtn = pillTextButton("Manage", accent = false) {
        manageMode = !manageMode
        render()
    }
    private val clearBtn = pillTextButton("Clear recent", accent = false) {
        listener.onClearUnpinned()
    }

    var fixedHeight = 0
        set(value) { if (field != value) { field = value; requestLayout() } }

    init {
        setBackgroundColor(theme.background)
        val barH = theme.dp(46f).toInt()
        footer.addView(abcBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, theme.dp(34f).toInt()))
        footer.addView(View(context), LinearLayout.LayoutParams(0, 1, 1f))
        footer.addView(
            clearBtn,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, theme.dp(34f).toInt()).apply {
                marginEnd = theme.dp(8f).toInt()
            },
        )
        footer.addView(manageBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, theme.dp(34f).toInt()))

        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT).apply { bottomMargin = barH })
        addView(empty, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT).apply { bottomMargin = barH })
        addView(footer, LayoutParams(LayoutParams.MATCH_PARENT, barH, Gravity.BOTTOM))
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        super.onMeasure(
            widthMeasureSpec,
            if (fixedHeight > 0) MeasureSpec.makeMeasureSpec(fixedHeight, MeasureSpec.EXACTLY) else heightMeasureSpec,
        )
    }

    fun show(items: List<ClipEntry>, macName: String?, resetManage: Boolean = false) {
        this.entries = items.take(MAX_ITEMS)
        this.macName = macName
        if (resetManage) manageMode = false
        render()
    }

    private fun render() {
        content.removeAllViews()
        val pinned = entries.filter { it.pinned }
        val recent = entries.filter { !it.pinned }
        val hasItems = entries.isNotEmpty()
        empty.visibility = if (hasItems) GONE else VISIBLE
        scroll.visibility = if (hasItems) VISIBLE else GONE

        clearBtn.visibility = if (recent.isNotEmpty()) VISIBLE else GONE
        manageBtn.visibility = if (hasItems) VISIBLE else GONE
        updatePillStyle(manageBtn, active = manageMode)
        manageBtn.text = if (manageMode) "Done" else "Manage"

        val now = System.currentTimeMillis()
        if (pinned.isNotEmpty()) {
            content.addView(sectionHeader("Pinned"))
            content.addView(twoColumnGrid(pinned, now))
        }
        if (recent.isNotEmpty()) {
            if (pinned.isNotEmpty()) content.addView(sectionHeader("Recent"))
            content.addView(twoColumnGrid(recent, now))
        }
    }

    private fun sectionHeader(title: String): TextView = TextView(context).apply {
        text = title
        setTextColor(theme.muted)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        setPadding(theme.dp(4f).toInt(), theme.dp(4f).toInt(), theme.dp(4f).toInt(), theme.dp(6f).toInt())
    }

    /** Balanced 2-column grid of clip cards, like Gboard's clipboard. */
    private fun twoColumnGrid(items: List<ClipEntry>, now: Long): View {
        val gap = theme.dp(8f).toInt()
        val row = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL }
        val left = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        val right = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        row.addView(left, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { marginEnd = gap / 2 })
        row.addView(right, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { marginStart = gap / 2 })
        items.forEachIndexed { i, entry ->
            val col = if (i % 2 == 0) left else right
            col.addView(card(entry, now))
        }
        return row
    }

    private fun card(entry: ClipEntry, now: Long): View {
        val box = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            val ph = theme.dp(12f).toInt()
            val pv = theme.dp(10f).toInt()
            setPadding(ph, pv, ph, theme.dp(8f).toInt())
            val shape = GradientDrawable().apply {
                cornerRadius = theme.dp(14f)
                setColor(if (entry.pinned) theme.specialKey else theme.card)
            }
            background = RippleDrawable(ColorStateList.valueOf(theme.pressedKey), shape, null)
            isClickable = true
            isLongClickable = true
            setOnClickListener {
                if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                if (manageMode) listener.onTogglePin(entry) else listener.onPickClip(entry)
            }
            setOnLongClickListener {
                if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                manageMode = !manageMode
                render()
                true
            }
        }

        if (entry.isImage) {
            val thumb = decodeThumb(entry.imageUri)
            if (thumb != null) {
                box.addView(
                    ImageView(context).apply {
                        setImageBitmap(thumb)
                        scaleType = ImageView.ScaleType.CENTER_CROP
                        clipToOutline = true
                        outlineProvider = object : android.view.ViewOutlineProvider() {
                            override fun getOutline(v: View, outline: android.graphics.Outline) {
                                outline.setRoundRect(0, 0, v.width, v.height, theme.dp(8f))
                            }
                        }
                    },
                    LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, theme.dp(72f).toInt()).apply {
                        bottomMargin = theme.dp(6f).toInt()
                    },
                )
            } else {
                box.addView(TextView(context).apply {
                    text = entry.imageName ?: "Image"
                    setTextColor(theme.ink)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
                    maxLines = 2
                    ellipsize = TextUtils.TruncateAt.END
                })
            }
        } else {
            box.addView(TextView(context).apply {
                text = entry.text.orEmpty().trim()
                setTextColor(theme.ink)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
                maxLines = 4
                ellipsize = TextUtils.TruncateAt.END
            })
        }

        // Meta + action row: origin/time on left, one-tap pin (and delete in Manage mode) on right.
        val meta = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, theme.dp(6f).toInt(), 0, 0)
        }
        val label = when {
            entry.fromMac -> macName ?: "Mac"
            entry.timeMillis > 0 -> DateUtils.getRelativeTimeSpanString(
                entry.timeMillis,
                now,
                DateUtils.MINUTE_IN_MILLIS,
                DateUtils.FORMAT_ABBREV_RELATIVE,
            ).toString()
            else -> "Copied"
        }
        meta.addView(
            TextView(context).apply {
                text = label
                setTextColor(if (entry.fromMac) theme.accent else theme.muted)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                typeface = if (entry.fromMac) Typeface.create("sans-serif-medium", Typeface.NORMAL) else Typeface.DEFAULT
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            },
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f),
        )

        if (!entry.isImage) {
            meta.addView(
                IconButton(
                    if (entry.pinned) Icons.Kind.PIN_FILLED else Icons.Kind.PIN,
                    if (entry.pinned) theme.accent else theme.muted,
                ) {
                    listener.onTogglePin(entry)
                },
                LinearLayout.LayoutParams(theme.dp(26f).toInt(), theme.dp(26f).toInt()),
            )
        }
        if (manageMode) {
            meta.addView(
                IconButton(Icons.Kind.TRASH, theme.danger) {
                    listener.onDeleteClip(entry)
                },
                LinearLayout.LayoutParams(theme.dp(26f).toInt(), theme.dp(26f).toInt()).apply {
                    marginStart = theme.dp(2f).toInt()
                },
            )
        }

        box.addView(meta, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        box.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = theme.dp(8f).toInt()
        }
        return box
    }

    private fun decodeThumb(uriStr: String?): Bitmap? = runCatching {
        val uri = Uri.parse(uriStr ?: return null)
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        val target = theme.dp(140f).toInt().coerceAtLeast(120)
        var sample = 1
        while (bounds.outWidth / sample > target * 2 || bounds.outHeight / sample > target * 2) sample *= 2
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, opts) }
    }.getOrNull()

    private fun pillTextButton(label: String, accent: Boolean, onClick: () -> Unit): TextView = TextView(context).apply {
        text = label
        gravity = Gravity.CENTER
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        val ph = theme.dp(14f).toInt()
        setPadding(ph, 0, ph, 0)
        updatePillStyle(this, active = accent)
        isClickable = true
        setOnClickListener {
            if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
            onClick()
        }
    }

    private fun updatePillStyle(btn: TextView, active: Boolean) {
        btn.setTextColor(if (active) theme.onAccent else theme.onSpecialKey)
        val shape = GradientDrawable().apply {
            cornerRadius = theme.dp(17f)
            setColor(if (active) theme.accent else theme.specialKey)
        }
        btn.background = RippleDrawable(ColorStateList.valueOf(theme.pressedSpecialKey), shape, null)
    }

    @SuppressLint("ViewConstructor")
    private inner class IconButton(
        private val kind: Icons.Kind,
        private val color: Int,
        onClick: () -> Unit,
    ) : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        init {
            isClickable = true
            setOnClickListener {
                performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                onClick()
            }
        }
        override fun onDraw(canvas: Canvas) {
            Icons.draw(canvas, kind, width / 2f, height / 2f, theme.dp(16f), color, paint)
        }
    }

    private companion object {
        const val MAX_ITEMS = 40
    }
}
