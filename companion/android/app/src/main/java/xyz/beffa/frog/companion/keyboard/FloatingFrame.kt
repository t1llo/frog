package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.RectF
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import androidx.core.graphics.ColorUtils
import kotlin.math.roundToInt

/**
 * The floating keyboard's card: the keyboard [content] (bar, keys and panels) above a band holding
 * Gboard's drag handle, clipped to a card rounded on all four corners and lifted on a soft shadow.
 * Dragging the band moves the card; [host] (the [KeyboardFrame] it is placed in) moves it and docks
 * the keyboard when the card is dropped against the bottom edge.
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
    }

    var host: Host? = null

    private val band = theme.dp(FloatingState.HANDLE_BAND_DP).roundToInt()
    private val handleW = theme.dp(FloatingState.HANDLE_WIDTH_DP)
    private val handleH = theme.dp(FloatingState.HANDLE_HEIGHT_DP)
    private val handlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = ColorUtils.setAlphaComponent(theme.ink, 0x73) }
    private val handleRect = RectF()
    private var dragging = false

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
        content.measure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY), contentHeightSpec)
        setMeasuredDimension(w, content.measuredHeight + band)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        val h = content.measuredHeight
        content.layout(0, 0, r - l, h)
        val cx = (r - l) / 2f
        val cy = h + band / 2f
        handleRect.set(cx - handleW / 2f, cy - handleH / 2f, cx + handleW / 2f, cy + handleH / 2f)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        invalidateOutline()
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(theme.background)
        canvas.drawRoundRect(handleRect, handleH / 2f, handleH / 2f, handlePaint)
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                // Only the handle band drags; touches on the keyboard belong to its own views.
                if (event.y < content.bottom) return false
                dragging = true
                parent?.requestDisallowInterceptTouchEvent(true)
                host?.onCardDragStart(event.rawX, event.rawY)
            }
            MotionEvent.ACTION_MOVE -> if (dragging) host?.onCardDrag(event.rawX, event.rawY)
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> if (dragging) {
                dragging = false
                host?.onCardDragEnd(cancelled = event.actionMasked == MotionEvent.ACTION_CANCEL)
            }
        }
        return dragging || event.actionMasked != MotionEvent.ACTION_DOWN
    }

    private class CardOutline(private val radius: Float) : ViewOutlineProvider() {
        override fun getOutline(view: View, outline: Outline) {
            outline.setRoundRect(0, 0, view.width, view.height, radius)
        }
    }
}
