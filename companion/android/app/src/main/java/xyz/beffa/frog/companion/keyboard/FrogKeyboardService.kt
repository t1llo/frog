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
import android.view.KeyCharacterMap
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
import xyz.beffa.frog.companion.clipboard.ContentReader
import xyz.beffa.frog.companion.clipboard.OutgoingItem
import xyz.beffa.frog.companion.data.Direction
import xyz.beffa.frog.companion.data.HistoryItem
import xyz.beffa.frog.companion.protocol.ClipKind
import xyz.beffa.frog.companion.service.CompanionStatus
import xyz.beffa.frog.companion.service.Link
import xyz.beffa.frog.companion.service.SendResult
import xyz.beffa.frog.companion.ui.MainActivity
import java.util.Locale

/**
 * Frog Keyboard: a Gboard-grade keyboard that is also Frog's clipboard bridge. While it is the
 * keyboard in use, every copy on the phone goes to your Mac ([ClipSync]), clips from your Mac wait in
 * the strip to paste with one tap, and the clipboard panel lists recent & pinned clips from both sides.
 */
class FrogKeyboardService :
    InputMethodService(),
    KeyboardView.Listener,
    Strip.Listener,
    EmojiPanel.Listener,
    EmojiSearchBar.Listener,
    ClipPanel.Listener,
    QuickPanel.Listener,
    FeaturesMenu.Listener,
    TextEditPanel.Listener,
    ResizePanel.Listener,
    OneHandedFrame.Rail.Listener,
    LanguagePopup.Listener {

    private lateinit var theme: KeyboardTheme
    private lateinit var prefs: KeyboardPrefs
    private lateinit var toolbarPrefs: ToolbarPrefs
    private var toolbarConfig = ToolbarConfig.DEFAULT
    private lateinit var learned: LearnedWords
    private lateinit var localClips: LocalClipStore
    private lateinit var sync: ClipSync
    private var audioManager: AudioManager? = null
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
    private var emojiSearchBar: EmojiSearchBar? = null
    private var stripBoxRef: FrameLayout? = null
    private var clipPanel: ClipPanel? = null
    private var quickPanel: QuickPanel? = null
    private var emoji: EmojiPanel? = null
    private var autofill: AutofillRow? = null
    private var autofillCount = 0
    private var featuresMenu: FeaturesMenu? = null
    private var textEditPanel: TextEditPanel? = null
    private var resizePanel: ResizePanel? = null
    private var oneHandedFrame: OneHandedFrame? = null
    private var languagePopup: LanguagePopup? = null
    private val textEditState = TextEditState()

    private var emojiSearchActive = false
    private val emojiQuery = StringBuilder()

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
    /** True when Shift is actively held by a finger (chorded uppercase). */
    private var shiftHeld = false
    /** Swipe-delete anchor state for live selection preview before committing deletion. */
    private var swipeDeleteAnchorEnd = -1
    private var swipeDeleteBeforeText = ""
    private var swipeDeleteSpan = 0
    private var pendingRecomposeAfterDelete = false
    private var correction: Correction? = null
    private var doubleSpaceUndo = false
    private val checks = object : LinkedHashMap<String, TextRules.Check>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, TextRules.Check>?) = size > 300
    }
    private var learnedDirty = 0

    private data class Correction(val typed: String, val corrected: String, val separator: String)

    // Clip state -----------------------------------------------------------------------------------
    private var status = CompanionStatus(false, null, Link.OFFLINE)
    private var history: List<HistoryItem> = emptyList()
    /**
     * The newest clip from either side, offered in the strip until tapped, until typing starts or
     * until it goes stale. After a tap it turns into Gboard's "Undo" chip for the paste ([undo]).
     */
    private var recent: Recent? = null
    private data class Recent(val text: String, val caption: String, val at: Long, val fromMac: Boolean = false, val undo: Boolean = false)
    private val chipExpiry = Runnable { refreshStrip() }

    override fun onCreate() {
        super.onCreate()
        prefs = KeyboardPrefs(this)
        toolbarPrefs = ToolbarPrefs(this)
        toolbarConfig = toolbarPrefs.toolbar
        theme = buildTheme()
        learned = LearnedWords.decode(prefs.learnedWords)
        localClips = LocalClipStore(this)
        audioManager = getSystemService(AudioManager::class.java)
        sync = ClipSync(this) { copy -> onLocalCopy(copy) }
        sync.start()

        scope.launch {
            predictor = withContext(Dispatchers.IO) { WordPredictor.loadFromAssets(this@FrogKeyboardService) }
            refreshStrip()
        }

        val controller = CompanionApp.controller(this)
        controller.start()
        scope.launch {
            combine(controller.status, controller.history.items) { s, h -> s to h }.collect { (s, h) ->
                val age = h.firstOrNull()?.let { System.currentTimeMillis() - it.timeMillis } ?: Long.MAX_VALUE
                val newestReceived = h.firstOrNull()?.takeIf {
                    it.direction == Direction.RECEIVED && it.id != history.firstOrNull()?.id && age in 0 until MAC_CHIP_MS
                }
                status = s
                history = h
                if (newestReceived != null && newestReceived.kind == ClipKind.TEXT && !newestReceived.text.isNullOrEmpty()) {
                    recent = Recent(newestReceived.text, "Mac", SystemClock.elapsedRealtime() - age, fromMac = true)
                }
                refreshStrip()
                when (strip?.activePanel) {
                    Strip.ActivePanel.CLIPBOARD -> refreshClipPanel()
                    Strip.ActivePanel.MAC -> quickPanel?.showMac(macState())
                    else -> Unit
                }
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
        KeyboardTheme(this, prefs.themeStyle, prefs.heightPreset, prefs.bottomLift, toolbarPrefs.heightScale).apply {
            vibrateEnabled = prefs.vibrate
        }

    private fun appearanceKey(config: Configuration = resources.configuration): String {
        val night = config.uiMode and Configuration.UI_MODE_NIGHT_MASK
        return "$night|${prefs.themeStyle.id}|${prefs.heightPreset.id}|${prefs.bottomLift.id}|${toolbarPrefs.heightScale}"
    }

    override fun onCreateInputView(): View {
        theme = buildTheme()
        appliedAppearanceKey = appearanceKey()
        val keyboard = KeyboardView(this, theme, this)
        val stripView = Strip(this, theme, this)
        val searchBar = EmojiSearchBar(this, theme, this).apply { visibility = View.GONE }
        val clips = ClipPanel(this, theme, this).apply { visibility = View.GONE }
        val quick = QuickPanel(this, theme, this).apply { visibility = View.GONE }
        val emojiPanel = EmojiPanel(this, theme, this).apply { visibility = View.GONE }
        val menu = FeaturesMenu(this, theme, this).apply { visibility = View.GONE }
        val textEdit = TextEditPanel(this, theme, this).apply { visibility = View.GONE }
        val resize = ResizePanel(this, theme, this).apply { visibility = View.GONE }
        val autofillRow = AutofillRow(this, theme)
        val overlay = KeyOverlay(this, theme)
        val popup = LanguagePopup(this, theme, this)
        keyboard.overlay = overlay
        keys = keyboard
        strip = stripView
        emojiSearchBar = searchBar
        clipPanel = clips
        quickPanel = quick
        emoji = emojiPanel
        autofill = autofillRow
        featuresMenu = menu
        textEditPanel = textEdit
        resizePanel = resize
        languagePopup = popup
        autofillCount = 0

        val body = FrameLayout(this).apply {
            addView(keyboard, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(clips, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(quick, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(emojiPanel, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(menu, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(textEdit, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(resize, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        // Password-manager chips sit over the center of the strip between left grid and right clipboard pill.
        val stripBox = FrameLayout(this).apply {
            addView(stripView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(
                autofillRow,
                FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, theme.stripHeight.toInt()).apply {
                    marginStart = theme.dp(46f).toInt()
                    marginEnd = theme.dp(46f).toInt()
                },
            )
        }
        stripBoxRef = stripBox
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(stripBox, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(searchBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(body, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        // One-handed mode narrows the whole column (bar, keys, panels) and adds Gboard's control rail.
        val frame = OneHandedFrame(this, theme, column, this).apply { side = toolbarPrefs.oneHanded }
        oneHandedFrame = frame
        return FrameLayout(this).apply {
            setBackgroundColor(theme.background)
            addView(frame, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(overlay, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            addView(popup, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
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
                // switcher in a ~48dp bar even when navigationBars inset only reports 16dp.
                // "Low" bottom spacing trusts the reported inset (no floor) and sits a little lower.
                val imeNavMin = if (systemNav > 0 && theme.bottomLift != KeyboardLift.LOW) theme.dp(48f).toInt() else 0
                val bottom = (maxOf(systemNav, imeNavMin) + theme.extraBottomPx).coerceAtLeast(0)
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
                    Strip.ActivePanel.CLIPBOARD -> openClipPanel(animate = false)
                    Strip.ActivePanel.LANGUAGE -> openQuickPanel(QuickPanel.Mode.LANGUAGE, animate = false)
                    Strip.ActivePanel.APPEARANCE -> openQuickPanel(QuickPanel.Mode.APPEARANCE, animate = false)
                    Strip.ActivePanel.EMOJI -> openEmoji(animate = false)
                    Strip.ActivePanel.MENU -> openMenu(animate = false)
                    Strip.ActivePanel.TEXT_EDIT -> openTextEdit(animate = false)
                    Strip.ActivePanel.RESIZE -> openResize(animate = false)
                    Strip.ActivePanel.MAC -> openQuickPanel(QuickPanel.Mode.MAC, animate = false)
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
        doubleSpaceUndo = false
        shiftHeld = false
        swipeDeleteAnchorEnd = -1
        swipeDeleteBeforeText = ""
        swipeDeleteSpan = 0
        pendingRecomposeAfterDelete = false
        autoSpace = false
        exitEmojiSearch(restoreEmojiPanel = false)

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
        languagePopup?.dismiss()
        textEditState.reset()
        closePanel(animate = false)
        updateAutoShift()
        applySystemBarsAppearance()
        refreshStrip()
    }

    private fun applyKeyboardConfig(layoutName: String, enterLook: EnterLook, shift: ShiftState) {
        theme.vibrateEnabled = prefs.vibrate
        keys?.apply {
            this.locale = primaryLanguage.locale
            this.vibrateEnabled = prefs.vibrate
            layout = when (field) {
                FieldKind.NUMBER -> Layouts.numbers(phone = false)
                FieldKind.PHONE -> Layouts.numbers(phone = true)
                else -> when (layoutName) {
                    "symbols" -> Layouts.symbols(field, showLanguageKey)
                    "more" -> Layouts.moreSymbols(field, showLanguageKey)
                    "numbers" -> Layouts.numbers(phone = false, allowReturnToLetters = true)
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
        languagePopup?.dismiss()
        showAutofill(emptyList())
        composing.clear()
        lastCommittedWord = null
        shiftHeld = false
        saveLearned(force = true)
        super.onFinishInputView(finishingInput)
    }

    override fun onUpdateSelection(oldSelStart: Int, oldSelEnd: Int, newSelStart: Int, newSelEnd: Int, candidatesStart: Int, candidatesEnd: Int) {
        super.onUpdateSelection(oldSelStart, oldSelEnd, newSelStart, newSelEnd, candidatesStart, candidatesEnd)
        selStart = newSelStart
        selEnd = newSelEnd
        val movedAway = composing.isNotEmpty() && (newSelStart != newSelEnd || candidatesEnd != newSelEnd || candidatesStart < 0)
        if (movedAway) {
            currentInputConnection?.finishComposingText()
            composing.clear()
            lastCommittedWord = null
            correction = null
            doubleSpaceUndo = false
            autoSpace = false
            refreshStrip()
        } else if (newSelStart != oldSelStart || newSelEnd != oldSelEnd) {
            doubleSpaceUndo = false
        }
        if (pendingRecomposeAfterDelete) {
            pendingRecomposeAfterDelete = false
            tryRecomposeWordBeforeCursor()
        }
        if (composing.isEmpty()) updateAutoShift()
    }

    // endregion

    // region keys

    override fun onKeyFeedback(kind: KeyFeedback) {
        if (prefs.vibrate) {
            val haptic = if (Build.VERSION.SDK_INT >= 27) HapticFeedbackConstants.KEYBOARD_PRESS else HapticFeedbackConstants.KEYBOARD_TAP
            keys?.performHapticFeedback(haptic)
        }
        if (prefs.sound) {
            val fx = when (kind) {
                KeyFeedback.DELETE -> AudioManager.FX_KEYPRESS_DELETE
                KeyFeedback.SPACE -> AudioManager.FX_KEYPRESS_SPACEBAR
                KeyFeedback.ENTER -> AudioManager.FX_KEYPRESS_RETURN
                KeyFeedback.STANDARD -> AudioManager.FX_KEYPRESS_STANDARD
            }
            audioManager?.playSoundEffect(fx, -1f)
        }
    }

    override fun onKeyFeedback() = onKeyFeedback(KeyFeedback.STANDARD)

    override fun onKeyReleaseFeedback() {
        // Single crisp press haptic only (no double-pulse buzz on release), matching Gboard's linear-motor feel.
    }

    override fun onText(text: String) {
        if (emojiSearchActive) {
            emojiQuery.append(text)
            refreshEmojiSearch()
            if (!shiftHeld && keys?.shift == ShiftState.ON) keys?.shift = ShiftState.OFF
            return
        }
        val ic = currentInputConnection ?: return
        strip?.toolbarForced = false
        // Dismiss the paste chip once typing begins, just like Gboard.
        recent = null
        correction = null
        doubleSpaceUndo = false
        val isWord = text.length == 1 && TextRules.isWordChar(text[0]) && field != FieldKind.NUMBER && field != FieldKind.PHONE
        if (isWord && !suggestionsOff && field != FieldKind.PASSWORD) {
            if (composing.isEmpty()) autoSpace = false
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
        // Keep Shift ON while physically held (chorded typing); drop after 1 letter on tap.
        if (!shiftHeld && keys?.shift == ShiftState.ON) keys?.shift = ShiftState.OFF
        if (!isWord) updateAutoShift()
        refreshStrip()
    }

    override fun onSpace() {
        if (emojiSearchActive) {
            if (emojiQuery.isNotEmpty() && !emojiQuery.endsWith(' ')) {
                emojiQuery.append(' ')
                refreshEmojiSearch()
            }
            return
        }
        val ic = currentInputConnection ?: return
        strip?.toolbarForced = false
        correction = null
        doubleSpaceUndo = false
        val now = SystemClock.elapsedRealtime()
        ic.beginBatchEdit()
        if (composing.isNotEmpty()) {
            finishWord(autocorrect = true, separator = " ")
        } else {
            val before = ic.getTextBeforeCursor(24, 0) ?: ""
            if (prefs.doubleSpacePeriod && !suggestionsOff && now - lastSpaceAt < DOUBLE_SPACE_MS && TextRules.doubleSpaceMakesPeriod(before)) {
                ic.deleteSurroundingText(1, 0)
                ic.commitText(". ", 1)
                doubleSpaceUndo = true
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
        // Gboard rule: Space on symbols or more-symbols auto-returns to letters.
        val k = keys
        if (k != null && (k.layout.name == "symbols" || k.layout.name == "more")) {
            k.layout = Layouts.letters(field, prefs.numberRow, keyLayout, suggestionLanguages, showLanguageKey)
        }
        if (!shiftHeld && k?.shift == ShiftState.ON) k.shift = ShiftState.OFF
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
        if (emojiSearchActive) {
            if (emojiQuery.isNotEmpty()) {
                if (repeat > WORD_DELETE_AFTER) emojiQuery.clear() else emojiQuery.deleteCharAt(emojiQuery.lastIndex)
                refreshEmojiSearch()
            }
            return
        }
        val ic = currentInputConnection ?: return
        strip?.toolbarForced = false
        autoSpace = false
        lastCommittedWord = null

        // Backspace right after a double-space period restores the space cleanly (Gboard behavior).
        if (repeat == 0 && doubleSpaceUndo) {
            doubleSpaceUndo = false
            lastSpaceAt = 0L
            if (ic.getTextBeforeCursor(2, 0)?.toString() == ". ") {
                ic.beginBatchEdit()
                ic.deleteSurroundingText(2, 0)
                ic.commitText(" ", 1)
                ic.endBatchEdit()
                updateAutoShift()
                refreshStrip()
                return
            }
        }
        doubleSpaceUndo = false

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
            // Synchronous code-point deletion keeps cursor/selection in sync (avoids async KEYCODE_DEL race).
            if (!ic.deleteSurroundingTextInCodePoints(1, 0)) {
                sendDownUpKeyEvents(KeyEvent.KEYCODE_DEL)
            }
        }
        updateAutoShift()
        refreshStrip()
    }

    /** Gboard-style non-destructive swipe-delete: highlights N words while dragging left/right. */
    override fun onDeleteSwipeUpdate(wordCount: Int) {
        val ic = currentInputConnection ?: return
        if (swipeDeleteAnchorEnd < 0) {
            if (composing.isNotEmpty()) {
                ic.finishComposingText()
                composing.clear()
            }
            swipeDeleteAnchorEnd = selEnd.coerceAtLeast(selStart)
            swipeDeleteBeforeText = ic.getTextBeforeCursor(160, 0)?.toString().orEmpty()
            swipeDeleteSpan = 0
        }
        val span = spanForWordsFromEnd(swipeDeleteBeforeText, wordCount)
        swipeDeleteSpan = span
        if (swipeDeleteAnchorEnd >= 0) {
            val start = (swipeDeleteAnchorEnd - span).coerceAtLeast(0)
            ic.setSelection(start, swipeDeleteAnchorEnd)
        }
    }

    override fun onDeleteSwipeCommit(commit: Boolean) {
        val ic = currentInputConnection
        val anchor = swipeDeleteAnchorEnd
        val span = swipeDeleteSpan
        swipeDeleteAnchorEnd = -1
        swipeDeleteBeforeText = ""
        swipeDeleteSpan = 0
        if (ic == null) return
        if (commit && span > 0) {
            if (anchor >= 0) {
                ic.commitText("", 1)
            } else {
                ic.deleteSurroundingText(span, 0)
            }
            lastCommittedWord = null
            autoSpace = false
            correction = null
        } else if (anchor >= 0) {
            ic.setSelection(anchor, anchor)
        }
        updateAutoShift()
        refreshStrip()
    }

    private fun spanForWordsFromEnd(text: String, wordCount: Int): Int {
        if (wordCount <= 0 || text.isEmpty()) return 0
        var i = text.length
        var found = 0
        while (i > 0 && found < wordCount) {
            while (i > 0 && text[i - 1].isWhitespace()) i--
            if (i == 0) break
            val startOfNonSpace = i
            while (i > 0 && !text[i - 1].isWhitespace()) i--
            if (i < startOfNonSpace) found++
        }
        return text.length - i
    }

    override fun onDeleteRelease() {
        // Defer recomposing until onUpdateSelection confirms the post-delete cursor position, preventing +1 offset bugs.
        if (suggestionsOff || composing.isNotEmpty()) return
        pendingRecomposeAfterDelete = true
    }

    private fun tryRecomposeWordBeforeCursor() {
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
        if (emojiSearchActive) {
            exitEmojiSearch(restoreEmojiPanel = false)
            return
        }
        val ic = currentInputConnection ?: return
        strip?.toolbarForced = false
        correction = null
        doubleSpaceUndo = false
        autoSpace = false
        lastCommittedWord = null
        if (composing.isNotEmpty()) finishWord(autocorrect = true, separator = "")
        // Only "no action" types a newline; Previous, Next, Go… are performed (Previous used to type "\n").
        if (EditorActions.entersNewline(enterAction)) {
            sendKeyChar('\n')
        } else {
            ic.performEditorAction(enterAction)
        }
        // Return to letters on Enter from symbols/more.
        val k = keys
        if (k != null && (k.layout.name == "symbols" || k.layout.name == "more")) {
            k.layout = Layouts.letters(field, prefs.numberRow, keyLayout, suggestionLanguages, showLanguageKey)
        }
        updateAutoShift()
        refreshStrip()
    }

    override fun onShiftTap() {
        keys?.let { it.shift = if (it.shift == ShiftState.OFF) ShiftState.ON else ShiftState.OFF }
    }

    override fun onShiftDoubleTap() {
        shiftHeld = false
        keys?.shift = ShiftState.LOCKED
    }

    override fun onShiftHoldStart() {
        val k = keys ?: return
        shiftHeld = true
        k.shift = if (k.shift == ShiftState.OFF) ShiftState.ON else ShiftState.OFF
    }

    override fun onShiftHoldEnd(typedWhileHeld: Boolean) {
        shiftHeld = false
        if (typedWhileHeld && keys?.shift == ShiftState.ON) {
            keys?.shift = ShiftState.OFF
        }
    }

    override fun onSymbolChordEnd() {
        val k = keys ?: return
        if (k.layout.name == "symbols" || k.layout.name == "more") {
            k.layout = Layouts.letters(field, prefs.numberRow, keyLayout, suggestionLanguages, showLanguageKey)
            updateAutoShift()
        }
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
        when (type) {
            KeyType.TO_SYMBOLS -> k.setLayoutPreservingTouches(Layouts.symbols(field, showLanguageKey))
            KeyType.TO_MORE_SYMBOLS -> k.layout = Layouts.moreSymbols(field, showLanguageKey)
            KeyType.TO_NUMBERS -> k.layout = Layouts.numbers(phone = false, allowReturnToLetters = true)
            else -> k.layout = Layouts.letters(field, prefs.numberRow, keyLayout, suggestionLanguages, showLanguageKey)
        }
        if (type == KeyType.TO_LETTERS) updateAutoShift()
    }

    private fun cyclePrimaryLanguage() {
        if (suggestionLanguages.size <= 1) {
            // Gboard's globe with a single language moves on to the next keyboard.
            if (!switchToNextInputMethod(false)) FrogKeyboard.showPicker(this)
            return
        }
        applyLanguages(suggestionLanguages.drop(1) + suggestionLanguages.first())
    }

    /** Makes [ordered] the active languages (first = primary) and refreshes keys and speller. */
    private fun applyLanguages(ordered: List<SuggestionLanguage>) {
        if (composing.isNotEmpty()) {
            currentInputConnection?.finishComposingText()
            composing.clear()
        }
        val rotated = ordered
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
        doubleSpaceUndo = false
        autoSpace = false
        if (selStart >= 0 && selEnd >= 0) {
            val clamped = if (delta > 0) {
                val avail = ic.getTextAfterCursor(delta, 0)?.length ?: 0
                minOf(delta, avail)
            } else {
                maxOf(delta, -selEnd)
            }
            if (clamped == 0) return
            val target = (selEnd + clamped).coerceAtLeast(0)
            if (ic.setSelection(target, target)) {
                selStart = target
                selEnd = target
                return
            }
        }
        val code = if (delta < 0) KeyEvent.KEYCODE_DPAD_LEFT else KeyEvent.KEYCODE_DPAD_RIGHT
        repeat(kotlin.math.abs(delta)) { sendDownUpKeyEvents(code) }
    }

    /** Long-press on space or the globe: Gboard's language switcher card. */
    override fun onSpaceLongPress() {
        if (emojiSearchActive) return
        if (prefs.vibrate) keys?.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
        languagePopup?.show(suggestionLanguages, primaryLanguage)
    }

    private fun updateAutoShift() {
        val k = keys ?: return
        if (shiftHeld || k.shift == ShiftState.LOCKED || k.layout.name != "letters") return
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
            repeat(2) { learn(typed) }
        } else {
            learn(word)
        }
        lastCommittedWord = word
        correction = null
        doubleSpaceUndo = false
        autoSpace = true
        lastSpaceAt = 0
        if (!shiftHeld && keys?.shift == ShiftState.ON) keys?.shift = ShiftState.OFF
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
        val r = refreshToolbar(s)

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
    }

    /**
     * The bar's own state: pinned tools for this field, the Mac button's tone and the recent-clip
     * chip. Returns the clip still on offer (null when none), which hides next-word predictions.
     */
    private fun refreshToolbar(s: Strip): Recent? {
        s.tools = toolbarConfig.visibleIn(field)
        s.linkTone = linkTone()
        val r = recent?.takeIf { SystemClock.elapsedRealtime() - it.at < chipLifetime(it) }
        if (r == null && recent != null) recent = null
        s.chip = r?.let {
            val kind = when {
                it.undo -> Strip.ChipKind.UNDO
                it.fromMac -> Strip.ChipKind.MAC
                LINK.containsMatchIn(it.text.take(64)) -> Strip.ChipKind.LINK
                else -> Strip.ChipKind.CLIP
            }
            Strip.Chip(it.text.take(CHIP_PREVIEW_CHARS), it.caption, kind, masked = field == FieldKind.PASSWORD && !it.undo)
        }
        s.removeCallbacks(chipExpiry)
        if (r != null) s.postDelayed(chipExpiry, (chipLifetime(r) - (SystemClock.elapsedRealtime() - r.at)).coerceAtLeast(50L))
        return r
    }

    /** Gboard offers a fresh copy for about a minute; clips from the Mac wait a little longer. */
    private fun chipLifetime(r: Recent) = when {
        r.undo -> UNDO_CHIP_MS
        r.fromMac -> MAC_CHIP_MS
        else -> CHIP_MS
    }

    /** Green while the paired Mac is connected, amber while Frog is looking for it. */
    private fun linkTone(): Strip.Tone = when {
        !status.paired -> Strip.Tone.OFF
        status.link == Link.WIFI || status.link == Link.BLUETOOTH -> Strip.Tone.GOOD
        status.link == Link.SEARCHING -> Strip.Tone.WAITING
        else -> Strip.Tone.OFF
    }

    private fun onLocalCopy(copy: ClipSync.Copy) {
        val text = copy.text
        if (!text.isNullOrBlank() && toolbarPrefs.clipboardHistory) {
            localClips.record(text)
            recent = Recent(text, if (copy.sent) "Sent" else "Copied", SystemClock.elapsedRealtime())
        } else {
            recent = null
        }
        refreshStrip()
        if (strip?.activePanel == Strip.ActivePanel.CLIPBOARD) refreshClipPanel()
    }

    private fun clipRetention() = ClipRetention(ClipRetention.GBOARD_MAX_AGE_MS, toolbarPrefs.clipsClearedAt)

    private fun refreshClipPanel(resetManage: Boolean = false) {
        val now = System.currentTimeMillis()
        localClips.expire(now, ClipRetention.GBOARD_MAX_AGE_MS)
        clipPanel?.show(
            localClips.history.mergedWith(history, now, clipRetention()),
            status.macName,
            resetManage = resetManage,
            enabled = toolbarPrefs.clipboardHistory,
            showTip = !toolbarPrefs.clipTipDismissed,
            paired = status.paired,
        )
        syncClipHeader()
    }

    private fun syncClipHeader() {
        val s = strip ?: return
        s.clipboardEnabled = toolbarPrefs.clipboardHistory
        s.clipEditing = clipPanel?.editing == true
    }

    override fun onChip() {
        val r = recent ?: return
        val ic = currentInputConnection ?: return
        if (r.undo) {
            // Gboard's Undo chip: take the paste back if it is still right before the cursor.
            val before = ic.getTextBeforeCursor(r.text.length, 0)?.toString()
            if (before == r.text) ic.deleteSurroundingText(r.text.length, 0)
            recent = null
        } else {
            if (composing.isNotEmpty()) finishWord(autocorrect = false, separator = "")
            ic.commitText(r.text, 1)
            recent = Recent(r.text, r.caption, SystemClock.elapsedRealtime(), undo = true)
        }
        lastCommittedWord = null
        updateAutoShift()
        refreshStrip()
    }

    override fun onSettings() = openApp(settings = true)

    override fun onBackFromPanel() {
        if (strip?.activePanel == Strip.ActivePanel.CLIPBOARD && clipPanel?.editing == true) {
            // Back leaves the clipboard's edit mode first, as Gboard's header does.
            clipPanel?.setEditing(false)
            syncClipHeader()
            return
        }
        closePanel(animate = true)
        updateAutoShift()
        refreshStrip()
    }

    override fun onMenuButton() {
        // Gboard's ⊞ opens the expanded features menu, also while typing.
        if (strip?.activePanel == Strip.ActivePanel.MENU) onBackFromPanel() else openMenu()
    }

    override fun onTool(tool: ToolbarTool) = runTool(tool)

    override fun onMenuTool(tool: ToolbarTool) = runTool(tool)

    override fun onMacButton() {
        if (strip?.activePanel == Strip.ActivePanel.MAC) onBackFromPanel() else openQuickPanel(QuickPanel.Mode.MAC)
    }

    override fun onToolbarChanged(config: ToolbarConfig) {
        toolbarConfig = config
        toolbarPrefs.toolbar = config
        strip?.tools = config.visibleIn(field)
    }

    private fun runTool(tool: ToolbarTool) {
        when (tool) {
            ToolbarTool.ONE_HANDED -> {
                setOneHanded(if (toolbarPrefs.oneHanded == OneHandedSide.OFF) toolbarPrefs.oneHandedLastSide else OneHandedSide.OFF)
                if (strip?.activePanel == Strip.ActivePanel.MENU) onBackFromPanel()
            }
            ToolbarTool.TEXT_EDITING -> openTextEdit()
            ToolbarTool.RESIZE -> openResize()
            ToolbarTool.EMOJI -> openEmoji()
            ToolbarTool.UNDO -> {
                if (strip?.activePanel != Strip.ActivePanel.NONE) onBackFromPanel()
                sendUndo()
            }
            ToolbarTool.LANGUAGES -> openQuickPanel(QuickPanel.Mode.LANGUAGE)
            ToolbarTool.MAC -> openQuickPanel(QuickPanel.Mode.MAC)
            ToolbarTool.CLIPBOARD -> openClipPanel()
            ToolbarTool.SETTINGS -> openApp(settings = true)
            ToolbarTool.THEME -> openQuickPanel(QuickPanel.Mode.APPEARANCE)
        }
    }

    /** Undo through the editor's own history (Ctrl+Z), which EditText and web editors honour. */
    private fun sendUndo() {
        val ic = currentInputConnection ?: return
        if (composing.isNotEmpty()) {
            ic.finishComposingText()
            composing.clear()
        }
        sendKey(ic, KeyEvent.KEYCODE_Z, KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_LEFT_ON)
        lastCommittedWord = null
        correction = null
        refreshStrip()
    }

    /**
     * Sends [code] down and up as a soft-keyboard key. FLAG_KEEP_TOUCH_MODE matters: without it the
     * app's ViewRootImpl treats arrows/Home/End/Ctrl+Z as leaving touch mode, swallows the first
     * press and starts drawing focus highlights (sendDownUpKeyEvents sets the same flags). With
     * [shift], a real left Shift is held around the key so plain EditTexts extend the selection.
     */
    private fun sendKey(ic: InputConnection, code: Int, meta: Int = 0, shift: Boolean = false) {
        val now = SystemClock.uptimeMillis()
        if (shift) ic.sendKeyEvent(softKeyEvent(now, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_SHIFT_LEFT, TextEditState.SHIFT_META))
        val m = if (shift) meta or TextEditState.SHIFT_META else meta
        ic.sendKeyEvent(softKeyEvent(now, KeyEvent.ACTION_DOWN, code, m))
        ic.sendKeyEvent(softKeyEvent(now, KeyEvent.ACTION_UP, code, m))
        if (shift) ic.sendKeyEvent(softKeyEvent(now, KeyEvent.ACTION_UP, KeyEvent.KEYCODE_SHIFT_LEFT, meta))
    }

    private fun softKeyEvent(time: Long, action: Int, code: Int, meta: Int) = KeyEvent(
        time, time, action, code, 0, meta, KeyCharacterMap.VIRTUAL_KEYBOARD, 0,
        KeyEvent.FLAG_SOFT_KEYBOARD or KeyEvent.FLAG_KEEP_TOUCH_MODE,
    )

    // One-handed mode -------------------------------------------------------------------------------

    private fun setOneHanded(side: OneHandedSide) {
        toolbarPrefs.oneHanded = side
        toolbarPrefs.oneHandedLastSide = side
        oneHandedFrame?.side = side
    }

    override fun onOneHandedExpand() = setOneHanded(OneHandedSide.OFF)

    override fun onOneHandedSwitchSide() = setOneHanded(toolbarPrefs.oneHanded.other)

    override fun onOneHandedResize() = openResize()

    // Features menu, Text editing and Resize ----------------------------------------------------------

    private fun finishComposingForPanel() {
        if (composing.isNotEmpty()) {
            currentInputConnection?.finishComposingText()
            composing.clear()
        }
    }

    private fun openMenu(animate: Boolean = true) {
        val k = keys ?: return
        val m = featuresMenu ?: return
        hideSubPanels()
        finishComposingForPanel()
        val stripH = stripBoxRef?.height?.takeIf { it > 0 } ?: theme.stripHeight.toInt()
        // Like Gboard, the menu takes the bar's row too: its top row is the bar in edit form.
        stripBoxRef?.visibility = View.GONE
        m.fixedHeight = k.height + stripH
        m.config = toolbarConfig
        m.field = field
        m.linkTone = linkTone()
        m.reset()
        k.visibility = View.INVISIBLE
        showPanelAnimated(m, animate)
        strip?.activePanel = Strip.ActivePanel.MENU
        syncAutofillVisibility()
    }

    private fun openTextEdit(animate: Boolean = true) {
        val k = keys ?: return
        val p = textEditPanel ?: return
        hideSubPanels()
        stripBoxRef?.visibility = View.VISIBLE
        finishComposingForPanel()
        textEditState.reset()
        p.selecting = false
        p.fixedHeight = k.height
        k.visibility = View.INVISIBLE
        showPanelAnimated(p, animate)
        strip?.activePanel = Strip.ActivePanel.TEXT_EDIT
        refreshStrip()
        syncAutofillVisibility()
    }

    override fun onTextEdit(action: TextEditAction) {
        val ic = currentInputConnection ?: return
        finishComposingForPanel()
        correction = null
        doubleSpaceUndo = false
        autoSpace = false
        lastCommittedWord = null
        when (val step = textEditState.apply(action, hasSelection = selEnd != selStart, multiLine = multiLine)) {
            is TextEditState.Step.Key -> sendKey(ic, step.keyCode, shift = step.extend)
            is TextEditState.Step.Menu -> ic.performContextMenuAction(
                when (step.action) {
                    TextEditState.MenuAction.SELECT_ALL -> android.R.id.selectAll
                    TextEditState.MenuAction.COPY -> android.R.id.copy
                    TextEditState.MenuAction.PASTE -> android.R.id.paste
                },
            )
            TextEditState.Step.Delete -> if (selEnd != selStart) {
                ic.commitText("", 1)
            } else if (!ic.deleteSurroundingTextInCodePoints(1, 0)) {
                sendDownUpKeyEvents(KeyEvent.KEYCODE_DEL)
            }
            TextEditState.Step.None -> Unit
        }
        textEditPanel?.selecting = textEditState.selecting
    }

    private fun openResize(animate: Boolean = true) {
        val k = keys ?: return
        val p = resizePanel ?: return
        val keysHeight = k.height.takeIf { it > 0 } ?: k.measuredHeight
        hideSubPanels()
        stripBoxRef?.visibility = View.VISIBLE
        finishComposingForPanel()
        p.start(keysHeight, toolbarPrefs.heightScale)
        // GONE, not INVISIBLE: the panel may be shorter than the keys while shrinking.
        k.visibility = View.GONE
        showPanelAnimated(p, animate)
        strip?.activePanel = Strip.ActivePanel.RESIZE
        refreshStrip()
        syncAutofillVisibility()
    }

    override fun onResizeDone(scale: Float) {
        val changed = KeyboardResize.clamp(scale) != toolbarPrefs.heightScale
        toolbarPrefs.heightScale = scale
        if (changed) rebuildInputView() else onBackFromPanel()
    }

    // Language switcher (long-press space) ----------------------------------------------------------

    override fun onPopupLanguage(language: SuggestionLanguage) {
        languagePopup?.dismiss()
        if (language != primaryLanguage) applyLanguages(listOf(language) + (suggestionLanguages - language))
    }

    override fun onPopupLanguageSettings() {
        languagePopup?.dismiss()
        openQuickPanel(QuickPanel.Mode.LANGUAGE)
    }

    override fun onPopupDismissed() = Unit

    // Password-manager chips never cover an open panel; they come back when it closes.
    private fun syncAutofillVisibility() {
        val show = autofillCount > 0 && strip?.activePanel == Strip.ActivePanel.NONE
        autofill?.visibility = if (show) View.VISIBLE else View.GONE
        strip?.autofillShowing = show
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

    private fun showPanelAnimated(target: View, animate: Boolean) {
        if (animate) {
            target.alpha = 0f
            target.visibility = View.VISIBLE
            target.animate().alpha(1f).setDuration(110L).start()
        } else {
            target.animate().cancel()
            target.alpha = 1f
            target.visibility = View.VISIBLE
        }
    }

    private fun openClipPanel(animate: Boolean = true) {
        val k = keys ?: return
        val p = clipPanel ?: return
        hideSubPanels()
        stripBoxRef?.visibility = View.VISIBLE
        if (composing.isNotEmpty()) {
            currentInputConnection?.finishComposingText()
            composing.clear()
        }
        p.fixedHeight = k.height
        // The clip is in the panel now; Gboard drops the bar's suggestion once it was opened.
        if (recent?.undo == false) recent = null
        strip?.activePanel = Strip.ActivePanel.CLIPBOARD
        refreshClipPanel(resetManage = true)
        k.visibility = View.INVISIBLE
        showPanelAnimated(p, animate)
        refreshStrip()
        syncAutofillVisibility()
    }

    private fun openQuickPanel(mode: QuickPanel.Mode, animate: Boolean = true) {
        val k = keys ?: return
        val q = quickPanel ?: return
        hideSubPanels()
        stripBoxRef?.visibility = View.VISIBLE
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
                prefs.autoCapitalize,
            )
            QuickPanel.Mode.MAC -> q.showMac(macState())
        }
        k.visibility = View.INVISIBLE
        showPanelAnimated(q, animate)
        strip?.activePanel = when (mode) {
            QuickPanel.Mode.LANGUAGE -> Strip.ActivePanel.LANGUAGE
            QuickPanel.Mode.APPEARANCE -> Strip.ActivePanel.APPEARANCE
            QuickPanel.Mode.MAC -> Strip.ActivePanel.MAC
        }
        refreshStrip()
        syncAutofillVisibility()
    }

    private fun macState(): QuickPanel.MacState {
        val text = when {
            !status.paired -> "Not paired"
            status.link == Link.WIFI -> "Connected over Wi-Fi"
            status.link == Link.BLUETOOTH -> "Connected over Bluetooth"
            status.link == Link.SEARCHING -> "Looking for your Mac…"
            status.link == Link.PAUSED -> "Paused"
            else -> "Not connected right now"
        }
        return QuickPanel.MacState(
            paired = status.paired,
            name = status.macName,
            status = text,
            connected = linkTone() == Strip.Tone.GOOD,
            sendCopies = prefs.sendCopies,
        )
    }

    override fun onSendClipboardToMac() {
        val snapshot = runCatching { ContentReader.primaryClip(this) }.getOrNull()
        if (snapshot == null) {
            Toast.makeText(this, "The clipboard is empty", Toast.LENGTH_SHORT).show()
            return
        }
        sendToMac { ContentReader.fromSnapshot(this, snapshot) }
    }

    override fun onSendClipToMac(entry: ClipEntry) {
        val text = entry.text ?: return
        sendToMac { OutgoingItem.text(text) }
    }

    private fun sendToMac(read: () -> OutgoingItem) {
        val controller = CompanionApp.controller(this)
        scope.launch {
            val result = runCatching {
                val item = withContext(Dispatchers.IO) { read() }
                controller.send(item)
            }.getOrNull()
            val message = when (result) {
                SendResult.Sending, SendResult.AlreadyOnMac -> "Sent to your Mac"
                SendResult.Queued -> "Will send when your Mac is back"
                SendResult.WaitingForWifi -> "Will send over Wi-Fi"
                SendResult.TooLarge -> "Too large to send"
                SendResult.NotPaired -> "Pair a Mac in the Frog app first"
                SendResult.Empty, null -> "Nothing to send"
            }
            Toast.makeText(this@FrogKeyboardService, message, Toast.LENGTH_SHORT).show()
        }
    }

    override fun onToggleSendCopies() {
        prefs.sendCopies = !prefs.sendCopies
        quickPanel?.showMac(macState())
    }

    override fun onOpenFrog() {
        closePanel(animate = false)
        openApp(settings = false)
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
        quickPanel?.showAppearance(prefs.themeStyle, prefs.heightPreset, prefs.bottomLift, prefs.numberRow, prefs.autocorrect, prefs.autoCapitalize)
    }

    override fun onToggleAutoCapitalize() {
        prefs.autoCapitalize = !prefs.autoCapitalize
        quickPanel?.showAppearance(prefs.themeStyle, prefs.heightPreset, prefs.bottomLift, prefs.numberRow, prefs.autocorrect, prefs.autoCapitalize)
        updateAutoShift()
    }

    override fun onSwitchSystemKeyboard() {
        languagePopup?.dismiss()
        FrogKeyboard.showPicker(this)
    }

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
        // Gboard keeps the clipboard open after a paste, so several clips can go in one after another.
        refreshStrip()
    }

    override fun onTogglePin(entry: ClipEntry) {
        localClips.togglePin(entry)
        refreshClipPanel()
    }

    override fun onDeleteClip(entry: ClipEntry) {
        deleteClip(entry)
        refreshClipPanel()
        refreshStrip()
    }

    private fun deleteClip(entry: ClipEntry) {
        localClips.delete(entry)
        CompanionApp.controller(this).history.remove(entry.id)
        if (recent?.text == entry.text) recent = null
    }

    override fun onClearUnpinned() {
        localClips.clearUnpinned()
        // Mac clips live in Frog's history; hide every unpinned one from before now in the keyboard.
        toolbarPrefs.clipsClearedAt = System.currentTimeMillis()
        if (recent?.undo == false) recent = null
        clipPanel?.setEditing(false)
        refreshClipPanel()
        refreshStrip()
    }

    override fun onCloseClipPanel() = onBackFromPanel()

    override fun onClipboardHeader(action: Strip.ClipHeaderAction) {
        val p = clipPanel ?: return
        when (action) {
            Strip.ClipHeaderAction.TOGGLE -> {
                toolbarPrefs.clipboardHistory = !toolbarPrefs.clipboardHistory
                p.setEditing(false)
                refreshClipPanel()
            }
            Strip.ClipHeaderAction.EDIT -> {
                p.setEditing(!p.editing)
                syncClipHeader()
            }
            Strip.ClipHeaderAction.PIN -> {
                val chosen = p.selectedEntries().filter { !it.isImage }
                localClips.setPinned(chosen, pinned = !chosen.all { it.pinned })
                p.setEditing(false)
                refreshClipPanel()
            }
            Strip.ClipHeaderAction.DELETE -> {
                p.selectedEntries().forEach(::deleteClip)
                p.setEditing(false)
                refreshClipPanel()
                refreshStrip()
            }
        }
    }

    override fun onEnableClipboard() {
        toolbarPrefs.clipboardHistory = true
        refreshClipPanel()
    }

    override fun onDismissClipTip() {
        toolbarPrefs.clipTipDismissed = true
        refreshClipPanel()
    }

    override fun onClipSelectionChanged(count: Int) {
        strip?.clipSelectedCount = count
        strip?.clipEditing = clipPanel?.editing == true
    }

    private fun hideSubPanels() {
        clipPanel?.apply { animate().cancel(); visibility = View.GONE }
        quickPanel?.apply { animate().cancel(); visibility = View.GONE }
        emoji?.apply { animate().cancel(); visibility = View.GONE }
        featuresMenu?.apply { animate().cancel(); visibility = View.GONE }
        textEditPanel?.apply { animate().cancel(); visibility = View.GONE }
        resizePanel?.apply { animate().cancel(); visibility = View.GONE }
    }

    private fun closePanel(animate: Boolean = true) {
        hideSubPanels()
        val k = keys
        if (k != null) {
            if (animate && k.visibility != View.VISIBLE) {
                k.alpha = 0f
                k.visibility = View.VISIBLE
                k.animate().alpha(1f).setDuration(100L).start()
            } else {
                k.animate().cancel()
                k.alpha = 1f
                k.visibility = View.VISIBLE
            }
        }
        strip?.activePanel = Strip.ActivePanel.NONE
        strip?.toolbarForced = false
        if (clipPanel?.editing == true) clipPanel?.setEditing(false)
        strip?.clipEditing = false
        if (!emojiSearchActive) stripBoxRef?.visibility = View.VISIBLE
        syncAutofillVisibility()
    }

    private fun openEmoji(animate: Boolean = true) {
        val k = keys ?: return
        val e = emoji ?: return
        hideSubPanels()
        if (composing.isNotEmpty()) finishWord(autocorrect = true, separator = "")
        val stripH = stripBoxRef?.height?.takeIf { it > 0 } ?: theme.stripHeight.toInt()
        stripBoxRef?.visibility = View.GONE
        e.fixedHeight = k.height + stripH
        e.open()
        k.visibility = View.INVISIBLE
        showPanelAnimated(e, animate)
        strip?.activePanel = Strip.ActivePanel.EMOJI
    }

    override fun onEmoji(emoji: String) {
        val ic = currentInputConnection ?: return
        correction = null
        doubleSpaceUndo = false
        autoSpace = false
        lastCommittedWord = null
        ic.commitText(emoji, 1)
    }

    override fun onEmojiClose() = onBackFromPanel()

    override fun onEmojiSearchStart() {
        emojiSearchActive = true
        emojiQuery.clear()
        closePanel(animate = false)
        keys?.apply {
            if (layout.name != "letters") {
                layout = Layouts.letters(field, prefs.numberRow, keyLayout, suggestionLanguages, showLanguageKey)
            }
            shift = ShiftState.OFF
        }
        stripBoxRef?.visibility = View.GONE
        emojiSearchBar?.visibility = View.VISIBLE
        refreshEmojiSearch()
    }

    override fun onPickSearchEmoji(emoji: String) {
        prefs.recordEmoji(emoji)
        onEmoji(emoji)
    }

    override fun onClearEmojiSearch() {
        emojiQuery.clear()
        refreshEmojiSearch()
    }

    override fun onCloseEmojiSearch() = exitEmojiSearch(restoreEmojiPanel = true)

    private fun exitEmojiSearch(restoreEmojiPanel: Boolean) {
        if (!emojiSearchActive && emojiSearchBar?.visibility != View.VISIBLE) return
        emojiSearchActive = false
        emojiQuery.clear()
        emojiSearchBar?.visibility = View.GONE
        stripBoxRef?.visibility = View.VISIBLE
        if (restoreEmojiPanel) openEmoji(animate = true) else refreshStrip()
    }

    private fun refreshEmojiSearch() {
        val q = emojiQuery.toString()
        val matches = if (q.isBlank()) {
            prefs.loadEmojiUsage().recentStrip(24)
        } else {
            EmojiData.search(q, limit = 40)
        }
        emojiSearchBar?.update(q, matches)
    }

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
        autofillCount = views.size
        syncAutofillVisibility()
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
        /** How long a fresh phone copy is offered in the bar (Gboard: about a minute). */
        const val CHIP_MS = 60_000L
        /** Clips from the Mac wait in the bar longer: they were sent to this phone on purpose. */
        const val MAC_CHIP_MS = 3 * 60_000L
        /** Gboard's Undo chip after pasting from the bar. */
        const val UNDO_CHIP_MS = 8_000L
        const val CHIP_PREVIEW_CHARS = 160
        val LINK = Regex("^\\s*(https?://|www\\.)", RegexOption.IGNORE_CASE)
    }
}
