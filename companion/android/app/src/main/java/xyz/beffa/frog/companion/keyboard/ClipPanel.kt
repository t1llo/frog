package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import android.util.LruCache
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.graphics.ColorUtils
import java.util.concurrent.Executors
import kotlin.math.roundToInt

/**
 * What the clipboard panel shows, kept free of Android so it is unit-tested: Gboard's three states
 * (off: the "turn on" card and tips; on and empty: tips; with clips: pinned, then recent, the tips
 * still below them) and its staggered two-column placement.
 */
/**
 * The clipboard panel's section labels ("RECENT", "TIPS"), also the Mac page's: Material's outline tone
 * (#757780 / #8F9099) on Dynamic Color, else the theme's muted ink a little toward its background.
 */
fun clipSectionLabelColor(context: Context, theme: KeyboardTheme): Int {
    if (theme.style == KeyboardThemeStyle.DYNAMIC && android.os.Build.VERSION.SDK_INT >= 31) {
        return context.getColor(if (theme.dark) android.R.color.system_neutral2_400 else android.R.color.system_neutral2_500)
    }
    return ColorUtils.blendARGB(theme.muted, theme.background, 0.17f)
}

object ClipPanelModel {
    enum class Section { OFF_CARD, TIPS, PINNED, RECENT }

    /** The panel's sections, top to bottom. Gboard keeps its tips below the clips. */
    fun sections(enabled: Boolean, pinned: Int, recent: Int): List<Section> =
        if (!enabled) {
            listOf(Section.OFF_CARD, Section.TIPS)
        } else {
            buildList {
                if (pinned > 0) add(Section.PINNED)
                if (recent > 0) add(Section.RECENT)
                add(Section.TIPS)
            }
        }

    /** The small label over [section], or null for the off card: every list of cards is labelled, as on Gboard. */
    fun label(section: Section): String? = when (section) {
        Section.OFF_CARD -> null
        Section.TIPS -> "TIPS"
        Section.PINNED -> "PINNED"
        Section.RECENT -> "RECENT"
    }

    // Gboard's measurements at 3 px per dp: a first label's baseline 29 px under the panel top, a
    // later one's 65 px under the cards above it, the cards 27 px under a label's baseline.
    const val LABEL_FIRST_BASELINE_DP = 29f / 3f
    const val LABEL_NEXT_BASELINE_DP = 65f / 3f
    const val LABEL_TO_CARDS_DP = 9f
    /**
     * Labels start 30 px in: with the bundled face's side bearings 'R' of RECENT then inks at x 33
     * and 'T' of TIPS at 31, as on Gboard (measured on the emulator capture).
     */
    const val LABEL_X_DP = 30f / 3f

    /**
     * A card's text: 14.75 sp (a 280 px wide "Call Anna back"), 64 px between lines, the first
     * baseline 83.5 px under a clip card's top (185.5 px under a tip card's, below its icon) and the
     * card ending 52.5 px under the last one: a one-line clip is 136 px tall, two lines 200, a tip 238 and 302.
     */
    const val TEXT_SP = 14.75f
    const val LINE_PITCH_DP = 64f / 3f
    const val CLIP_FIRST_BASELINE_DP = 83.5f / 3f
    const val TIP_FIRST_BASELINE_DP = 185.5f / 3f
    const val CARD_BOTTOM_DP = 52.5f / 3f

    /** A card's height for [lines] of text whose first baseline is [firstBaselineDp] down. */
    fun cardHeightDp(lines: Int, firstBaselineDp: Float): Float =
        firstBaselineDp + (lines.coerceAtLeast(1) - 1) * LINE_PITCH_DP + CARD_BOTTOM_DP

    /** The most clips the panel lists (the Mac page's "FROM YOUR MAC" too). */
    const val MAX_CLIPS = 40

    /** [PAIR] is the Mac page's, for pairing a Mac. */
    enum class TipIcon { TOGGLE, CLIP, PIN, EDIT, MAC, PAIR }
    data class Tip(val icon: TipIcon, val text: String)

    /**
     * Frog's own tips, in Gboard's order of subjects: what is kept (with the on/off switch's icon),
     * pasting (with the clipboard's), then pinning, selecting, and last the Mac, which says how to
     * get its copies when not paired.
     */
    fun tips(paired: Boolean): List<Tip> = listOf(
        Tip(TipIcon.TOGGLE, "Anything you copy is kept here for an hour. The switch above turns this off."),
        Tip(TipIcon.CLIP, "Tap a clip to paste it where you are typing."),
        Tip(TipIcon.PIN, "Touch and hold a clip to pin it, so it stays."),
        Tip(TipIcon.EDIT, "Use the pencil to select several clips at once."),
        Tip(
            TipIcon.MAC,
            if (paired) "Copies from your Mac appear here too." else "Pair your Mac in the Frog app to see its copies here too.",
        ),
    )

