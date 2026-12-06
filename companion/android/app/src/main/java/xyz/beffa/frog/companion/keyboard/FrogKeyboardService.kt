package xyz.beffa.frog.companion.keyboard

import android.content.ClipDescription
import android.content.Intent
import android.content.res.Configuration
import android.inputmethodservice.InputMethodService
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.text.InputType
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputContentInfo
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.Toast
import androidx.core.view.WindowInsetsControllerCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import xyz.beffa.frog.companion.CompanionApp
import xyz.beffa.frog.companion.data.Direction
import xyz.beffa.frog.companion.data.HistoryItem
import xyz.beffa.frog.companion.protocol.ClipKind
import xyz.beffa.frog.companion.service.CompanionStatus
import xyz.beffa.frog.companion.service.Link
import xyz.beffa.frog.companion.ui.MainActivity
import java.util.Locale

/**
 * Frog Keyboard: a full Gboard-style keyboard that is also Frog's clipboard bridge. While it is the
 * keyboard in use, every copy on the phone goes to your Mac ([ClipSync]), clips from your Mac wait in
 * the strip to paste with one tap, and the clipboard panel lists recent & pinned clips from both sides.
 */
class FrogKeyboardService :
    InputMethodService(),
    KeyboardView.Listener,
    Strip.Listener,
    EmojiPanel.Listener,
    ClipPanel.Listener,
    QuickPanel.Listener {

    private lateinit var theme: KeyboardTheme
    private lateinit var prefs: KeyboardPrefs
    private lateinit var learned: LearnedWords
    private lateinit var localClips: LocalClipStore
    private lateinit var sync: ClipSync
    private var predictor: WordPredictor? = null
    private var speller: Speller? = null
    private var spellerLocale: Locale? = null
    private var keyLayout: KeyLayout = KeyLayout.QWERTY
    private var suggestionLanguages: List<SuggestionLanguage> = listOf(SuggestionLanguage.EN)
    private val primaryLanguage: SuggestionLanguage get() = suggestionLanguages.firstOrNull() ?: SuggestionLanguage.EN
    private val showLanguageKey get() = suggestionLanguages.size > 1
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private var appliedAppearanceKey = ""

    private var keys: KeyboardView? = null
    private var strip: Strip? = null
    private var clipPanel: ClipPanel? = null
    private var quickPanel: QuickPanel? = null
    private var emoji: EmojiPanel? = null
    private var autofill: AutofillRow? = null

    // Editor state ---------------------------------------------------------------------------------
    private var field = FieldKind.TEXT
    private var suggestionsOff = false
    private var multiLine = false
    private var enterAction = EditorInfo.IME_ACTION_NONE
    private val composing = StringBuilder()
    private var lastCommittedWord: String? = null
    private var selStart = 0
    private var selEnd = 0
    private var lastSpaceAt = 0L
    /** A space the keyboard added after a picked word; punctuation typed next takes its place. */
    private var autoSpace = false
    private var correction: Correction? = null
    private val checks = object : LinkedHashMap<String, TextRules.Check>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, TextRules.Check>?) = size > 300
    }
    private var learnedDirty = 0

    private data class Correction(val typed: String, val corrected: String, val separator: String)

    // Clip state -----------------------------------------------------------------------------------
    private var status = CompanionStatus(false, null, Link.OFFLINE)
    private var history: List<HistoryItem> = emptyList()
    /** The newest clip from either side, offered in the strip for a short while. */
    private var recent: Recent? = null
    private data class Recent(val text: String, val caption: String, val at: Long)

    override fun onCreate() {
        super.onCreate()
        prefs = KeyboardPrefs(this)
        theme = buildTheme()
        learned = LearnedWords.decode(prefs.learnedWords)
        localClips = LocalClipStore(this)
        sync = ClipSync(this) { copy -> onLocalCopy(copy) }
        sync.start()

        scope.launch {
            predictor = withContext(Dispatchers.IO) { WordPredictor.loadFromAssets(this@FrogKeyboardService) }
            refreshStrip()
        }

        val controller = CompanionApp.controller(this)
        // Keep the link to the Mac up while the keyboard is in use.
        controller.start()
        scope.launch {
            combine(controller.status, controller.history.items) { s, h -> s to h }.collect { (s, h) ->
                val age = h.firstOrNull()?.let { System.currentTimeMillis() - it.timeMillis } ?: Long.MAX_VALUE
                val newestReceived = h.firstOrNull()?.takeIf {
                    it.direction == Direction.RECEIVED && it.id != history.firstOrNull()?.id && age in 0 until CHIP_MS
                }
                status = s
                history = h
                if (newestReceived != null && newestReceived.kind == ClipKind.TEXT && !newestReceived.text.isNullOrEmpty()) {
                    recent = Recent(newestReceived.text, "Mac", SystemClock.elapsedRealtime() - age)
                }
                refreshStrip()
                if (strip?.activePanel == Strip.ActivePanel.CLIPBOARD) refreshClipPanel()
            }
        }
    }

    override fun onDestroy() {
        sync.stop()
        speller?.close()
        saveLearned(force = true)
        scope.cancel()
        super.onDestroy()
    }

    private fun buildTheme(): KeyboardTheme =
        KeyboardTheme(this, prefs.themeStyle, prefs.heightPreset, prefs.bottomLift)

    private fun appearanceKey(config: Configuration = resources.configuration): String {
        val night = config.uiMode and Configuration.UI_MODE_NIGHT_MASK
        return "$night|${prefs.themeStyle.id}|${prefs.heightPreset.id}|${prefs.bottomLift.id}"
    }

    override fun onCreateInputView(): View {
        theme = buildTheme()
        appliedAppearanceKey = appearanceKey()
        val keyboard = KeyboardView(this, theme, this)
        val stripView = Strip(this, theme, this)
        val clips = ClipPanel(this, theme, this).apply { visibility = View.GONE }
        val quick = QuickPanel(this, theme, this).apply { visibility = View.GONE }
        val emojiPanel = EmojiPanel(this, theme, this).apply { visibility = View.GONE }
        val autofillRow = AutofillRow(this, theme)
        val overlay = KeyOverlay(this, theme)
        keyboard.overlay = overlay
        keys = keyboard
        strip = stripView
        clipPanel = clips
        quickPanel = quick
        emoji = emojiPanel
        autofill = autofillRow

        val body = FrameLayout(this).apply {
            addView(keyboard, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(clips, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(quick, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(emojiPanel, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        // Password-manager chips sit over the center of the strip between the left grid and right clipboard pill.
        val stripBox = FrameLayout(this).apply {
            addView(stripView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(
                autofillRow,
                FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, theme.stripHeight.toInt()).apply {
                    marginStart = theme.dp(50f).toInt()
                    marginEnd = theme.dp(50f).toInt()
                },
            )
        }
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(stripBox, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(body, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        return FrameLayout(this).apply {
            setBackgroundColor(theme.background)
            addView(column, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(overlay, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            // Sit cleanly above gesture bar / OEM IME dismiss buttons, with our color behind them.
            fun applyBottomInset(insets: android.view.WindowInsets) {
                val systemNav = if (Build.VERSION.SDK_INT >= 30) {
                    maxOf(
                        insets.getInsets(android.view.WindowInsets.Type.navigationBars()).bottom,
                        insets.getInsets(android.view.WindowInsets.Type.mandatorySystemGestures()).bottom,
                        insets.getInsets(android.view.WindowInsets.Type.tappableElement()).bottom,
                    )
                } else {
                    @Suppress("DEPRECATION") insets.systemWindowInsetBottom
                }
                // OEM ROMs (e.g. OxygenOS/ColorOS Android 17) place the IME collapse chevron & keyboard
                // switcher in a ~44-48dp bottom strip even when navigationBars inset only reports 16dp.
                val imeNavMin = if (systemNav > 0) theme.dp(48f).toInt() else 0
                val bottom = maxOf(systemNav, imeNavMin) + theme.extraBottomPx
                if (paddingBottom != bottom) setPadding(0, 0, 0, bottom)
            }
            setOnApplyWindowInsetsListener { _, insets ->
                applyBottomInset(insets)
                insets
            }
            addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
                override fun onViewAttachedToWindow(v: View) {
                    v.rootWindowInsets?.let(::applyBottomInset)
                    v.requestApplyInsets()
                    applySystemBarsAppearance()
                }
                override fun onViewDetachedFromWindow(v: View) = Unit
            })
            post { applySystemBarsAppearance() }
        }
    }

    override fun onWindowShown() {
        super.onWindowShown()
        applySystemBarsAppearance()
    }

    private fun applySystemBarsAppearance() {
        val w = window?.window ?: return
        @Suppress("DEPRECATION")
        w.navigationBarColor = theme.background
        if (Build.VERSION.SDK_INT >= 29) {
            w.isNavigationBarContrastEnforced = false
        }
        WindowInsetsControllerCompat(w, w.decorView).isAppearanceLightNavigationBars = !theme.dark
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (keys != null && appearanceKey(newConfig) != appliedAppearanceKey) {
            rebuildInputView(reopenPanel = strip?.activePanel ?: Strip.ActivePanel.NONE)
        }
    }

    private fun rebuildInputView(reopenPanel: Strip.ActivePanel = Strip.ActivePanel.NONE) {
        val prevLayoutName = keys?.layout?.name ?: "letters"
        val prevEnter = keys?.enterLook ?: EnterLook.NEWLINE
        val prevShift = keys?.shift ?: ShiftState.OFF
        setInputView(onCreateInputView())
        applyKeyboardConfig(layoutName = prevLayoutName, enterLook = prevEnter, shift = prevShift)
        applySystemBarsAppearance()
        if (reopenPanel != Strip.ActivePanel.NONE) {
            keys?.post {
                when (reopenPanel) {
                    Strip.ActivePanel.CLIPBOARD -> openClipPanel()
                    Strip.ActivePanel.LANGUAGE -> openQuickPanel(QuickPanel.Mode.LANGUAGE)
                    Strip.ActivePanel.APPEARANCE -> openQuickPanel(QuickPanel.Mode.APPEARANCE)
                    Strip.ActivePanel.EMOJI -> openEmoji()
                    Strip.ActivePanel.NONE -> Unit
                }
            }
        }
        refreshStrip()
    }

    override fun onEvaluateFullscreenMode() = false

    // region editor lifecycle

    override fun onStartInputView(info: EditorInfo, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        if (appearanceKey() != appliedAppearanceKey) {
            setInputView(onCreateInputView())
        }
        val cls = info.inputType and InputType.TYPE_MASK_CLASS
        val variation = info.inputType and InputType.TYPE_MASK_VARIATION
        val flags = info.inputType and InputType.TYPE_MASK_FLAGS
        field = when {
            cls == InputType.TYPE_CLASS_NUMBER -> if (variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD) FieldKind.PASSWORD else FieldKind.NUMBER
            cls == InputType.TYPE_CLASS_PHONE -> FieldKind.PHONE
            cls == InputType.TYPE_CLASS_DATETIME -> FieldKind.NUMBER
            variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
                variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
                variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD -> FieldKind.PASSWORD
            variation == InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS ||
                variation == InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS -> FieldKind.EMAIL
            variation == InputType.TYPE_TEXT_VARIATION_URI -> FieldKind.URL
            else -> FieldKind.TEXT
        }
        suggestionsOff = field != FieldKind.TEXT ||
            flags and InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS != 0 ||
            variation == InputType.TYPE_TEXT_VARIATION_FILTER ||
            cls == 0
        multiLine = flags and InputType.TYPE_TEXT_FLAG_MULTI_LINE != 0
        enterAction = if (info.imeOptions and EditorInfo.IME_FLAG_NO_ENTER_ACTION != 0) {
            EditorInfo.IME_ACTION_NONE
        } else {
            info.imeOptions and EditorInfo.IME_MASK_ACTION
        }
        selStart = info.initialSelStart
        selEnd = info.initialSelEnd
        composing.clear()
        lastCommittedWord = null
        correction = null
        autoSpace = false

        keyLayout = prefs.keyLayout
        suggestionLanguages = prefs.suggestionLanguages
        syncSpeller(primaryLanguage.locale)

        val enterLook = when {
            multiLine && enterAction in listOf(EditorInfo.IME_ACTION_NONE, EditorInfo.IME_ACTION_UNSPECIFIED) -> EnterLook.NEWLINE
            enterAction == EditorInfo.IME_ACTION_SEARCH -> EnterLook.SEARCH
            enterAction == EditorInfo.IME_ACTION_SEND -> EnterLook.SEND
            enterAction == EditorInfo.IME_ACTION_NEXT -> EnterLook.NEXT
            enterAction == EditorInfo.IME_ACTION_GO -> EnterLook.GO
            enterAction == EditorInfo.IME_ACTION_DONE -> EnterLook.DONE
            else -> EnterLook.NEWLINE
        }
        applyKeyboardConfig(layoutName = "letters", enterLook = enterLook, shift = ShiftState.OFF)
        closePanel()
        updateAutoShift()
        applySystemBarsAppearance()
        refreshStrip()
    }

    private fun applyKeyboardConfig(layoutName: String, enterLook: EnterLook, shift: ShiftState) {
        keys?.apply {
            this.locale = primaryLanguage.locale
            layout = when (field) {
                FieldKind.NUMBER -> Layouts.numbers(phone = false)
                FieldKind.PHONE -> Layouts.numbers(phone = true)
                else -> when (layoutName) {
                    "symbols" -> Layouts.symbols(field, showLanguageKey)
                    "more" -> Layouts.moreSymbols(field, showLanguageKey)
                    else -> Layouts.letters(field, prefs.numberRow, keyLayout, suggestionLanguages, showLanguageKey)
                }
            }
            this.enterLook = enterLook
            spaceLabel = SuggestionLanguage.spaceLabel(suggestionLanguages)
            this.shift = shift
        }
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        keys?.cancelAll()
        showAutofill(emptyList())
        composing.clear()
        lastCommittedWord = null
        saveLearned(force = true)
        super.onFinishInputView(finishingInput)
    }

    override fun onUpdateSelection(oldSelStart: Int, oldSelEnd: Int, newSelStart: Int, newSelEnd: Int, candidatesStart: Int, candidatesEnd: Int) {
        super.onUpdateSelection(oldSelStart, oldSelEnd, newSelStart, newSelEnd, candidatesStart, candidatesEnd)
        selStart = newSelStart
        selEnd = newSelEnd
        val movedAway = composing.isNotEmpty() && (newSelStart != newSelEnd || candidatesEnd != newSelEnd || candidatesStart < 0)
        if (movedAway) {
            // The user tapped elsewhere in the text: keep the word as typed.
            currentInputConnection?.finishComposingText()
            composing.clear()
            lastCommittedWord = null
            correction = null
            autoSpace = false
            refreshStrip()
        }
        if (composing.isEmpty()) updateAutoShift()
    }

    // endregion

    // region keys

    override fun onKeyFeedback() {
        if (prefs.vibrate) keys?.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
        if (prefs.sound) getSystemService(AudioManager::class.java)?.playSoundEffect(AudioManager.FX_KEYPRESS_STANDARD, -1f)
    }

    override fun onText(text: String) {
        val ic = currentInputConnection ?: return
        strip?.toolbarForced = false
        correction = null
        val isWord = text.length == 1 && TextRules.isWordChar(text[0]) && field != FieldKind.NUMBER && field != FieldKind.PHONE
        if (isWord && !suggestionsOff && field != FieldKind.PASSWORD) {
            if (composing.isEmpty()) {
                autoSpace = false
            }
            lastCommittedWord = null
            composing.append(text)
            ic.setComposingText(composing, 1)
            askSpeller()
        } else {
            ic.beginBatchEdit()
            if (autoSpace && TextRules.attachesToWord(text) && ic.getTextBeforeCursor(1, 0)?.toString() == " ") {
                ic.deleteSurroundingText(1, 0)
                ic.commitText("$text ", 1)
                autoSpace = true
            } else {
                if (composing.isNotEmpty()) finishWord(autocorrect = TextRules.attachesToWord(text), separator = "")
                ic.commitText(text, 1)
                autoSpace = false
            }
            ic.endBatchEdit()
            lastCommittedWord = null
        }
        if (keys?.shift == ShiftState.ON) keys?.shift = ShiftState.OFF
        // ". " and friends start a sentence.
        if (!isWord) updateAutoShift()
        refreshStrip()
    }

    override fun onSpace() {
        val ic = currentInputConnection ?: return
        correction = null
        val now = SystemClock.elapsedRealtime()
        ic.beginBatchEdit()
        if (composing.isNotEmpty()) {
            finishWord(autocorrect = true, separator = " ")
        } else {
            val before = ic.getTextBeforeCursor(24, 0) ?: ""
            if (prefs.doubleSpacePeriod && !suggestionsOff && now - lastSpaceAt < DOUBLE_SPACE_MS && TextRules.doubleSpaceMakesPeriod(before)) {
                ic.deleteSurroundingText(1, 0)
                ic.commitText(". ", 1)
                lastCommittedWord = null
            } else {
                val w = TextRules.wordBefore(before)
                lastCommittedWord = w.ifEmpty { null }
                ic.commitText(" ", 1)
            }
        }
        ic.endBatchEdit()
        autoSpace = false
        lastSpaceAt = now
        if (keys?.shift == ShiftState.ON) keys?.shift = ShiftState.OFF
        updateAutoShift()
        refreshStrip()
    }

    /** Ends the word being typed: applies a confident correction, commits it and [separator]. */
    private fun finishWord(autocorrect: Boolean, separator: String) {
        val ic = currentInputConnection ?: return
        val typed = composing.toString()
        composing.clear()
        if (typed.isEmpty()) {
            if (separator.isNotEmpty()) ic.commitText(separator, 1)
            return
        }
        val fix = if (autocorrect && prefs.autocorrect && !suggestionsOff) {
            computeAutoCorrection(typed)
        } else {
            null
        }
        val final = fix ?: typed
        ic.commitText(final + separator, 1)
        lastCommittedWord = if (separator == " ") final else null
        if (fix != null) {
            correction = Correction(typed, fix, separator)
        } else {
            learn(typed)
        }
    }

    override fun onDelete(repeat: Int) {
        val ic = currentInputConnection ?: return
        autoSpace = false
        lastCommittedWord = null
        // Delete right after an autocorrection brings back what you typed, and remembers it.
        val undo = correction
        correction = null
        if (repeat == 0 && undo != null) {
            val expected = undo.corrected + undo.separator
            val before = ic.getTextBeforeCursor(expected.length, 0)?.toString()
            if (before == expected) {
                ic.beginBatchEdit()
                ic.deleteSurroundingText(expected.length, 0)
                composing.clear().append(undo.typed)
                ic.setComposingText(composing, 1)
                ic.endBatchEdit()
                repeat(2) { learn(undo.typed) }
                refreshStrip()
                return
            }
        }
        if (composing.isNotEmpty()) {
            if (repeat > WORD_DELETE_AFTER) {
                composing.clear()
            } else {
                val end = composing.length
                val cut = Character.offsetByCodePoints(composing, end, -1)
                composing.delete(cut, end)
            }
            ic.setComposingText(composing, 1)
            if (composing.isEmpty()) updateAutoShift() else askSpeller()
            refreshStrip()
            return
        }
        if (selEnd > selStart) {
            ic.commitText("", 1)
        } else if (repeat > WORD_DELETE_AFTER) {
            val before = ic.getTextBeforeCursor(64, 0)?.toString().orEmpty()
            val trimmed = before.trimEnd()
            val word = TextRules.wordBefore(trimmed).ifEmpty { trimmed.takeLast(1) }
            val count = (before.length - trimmed.length) + word.length
            if (count > 0) ic.deleteSurroundingText(count, 0) else ic.sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DEL))
        } else {
            sendDownUpKeyEvents(KeyEvent.KEYCODE_DEL)
        }
        updateAutoShift()
        refreshStrip()
    }

    override fun onDeleteWord() {
        val ic = currentInputConnection ?: return
        autoSpace = false
        lastCommittedWord = null
        correction = null
        if (composing.isNotEmpty()) {
            composing.clear()
            ic.setComposingText("", 1)
            updateAutoShift()
            refreshStrip()
            return
        }
        val before = ic.getTextBeforeCursor(64, 0)?.toString().orEmpty()
        val trimmed = before.trimEnd()
        val word = TextRules.wordBefore(trimmed).ifEmpty { trimmed.takeLast(1) }
        val count = (before.length - trimmed.length) + word.length
        if (count > 0) ic.deleteSurroundingText(count, 0)
        updateAutoShift()
        refreshStrip()
    }

    override fun onDeleteRelease() {
        // Backspacing into the end of a word picks it up again, so suggestions and corrections apply to it.
        if (suggestionsOff || composing.isNotEmpty() || selStart != selEnd || selStart <= 0) return
        val ic = currentInputConnection ?: return
        val after = ic.getTextAfterCursor(1, 0)
        if (!after.isNullOrEmpty() && TextRules.isWordChar(after[0])) return
        val word = TextRules.wordBefore(ic.getTextBeforeCursor(48, 0) ?: return)
        if (word.isEmpty() || word.length > 40) return
        if (ic.setComposingRegion(selStart - word.length, selStart)) {
            composing.append(word)
            askSpeller()
            refreshStrip()
        }
    }

    override fun onEnter() {
        val ic = currentInputConnection ?: return
        correction = null
        autoSpace = false
        lastCommittedWord = null
        if (composing.isNotEmpty()) finishWord(autocorrect = true, separator = "")
        val newline = keys?.enterLook == EnterLook.NEWLINE
        if (newline || enterAction == EditorInfo.IME_ACTION_NONE || enterAction == EditorInfo.IME_ACTION_UNSPECIFIED) {
            sendKeyChar('\n')
        } else {
            ic.performEditorAction(enterAction)
        }
        updateAutoShift()
        refreshStrip()
    }

    override fun onShiftTap() {
        keys?.let { it.shift = if (it.shift == ShiftState.OFF) ShiftState.ON else ShiftState.OFF }
    }

    override fun onShiftDoubleTap() {
        keys?.shift = ShiftState.LOCKED
    }

    override fun onSwitch(type: KeyType) {
        val k = keys ?: return
        if (type == KeyType.EMOJI) {
            openEmoji()
            return
        }
        if (type == KeyType.LANGUAGE) {
            cyclePrimaryLanguage()
            return
        }
        k.layout = when (type) {
            KeyType.TO_SYMBOLS -> Layouts.symbols(field, showLanguageKey)
            KeyType.TO_MORE_SYMBOLS -> Layouts.moreSymbols(field, showLanguageKey)
            else -> Layouts.letters(field, prefs.numberRow, keyLayout, suggestionLanguages, showLanguageKey)
        }
        if (type == KeyType.TO_LETTERS) updateAutoShift()
    }

    private fun cyclePrimaryLanguage() {
        if (suggestionLanguages.size <= 1) {
            openQuickPanel(QuickPanel.Mode.LANGUAGE)
            return
        }
        if (composing.isNotEmpty()) {
            currentInputConnection?.finishComposingText()
            composing.clear()
        }
        val rotated = suggestionLanguages.drop(1) + suggestionLanguages.first()
        suggestionLanguages = rotated
        prefs.suggestionLanguages = rotated
        syncSpeller(primaryLanguage.locale)
        keys?.apply {
            locale = primaryLanguage.locale
            spaceLabel = SuggestionLanguage.spaceLabel(suggestionLanguages)
            if (layout.name == "letters") {
                layout = Layouts.letters(field, prefs.numberRow, keyLayout, suggestionLanguages, showLanguageKey)
            }
        }
        refreshStrip()
    }

    private fun syncSpeller(locale: Locale) {
        if (suggestionsOff) return
        if (speller != null && spellerLocale == locale) return
        speller?.close()
        speller = Speller(this, locale) { onCheck(it) }
        spellerLocale = locale
        checks.clear()
    }

    override fun onCursor(delta: Int) {
        val ic = currentInputConnection ?: return
        if (composing.isNotEmpty()) {
            ic.finishComposingText()
            composing.clear()
            refreshStrip()
        }
        lastCommittedWord = null
        correction = null
        autoSpace = false
        val code = if (delta < 0) KeyEvent.KEYCODE_DPAD_LEFT else KeyEvent.KEYCODE_DPAD_RIGHT
        repeat(kotlin.math.abs(delta)) { sendDownUpKeyEvents(code) }
    }

    override fun onSpaceLongPress() = openQuickPanel(QuickPanel.Mode.LANGUAGE)

    private fun updateAutoShift() {
        val k = keys ?: return
        if (k.shift == ShiftState.LOCKED || k.layout.name != "letters") return
        val ic = currentInputConnection ?: return
        val caps = prefs.autoCapitalize && field == FieldKind.TEXT && composing.isEmpty() &&
            selStart == selEnd && ic.getCursorCapsMode(currentInputEditorInfo?.inputType ?: 0) != 0
        k.shift = if (caps) ShiftState.ON else ShiftState.OFF
    }

    // endregion

    // region suggestions

    private fun askSpeller() {
        val word = composing.toString()
        if (word.length >= 2 && !checks.containsKey(word)) speller?.check(word)
    }

    private fun onCheck(check: TextRules.Check) {
        checks[check.word] = check
        if (composing.toString() == check.word) refreshStrip()
    }

    private fun computeAutoCorrection(typed: String): String? {
        val pred = predictor
        val check = checks[typed]
        val locale = primaryLanguage.locale
        if (pred != null) {
            return pred.suggest(
                typed = typed,
                languages = suggestionLanguages.map { it.id },
                locale = locale,
                learnedCount = learned.count(typed),
                learnedCompletions = learned.completions(typed),
                spellerCheck = check,
            ).autoCorrection
        }
        return TextRules.autocorrection(typed, check, learned.count(typed), locale)
    }

    override fun onPick(index: Int, word: String) {
        val ic = currentInputConnection ?: return
        val wasComposing = composing.isNotEmpty()
        val typed = composing.toString()
        composing.clear()
        ic.beginBatchEdit()
        ic.commitText("$word ", 1)
        ic.endBatchEdit()
        if (wasComposing && index == 0) {
            // Picking what you typed means "this is a word": autocorrect leaves it alone from now on.
            repeat(2) { learn(typed) }
        } else {
            learn(word)
        }
        lastCommittedWord = word
        correction = null
        autoSpace = true
        lastSpaceAt = 0
        if (keys?.shift == ShiftState.ON) keys?.shift = ShiftState.OFF
        updateAutoShift()
        refreshStrip()
    }

    private fun learn(word: String) {
        if (suggestionsOff) return
        learned.learn(word)
        saveLearned()
    }

    private fun saveLearned(force: Boolean = false) {
        if (!::learned.isInitialized) return
        learnedDirty++
        if (force || learnedDirty >= 20) {
            prefs.learnedWords = learned.encode()
            learnedDirty = 0
        }
    }

    // endregion

    // region strip, clipboard, and inline quick panels

    private fun refreshStrip() {
        val s = strip ?: return
        val r = recent?.takeIf { SystemClock.elapsedRealtime() - it.at < CHIP_MS && field != FieldKind.PASSWORD }
        s.chip = r?.let { Strip.Chip(it.text, it.caption) }

        val typed = composing.toString()
        val langIds = suggestionLanguages.map { it.id }
        val locale = primaryLanguage.locale

        if (typed.isNotEmpty() && !suggestionsOff) {
            val check = checks[typed]
            val pred = predictor
            if (pred != null) {
                val res = pred.suggest(
                    typed = typed,
                    languages = langIds,
                    locale = locale,
                    learnedCount = learned.count(typed),
                    learnedCompletions = learned.completions(typed),
                    spellerCheck = check,
                )
                val auto = if (prefs.autocorrect) res.autoCorrection else null
                val middle = auto ?: res.suggestions.getOrElse(0) { "" }
                val right = res.suggestions.firstOrNull { it != middle }.orEmpty()
                s.suggestions = listOf(typed, middle, right)
                s.autoIndex = if (auto != null && middle == auto) 1 else -1
            } else {
                val list = TextRules.stripSuggestions(typed, check, learned.completions(typed), locale)
                s.suggestions = list
                val auto = if (prefs.autocorrect) TextRules.autocorrection(typed, check, learned.count(typed), locale) else null
                s.autoIndex = if (auto != null) list.indexOf(auto).takeIf { it > 0 } ?: -1 else -1
            }
        } else if (typed.isEmpty() && r == null && !suggestionsOff && !lastCommittedWord.isNullOrEmpty()) {
            val next = predictor?.nextWords(lastCommittedWord!!, langIds).orEmpty()
            s.suggestions = if (next.isNotEmpty()) List(3) { next.getOrElse(it) { "" } } else emptyList()
            s.autoIndex = -1
        } else {
            s.suggestions = emptyList()
            s.autoIndex = -1
        }

        s.linkTone = when {
            !status.paired || !prefs.sendCopies -> Strip.Tone.OFF
            status.link == Link.WIFI || status.link == Link.BLUETOOTH -> Strip.Tone.GOOD
            else -> Strip.Tone.WAITING
        }
    }

    private fun onLocalCopy(copy: ClipSync.Copy) {
        val text = copy.text
        if (!text.isNullOrBlank()) {
            localClips.record(text)
            recent = Recent(text, if (copy.sent) "Sent" else "Copied", SystemClock.elapsedRealtime())
        } else {
            recent = null
        }
        refreshStrip()
        if (strip?.activePanel == Strip.ActivePanel.CLIPBOARD) refreshClipPanel()
    }

    private fun refreshClipPanel(resetManage: Boolean = false) {
        clipPanel?.show(localClips.history.mergedWith(history), status.macName, resetManage = resetManage)
    }

    override fun onChip() {
        val r = recent ?: return
        if (composing.isNotEmpty()) finishWord(autocorrect = false, separator = "")
        currentInputConnection?.commitText(r.text, 1)
        recent = null
        lastCommittedWord = null
        refreshStrip()
    }

    override fun onSettings() = openApp(settings = true)

    override fun onBackFromPanel() {
        closePanel()
        updateAutoShift()
        refreshStrip()
    }

    override fun onMenuButton() {
        if (strip?.activePanel == Strip.ActivePanel.APPEARANCE) onBackFromPanel() else openQuickPanel(QuickPanel.Mode.APPEARANCE)
    }

    override fun onClipboardButton() {
        if (strip?.activePanel == Strip.ActivePanel.CLIPBOARD) onBackFromPanel() else openClipPanel()
    }

    override fun onEmojiButton() {
        if (strip?.activePanel == Strip.ActivePanel.EMOJI) onBackFromPanel() else openEmoji()
    }

    override fun onLanguageButton() {
        if (strip?.activePanel == Strip.ActivePanel.LANGUAGE) onBackFromPanel() else openQuickPanel(QuickPanel.Mode.LANGUAGE)
    }

    override fun onAppearanceButton() {
        if (strip?.activePanel == Strip.ActivePanel.APPEARANCE) onBackFromPanel() else openQuickPanel(QuickPanel.Mode.APPEARANCE)
    }

    private fun openClipPanel() {
        val k = keys ?: return
        val p = clipPanel ?: return
        hideSubPanels()
        if (composing.isNotEmpty()) {
            currentInputConnection?.finishComposingText()
            composing.clear()
        }
        p.fixedHeight = k.height
        refreshClipPanel(resetManage = true)
        p.visibility = View.VISIBLE
        k.visibility = View.INVISIBLE
        strip?.activePanel = Strip.ActivePanel.CLIPBOARD
        refreshStrip()
    }

    private fun openQuickPanel(mode: QuickPanel.Mode) {
        val k = keys ?: return
        val q = quickPanel ?: return
        hideSubPanels()
        if (composing.isNotEmpty()) {
            currentInputConnection?.finishComposingText()
            composing.clear()
        }
        q.fixedHeight = k.height
        when (mode) {
            QuickPanel.Mode.LANGUAGE -> q.showLanguage(keyLayout, suggestionLanguages)
            QuickPanel.Mode.APPEARANCE -> q.showAppearance(
                prefs.themeStyle,
                prefs.heightPreset,
                prefs.bottomLift,
                prefs.numberRow,
                prefs.autocorrect,
            )
        }
        q.visibility = View.VISIBLE
        k.visibility = View.INVISIBLE
        strip?.activePanel = if (mode == QuickPanel.Mode.LANGUAGE) Strip.ActivePanel.LANGUAGE else Strip.ActivePanel.APPEARANCE
        refreshStrip()
    }

    override fun onPickKeyLayout(layout: KeyLayout) {
        keyLayout = layout
        prefs.keyLayout = layout
        keys?.apply {
            if (this.layout.name == "letters") {
                this.layout = Layouts.letters(field, prefs.numberRow, keyLayout, suggestionLanguages, showLanguageKey)
            }
        }
        quickPanel?.showLanguage(keyLayout, suggestionLanguages)
    }

    override fun onToggleSuggestionLanguage(language: SuggestionLanguage) {
        val next = if (language in suggestionLanguages) {
            if (suggestionLanguages.size <= 1) suggestionLanguages else suggestionLanguages - language
        } else {
            suggestionLanguages + language
        }
        suggestionLanguages = next
        prefs.suggestionLanguages = next
        syncSpeller(primaryLanguage.locale)
        keys?.apply {
            locale = primaryLanguage.locale
            spaceLabel = SuggestionLanguage.spaceLabel(suggestionLanguages)
            if (layout.name == "letters") {
                layout = Layouts.letters(field, prefs.numberRow, keyLayout, suggestionLanguages, showLanguageKey)
            }
        }
        quickPanel?.showLanguage(keyLayout, suggestionLanguages)
        refreshStrip()
    }

    override fun onPickThemeStyle(style: KeyboardThemeStyle) {
        prefs.themeStyle = style
        rebuildInputView(reopenPanel = Strip.ActivePanel.APPEARANCE)
    }

    override fun onPickHeight(height: KeyboardHeight) {
        prefs.heightPreset = height
        rebuildInputView(reopenPanel = Strip.ActivePanel.APPEARANCE)
    }

    override fun onPickLift(lift: KeyboardLift) {
        prefs.bottomLift = lift
        rebuildInputView(reopenPanel = Strip.ActivePanel.APPEARANCE)
    }

    override fun onToggleNumberRow() {
        prefs.numberRow = !prefs.numberRow
        rebuildInputView(reopenPanel = Strip.ActivePanel.APPEARANCE)
    }

    override fun onToggleAutocorrect() {
        prefs.autocorrect = !prefs.autocorrect
        quickPanel?.showAppearance(prefs.themeStyle, prefs.heightPreset, prefs.bottomLift, prefs.numberRow, prefs.autocorrect)
    }

    override fun onSwitchSystemKeyboard() = FrogKeyboard.showPicker(this)

    override fun onCloseQuickPanel() = onBackFromPanel()

    override fun onPickClip(entry: ClipEntry) {
        val ic = currentInputConnection ?: return
        when {
            !entry.isImage && entry.text != null -> ic.commitText(entry.text, 1)
            entry.isImage && entry.imageUri != null -> {
                val uri = Uri.parse(entry.imageUri)
                val mime = entry.imageMime ?: "image/*"
                val mimes = currentInputEditorInfo?.contentMimeTypes.orEmpty()
                val accepted = mimes.any { ClipDescription.compareMimeTypes(mime, it) }
                if (!accepted || !commitImage(ic, uri, mime, entry.imageName ?: "Image")) {
                    Toast.makeText(this, "This field doesn't take images. It's on your clipboard, paste it from the app's menu.", Toast.LENGTH_SHORT).show()
                }
            }
        }
        lastCommittedWord = null
        closePanel()
        refreshStrip()
    }

    override fun onTogglePin(entry: ClipEntry) {
        localClips.togglePin(entry)
        refreshClipPanel()
    }

    override fun onDeleteClip(entry: ClipEntry) {
        localClips.delete(entry)
        CompanionApp.controller(this).history.remove(entry.id)
        if (recent?.text == entry.text) recent = null
        refreshClipPanel()
        refreshStrip()
    }

    override fun onClearUnpinned() {
        localClips.clearUnpinned()
        recent = null
        refreshClipPanel()
        refreshStrip()
    }

    override fun onCloseClipPanel() = onBackFromPanel()

    private fun hideSubPanels() {
        clipPanel?.visibility = View.GONE
        quickPanel?.visibility = View.GONE
        emoji?.visibility = View.GONE
    }

    private fun closePanel() {
        hideSubPanels()
        keys?.visibility = View.VISIBLE
        strip?.activePanel = Strip.ActivePanel.NONE
        strip?.toolbarForced = false
    }

    private fun openEmoji() {
        val k = keys ?: return
        val e = emoji ?: return
        hideSubPanels()
        if (composing.isNotEmpty()) finishWord(autocorrect = true, separator = "")
        e.fixedHeight = k.height
        e.open()
        e.visibility = View.VISIBLE
        k.visibility = View.INVISIBLE
        strip?.activePanel = Strip.ActivePanel.EMOJI
        refreshStrip()
    }

    override fun onEmoji(emoji: String) {
        val ic = currentInputConnection ?: return
        correction = null
        autoSpace = false
        lastCommittedWord = null
        ic.commitText(emoji, 1)
    }

    override fun onEmojiClose() = onBackFromPanel()

    // Password managers ----------------------------------------------------------------------------

    override fun onCreateInlineSuggestionsRequest(uiExtras: android.os.Bundle): android.view.inputmethod.InlineSuggestionsRequest? =
        if (Build.VERSION.SDK_INT >= 30) runCatching { AutofillRow.request(this, theme) }.getOrNull() else null

    override fun onInlineSuggestionsResponse(response: android.view.inputmethod.InlineSuggestionsResponse): Boolean {
        if (Build.VERSION.SDK_INT < 30) return false
        AutofillRow.inflate(this, response.inlineSuggestions) { views -> showAutofill(views) }
        return true
    }

    private fun showAutofill(views: List<View>) {
        autofill?.show(views)
        strip?.autofillShowing = views.isNotEmpty()
    }

    private fun commitImage(ic: InputConnection, uri: Uri, mime: String, label: String): Boolean {
        val info = InputContentInfo(uri, ClipDescription(label, arrayOf(mime)), null)
        return runCatching { ic.commitContent(info, InputConnection.INPUT_CONTENT_GRANT_READ_URI_PERMISSION, null) }.getOrDefault(false)
    }

    private fun openApp(settings: Boolean = false) {
        startActivity(
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(MainActivity.EXTRA_OPEN_SETTINGS, settings),
        )
    }

    // endregion

    private companion object {
        const val DOUBLE_SPACE_MS = 1_200L
        const val WORD_DELETE_AFTER = 14
        const val CHIP_MS = 3 * 60_000L
    }
}
