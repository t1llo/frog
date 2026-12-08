package xyz.beffa.frog.companion.debug

import android.app.Activity
import android.os.Bundle
import android.text.InputType
import android.view.Gravity
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import xyz.beffa.frog.companion.keyboard.KeyboardDemo

/**
 * Debug-only host for keyboard captures: one focused field whose type comes from the `field` extra
 * (text, message, email, url, number, phone, password, search), so every keyboard is shown under
 * identical conditions.
 *
 *     adb shell am start -n com.tillo.frogcompanion/xyz.beffa.frog.companion.debug.KeyboardPlaygroundActivity --es field text
 *
 * Frog's Mac features without a Mac ([KeyboardDemo]): `mac_demo` pretends a paired Mac (`connected`,
 * `bluetooth`, `searching`, `offline`, `unpaired`; `off` ends it, and it runs out after an hour) and `mac_clip` hands the strip a
 * clip from it, once per start:
 *
 *     adb shell am start -n com.tillo.frogcompanion/xyz.beffa.frog.companion.debug.KeyboardPlaygroundActivity \
 *         --es field text --es mac_demo connected --es mac_clip 'Dinner at 8?'
 *
 * Clips without key events (`--es copy 'first|second'` copies each in turn once the keyboard is up):
 *
 *     adb shell am start -n com.tillo.frogcompanion/xyz.beffa.frog.companion.debug.KeyboardPlaygroundActivity \
 *         --es field text --es copy 'Meeting at 5pm|Call Anna back'
 *
 * A prefilled field (`--es text '...'`, cursor at the end), e.g. to record a long held delete.
 *
 * Password-manager chips without a password manager ([DemoAutofillService]):
 *
 *     adb shell settings put secure autofill_service com.tillo.frogcompanion/xyz.beffa.frog.companion.debug.DemoAutofillService
 *     adb shell am start -n com.tillo.frogcompanion/xyz.beffa.frog.companion.debug.KeyboardPlaygroundActivity --es field password
 */
class KeyboardPlaygroundActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val field = intent.getStringExtra("field") ?: "text"
        // Stored before the field takes focus, so the keyboard sees the demo when the field opens.
        KeyboardDemo.save(this, intent.getStringExtra("mac_demo"), intent.getStringExtra("mac_clip"), System.currentTimeMillis())
        val density = resources.displayMetrics.density
        val pad = (16 * density).toInt()
        val edit = EditText(this).apply {
            id = android.R.id.edit
            hint = "Type here"
            textSize = 18f
            inputType = when (field) {
                "message" -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or
                    InputType.TYPE_TEXT_VARIATION_SHORT_MESSAGE or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
                "email" -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS
                "url" -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
                "number" -> InputType.TYPE_CLASS_NUMBER
                "phone" -> InputType.TYPE_CLASS_PHONE
                "password" -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
                "search" -> InputType.TYPE_CLASS_TEXT
                else -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or
                    InputType.TYPE_TEXT_FLAG_AUTO_CORRECT
            }
            if (field == "search") imeOptions = EditorInfo.IME_ACTION_SEARCH
            if (field == "message") imeOptions = EditorInfo.IME_ACTION_SEND
            gravity = Gravity.TOP or Gravity.START
            // Autofill skips multi-line views, so the login field stays one line for the demo autofill chips.
            if (field == "password") {
                isSingleLine = true
                setAutofillHints(android.view.View.AUTOFILL_HINT_PASSWORD)
            } else {
                minLines = 3
            }
        }
        // `--es text '...'`: starts the field with this text and the cursor at its end (no key events).
        intent.getStringExtra("text")?.let { edit.setText(it); edit.setSelection(it.length) }
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            fitsSystemWindows = true
            setPadding(pad, pad, pad, pad)
            addView(TextView(this@KeyboardPlaygroundActivity).apply { text = "Field: $field"; textSize = 14f })
            addView(edit, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        setContentView(root)
        edit.requestFocus()
        edit.post { getSystemService(InputMethodManager::class.java).showSoftInput(edit, InputMethodManager.SHOW_IMPLICIT) }
        // `--es copy 'first|second|third'`: copies each clip in turn while the keyboard is up, the way a
        // person copies text, without the key events that would put a keyboard into hardware-keyboard mode.
        intent.getStringExtra("copy")?.split('|')?.filter { it.isNotEmpty() }?.forEachIndexed { i, clip ->
            edit.postDelayed({
                getSystemService(android.content.ClipboardManager::class.java)
                    .setPrimaryClip(android.content.ClipData.newPlainText("playground", clip))
            }, 1200L + 700L * i)
        }
    }
}