    /**
     * Gboard's staggered grid: each tile, in order, goes to the shorter column (the left one on a tie).
     * Writes each tile's column (0 or 1) and top into [columns] and [tops] and returns the grid's height.
     */
    fun place(heights: IntArray, count: Int, gap: Int, columns: IntArray, tops: IntArray): Int {
        var left = 0
        var right = 0
        for (i in 0 until count) {
            if (left <= right) {
                columns[i] = 0
                tops[i] = left
                left += heights[i] + gap
            } else {
                columns[i] = 1
                tops[i] = right
                right += heights[i] + gap
            }
        }
        val tallest = maxOf(left, right)
        return if (tallest > 0) tallest - gap else 0
    }
}

/**
 * Gboard's clipboard panel, in the keys' place. The header (drawn by [Strip]) has the back circle,
 * "Clipboard", the on/off switch and the edit pencil. Below, as on Gboard: while the clipboard is off a
 * card offering to turn it on (pointing at the switch) and the tips; while it is on and empty only
 * the tips; otherwise the pinned and recent clips as a staggered 2-column grid, the tips below them. Tap pastes and keeps
 * the panel open, touch and hold offers Pin / Delete (plus Frog's "Send to Mac"), and the pencil
 * selects several clips for the header's pin and delete. Clips from the Mac carry the green Mac glyph.
 * [showMac] turns the same panel into Frog's Mac page ([MacPageModel]), so it reads as the clipboard.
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
        fun onCloseClipPanel()
        /** The off-state's "Turn on clipboard" button. */
        fun onEnableClipboard() {}
        fun onSendClipToMac(entry: ClipEntry) {}
        /** Edit mode's selection changed; the header shows the count. */
        fun onClipSelectionChanged(count: Int) {}
        /** The Mac page ([showMac]): its send tile, pair pill or a Mac clip was tapped. */
        fun onMacTap(tap: MacPageModel.Tap) {}
    }

    private var entries: List<ClipEntry> = emptyList()
    private var enabled = true
    private var paired = false
    /** Set while this panel is the Mac page ([showMac]) rather than the clipboard. */
    private var mac: MacPageModel.Page? = null

    var editing = false
        private set
    private val selected = LinkedHashSet<String>()

    private val content = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(0, 0, 0, theme.dp(8f).toInt())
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

    // Shared drawing state: every view below draws on the main thread, one at a time.
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    /** Tile text: regular ink, as Gboard's clips and tips. */
    private val tilePaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = theme.keyFace
        textSize = theme.sp(ClipPanelModel.TEXT_SP)
        color = theme.ink
    }
    /** A disabled tile's text (the Mac page's send tile with nothing to send): Material's 38 % ink. */
    private val disabledInk = ColorUtils.setAlphaComponent(theme.ink, 0x61)
    private val disabledTilePaint = TextPaint(tilePaint).apply { color = disabledInk }
    /** "RECENT", "TIPS": 12 sp caps, spaced out, in Material's outline tone (#757780 / #8F9099). */
    private val labelPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = theme.keyFace
        textSize = theme.sp(12f)
        letterSpacing = 0.1f
        color = clipSectionLabelColor(context, theme)
    }

    /**
     * A tip's icon circle and glyph: Gboard's primary container (#D9E2FF light, #2F4578 dark) and the
     * opposite tone at 80 % over it. Themes without wallpaper colours use their own tonal key colours.
     */
    private val tipCircle: Int
    private val tipGlyph: Int
    init {
        val container = systemColor(if (theme.dark) android.R.color.system_accent1_700 else android.R.color.system_accent1_100)
        val onContainer = systemColor(if (theme.dark) android.R.color.system_accent1_100 else android.R.color.system_accent1_700)
        tipCircle = container ?: theme.panelTonal
        tipGlyph = ColorUtils.blendARGB(tipCircle, onContainer ?: theme.onPanelTonal, 0.8f)
    }

    /** A Material You system colour, only for the Dynamic Color theme (the others keep their own). */
    private fun systemColor(res: Int): Int? =
        if (theme.style == KeyboardThemeStyle.DYNAMIC && android.os.Build.VERSION.SDK_INT >= 31) context.getColor(res) else null

    private val tileLinePitch = theme.dp(ClipPanelModel.LINE_PITCH_DP)
    private val gridMargin = theme.dp(20f / 3f)
    private val gridGutter = theme.dp(28f / 3f)
    private val gridGap = theme.dp(8f)

    init {
        setBackgroundColor(theme.background)
        // A copy arrives as key events (out of touch mode), and the rebuilt list then hands focus to
        // the ScrollView, which drew Android's default focus highlight over the whole panel: the
        // body and cards came out 4 % darker. Nothing here takes key focus, as on Gboard.
        isFocusable = false
        descendantFocusability = FOCUS_BLOCK_DESCENDANTS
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
        paired: Boolean = false,
    ) {
        this.mac = null
        this.entries = items.take(MAX_ITEMS)
        this.enabled = enabled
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

    /**
     * Shows Frog's Mac page ([MacPageModel]) in this panel's own language: its labels, the send tile and
     * the Mac's clips as clipboard tiles in the two-column grid, and tips. Taps go to
     * [Listener.onMacTap]; there is no edit mode or touch-and-hold menu here. [resetScroll] on a fresh open.
     */
    fun showMac(page: MacPageModel.Page, resetScroll: Boolean = false) {
        mac = page
        entries = page.macClips.take(MAX_ITEMS)
        enabled = true
        paired = page.paired
        editing = false
        selected.clear()
        if (resetScroll) scroll.scrollTo(0, 0)
        hideMenu()
        render()
    }

    private fun render() {
        mac?.let {
            renderMac(it)
            return
        }
        content.removeAllViews()
        val pinned = if (enabled) entries.filter { it.pinned } else emptyList()
        val recent = if (enabled) entries.filter { !it.pinned } else emptyList()
        val sections = ClipPanelModel.sections(enabled, pinned.size, recent.size)
        var afterCard = false
        for ((i, section) in sections.withIndex()) {
            // Gboard: a first label's baseline sits 29 px under the panel top, a later one's 65 px
            // under the cards before it.
            val label = ClipPanelModel.label(section)
            val topGap = if (i == 0 && !afterCard) ClipPanelModel.LABEL_FIRST_BASELINE_DP else ClipPanelModel.LABEL_NEXT_BASELINE_DP
            if (label != null) content.addView(LabelView(label, theme.dp(topGap)))
            when (section) {
                ClipPanelModel.Section.OFF_CARD -> {
                    content.addView(OffCard())
                    afterCard = true
                }
                ClipPanelModel.Section.TIPS -> content.addView(grid(ClipPanelModel.tips(paired).map(::tipTile), label != null))
                ClipPanelModel.Section.PINNED -> content.addView(grid(pinned.map(::clipTile), label != null))
                ClipPanelModel.Section.RECENT -> content.addView(grid(recent.map(::clipTile), label != null))
            }
        }
    }

    /**
     * The Mac page, top to bottom ([MacPageModel.sections]): labels spaced as the clipboard's (the first
     * baseline 29 px down, a later one 65 px under what is above it), then the pill or the tiles.
     */
    private fun renderMac(page: MacPageModel.Page) {
        content.removeAllViews()
        for ((i, section) in MacPageModel.sections(page).withIndex()) {
            val label = MacPageModel.label(section, page)
            val topGap = if (i == 0) ClipPanelModel.LABEL_FIRST_BASELINE_DP else ClipPanelModel.LABEL_NEXT_BASELINE_DP
            if (label != null) content.addView(LabelView(label, theme.dp(topGap)))
            when (section) {
                MacPageModel.Section.PAIR -> content.addView(pairPill())
                // The status label stands alone over the send tile's label.
                MacPageModel.Section.STATUS -> Unit
                MacPageModel.Section.SEND -> content.addView(grid(listOf(sendTile(page)), labelled = true))
                MacPageModel.Section.FROM_MAC -> content.addView(grid(entries.map(::clipTile), labelled = true))
                MacPageModel.Section.TIPS -> content.addView(grid(MacPageModel.tips(page).map(::tipTile), labelled = true))
            }
        }
    }

    /**
     * "SEND TO MAC": a clip tile holding what is on the clipboard now (two lines at most) with the
     * send glyph where a clip's badges go; a tap sends it. With nothing to send it is drawn disabled.
     */
    private fun sendTile(page: MacPageModel.Page): TileView {
        val clip = page.clip
        val tap = MacPageModel.sendTap(page)
        return TileView(
            clip ?: MacPageModel.NO_CLIP_TEXT,
            null,
            null,
            maxLines = MacPageModel.SEND_MAX_LINES,
            paint = if (tap != null) tilePaint else disabledTilePaint,
            sendBadge = true,
        ).apply {
            background = tileBackground(selected = false, ripple = tap != null)
            isEnabled = tap != null
            contentDescription = if (clip != null) "Send to Mac: ${clip.take(80)}" else MacPageModel.NO_CLIP_TEXT
            if (tap != null) {
                isClickable = true
                setOnClickListener {
                    tick(this)
                    listener.onMacTap(tap)
                }
            }
        }
    }

    /**
     * The Mac page's "Pair a Mac": Gboard's tonal pill (the "Turn on clipboard" one: 34 dp, 14 sp medium,
     * 24 dp each side) in the panels' secondary container colour, on the tiles' left edge.
     */
    private fun pairPill(): View = TextView(context).apply {
        text = MacPageModel.PAIR_LABEL
        setTextSize(TypedValue.COMPLEX_UNIT_PX, theme.sp(14f))
        typeface = theme.keyMediumFace
        setTextColor(ColorUtils.blendARGB(theme.accent, theme.ink, 0.35f))
        includeFontPadding = false
        gravity = Gravity.CENTER
        val ph = theme.dp(24f).roundToInt()
        setPadding(ph, 0, ph, 0)
        val pill = GradientDrawable().apply {
            cornerRadius = theme.dp(PILL_HEIGHT_DP / 2f)
            setColor(theme.panelTonal)
        }
        background = RippleDrawable(ColorStateList.valueOf(theme.pressedPanelTonal), pill, null)
        isClickable = true
        setOnClickListener {
            tick(this)
            listener.onMacTap(MacPageModel.Tap.Pair)
        }
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, theme.dp(PILL_HEIGHT_DP).roundToInt()).apply {
            leftMargin = gridMargin.roundToInt()
            topMargin = theme.dp(ClipPanelModel.LABEL_FIRST_BASELINE_DP).roundToInt()
        }
    }

    // region pieces

    private fun grid(tiles: List<TileView>, labelled: Boolean): View = StaggeredGrid().apply {
        for (t in tiles) addView(t)
        // Under a label the cards start 27 px (9 dp) below its baseline; without one, 8 dp down.
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = theme.dp(if (labelled) ClipPanelModel.LABEL_TO_CARDS_DP else 8f).roundToInt()
        }
    }

    private fun tipTile(tip: ClipPanelModel.Tip): TileView = TileView(tip.text, tip.icon, null).apply {
        background = tileBackground(selected = false, ripple = false)
    }

    private fun clipTile(entry: ClipEntry): TileView {
        // On the Mac page every clip is the Mac's: no Mac badge (its label says so), no edit mode and
        // no touch-and-hold menu; a tap pastes, exactly like a clipboard tile's.
        val macPage = mac != null
        return TileView(entry.text.orEmpty().trim().take(PREVIEW_CHARS), null, entry, macBadge = !macPage).apply {
            isSelectedClip = entry.id in selected
            background = tileBackground(isSelectedClip, ripple = true)
            isClickable = true
            contentDescription = if (entry.isImage) entry.imageName ?: "Image" else entry.text?.take(80)
            setOnClickListener {
                tick(this)
                if (macPage) {
                    listener.onMacTap(MacPageModel.clipTap(entry))
                } else if (editing) {
                    if (!selected.remove(entry.id)) selected.add(entry.id)
                    isSelectedClip = entry.id in selected
                    background = tileBackground(isSelectedClip, ripple = true)
                    listener.onClipSelectionChanged(selected.size)
                } else {
                    listener.onPickClip(entry)
                }
            }
            if (!macPage) {
                isLongClickable = true
                setOnLongClickListener {
                    if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                    if (!editing) showMenu(entry, this)
                    true
                }
            }
            if (entry.isImage) loadThumb(entry.imageUri, this)
        }
    }

    private fun tileBackground(selected: Boolean, ripple: Boolean): android.graphics.drawable.Drawable {
        val shape = GradientDrawable().apply {
            cornerRadius = theme.dp(8f)
            setColor(if (selected) ColorUtils.blendARGB(theme.key, theme.accent, 0.18f) else theme.key)
            if (selected) setStroke(theme.dp(2f).toInt(), theme.accent)
        }
        return if (ripple) RippleDrawable(ColorStateList.valueOf(theme.pressedKey), shape, null) else shape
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

    // region views

    private fun tick(v: View) {
        if (theme.vibrateEnabled) v.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
    }

    /** Cap height of [face] per px of text size, measured once per face. */
    private fun capRatio(face: Typeface): Float {
        val p = Paint()
        p.typeface = face
        p.textSize = 1000f
        val b = Rect()
        p.getTextBounds("H", 0, 1, b)
        return (b.height() / 1000f).takeIf { it in 0.3f..0.95f } ?: 0.711f
    }

    /** A section's small label ("TIPS"), its baseline [baselineFromTop] px under the view's top. */
    @SuppressLint("ViewConstructor")
    private inner class LabelView(private val text: String, private val baselineFromTop: Float) : View(context) {
        /** [text], cut with an ellipsis when it is wider than the panel (a long Mac name). */
        private var shown = text

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val w = MeasureSpec.getSize(widthMeasureSpec)
            val avail = w - 2 * theme.dp(ClipPanelModel.LABEL_X_DP)
            shown = if (avail > 0f && labelPaint.measureText(text) > avail) {
                TextUtils.ellipsize(text, labelPaint, avail, TextUtils.TruncateAt.END).toString()
            } else {
                text
            }
            setMeasuredDimension(w, baselineFromTop.roundToInt())
        }

        override fun onDraw(canvas: Canvas) {
            canvas.drawText(shown, theme.dp(ClipPanelModel.LABEL_X_DP), baselineFromTop, labelPaint)
        }
    }

    /**
     * Gboard's two columns: 6.7 dp side margins, a 9.3 dp gutter and 8 dp between cards; each card goes
     * to the shorter column ([ClipPanelModel.place]).
     */
    @SuppressLint("ViewConstructor")
    private inner class StaggeredGrid : ViewGroup(context) {
        private var heights = IntArray(0)
        private var columns = IntArray(0)
        private var tops = IntArray(0)

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val w = MeasureSpec.getSize(widthMeasureSpec)
            val colW = ((w - 2 * gridMargin - gridGutter) / 2f).toInt().coerceAtLeast(0)
            val n = childCount
            if (heights.size < n) {
                heights = IntArray(n)
                columns = IntArray(n)
                tops = IntArray(n)
            }
            val childW = MeasureSpec.makeMeasureSpec(colW, MeasureSpec.EXACTLY)
            val childH = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
            for (i in 0 until n) {
                val c = getChildAt(i)
                c.measure(childW, childH)
                heights[i] = c.measuredHeight
            }
            val h = ClipPanelModel.place(heights, n, gridGap.roundToInt(), columns, tops)
            setMeasuredDimension(w, h)
        }

        override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
            val w = r - l
            val colW = ((w - 2 * gridMargin - gridGutter) / 2f).toInt().coerceAtLeast(0)
            val leftX = gridMargin.roundToInt()
            val rightX = (w - gridMargin).roundToInt() - colW
            for (i in 0 until childCount) {
                val c = getChildAt(i)
                val x = if (columns[i] == 0) leftX else rightX
                c.layout(x, tops[i], x + c.measuredWidth, tops[i] + c.measuredHeight)
            }
        }
    }

    /**
     * One card of the grid: a tip (a tonal circle with its glyph above the text) or a clip (up to four
     * lines, or a picture filling the card), Gboard's 8 dp corners, 14 sp text 12 dp in, lines 21.3 dp
     * apart and 18 dp under the last one. A clip's badges (pinned, from the Mac) or, while selecting,
     * its check sit top right. Everything is laid out in onMeasure; onDraw only draws.
     */
    @SuppressLint("ViewConstructor")
    private inner class TileView(
        private val text: String,
        private val tipIcon: ClipPanelModel.TipIcon?,
        private val entry: ClipEntry?,
        private val maxLines: Int = if (tipIcon != null) TIP_MAX_LINES else CLIP_MAX_LINES,
        private val paint: TextPaint = tilePaint,
        /** A clip from the Mac carries the green Mac glyph (not on the Mac page, where all are). */
        private val macBadge: Boolean = true,
        /** The Mac page's send tile: the send glyph where a clip's badges go. */
        private val sendBadge: Boolean = false,
    ) : View(context) {
        var isSelectedClip = false
            set(value) { if (field != value) { field = value; invalidate() } }

        private var layout: StaticLayout? = null
        private var layoutWidth = -1
        private var firstBaseline = 0f
        private var bitmap: Bitmap? = null
        private val shaderMatrix = Matrix()
        private val bitmapPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        private val bounds = RectF()

        private val isImage get() = entry?.isImage == true
        private val badges get() = sendBadge || entry != null && (entry.pinned || (macBadge && entry.fromMac))

        fun setBitmap(bmp: Bitmap) {
            bitmap = bmp
            bitmapPaint.shader = BitmapShader(bmp, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
            fitBitmap()
            invalidate()
        }

        /** Centre-crops the picture into the card. */
        private fun fitBitmap() {
            val bmp = bitmap ?: return
            if (width <= 0 || height <= 0) return
            val scale = maxOf(width / bmp.width.toFloat(), height / bmp.height.toFloat())
            shaderMatrix.setScale(scale, scale)
            shaderMatrix.postTranslate((width - bmp.width * scale) / 2f, (height - bmp.height * scale) / 2f)
            bitmapPaint.shader?.setLocalMatrix(shaderMatrix)
        }

        override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
            super.onSizeChanged(w, h, oldw, oldh)
            bounds.set(0f, 0f, w.toFloat(), h.toFloat())
            fitBitmap()
        }

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val w = MeasureSpec.getSize(widthMeasureSpec)
            if (isImage) {
                setMeasuredDimension(w, theme.dp(IMAGE_TILE_DP).roundToInt())
                return
            }
            val padStart = theme.dp(12f)
            val padEnd = theme.dp(if (badges || editing) 34f else 12f)
            val avail = (w - padStart - padEnd).toInt().coerceAtLeast(1)
            if (layout == null || layoutWidth != avail) {
                val fm = paint.fontMetricsInt
                val extra = tileLinePitch - (fm.descent - fm.ascent)
                layout = StaticLayout.Builder.obtain(text, 0, text.length, paint, avail)
                    .setAlignment(Layout.Alignment.ALIGN_NORMAL)
                    .setIncludePad(false)
                    .setLineSpacing(extra, 1f)
                    .setMaxLines(maxLines)
                    .setEllipsize(TextUtils.TruncateAt.END)
                    .build()
                layoutWidth = avail
            }
            // Gboard: a tip's first line sits under its 22 dp circle (12 dp in), a clip's near the card
            // top; the card ends 17.5 dp under the last baseline ([ClipPanelModel.cardHeightDp]).
            val firstDp = if (tipIcon != null) ClipPanelModel.TIP_FIRST_BASELINE_DP else ClipPanelModel.CLIP_FIRST_BASELINE_DP
            firstBaseline = theme.dp(firstDp)
            val lines = layout?.lineCount ?: 1
            setMeasuredDimension(w, theme.dp(ClipPanelModel.cardHeightDp(lines, firstDp)).roundToInt())
        }

        override fun onDraw(canvas: Canvas) {
            if (isImage) {
                if (bitmap != null) {
                    val r = theme.dp(8f)
                    canvas.drawRoundRect(bounds, r, r, bitmapPaint)
                }
            } else {
                if (tipIcon != null) drawTipIcon(canvas, tipIcon)
                val l = layout
                if (l != null) {
                    canvas.save()
                    canvas.translate(theme.dp(12f), firstBaseline - l.getLineBaseline(0))
                    l.draw(canvas)
                    canvas.restore()
                }
            }
            val cy = theme.dp(6f + 11f)
            var cx = width - theme.dp(6f + 11f)
            if (sendBadge) {
                val ink = if (isEnabled) theme.muted else disabledInk
                ToolbarIcons.draw(canvas, ToolbarIcons.Kind.SEND_TO_MAC, cx, cy, theme.dp(16f), ink, fill)
                return
            }
            val e = entry ?: return
            if (editing) {
                drawSelectDot(canvas, cx, cy, isSelectedClip)
                return
            }
            if (e.pinned) {
                drawBadge(canvas, cx, cy) { x -> ToolbarIcons.draw(canvas, ToolbarIcons.Kind.PIN_FILLED, x, cy, theme.dp(14f), theme.muted, fill) }
                cx -= theme.dp(22f)
            }
            if (e.fromMac && macBadge) {
                drawBadge(canvas, cx, cy) { x -> ChipGlyphs.draw(canvas, ChipGlyphs.Kind.MAC, x, cy, theme.dp(14f), theme.good, fill) }
            }
        }

        /** Over a picture a badge gets a key-coloured disc so it stays readable. */
        private inline fun drawBadge(canvas: Canvas, cx: Float, cy: Float, glyph: (Float) -> Unit) {
            if (isImage) {
                fill.color = theme.key
                canvas.drawCircle(cx, cy, theme.dp(11f), fill)
            }
            glyph(cx)
        }

        private fun drawTipIcon(canvas: Canvas, icon: ClipPanelModel.TipIcon) {
            val cx = theme.dp(12f + 11f)
            val cy = theme.dp(12f + 11f)
            fill.color = tipCircle
            canvas.drawCircle(cx, cy, theme.dp(11f), fill)
            val tint = tipGlyph
            val box = theme.dp(14f)
            when (icon) {
                ClipPanelModel.TipIcon.TOGGLE -> ChipGlyphs.draw(canvas, ChipGlyphs.Kind.TOGGLE_ON, cx, cy, box, tint, fill)
                // Gboard's second tip has a plain board, without the lines of the bar's clipboard.
                ClipPanelModel.TipIcon.CLIP -> ToolbarIcons.draw(canvas, ToolbarIcons.Kind.CLIP_PLAIN, cx, cy, box, tint, fill)
                ClipPanelModel.TipIcon.PIN -> ToolbarIcons.draw(canvas, ToolbarIcons.Kind.PIN, cx, cy, box, tint, fill)
                ClipPanelModel.TipIcon.EDIT -> ToolbarIcons.draw(canvas, ToolbarIcons.Kind.PENCIL, cx, cy, box, tint, fill)
                ClipPanelModel.TipIcon.MAC -> ChipGlyphs.draw(canvas, ChipGlyphs.Kind.MAC, cx, cy, box, tint, fill)
                ClipPanelModel.TipIcon.PAIR -> ToolbarIcons.draw(canvas, ToolbarIcons.Kind.MAC_ADD, cx, cy, box, tint, fill)
            }
        }

        private fun drawSelectDot(canvas: Canvas, cx: Float, cy: Float, on: Boolean) {
            val r = theme.dp(9.5f)
            if (on) {
                fill.color = theme.accent
                canvas.drawCircle(cx, cy, r, fill)
                ToolbarIcons.draw(canvas, ToolbarIcons.Kind.CHECK, cx, cy, theme.dp(16f), theme.onAccent, fill)
            } else {
                if (isImage) {
                    fill.color = theme.key
                    canvas.drawCircle(cx, cy, r, fill)
                }
                fill.style = Paint.Style.STROKE
                fill.strokeWidth = theme.dp(1.8f)
                fill.color = theme.muted
                canvas.drawCircle(cx, cy, r, fill)
                fill.style = Paint.Style.FILL
            }
        }
    }

    /**
     * The card shown while the clipboard is off: lined-clipboard glyph, a title, a line on what turning
     * it on does and the "Turn on clipboard" pill, to Gboard's measured layout. A 45° pointer joins it to
     * the switch in the header (the strip draws the pointer's upper part).
     */
    @SuppressLint("ViewConstructor")
    private inner class OffCard : View(context) {
        private val titleFace = theme.keyMediumFace
        private val titlePaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = titleFace
            textSize = theme.sp(12f) / capRatio(titleFace)
            color = theme.ink
        }
        private val bodyPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = theme.keyFace
            textSize = theme.sp(12f)
            color = theme.hintInk
        }
        private val pillPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = theme.keyMediumFace
            textSize = theme.sp(14f)
            color = ColorUtils.blendARGB(theme.accent, theme.ink, 0.35f)
        }
        private val pillTextWidth = pillPaint.measureText(PILL)
        private val card = RectF()
        private val pill = RectF()
        private val pointer = Path()
        private var body: StaticLayout? = null
        private var titleBaseline = 0f
        private var bodyBaseline = 0f
        private var pillPressed = false
        private val bodyPitch = theme.dp(21f)

        init {
            isClickable = true
            contentDescription = "$TITLE. $BODY"
        }

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val w = MeasureSpec.getSize(widthMeasureSpec)
            val cardTop = theme.dp(1f)
            card.set(gridMargin, cardTop, w - gridMargin, 0f)
            val avail = (card.width() - theme.dp(32f)).toInt().coerceAtLeast(1)
            if (body?.width != avail) {
                val fm = bodyPaint.fontMetricsInt
                body = StaticLayout.Builder.obtain(BODY, 0, BODY.length, bodyPaint, avail)
                    .setIncludePad(false)
                    .setLineSpacing(bodyPitch - (fm.descent - fm.ascent), 1f)
                    .build()
            }
            titleBaseline = cardTop + theme.dp(92f / 3f)
            bodyBaseline = titleBaseline + theme.dp(33f)
            val lastBody = bodyBaseline + ((body?.lineCount ?: 1) - 1) * bodyPitch
            val pillTop = lastBody + theme.dp(65f / 3f)
            val pillRight = card.right - theme.dp(10f)
            pill.set(pillRight - pillTextWidth - theme.dp(48f), pillTop, pillRight, pillTop + theme.dp(34f))
            card.bottom = pill.bottom + theme.dp(14f)
            buildPointer(w, cardTop)
            setMeasuredDimension(w, card.bottom.roundToInt())
        }

        /** The pointer's lower part, from the panel top down into the card, under the switch. */
        private fun buildPointer(w: Int, cardTop: Float) {
            val g = StripGeometry(w.toFloat(), theme.stripHeight, theme.density, theme.widthScale, theme.stripRowCenter, theme.metrics.sidePad)
            val x = g.clipToggleX
            val half = theme.stripHeight - g.clipPointerTipY
            val bottom = cardTop + theme.dp(2f)
            pointer.rewind()
            pointer.moveTo(x - half, 0f)
            pointer.lineTo(x + half, 0f)
            pointer.lineTo(x + half + bottom, bottom)
            pointer.lineTo(x - half - bottom, bottom)
            pointer.close()
        }

        override fun onDraw(canvas: Canvas) {
            fill.color = theme.key
            canvas.drawPath(pointer, fill)
            val r = theme.dp(20f)
            canvas.drawRoundRect(card, r, r, fill)

            ChipGlyphs.draw(canvas, ChipGlyphs.Kind.CLIP, card.left + theme.dp(26.8f), card.top + theme.dp(24.3f), theme.dp(19.5f), theme.accent, fill)
            canvas.drawText(TITLE, card.left + theme.dp(48f), titleBaseline, titlePaint)
            body?.let {
                canvas.save()
                canvas.translate(card.left + theme.dp(16f), bodyBaseline - it.getLineBaseline(0))
                it.draw(canvas)
                canvas.restore()
            }
            fill.color = if (pillPressed) theme.pressedPanelTonal else theme.panelTonal
            val pr = pill.height() / 2f
            canvas.drawRoundRect(pill, pr, pr, fill)
            pillPaint.getFontMetrics(fm)
            canvas.drawText(PILL, pill.centerX() - pillTextWidth / 2f, pill.centerY() - (fm.ascent + fm.descent) / 2f, pillPaint)
        }

        private val fm = Paint.FontMetrics()

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            val inside = event.x >= pill.left - theme.dp(4f) && event.x <= pill.right + theme.dp(4f) &&
                event.y >= pill.top - theme.dp(6f) && event.y <= pill.bottom + theme.dp(6f)
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    if (!inside) return false
                    pillPressed = true
                    invalidate()
                }
                MotionEvent.ACTION_MOVE -> if (!inside && pillPressed) {
                    pillPressed = false
                    invalidate()
                }
                MotionEvent.ACTION_UP -> {
                    val fire = pillPressed && inside
                    pillPressed = false
                    invalidate()
                    if (fire) {
                        tick(this)
                        listener.onEnableClipboard()
                    }
                }
                MotionEvent.ACTION_CANCEL -> {
                    pillPressed = false
                    invalidate()
                }
            }
            return true
        }

        override fun performClick(): Boolean {
            super.performClick()
            listener.onEnableClipboard()
            return true
        }
    }

    @SuppressLint("ViewConstructor")
    private inner class GlyphView(private val kind: ToolbarIcons.Kind, private val color: Int, private val sizeDp: Float) : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        override fun onDraw(canvas: Canvas) {
            ToolbarIcons.draw(canvas, kind, width / 2f, height / 2f, theme.dp(sizeDp), color, paint)
        }
    }

    // endregion

    // region thumbnails (decoded off the main thread, cached)

    private fun loadThumb(uriStr: String?, into: TileView) {
        val key = uriStr ?: return
        thumbs.get(key)?.let {
            into.setBitmap(it)
            return
        }
        into.tag = key
        val target = theme.dp(140f).toInt().coerceAtLeast(120)
        val resolver = context.contentResolver
        decoder.execute {
            val bmp = decodeThumb(resolver, key, target)
            mainHandler.post {
                if (bmp != null) thumbs.put(key, bmp)
                if (into.tag == key && bmp != null) into.setBitmap(bmp)
            }
        }
    }

    // endregion

    private companion object {
        const val MAX_ITEMS = ClipPanelModel.MAX_CLIPS
        const val PREVIEW_CHARS = 400
        /** Gboard's tonal pill ("Turn on clipboard"): 34 dp tall. */
        const val PILL_HEIGHT_DP = 34f
        const val CLIP_MAX_LINES = 4
        const val TIP_MAX_LINES = 8
        const val IMAGE_TILE_DP = 96f
        const val TITLE = "Clipboard is off"
        const val BODY = "Turn it on to keep what you copy for an hour and pin the clips you paste often."
        const val PILL = "Turn on clipboard"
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
