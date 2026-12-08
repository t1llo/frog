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
 * Frog's Mac page, behind the bar's Mac button, kept free of Android so it is unit-tested. It speaks
 * the clipboard panel's language ([ClipPanel] draws it): the header has the back circle, the Mac's
 * name, the "send copies" switch and settings; below, a status label ("MY MAC · CONNECTED"), "SEND TO
 * MAC" with one tile holding what is on the clipboard now (a tap sends it), "FROM YOUR MAC" with the
 * clips the Mac sent as clipboard tiles (a tap pastes, as on the clipboard) and the tips last. Without
 * a paired Mac it shows a tonal "Pair a Mac" pill and one tip.
 */
object MacPageModel {
    enum class Section { PAIR, STATUS, SEND, FROM_MAC, TIPS }

    data class Page(
        val paired: Boolean,
        /** The paired Mac's name, when it gave one. */
        val name: String?,
        val connected: Boolean,
        /** The header switch: copies made on the phone go to the Mac by themselves. */
        val sendCopies: Boolean,
        /** What "Send to Mac" would send now (the clipboard's text, masked when sensitive), or null. */
        val clip: String?,
        /** Clips received from the Mac, newest first ([macClips]). */
        val macClips: List<ClipEntry>,
    )

    /** What a tap on the page does. */
    sealed interface Tap {
        /** The "SEND TO MAC" tile: send the clipboard now. */
        data object Send : Tap
        /** The "Pair a Mac" pill: open Frog, where pairing happens. */
        data object Pair : Tap
        /** A "FROM YOUR MAC" tile: paste it, as a clipboard tile does. */
        data class Paste(val entry: ClipEntry) : Tap
    }

    const val SEND_LABEL = "SEND TO MAC"
    const val FROM_MAC_LABEL = "FROM YOUR MAC"
    const val TIPS_LABEL = "TIPS"
    const val PAIR_LABEL = "Pair a Mac"
    /** The send tile without a clip, drawn disabled. */
    const val NO_CLIP_TEXT = "Copy something to send it to your Mac"
    /** The send tile for a clip the app marked sensitive (a password): never shown in clear. */
    const val MASKED = "••••••••"
    /** The send tile's text: two lines, then an ellipsis. */
    const val SEND_MAX_LINES = 2
    /** Characters of the clipboard read for the send tile's two lines. */
    const val PREVIEW_CHARS = 200

    fun sections(page: Page): List<Section> =
        if (!page.paired) {
            listOf(Section.PAIR, Section.TIPS)
        } else {
            buildList {
                add(Section.STATUS)
                add(Section.SEND)
                if (page.macClips.isNotEmpty()) add(Section.FROM_MAC)
                add(Section.TIPS)
            }
        }

    /** The small label over [section] ("RECENT" style), or null for the pair pill. */
    fun label(section: Section, page: Page): String? = when (section) {
        Section.PAIR -> null
        Section.STATUS -> status(page.name, page.connected)
        Section.SEND -> SEND_LABEL
        Section.FROM_MAC -> FROM_MAC_LABEL
        Section.TIPS -> TIPS_LABEL
    }

    /** "MY MAC · CONNECTED" or "· NOT CONNECTED", in the labels' capitals. */
    fun status(name: String?, connected: Boolean): String =
        "${displayName(name)} · ${if (connected) "connected" else "not connected"}".uppercase()

    /** The header's title: the paired Mac's name, or "Mac". */
    fun title(page: Page): String = if (page.paired) name(page.name) ?: "Mac" else "Mac"

    private fun displayName(name: String?): String = name(name) ?: "Your Mac"

    private fun name(name: String?): String? = name?.trim()?.takeIf { it.isNotEmpty() }

    /** The clips the Mac sent, newest first, at most the clipboard's [ClipPanelModel.MAX_CLIPS]. */
    fun macClips(entries: List<ClipEntry>, max: Int = ClipPanelModel.MAX_CLIPS): List<ClipEntry> =
        entries.filter { it.fromMac }.sortedByDescending { it.timeMillis }.take(max)

    /** Frog's own tips, with the clipboard tips' icons: the switch's state, then where Mac clips come from. */
    fun tips(page: Page): List<ClipPanelModel.Tip> =
        if (!page.paired) {
            listOf(ClipPanelModel.Tip(ClipPanelModel.TipIcon.PAIR, "Pair your Mac in the Frog app to share what you copy between your phone and your Mac."))
        } else {
            listOf(
                ClipPanelModel.Tip(
                    ClipPanelModel.TipIcon.TOGGLE,
                    if (page.sendCopies) {
                        "What you copy is sent to your Mac. The switch above turns this off."
                    } else {
                        "Turn on the switch above to send what you copy to your Mac."
                    },
                ),
                ClipPanelModel.Tip(ClipPanelModel.TipIcon.MAC, "Copy something on your Mac to see it here. Tap it to paste."),
            )
        }

    /** One piece of the page, top to bottom ([layout]); [ClipPanel] turns each into its own view. */
    sealed interface Block {
        /** A "RECENT"-style label whose baseline sits [topGapDp] under what is above it. */
        data class Label(val text: String, val topGapDp: Float) : Block
        /** The tonal "Pair a Mac" pill; a tap is [Tap.Pair]. */
        data object PairPill : Block
        /** Tiles in the clipboard's two-column staggered grid ([ClipPanelModel.place]). */
        data class Grid(val tiles: List<Tile>) : Block
    }

