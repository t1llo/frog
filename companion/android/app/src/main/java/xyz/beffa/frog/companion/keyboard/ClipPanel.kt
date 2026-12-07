package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.util.LruCache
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
import androidx.core.graphics.ColorUtils
import java.util.concurrent.Executors

/**
 * Gboard's clipboard panel, in the keys' place. The header (drawn by [Strip]) has the back circle,
 * "Clipboard", the on/off switch and the edit pencil. Below: a dismissible tips card, a Pinned
 * section and the recent clips, as 2-column tiles. Tap pastes and keeps the panel open (paste more),
 * touch and hold opens Pin / Delete (plus Frog's "Send to Mac"), and the pencil switches to
 * multi-select for pinning or deleting several at once. Clips from the Mac carry a small Mac label.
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
        /** The off-state's "Turn on clipboard" button. */
        fun onEnableClipboard() {}
        fun onDismissClipTip() {}
        fun onSendClipToMac(entry: ClipEntry) {}
        /** Edit mode's selection changed; the header shows the count. */
        fun onClipSelectionChanged(count: Int) {}
    }

    private var entries: List<ClipEntry> = emptyList()
    private var macName: String? = null
    private var enabled = true
    private var showTip = false
    private var paired = false

    var editing = false
        private set
    private val selected = LinkedHashSet<String>()

    private val content = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        val p = theme.dp(8f).toInt()
        setPadding(p, theme.dp(4f).toInt(), p, theme.dp(10f).toInt())
    }
    private val scroll = ScrollView(context).apply {
        isVerticalScrollBarEnabled = true
        overScrollMode = OVER_SCROLL_NEVER
        addView(content, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
    }
    private val menuHost = FrameLayout(context).apply {
        visibility = GONE
        setBackgroundColor(ColorUtils.setAlphaComponent(theme.background, 0x80))
        isClickable = true
        setOnClickListener { hideMenu() }
    }

    var fixedHeight = 0
        set(value) { if (field != value) { field = value; requestLayout() } }

    private val mainHandler = Handler(Looper.getMainLooper())

    init {
        setBackgroundColor(theme.background)
        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        addView(menuHost, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        super.onMeasure(
            widthMeasureSpec,
            if (fixedHeight > 0) MeasureSpec.makeMeasureSpec(fixedHeight, MeasureSpec.EXACTLY) else heightMeasureSpec,
        )
    }

    fun show(
        items: List<ClipEntry>,
        macName: String?,
        resetManage: Boolean = false,
        enabled: Boolean = true,
        showTip: Boolean = false,
        paired: Boolean = false,
    ) {
        this.entries = items.take(MAX_ITEMS)
        this.macName = macName
        this.enabled = enabled
        this.showTip = showTip
        this.paired = paired
        if (resetManage) {
            setEditing(false)
            scroll.scrollTo(0, 0)
        }
        // Drop selections of clips that are gone.
        val ids = entries.mapTo(HashSet()) { it.id }
        if (selected.retainAll(ids)) listener.onClipSelectionChanged(selected.size)
        hideMenu()
        render()
    }

    fun setEditing(on: Boolean) {
        if (editing == on && (on || selected.isEmpty())) return
        editing = on
        selected.clear()
        listener.onClipSelectionChanged(0)
        render()
    }

    fun selectedEntries(): List<ClipEntry> = entries.filter { it.id in selected }

    private fun render() {
        content.removeAllViews()
        if (!enabled) {
            content.addView(offState())
            return
        }
        if (showTip && !editing) content.addView(tipCard())
        if (editing && entries.isNotEmpty()) content.addView(editBar())

        val pinned = entries.filter { it.pinned }
        val recent = entries.filter { !it.pinned }
        if (entries.isEmpty()) {
            content.addView(emptyText("Copied text and images appear here"))
            return
        }
        if (pinned.isNotEmpty()) {
            content.addView(sectionHeader("Pinned", ToolbarIcons.Kind.PIN))
            content.addView(twoColumnGrid(pinned))
        }
        if (recent.isNotEmpty()) {
            if (pinned.isNotEmpty()) content.addView(sectionHeader("Recent", null))
            content.addView(twoColumnGrid(recent))
        }
    }

    // region pieces

    private fun offState(): View = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER_HORIZONTAL
        val p = theme.dp(24f).toInt()
        setPadding(p, theme.dp(28f).toInt(), p, p)
        addView(GlyphView(ToolbarIcons.Kind.CLIPBOARD, theme.muted, 32f), LinearLayout.LayoutParams(theme.dp(40f).toInt(), theme.dp(40f).toInt()))
        addView(TextView(context).apply {
            text = "Clipboard is off"
            gravity = Gravity.CENTER
            setTextColor(theme.ink)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            typeface = theme.keyMediumFace
            setPadding(0, theme.dp(10f).toInt(), 0, theme.dp(4f).toInt())
        })
        addView(TextView(context).apply {
            text = "Turn it on to keep what you copy for an hour and pin what you paste often. Clips from your Mac still wait in the bar."
            gravity = Gravity.CENTER
            setTextColor(theme.muted)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
        })
        addView(
            pill("Turn on clipboard", primary = true) { listener.onEnableClipboard() },
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, theme.dp(40f).toInt()).apply { topMargin = theme.dp(16f).toInt() },
        )
    }

    private fun tipCard(): View = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        val p = theme.dp(14f).toInt()
        setPadding(p, p, p, theme.dp(6f).toInt())
        background = GradientDrawable().apply {
            cornerRadius = theme.dp(12f)
            setColor(theme.specialKey)
        }
        addView(TextView(context).apply {
            text = "Welcome to Clipboard"
            setTextColor(theme.onSpecialKey)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14.5f)
            typeface = theme.keyMediumFace
        })
        addView(TextView(context).apply {
            text = "Copied text and images appear here. Touch and hold a clip to pin it; unpinned clips are deleted after 1 hour. Copies from your Mac show up here too."
            setTextColor(theme.onSpecialKey)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            setPadding(0, theme.dp(4f).toInt(), 0, 0)
        })
        addView(
            textButton("Got it", theme.onSpecialKey) { listener.onDismissClipTip() },
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, theme.dp(36f).toInt()).apply { gravity = Gravity.END },
        )
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            val m = theme.dp(2f).toInt()
            setMargins(m, theme.dp(4f).toInt(), m, theme.dp(8f).toInt())
        }
    }

    private fun editBar(): View = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(0, 0, 0, theme.dp(4f).toInt())
        val allSelected = selected.size == entries.size
        addView(textButton(if (allSelected) "Select none" else "Select all", theme.accent) {
            if (allSelected) selected.clear() else entries.mapTo(selected) { it.id }
            listener.onClipSelectionChanged(selected.size)
            render()
        })
        addView(View(context), LinearLayout.LayoutParams(0, 1, 1f))
        if (entries.any { !it.pinned }) {
            addView(textButton("Clear recent", theme.accent) { listener.onClearUnpinned() })
        }
    }

    private fun emptyText(text: String) = TextView(context).apply {
        this.text = text
        gravity = Gravity.CENTER
        setTextColor(theme.muted)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
        val p = theme.dp(28f).toInt()
        setPadding(p, p, p, p)
    }

    private fun sectionHeader(title: String, icon: ToolbarIcons.Kind?): View = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(theme.dp(6f).toInt(), theme.dp(6f).toInt(), theme.dp(4f).toInt(), theme.dp(6f).toInt())
        if (icon != null) {
            addView(GlyphView(icon, theme.muted, 16f), LinearLayout.LayoutParams(theme.dp(18f).toInt(), theme.dp(18f).toInt()).apply {
                marginEnd = theme.dp(6f).toInt()
            })
        }
        addView(TextView(context).apply {
            text = title
            setTextColor(theme.muted)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = theme.keyMediumFace
        })
    }

    /** Two columns of tiles; each goes to the shorter column so the grid stays balanced. */
    private fun twoColumnGrid(items: List<ClipEntry>): View {
        val gap = theme.dp(8f).toInt()
        val row = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL }
        val left = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        val right = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        row.addView(left, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { marginEnd = gap / 2 })
        row.addView(right, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { marginStart = gap / 2 })
        var leftWeight = 0
        var rightWeight = 0
        for (entry in items) {
            val weight = estimatedLines(entry)
            if (leftWeight <= rightWeight) {
                left.addView(tile(entry))
                leftWeight += weight
            } else {
                right.addView(tile(entry))
                rightWeight += weight
            }
        }
        return row
    }

    private fun estimatedLines(e: ClipEntry): Int = if (e.isImage) 4 else (1 + (e.text?.length ?: 0) / 22).coerceAtMost(3) + if (e.fromMac) 1 else 0

    private fun tile(entry: ClipEntry): View {
        val isSelected = entry.id in selected
        val box = FrameLayout(context).apply {
            val shape = GradientDrawable().apply {
                cornerRadius = theme.dp(8f)
                setColor(if (isSelected) ColorUtils.blendARGB(theme.key, theme.accent, 0.18f) else theme.key)
                if (isSelected) setStroke(theme.dp(2f).toInt(), theme.accent)
            }
            background = RippleDrawable(ColorStateList.valueOf(theme.pressedKey), shape, null)
            isClickable = true
            isLongClickable = true
            setOnClickListener {
                tick(this)
                if (editing) {
                    if (!selected.remove(entry.id)) selected.add(entry.id)
                    listener.onClipSelectionChanged(selected.size)
                    render()
                } else {
                    listener.onPickClip(entry)
                }
            }
            setOnLongClickListener {
                if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                if (!editing) showMenu(entry, this)
                true
            }
        }
        val inner = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            val ph = theme.dp(12f).toInt()
            setPadding(ph, theme.dp(10f).toInt(), ph, theme.dp(10f).toInt())
        }
        box.addView(inner, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))

        if (entry.isImage) {
            val image = ImageView(context).apply {
                scaleType = ImageView.ScaleType.CENTER_CROP
                clipToOutline = true
                outlineProvider = object : android.view.ViewOutlineProvider() {
                    override fun getOutline(v: View, outline: android.graphics.Outline) {
                        outline.setRoundRect(0, 0, v.width, v.height, theme.dp(6f))
                    }
                }
                setBackgroundColor(theme.card)
            }
            inner.addView(image, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, theme.dp(76f).toInt()))
            loadThumb(entry.imageUri, image)
        } else {
            inner.addView(TextView(context).apply {
                text = entry.text.orEmpty().trim().take(PREVIEW_CHARS)
                setTextColor(theme.ink)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
                typeface = theme.keyFace
                maxLines = 3
                ellipsize = TextUtils.TruncateAt.END
            })
        }
        if (entry.fromMac) {
            // Frog extra: where the clip came from.
            inner.addView(LinearLayout(context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(0, theme.dp(6f).toInt(), 0, 0)
                addView(GlyphView(ToolbarIcons.Kind.MAC, theme.good, 15f), LinearLayout.LayoutParams(theme.dp(16f).toInt(), theme.dp(16f).toInt()).apply {
                    marginEnd = theme.dp(5f).toInt()
                })
                addView(TextView(context).apply {
                    text = macName ?: "Mac"
                    setTextColor(theme.good)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
                    typeface = theme.keyMediumFace
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })
            })
        }
        if (editing) {
            box.addView(SelectDot(isSelected), LayoutParams(theme.dp(22f).toInt(), theme.dp(22f).toInt(), Gravity.TOP or Gravity.END).apply {
                setMargins(0, theme.dp(6f).toInt(), theme.dp(6f).toInt(), 0)
            })
            if (!entry.isImage) inner.setPadding(inner.paddingLeft, inner.paddingTop, theme.dp(30f).toInt(), inner.paddingBottom)
        } else if (entry.pinned) {
            box.addView(GlyphView(ToolbarIcons.Kind.PIN_FILLED, theme.muted, 14f), LayoutParams(theme.dp(18f).toInt(), theme.dp(18f).toInt(), Gravity.TOP or Gravity.END).apply {
                setMargins(0, theme.dp(6f).toInt(), theme.dp(6f).toInt(), 0)
            })
            if (!entry.isImage) inner.setPadding(inner.paddingLeft, inner.paddingTop, theme.dp(26f).toInt(), inner.paddingBottom)
        }
        box.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = theme.dp(8f).toInt()
        }
        return box
    }

    // endregion

    // region long-press menu

    private fun showMenu(entry: ClipEntry, anchor: View) {
        menuHost.removeAllViews()
        val card = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            val p = theme.dp(6f).toInt()
            setPadding(0, p, 0, p)
            background = GradientDrawable().apply {
                cornerRadius = theme.dp(12f)
                setColor(theme.popup)
            }
            elevation = theme.dp(6f)
            isClickable = true
        }
        if (!entry.isImage) {
            card.addView(menuRow(if (entry.pinned) "Unpin" else "Pin", if (entry.pinned) ToolbarIcons.Kind.PIN_FILLED else ToolbarIcons.Kind.PIN) {
                listener.onTogglePin(entry)
            })
        }
        card.addView(menuRow("Delete", ToolbarIcons.Kind.TRASH) { listener.onDeleteClip(entry) })
        if (paired && !entry.fromMac && !entry.isImage) {
            card.addView(menuRow("Send to Mac", ToolbarIcons.Kind.MAC) { listener.onSendClipToMac(entry) })
        }
        val w = theme.dp(184f).toInt()
        val loc = IntArray(2)
        val me = IntArray(2)
        anchor.getLocationInWindow(loc)
        getLocationInWindow(me)
        val ax = loc[0] - me[0]
        val ay = loc[1] - me[1]
        val left = (ax + anchor.width / 2 - w / 2).coerceIn(theme.dp(8f).toInt(), (width - w - theme.dp(8f).toInt()).coerceAtLeast(0))
        val rows = card.childCount
        val estH = rows * theme.dp(44f).toInt() + theme.dp(12f).toInt()
        val top = (ay + anchor.height / 2 - estH / 2).coerceIn(theme.dp(4f).toInt(), (height - estH - theme.dp(4f).toInt()).coerceAtLeast(0))
        menuHost.addView(card, LayoutParams(w, LayoutParams.WRAP_CONTENT).apply {
            leftMargin = left
            topMargin = top
        })
        menuHost.visibility = VISIBLE
        menuHost.alpha = 0f
        menuHost.animate().alpha(1f).setDuration(100L).start()
    }

    private fun hideMenu() {
        if (menuHost.visibility != VISIBLE) return
        menuHost.animate().cancel()
        menuHost.visibility = GONE
        menuHost.removeAllViews()
    }

    private fun menuRow(label: String, icon: ToolbarIcons.Kind, onClick: () -> Unit): View = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        val ph = theme.dp(14f).toInt()
        setPadding(ph, 0, ph, 0)
        minimumHeight = theme.dp(44f).toInt()
        background = RippleDrawable(ColorStateList.valueOf(theme.pressedKey), null, GradientDrawable().apply { setColor(0xFFFFFFFF.toInt()) })
        isClickable = true
        setOnClickListener {
            tick(this)
            hideMenu()
            onClick()
        }
        addView(GlyphView(icon, theme.ink, 20f), LinearLayout.LayoutParams(theme.dp(22f).toInt(), theme.dp(22f).toInt()).apply {
            marginEnd = theme.dp(12f).toInt()
        })
        addView(TextView(context).apply {
            text = label
            setTextColor(theme.ink)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            typeface = theme.keyFace
        })
    }

    // endregion

    // region small views

    private fun tick(v: View) {
        if (theme.vibrateEnabled) v.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
    }

    private fun textButton(label: String, color: Int, onClick: () -> Unit): TextView = TextView(context).apply {
        text = label
        gravity = Gravity.CENTER
        setTextColor(color)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
        typeface = theme.keyMediumFace
        val ph = theme.dp(12f).toInt()
        setPadding(ph, theme.dp(8f).toInt(), ph, theme.dp(8f).toInt())
        background = RippleDrawable(
            ColorStateList.valueOf(theme.pressedKey),
            null,
            GradientDrawable().apply { cornerRadius = theme.dp(18f); setColor(0xFFFFFFFF.toInt()) },
        )
        isClickable = true
        setOnClickListener {
            tick(this)
            onClick()
        }
    }

    private fun pill(label: String, primary: Boolean, onClick: () -> Unit): TextView = TextView(context).apply {
        text = label
        gravity = Gravity.CENTER
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
        typeface = theme.keyMediumFace
        val ph = theme.dp(20f).toInt()
        setPadding(ph, 0, ph, 0)
        setTextColor(if (primary) theme.onAccent else theme.onSpecialKey)
        val shape = GradientDrawable().apply {
            cornerRadius = theme.dp(20f)
            setColor(if (primary) theme.accent else theme.specialKey)
        }
        background = RippleDrawable(ColorStateList.valueOf(theme.pressedSpecialKey), shape, null)
        isClickable = true
        setOnClickListener {
            tick(this)
            onClick()
        }
    }

    @SuppressLint("ViewConstructor")
    private inner class GlyphView(private val kind: ToolbarIcons.Kind, private val color: Int, private val sizeDp: Float) : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        override fun onDraw(canvas: Canvas) {
            ToolbarIcons.draw(canvas, kind, width / 2f, height / 2f, theme.dp(sizeDp), color, paint)
        }
    }

    @SuppressLint("ViewConstructor")
    private inner class SelectDot(private val on: Boolean) : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        override fun onDraw(canvas: Canvas) {
            val cx = width / 2f
            val cy = height / 2f
            val r = width / 2f - theme.dp(1.5f)
            if (on) {
                paint.color = theme.accent
                canvas.drawCircle(cx, cy, r, paint)
                ToolbarIcons.draw(canvas, ToolbarIcons.Kind.CHECK, cx, cy, theme.dp(16f), theme.onAccent, paint)
            } else {
                paint.style = Paint.Style.STROKE
                paint.strokeWidth = theme.dp(1.8f)
                paint.color = theme.muted
                canvas.drawCircle(cx, cy, r, paint)
                paint.style = Paint.Style.FILL
            }
        }
    }

    // endregion

    // region thumbnails (decoded off the main thread, cached)

    private fun loadThumb(uriStr: String?, into: ImageView) {
        val key = uriStr ?: return
        thumbs.get(key)?.let {
            into.setImageBitmap(it)
            return
        }
        into.tag = key
        val target = theme.dp(140f).toInt().coerceAtLeast(120)
        val resolver = context.contentResolver
        decoder.execute {
            val bmp = decodeThumb(resolver, key, target)
            mainHandler.post {
                if (bmp != null) thumbs.put(key, bmp)
                if (into.tag == key && bmp != null) into.setImageBitmap(bmp)
            }
        }
    }

    // endregion

    private companion object {
        const val MAX_ITEMS = 40
        const val PREVIEW_CHARS = 400
        val decoder = Executors.newSingleThreadExecutor { r -> Thread(r, "frog-clip-thumbs").apply { isDaemon = true } }
        val thumbs = object : LruCache<String, Bitmap>(8 * 1024 * 1024) {
            override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
        }

        fun decodeThumb(resolver: android.content.ContentResolver, uriStr: String, target: Int): Bitmap? = runCatching {
            val uri = Uri.parse(uriStr)
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return@runCatching null
            var sample = 1
            while (bounds.outWidth / sample > target * 2 || bounds.outHeight / sample > target * 2) sample *= 2
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, opts) }
        }.getOrNull()
    }
}
