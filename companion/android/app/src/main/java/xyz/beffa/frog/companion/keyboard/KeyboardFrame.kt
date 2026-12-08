package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.Shader
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Root of the input view, laid out like Gboard's window: the keyboard [panel] sits at the bottom and
 * a transparent headroom band above it lets key previews and long-press panels rise past the
 * keyboard's top edge. The band also carries Gboard's elevation shadow, drawn above the top edge
 * (over the app) rather than inside the keyboard. The service reports [keyboardTopInWindow] as the
 * content inset, so apps lay out down to the keyboard and taps in the band reach the app.
 *
 * With [floating] set, the window spans the screen instead and [panel] is a [FloatingCard] placed
 * where [FloatingState] says; the key overlay follows the card, so previews and long-press panels
 * behave exactly as when docked. The service then reports only the card as touchable.
 *
 * While the [searchView] (Gboard's "Search emoji" header and results) shows, the frame fills the
 * window too: the search sits on the keyboard's top edge and Gboard's scrim dims the app above it.
 * [Popup]s (the emoji panel's skin-tone popup) are laid over the whole frame and may reach up into
 * the headroom band.
 *
 * Resize mode's overlay ([resizeOverlay], a [ResizePanel]) lies over the keyboard itself: docked, from
 * the bar's top to the keyboard's bottom above its navigation band; floating, over the whole card.
 */
@SuppressLint("ViewConstructor")
class KeyboardFrame(
    context: Context,
    private val theme: KeyboardTheme,
    val panel: View,
    private val overlay: View,
    private val floating: FloatingState? = null,
) : FrameLayout(context), FloatingCard.Host {

    /** What the floating card reports back: a move to save, a drop that docks the keyboard, or its hide chevron. */
    interface FloatingListener {
        fun onFloatingMoved()
        fun onFloatingDock()
        fun onFloatingHide()
    }

    /**
     * Something a view inside the keyboard draws over the app above the keyboard's top edge, like
     * the features menu's "Drag here to replace" tip. Drawn in that view's own coordinates; [room]
     * is how far this window reaches above the view's top (px), so it can stay on screen.
     */
    interface Above {
        val aboveVisible: Boolean
        fun drawAbove(canvas: Canvas, room: Float)
    }

    /**
     * A view laid over the whole frame that can reach past the keyboard's top into the headroom band,
     * like the emoji panel's skin-tone popup. It draws in the frame's coordinates, measures to nothing
     * unless given an exact size, and takes touches where [touchBounds] says while it is open (the
     * service reports that area as touchable).
     */
    interface Popup {
        /** False while closed; else fills [out] with the area it takes touches in, in its own coordinates. */
        fun touchBounds(out: Rect): Boolean
    }

    /** A [searchView] that hears taps on the scrim above it. */
    interface Scrim {
        fun onScrimTap()
    }

    var floatingListener: FloatingListener? = null

    /** Drawn after everything else while its view is shown; see [Above]. */
    var above: Above? = null

    /** The navigation bar's height at the bottom of the window; a floating card stays above it. */
    var bottomInset = 0
        set(value) {
            if (field != value) {
                field = value
                if (floating != null) requestLayout()
            }
        }

    val isFloating: Boolean get() = floating != null

    /**
     * Emoji search's header and results card: laid out on the keyboard's top edge while it is visible,
     * when the frame takes the whole window (the service sizes it) and dims the app above with the scrim.
     */
    var searchView: View? = null
        set(value) {
            if (field === value) return
            field?.let { removeView(it) }
            field = value
            if (value != null) {
                // Under the key overlay, so previews of the top keys still draw over the search.
                addView(value, indexOfChild(overlay), LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            }
        }

    /** True while the emoji search shows: the frame fills the window and draws the scrim. */
    val searching: Boolean get() = searchView?.visibility == View.VISIBLE

    /**
     * Resize mode's overlay, laid over the keyboard (see the class doc) and above everything else; its
     * owner keeps it GONE while Resize is off. Moved here from wherever it was built.
     */
    var resizeOverlay: View? = null
        set(value) {
            if (field === value) return
            field?.let { removeView(it) }
            field = value
            if (value != null) {
                (value.parent as? ViewGroup)?.removeView(value)
                addView(value, LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
                // Floating, above the elevated card and the overlay lifted over it.
                if (floating != null) value.translationZ = overlay.translationZ + theme.dp(2f)
                (value as? ResizePanel)?.cardMover = if (floating != null) this else null
            }
        }

    private val popups = ArrayList<View>(1)
    private val scrimPaint = Paint().apply { color = SCRIM_COLOR }
    private var scrimDown = false

    private val headroom = (KeyboardGeometry.OVERLAY_HEADROOM_DP * theme.density).toInt()
    private val shadowHeight = theme.metrics.topShadow
    private val shadowPaint = Paint()
    private var shadowFor = Int.MIN_VALUE
    private val loc = IntArray(2)
    private val aboveLoc = IntArray(2)
    private val dockThreshold = theme.dp(FloatingState.DOCK_THRESHOLD_DP).roundToInt()
    private var dragRawX = 0f
    private var dragRawY = 0f
    private var dragLeft = 0f
    private var dragBottom = 0f

    init {
        clipChildren = false
        if (floating == null) {
            addView(
                panel,
                LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM).apply {
                    topMargin = headroom
                },
            )
        } else {
            addView(panel, LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            (panel as? FloatingCard)?.host = this
            // The card is elevated, which would draw it over a later sibling: lift the overlay
            // above it so previews and long-press panels stay on top. It has no outline, so no shadow.
            overlay.translationZ = theme.dp(FloatingState.ELEVATION_DP + 1f)
            // The overlay is not clipped to the card: round its long-press scrim to the card's corners.
            (overlay as? KeyOverlay)?.scrimRadius = theme.dp(FloatingState.CORNER_DP)
        }
        addView(overlay, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val f = floating
        if (f == null && !searching) {
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            measureResize()
            return
        }
        // Floating or searching: take the whole window, for the card or for the scrim over the app.
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val h = if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.UNSPECIFIED) {
            resources.displayMetrics.heightPixels
        } else {
            MeasureSpec.getSize(heightMeasureSpec)
        }
        val cardW = f?.cardWidth(w) ?: w
        panel.measure(
            MeasureSpec.makeMeasureSpec(cardW, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(h, MeasureSpec.AT_MOST),
        )
        overlay.measure(
            MeasureSpec.makeMeasureSpec(cardW, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(panel.measuredHeight + headroom, MeasureSpec.EXACTLY),
        )
        // The search fits the room above the keyboard (see [EmojiSearchLayout.fit]); a floating card's
        // room is known once it is placed, so onLayout measures it again if it has less.
        searchView?.takeIf { it.visibility != View.GONE }?.measure(
            MeasureSpec.makeMeasureSpec(cardW, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec((h - panel.measuredHeight).coerceAtLeast(0), MeasureSpec.AT_MOST),
        )
        for (p in popups) {
            if (p.visibility == View.GONE) continue
            p.measure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY))
        }
        measureResize()
        setMeasuredDimension(w, h)
    }

    /** The keyboard's height under Resize's overlay: docked, without its navigation band. */
    private fun resizeHeight(panelHeight: Int): Int =
        (panelHeight - if (floating == null) panel.paddingBottom else 0).coerceAtLeast(0)

    private fun measureResize() {
        val r = resizeOverlay?.takeIf { it.visibility != View.GONE } ?: return
        r.measure(
            MeasureSpec.makeMeasureSpec(panel.measuredWidth, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(resizeHeight(panel.measuredHeight), MeasureSpec.EXACTLY),
        )
    }

    private fun layoutResize() {
        val r = resizeOverlay?.takeIf { it.visibility != View.GONE } ?: return
        r.layout(panel.left, panel.top, panel.right, panel.top + resizeHeight(panel.height))
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val f = floating
        if (f == null && !searching) {
            super.onLayout(changed, left, top, right, bottom)
        } else {
            val w = right - left
            val h = bottom - top
            val cardW = panel.measuredWidth
            val cardH = panel.measuredHeight
            if (f != null) {
                f.place(w, usableBottom(), cardW, cardH, FloatingState.defaultLift(theme.density))
                panel.layout(f.placedLeft, f.placedTop, f.placedLeft + cardW, f.placedTop + cardH)
            } else {
                // Docked while searching: the keyboard stays at the bottom, where it is when typing.
                panel.layout(0, h - cardH, cardW, h)
            }
            overlay.layout(panel.left, panel.top - headroom, panel.right, panel.bottom)
            searchView?.takeIf { it.visibility != View.GONE }?.let { s -> layoutSearch(s, if (f != null) usableBottom() else h) }
            for (p in popups) if (p.visibility != View.GONE) p.layout(0, 0, w, h)
            // The tip above the card is drawn by this view at the card's position.
            if (above != null) invalidate()
        }
        // The long-press scrim dims the keyboard only, never the app behind the headroom band.
        (overlay as? KeyOverlay)?.scrimTop = (panel.top - overlay.top).toFloat()
        layoutResize()
    }

    /**
     * The search on the keyboard's top edge, never over the keyboard: it is measured again for the
     * room above it, and a floating card high on the screen with more room below has it there.
     */
    private fun layoutSearch(s: View, bottom: Int) {
        val above = panel.top
        val below = if (floating != null) bottom - panel.bottom else 0
        val under = s.measuredHeight > above && below > above
        val room = (if (under) below else above).coerceAtLeast(0)
        if (s.measuredHeight > room) {
            s.measure(
                MeasureSpec.makeMeasureSpec(panel.width, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(room, MeasureSpec.AT_MOST),
            )
        }
        val top = if (under) panel.bottom else (panel.top - s.measuredHeight).coerceAtLeast(0)
        s.layout(panel.left, top, panel.right, top + s.measuredHeight)
    }

    private fun usableBottom(): Int = (height - bottomInset).coerceAtLeast(0)

    /** Window y of the keyboard's top edge, or -1 when the keyboard is not on screen. */
    fun keyboardTopInWindow(): Int {
        if (!panel.isShown) return -1
        panel.getLocationInWindow(loc)
        return loc[1]
    }

    /**
     * Fills [out] with the floating card's bounds in window coordinates (left, top, right, bottom).
     * False when not floating or the card is not on screen.
     */
    fun cardBoundsInWindow(out: IntArray): Boolean {
        if (floating == null || !panel.isShown) return false
        panel.getLocationInWindow(loc)
        out[0] = loc[0]
        out[1] = loc[1]
        out[2] = loc[0] + panel.width
        out[3] = loc[1] + panel.height
        return true
    }

    /** Window y of this view's bottom edge. */
    fun bottomInWindow(): Int {
        getLocationInWindow(loc)
        return loc[1] + height
    }

    /**
     * Lays [view] over the whole frame, above the keys and their overlay; see [Popup]. Its owner keeps
     * it GONE while closed, so it measures and draws nothing then.
     */
    fun addPopup(view: View) {
        if (view.parent === this) return
        (view.parent as? ViewGroup)?.removeView(view)
        popups.add(view)
        addView(view, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        // Floating, the overlay is lifted over the elevated card; a popup goes above both.
        if (floating != null) view.translationZ = overlay.translationZ + theme.dp(1f)
    }

    /** Where an open [Popup] takes touches, in window coordinates; false when none is open. */
    fun popupBoundsInWindow(out: Rect): Boolean {
        for (v in popups) {
            val p = v as? Popup ?: continue
            if (!v.isShown || !p.touchBounds(out)) continue
            v.getLocationInWindow(aboveLoc)
            out.offset(aboveLoc[0], aboveLoc[1])
            return true
        }
        return false
    }

    override fun dispatchDraw(canvas: Canvas) {
        val search = searchView?.takeIf { it.visibility == View.VISIBLE }
        if (search != null) drawScrim(canvas, search)
        if (floating == null && panel.visibility == View.VISIBLE && shadowHeight > 0f) {
            drawTopShadow(canvas, (search?.top ?: panel.top).toFloat())
        }
        super.dispatchDraw(canvas)
        drawAboveLayer(canvas)
    }

    /** Gboard's scrim over the app while searching: 43% black (the app at 57% of its brightness). */
    private fun drawScrim(canvas: Canvas, search: View) {
        if (floating == null) {
            canvas.drawRect(0f, 0f, width.toFloat(), search.top.toFloat(), scrimPaint)
            return
        }
        val saved = canvas.save()
        canvas.clipOutRect(panel.left, panel.top, panel.right, panel.bottom)
        canvas.clipOutRect(search.left, search.top, search.right, search.bottom)
        canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), scrimPaint)
        canvas.restoreToCount(saved)
    }

    /** A tap on the scrim (outside the keyboard and the search) ends the search, like Back. */
    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        val search = searchView?.takeIf { it.visibility == View.VISIBLE } ?: return super.onTouchEvent(event)
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> scrimDown = !contains(panel, event) && !contains(search, event)
            MotionEvent.ACTION_UP -> {
                if (scrimDown && !contains(panel, event) && !contains(search, event)) (search as? Scrim)?.onScrimTap()
                scrimDown = false
            }
            MotionEvent.ACTION_CANCEL -> scrimDown = false
        }
        return true
    }

    private fun contains(v: View, e: MotionEvent): Boolean =
        e.x >= v.left && e.x < v.right && e.y >= v.top && e.y < v.bottom

    private fun drawAboveLayer(canvas: Canvas) {
        val a = above ?: return
        val v = a as? View ?: return
        if (!v.isShown || !a.aboveVisible) return
        v.getLocationInWindow(aboveLoc)
        getLocationInWindow(loc)
        val saved = canvas.save()
        val room = (aboveLoc[1] - loc[1]).toFloat()
        canvas.translate((aboveLoc[0] - loc[0]).toFloat(), room)
        a.drawAbove(canvas, room)
        canvas.restoreToCount(saved)
    }

    /**
     * Gboard's shadow: about 11 px (at 1080 px) above the edge, up to 4% black at the edge in both
     * themes (#E5E4EB over #EEEDF4 in light, a faint #1D1E23 in dark), fading out with an ease-in.
     */
    private fun drawTopShadow(canvas: Canvas, edge: Float) {
        val top = edge - shadowHeight
        if (shadowFor != edge.toInt()) {
            shadowFor = edge.toInt()
            val stops = FloatArray(SHADOW_STOPS) { it / (SHADOW_STOPS - 1f) }
            val colors = IntArray(SHADOW_STOPS) { i ->
                val a = SHADOW_EDGE_ALPHA * stops[i].toDouble().pow(1.5).toFloat()
                (a.toInt().coerceIn(0, 255)) shl 24
            }
            shadowPaint.shader = LinearGradient(0f, top, 0f, edge, colors, stops, Shader.TileMode.CLAMP)
        }
        canvas.drawRect(0f, top, width.toFloat(), edge, shadowPaint)
    }

    // region floating card drag

    override fun onCardDragStart(rawX: Float, rawY: Float) {
        val f = floating ?: return
        dragRawX = rawX
        dragRawY = rawY
        dragLeft = f.placedLeft.toFloat()
        dragBottom = (f.placedTop + panel.height).toFloat()
    }

    override fun onCardDrag(rawX: Float, rawY: Float) {
        val f = floating ?: return
        f.moveTo(dragLeft + rawX - dragRawX, dragBottom + rawY - dragRawY, width, usableBottom(), panel.width, panel.height)
        requestLayout()
    }

    override fun onCardDragEnd(cancelled: Boolean) {
        val f = floating ?: return
        if (!cancelled && f.shouldDock(usableBottom(), dockThreshold)) {
            floatingListener?.onFloatingDock()
        } else {
            floatingListener?.onFloatingMoved()
        }
    }

    override fun onCardHide() {
        floatingListener?.onFloatingHide()
    }

    // endregion

    private companion object {
        const val SHADOW_STOPS = 6
        const val SHADOW_EDGE_ALPHA = 10f
        /** Black at 110/255: Gboard's search scrim leaves the app at 0.567 of its brightness. */
        const val SCRIM_COLOR = 0x6E000000
    }
}