    /** A grid tile: the send tile, a clip from the Mac, or a tip card. */
    sealed interface Tile {
        /** "SEND TO MAC": [text] in at most [SEND_MAX_LINES] lines; drawn disabled when [tap] is null. */
        data class Send(val text: String, val tap: Tap?) : Tile
        /** A clip from the Mac, drawn as a clipboard tile; a tap pastes it ([clipTap]). */
        data class Clip(val entry: ClipEntry) : Tile {
            val tap: Tap get() = clipTap(entry)
        }
        data class TipCard(val tip: ClipPanelModel.Tip) : Tile
    }

    /**
     * The page, top to bottom: each section's label (the first baseline 29 px under the top, a later
     * one 65 px under what is above, as on the clipboard), then the pill or its grid. The status label
     * stands alone over the send tile's label.
     */
    fun layout(page: Page): List<Block> = buildList {
        for ((i, section) in sections(page).withIndex()) {
            val gap = if (i == 0) ClipPanelModel.LABEL_FIRST_BASELINE_DP else ClipPanelModel.LABEL_NEXT_BASELINE_DP
            label(section, page)?.let { add(Block.Label(it, gap)) }
            when (section) {
                Section.PAIR -> add(Block.PairPill)
                Section.STATUS -> Unit
                Section.SEND -> add(Block.Grid(listOf(Tile.Send(page.clip ?: NO_CLIP_TEXT, sendTap(page)))))
                Section.FROM_MAC -> add(Block.Grid(page.macClips.take(ClipPanelModel.MAX_CLIPS).map { Tile.Clip(it) }))
                Section.TIPS -> add(Block.Grid(tips(page).map { Tile.TipCard(it) }))
            }
        }
    }

    /** The send tile's tap: nothing while there is nothing to send (the tile is disabled then). */
    fun sendTap(page: Page): Tap? = if (page.clip != null) Tap.Send else null

    fun clipTap(entry: ClipEntry): Tap = Tap.Paste(entry)

    /**
     * The send tile's preview, read from the clipboard again only when the clip changed: keyed by its
     * description's timestamp, so a page refresh (a link or history change) never copies a large clip
     * across the binder on the main thread. A clipboard without a clip has no preview; a clip without a
     * timestamp (0) is read every time.
     */
    class PreviewCache {
        private var stamp = NONE
        private var preview: String? = null

        /** [stamp]: the clip description's timestamp, or null for an empty clipboard; [read] reads the clip. */
        fun get(stamp: Long?, read: () -> String?): String? {
            if (stamp == null) {
                this.stamp = NONE
                preview = null
                return null
            }
            if (stamp > 0L && stamp == this.stamp) return preview
            preview = read()
            this.stamp = if (stamp > 0L) stamp else NONE
            return preview
        }

        private companion object {
            const val NONE = Long.MIN_VALUE
        }
    }

    /** Runs [tap] on [listener]: the same calls the service makes for the clipboard and the Mac button. */
    fun dispatch(tap: Tap, listener: QuickPanel.Listener) = when (tap) {
        Tap.Send -> listener.onSendClipboardToMac()
        Tap.Pair -> listener.onOpenFrog()
        is Tap.Paste -> listener.onPickClip(tap.entry)
    }
}

/**
 * Inline quick-settings panel that takes the keys' place for fast in-keyboard adjustments:
 * - [Mode.LANGUAGE]: independently pick physical key layout (e.g. QWERTZ + ÄÖÜ) and active word
 *   suggestion languages (e.g. English, or English + Deutsch), plus Switch keyboard.
 * - [Mode.MAC]: Frog's Mac page behind the bar's Mac button ([MacPageModel]), drawn by a [ClipPanel] so
 *   its labels, tiles, grid and tips are the clipboard's own. The automatic-send switch and settings
 *   sit in the strip's header ([Strip]), where the clipboard has its switch and pencil.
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
        /** Mac page: a clip from the Mac was tapped; paste it, as a clipboard tile does. */
        fun onPickClip(entry: ClipEntry) {}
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

    /** The Mac page, made on its first open. */
    private var macPage: ClipPanel? = null

    /** The Mac page's taps, routed to this panel's [listener] ([MacPageModel.dispatch]). */
    private val macPageListener = object : ClipPanel.Listener {
        override fun onPickClip(entry: ClipEntry) = MacPageModel.dispatch(MacPageModel.clipTap(entry), listener)
        override fun onTogglePin(entry: ClipEntry) = Unit
        override fun onDeleteClip(entry: ClipEntry) = Unit
        override fun onCloseClipPanel() = listener.onCloseQuickPanel()
        override fun onMacTap(tap: MacPageModel.Tap) = MacPageModel.dispatch(tap, listener)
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
        macPage?.visibility = GONE
        scroll.visibility = VISIBLE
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
     * Frog's Mac page ([MacPageModel]), drawn by a [ClipPanel] in its Mac form so it reads as the
     * clipboard: same labels, tiles, two-column grid and tips. [resetScroll] on a fresh open.
     */
    fun showMac(page: MacPageModel.Page, resetScroll: Boolean = false) {
        mode = Mode.MAC
        scroll.visibility = GONE
        val panel = macPage ?: ClipPanel(context, theme, macPageListener).also {
            macPage = it
            addView(it, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        }
        panel.visibility = VISIBLE
        panel.showMac(page, resetScroll)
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
        setTextColor(if (selected) theme.onPanelTonal else theme.ink)
        val ph = theme.dp(11.5f).toInt()
        val pv = theme.dp(6f).toInt()
        setPadding(ph, pv, ph, pv)
        val shape = GradientDrawable().apply {
            cornerRadius = theme.dp(16f)
            setColor(if (selected) theme.panelTonal else theme.card)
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
}
