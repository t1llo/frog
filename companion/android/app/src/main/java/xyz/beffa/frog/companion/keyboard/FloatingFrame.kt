package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import androidx.core.graphics.ColorUtils
import kotlin.math.abs

/**
 * The floating keyboard's card, as Gboard draws it ([FloatingGeometry]): the keyboard [content] (bar,
 * keys and panels) inset from the card's sides, above a band holding the hide chevron and the drag
 * handle, clipped to a card rounded on all four corners and lifted on a soft shadow. Tapping the
 * chevron hides the keyboard; dragging anywhere else in the band moves the card, which [host] (the
 * [KeyboardFrame] it is placed in) does, docking the keyboard when the card is dropped on the bottom.
 */
@SuppressLint("ViewConstructor")
class FloatingCard(
    context: Context,
    private val theme: KeyboardTheme,
    val content: View,
) : ViewGroup(context) {

    interface Host {
        fun onCardDragStart(rawX: Float, rawY: Float)
        fun onCardDrag(rawX: Float, rawY: Float)
        fun onCardDragEnd(cancelled: Boolean)

        /** The band's chevron was tapped: hide the keyboard. */
        fun onCardHide() = Unit
    }

    var host: Host? = null

    private val unit = theme.referenceUnit
    private val inset = FloatingGeometry.inset(unit)
    private val band = FloatingGeometry.band(unit)
    private val handleW = FloatingGeometry.HANDLE_WIDTH_REF * unit
    private val handleH = FloatingGeometry.HANDLE_HEIGHT_REF * unit
    private val handlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = ColorUtils.blendARGB(theme.background, theme.ink, FloatingGeometry.handleInk(theme.dark))
    }
    private val chevronPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.BUTT
        strokeJoin = Paint.Join.MITER
        strokeWidth = CHEVRON_STROKE
        color = theme.hintInk
    }
    private val chevron = Path().apply {
        // ⌄, 36 x 22 px of ink centred on the origin (reference px).
        moveTo(-15.75f, -8.5f)
        lineTo(0f, 7.25f)
        lineTo(15.75f, -8.5f)
    }
    private val handleRect = RectF()
    private var chevronX = 0f
    private var chevronY = 0f
    private var dragging = false
    private var chevronDown = false
    private var downX = 0f
    private var downY = 0f
    private val touchSlop = android.view.ViewConfiguration.get(context).scaledTouchSlop

    init {
        setWillNotDraw(false)
        addView(content)
        outlineProvider = CardOutline(theme.dp(FloatingState.CORNER_DP))
        clipToOutline = true
        elevation = theme.dp(FloatingState.ELEVATION_DP)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val contentHeightSpec = if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.UNSPECIFIED) {
            MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        } else {
            MeasureSpec.makeMeasureSpec((MeasureSpec.getSize(heightMeasureSpec) - band).coerceAtLeast(0), MeasureSpec.AT_MOST)
        }
        content.measure(MeasureSpec.makeMeasureSpec(FloatingGeometry.contentWidth(w, unit), MeasureSpec.EXACTLY), contentHeightSpec)
        setMeasuredDimension(w, content.measuredHeight + band)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        val w = r - l
        val h = b - t
        content.layout(inset, 0, inset + content.measuredWidth, content.measuredHeight)
        val cy = h - FloatingGeometry.HANDLE_ABOVE_BOTTOM_REF * unit
        handleRect.set(w / 2f - handleW / 2f, cy - handleH / 2f, w / 2f + handleW / 2f, cy + handleH / 2f)
        chevronX = FloatingGeometry.CHEVRON_X_REF * unit
        chevronY = h - FloatingGeometry.CHEVRON_ABOVE_BOTTOM_REF * unit
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        invalidateOutline()
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.background)
        canvas.drawRoundRect(handleRect, handleH / 2f, handleH / 2f, handlePaint)
        val saved = canvas.save()
        canvas.translate(chevronX, chevronY)
        canvas.scale(unit, unit)
        canvas.drawPath(chevron, chevronPaint)
        canvas.restoreToCount(saved)
    }

    /**
     * Touches in the card's side margins beside the keyboard belong to it, as the edge keys reach the
     * card's edge: such pointers are moved just inside before the normal dispatch.
     */
    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        if (inset <= 0 || !anyPointerInMargin(ev)) return super.dispatchTouchEvent(ev)
        val moved = movedIntoContent(ev)
        try {
            return super.dispatchTouchEvent(moved)
        } finally {
            moved.recycle()
        }
    }

    private fun inMargin(x: Float, y: Float) = y < content.bottom && (x < content.left || x >= content.right)

    private fun anyPointerInMargin(ev: MotionEvent): Boolean {
        for (i in 0 until ev.pointerCount) if (inMargin(ev.getX(i), ev.getY(i))) return true
        return false
    }

    private var pointerProps = emptyArray<MotionEvent.PointerProperties>()
    private var pointerCoords = emptyArray<MotionEvent.PointerCoords>()

    private fun movedIntoContent(ev: MotionEvent): MotionEvent {
        val n = ev.pointerCount
        if (pointerProps.size < n) {
            pointerProps = Array(n) { MotionEvent.PointerProperties() }
            pointerCoords = Array(n) { MotionEvent.PointerCoords() }
        }
        // Built in screen coordinates, then offset back to this view's, as the framework does.
        val ox = ev.rawX - ev.x
        val oy = ev.rawY - ev.y
        for (i in 0 until n) {
            ev.getPointerProperties(i, pointerProps[i])
            val c = pointerCoords[i]
            ev.getPointerCoords(i, c)
            if (inMargin(c.x, c.y)) c.x = c.x.coerceIn(content.left + 0.5f, content.right - 0.5f)
            c.x += ox
            c.y += oy
        }
        val out = MotionEvent.obtain(
            ev.downTime, ev.eventTime, ev.action, n, pointerProps, pointerCoords, ev.metaState, ev.buttonState,
            ev.xPrecision, ev.yPrecision, ev.deviceId, ev.edgeFlags, ev.source, ev.flags,
        )
        out.offsetLocation(-ox, -oy)
        return out
    }

    private fun onChevron(x: Float, y: Float): Boolean {
        val reach = CHEVRON_HIT_REF * unit
        return abs(x - chevronX) <= reach && abs(y - chevronY) <= reach
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                // Only the band takes touches; the keyboard's belong to its own views.
                if (event.y < content.bottom) return false
                parent?.requestDisallowInterceptTouchEvent(true)
                downX = event.rawX
                downY = event.rawY
                chevronDown = onChevron(event.x, event.y)
                if (!chevronDown) {
                    dragging = true
                    host?.onCardDragStart(event.rawX, event.rawY)
                }
            }
            MotionEvent.ACTION_MOVE -> {
                // A press on the chevron that moves turns into a drag, like anywhere else in the band.
                if (chevronDown && (abs(event.rawX - downX) > touchSlop || abs(event.rawY - downY) > touchSlop)) {
                    chevronDown = false
                    dragging = true
                    host?.onCardDragStart(downX, downY)
                }
                if (dragging) host?.onCardDrag(event.rawX, event.rawY)
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                val cancelled = event.actionMasked == MotionEvent.ACTION_CANCEL
                if (dragging) {
                    dragging = false
                    host?.onCardDragEnd(cancelled)
                } else if (chevronDown && !cancelled) {
                    if (theme.vibrateEnabled) performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                    host?.onCardHide()
                }
                chevronDown = false
            }
        }
        return true
    }

    private class CardOutline(private val radius: Float) : ViewOutlineProvider() {
        override fun getOutline(view: View, outline: Outline) {
            outline.setRoundRect(0, 0, view.width, view.height, radius)
        }
    }

    private companion object {
        /** The chevron's stroke (reference px): Gboard's arms are 8 px wide across at 45°. */
        const val CHEVRON_STROKE = 5.66f

        /** Half the chevron's touch target (reference px), 48 dp across. */
        const val CHEVRON_HIT_REF = 72f
    }
}
