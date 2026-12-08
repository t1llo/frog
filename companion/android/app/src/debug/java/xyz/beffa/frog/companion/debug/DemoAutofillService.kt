package xyz.beffa.frog.companion.debug

import android.app.PendingIntent
import android.app.assist.AssistStructure
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.drawable.Icon
import android.os.Build
import android.os.CancellationSignal
import android.service.autofill.AutofillService
import android.service.autofill.Dataset
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.InlinePresentation
import android.service.autofill.SaveCallback
import android.service.autofill.SaveRequest
import android.text.InputType
import android.view.autofill.AutofillId
import android.view.autofill.AutofillValue
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import androidx.autofill.inline.UiVersions
import androidx.autofill.inline.v1.InlineSuggestionUi

/**
 * Debug builds only: a pretend password manager for captures of the keyboard's autofill chips. It
 * offers one login, as an inline suggestion, for password fields of this app (the keyboard
 * playground) and nothing anywhere else. Turn it on with
 *
 *     adb shell settings put secure autofill_service com.tillo.frogcompanion/xyz.beffa.frog.companion.debug.DemoAutofillService
 *
 * and open the playground with `--es field password`. `adb shell settings delete secure autofill_service`
 * (or picking another service in Settings) turns it off again.
 */
class DemoAutofillService : AutofillService() {
    override fun onFillRequest(request: FillRequest, cancellationSignal: CancellationSignal, callback: FillCallback) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            callback.onSuccess(null)
            return
        }
        callback.onSuccess(runCatching { response(request) }.getOrNull())
    }

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) = callback.onSuccess()

    @RequiresApi(Build.VERSION_CODES.R)
    private fun response(request: FillRequest): FillResponse? {
        val structure = request.fillContexts.lastOrNull()?.structure ?: return null
        if (structure.activityComponent?.packageName != packageName) return null
        val target = passwordField(structure) ?: return null
        val spec = request.inlineSuggestionsRequest?.inlinePresentationSpecs?.firstOrNull() ?: return null
        if (!UiVersions.getVersions(spec.style).contains(UiVersions.INLINE_UI_VERSION_1)) return null

        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, KeyboardPlaygroundActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val content = InlineSuggestionUi.newContentBuilder(open)
            .setStartIcon(Icon.createWithBitmap(keyGlyph()))
            .setTitle(LOGIN)
            .setContentDescription("Sign in as $LOGIN")
            .build()
        val inline = InlinePresentation(content.slice, spec, false)
        val menu = RemoteViews(packageName, android.R.layout.simple_list_item_1).apply {
            setTextViewText(android.R.id.text1, LOGIN)
        }
        @Suppress("DEPRECATION")
        val dataset = Dataset.Builder()
            .setValue(target, AutofillValue.forText(PASSWORD), menu, inline)
            .build()
        return FillResponse.Builder().addDataset(dataset).build()
    }

    /** The first text password field in the window. */
    private fun passwordField(structure: AssistStructure): AutofillId? {
        for (i in 0 until structure.windowNodeCount) {
            find(structure.getWindowNodeAt(i).rootViewNode)?.let { return it }
        }
        return null
    }

    private fun find(node: AssistStructure.ViewNode): AutofillId? {
        val type = node.inputType
        val variation = type and InputType.TYPE_MASK_VARIATION
        if (type and InputType.TYPE_MASK_CLASS == InputType.TYPE_CLASS_TEXT &&
            (variation == InputType.TYPE_TEXT_VARIATION_PASSWORD || variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD)
        ) {
            node.autofillId?.let { return it }
        }
        for (i in 0 until node.childCount) find(node.getChildAt(i))?.let { return it }
        return null
    }

    /** A key in the keyboard's ink colour for this theme, drawn by Frog. */
    private fun keyGlyph(): Bitmap {
        val size = (24 * resources.displayMetrics.density).toInt().coerceAtLeast(24)
        val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val s = size / 24f
        canvas.scale(s, s)
        val night = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (night) 0xFFE2E2E9.toInt() else 0xFF1A1B20.toInt()
            style = Paint.Style.STROKE
            strokeWidth = 2f
            strokeCap = Paint.Cap.ROUND
        }
        canvas.drawCircle(7.2f, 12f, 4f, paint)
        canvas.drawLine(11.2f, 12f, 21f, 12f, paint)
        canvas.drawLine(17.2f, 12f, 17.2f, 15.4f, paint)
        canvas.drawLine(20.4f, 12f, 20.4f, 14.6f, paint)
        return bmp
    }

    private companion object {
        const val LOGIN = "demo@frog.example"
        const val PASSWORD = "frog-demo-password"
    }
}
