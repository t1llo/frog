package xyz.beffa.frog.companion.keyboard

import android.annotation.SuppressLint
import android.content.ClipDescription
import android.content.Intent
import android.content.res.Configuration
import android.inputmethodservice.InputMethodService
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.InputType
import android.view.Choreographer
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
import xyz.beffa.frog.companion.keyboard.glide.GestureDecoder
import xyz.beffa.frog.companion.keyboard.glide.GlideEditor
import xyz.beffa.frog.companion.keyboard.glide.GlideLiveGuess
import xyz.beffa.frog.companion.keyboard.glide.GlideRules
import xyz.beffa.frog.companion.keyboard.glide.GlideSession
import xyz.beffa.frog.companion.protocol.ClipKind
import xyz.beffa.frog.companion.service.CompanionStatus
import xyz.beffa.frog.companion.service.Link
import xyz.beffa.frog.companion.service.SendResult
import xyz.beffa.frog.companion.ui.MainActivity
import xyz.beffa.frog.companion.ui.MainRoute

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
    GlideInput.Listener,
    FeaturesMenu.Listener,
    TextEditPanel.Listener,
    ResizePanel.Listener,
    OneHandedFrame.Rail.Listener,
    LanguagePopup.Listener {

    private lateinit var theme: KeyboardTheme
    private lateinit var prefs: KeyboardPrefs
    private lateinit var toolbarPrefs: ToolbarPrefs
    private var toolbarConfig = ToolbarConfig.DEFAULT
    private lateinit var suggestionEngine: SuggestionEngine
    private lateinit var localClips: LocalClipStore
    private lateinit var sync: ClipSync
    private var audioManager: AudioManager? = null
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
    private var keyboardFrame: KeyboardFrame? = null
    private var clipPanel: ClipPanel? = null
    /** Whether the features menu showing now opened with its tip, so a rebuild reopens it alike. */
    private var menuTipThisOpen = false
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

    /** Emoji search's state: whether it runs, the field's Enter look it replaces, which keys show. */
    private val emojiSearch = EmojiSearchSession()
    private val emojiSearchActive: Boolean get() = emojiSearch.active
    private val emojiQuery = StringBuilder()
    /** Snapshot taken when emoji search starts, so each keystroke only runs the search itself. */
    private var emojiSearchUsage: EmojiUsage = EmojiUsage()
    private var emojiSearchCounts: Map<String, Int> = emptyMap()
    private var emojiSearchChoices: EmojiVariantChoices = EmojiVariantChoices()
    private var emojiSearchTone = SkinTone.NONE
    /** Where the emoji panel's skin-tone popup takes touches, for [onComputeInsets]. */
    private val emojiPopupBounds = android.graphics.Rect()

    // Editor state ---------------------------------------------------------------------------------
    private var field = FieldKind.TEXT
    private var suggestionsOff = false
    private var multiLine = false
    private var enterAction = EditorInfo.IME_ACTION_NONE
    private val composing = StringBuilder()
    /** The word just committed with its context; while set, the strip predicts the next word. */
    private var lastCommittedWord: TypingContext? = null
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
    /** Where the cursor lands after the last delete outside a composing word, until onUpdateSelection reports it; -1 = known. */
    private var tapDeleteCursor = -1
    /** The text before the cursor from the keyboard's own reads, so Delete can remove a whole emoji without a read. */
    private val beforeCursor = BeforeCursorMirror()
    /** Characters after the cursor while the space bar is a trackpad, read once per drag; -1 = unknown. */
    private var cursorRoomAfter = -1
    private val mainHandler = Handler(Looper.getMainLooper())
    private var stripRefreshPosted = false
    private val stripRefresh = Runnable {
        stripRefreshPosted = false
        refreshStrip()
    }
    private var correction: Correction? = null
    private var doubleSpaceUndo = false
    /** Where the double-space period left the cursor ([BeforeCursorMirror.expectedStart]); its undo needs the cursor there. */
    private var doubleSpaceAt = -1
    /** The words before the word being typed; null until read for the current word. */
    private var composingContext: TypingContext? = null
    /** The word being typed is glued to the text before it ("me@gmail"): no autocorrection. */
    private var composingGlued = false
    /** The word being typed follows a space or the field start: deleted back to nothing, the strip predicts there. */
    private var composingAfterSpace = false
    /** The word being typed was taken up again after it was committed: no autocorrection (as LatinIME). */
    private var composingResumed = false
    /** Typed words whose autocorrection the person undid in this session. */
    private val rejectedCorrections = HashSet<String>()
    /** The app asked for no personalised learning (incognito tabs). */
    private var noLearning = false
    /** The question the strip waits for; answers to older ones are dropped. */
    private var stripQuery: SuggestionEngine.Query? = null

    private data class Correction(val typed: String, val corrected: String, val separator: String, val context: TypingContext)

    // Glide typing ---------------------------------------------------------------------------------
    private var glideEngine: GlideEngine? = null
    private val glideSession = GlideSession()
    /** Best guesses while a glide is still in progress, shown live in the strip. */
    private var glideLive: List<String> = emptyList()
    private val glideLiveGuess = GlideLiveGuess()
    private var glideContext: GestureDecoder.Context? = null
    /** Counts glides, so a next-word answer that arrives after its glide ended is dropped. */
    private var glideContextSeq = 0
    /** The words before the glided word, for learning it once it is finished. */
    private var glideWordContext: TypingContext = TypingContext.NONE

    // Clip state -----------------------------------------------------------------------------------
    private var status = CompanionStatus(false, null, Link.OFFLINE)
    private var history: List<HistoryItem> = emptyList()
    /**
     * The newest clip from either side, offered once per copy as Gboard does: until pasted, deleted,
     * replaced, pushed out by an Undo chip or stale ([ClipChipState]). After a tap it turns into
     * Gboard's "Undo" chip for the paste.
     */
    private val clipChip = ClipChipState()
    /** Wakes the strip when its chip changes by itself: a clip expires or a delete's Undo shows up. */
    private val chipTimer = Runnable { stripRefresher.request() }
    /**
     * Caps how long the strip keeps a cursor drag's content while the new position's words are computed:
     * it then shows the new state without them (they follow when ready), never the old words.
     */
    private val stripSettle = Runnable {
        val s = strip
        if (s != null && s.isAttachedToWindow && s.settleCursorDrag()) {
            showSlots(TextRules.StripSlots.EMPTY)
            refreshStripNow()
        }
    }
    /** The debug build's fake Mac link ([KeyboardDemo]); always null in release. */
    private var demoLink: CompanionStatus? = null
    /** The strip is rebuilt once per frame, after a key's edit reached the app ([refreshStrip]). */
    private val stripFrame: Choreographer.FrameCallback = Choreographer.FrameCallback { stripRefresher.frame() }
    private val stripRefresher: FrameCoalescer = FrameCoalescer(
        schedule = { Choreographer.getInstance().postFrameCallback(stripFrame) },
        unschedule = { Choreographer.getInstance().removeFrameCallback(stripFrame) },
        action = { rebuildStrip() },
    )
    /** The focused field as far as the strip cares (password fields get the number row). */
    private var stripField = StripModeRules.FieldInfo(0)
    /** Counts autofill responses and field changes, so a late inflate never shows another field's logins. */
    private var autofillGeneration = 0

    override fun onCreate() {
        super.onCreate()
        prefs = KeyboardPrefs(this)
        toolbarPrefs = ToolbarPrefs(this)
        toolbarConfig = toolbarPrefs.toolbar
        theme = buildTheme()
        suggestionEngine = SuggestionEngine(
            openLexicon = { language -> runCatching { assets.open("dict/$language.dict").use(Lexicon::read) }.getOrNull() },
            store = PrefsHistoryStore(prefs),
            deliver = mainExecutor,
        )
        localClips = LocalClipStore(this)
        audioManager = getSystemService(AudioManager::class.java)
        sync = ClipSync(this) { copy -> onLocalCopy(copy) }
        sync.start()
        runCatching { clipboardManager()?.addPrimaryClipChangedListener(macClipListener) }
        glideEngine = GlideEngine()

        val controller = CompanionApp.controller(this)
        controller.start()
        scope.launch {
            combine(controller.status, controller.history.items) { s, h -> s to h }.collect { (s, h) ->
                val age = h.firstOrNull()?.let { System.currentTimeMillis() - it.timeMillis } ?: Long.MAX_VALUE
                val newestReceived = h.firstOrNull()?.takeIf {
                    it.direction == Direction.RECEIVED && it.id != history.firstOrNull()?.id && age in 0 until ClipChipState.MAC_CHIP_MS
                }
                status = s
                history = h
                if (newestReceived != null && newestReceived.kind == ClipKind.TEXT && !newestReceived.text.isNullOrEmpty()) {
                    clipChip.onMacClip(newestReceived.text, SystemClock.elapsedRealtime() - age)
                }
                refreshStrip()
                when (strip?.activePanel) {
                    Strip.ActivePanel.CLIPBOARD -> refreshClipPanel()
                    Strip.ActivePanel.MAC -> showMacPage()
                    else -> Unit
                }
            }
        }
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(stripRefresh)
        // No strip rebuild after the engines below are closed.
        stripRefresher.cancel()
        strip?.removeCallbacks(chipTimer)
        sync.stop()
        runCatching { clipboardManager()?.removePrimaryClipChangedListener(macClipListener) }
        suggestionEngine.close()
        glideEngine?.close()
        scope.cancel()
        super.onDestroy()
    }

    private fun buildTheme(): KeyboardTheme {
        // One-handed, Gboard shrinks the whole keyboard, bar included: it is laid out for a narrower window.
        val oneHandedWidth = if (oneHandedLayout()) OneHandedGeometry.layoutWidthDp(resources.configuration.screenWidthDp) else null
        // Floating, Gboard's card has a geometry (and a Resize height) of its own ([FloatingGeometry]).
        val floats = floatingPrefs.enabled()
        return KeyboardTheme(
            this, prefs.themeStyle, prefs.heightPreset, prefs.bottomLift, toolbarPrefs.scale(floats), oneHandedWidth,
            resizeLiftDp = toolbarPrefs.resizeLiftDp,
            floating = floats,
        ).apply {
            vibrateEnabled = prefs.vibrate
        }
    }

    private fun appearanceKey(config: Configuration = resources.configuration): String {
        val night = config.uiMode and Configuration.UI_MODE_NIGHT_MASK
        val style = prefs.themeStyle
        // A "My themes" slot can be reused for new colours, so its colours are part of the key too.
        val mine = if (style.isMine) MyThemeStore(this).get(style)?.encode().orEmpty() else ""
        return "$night|${style.id}$mine|${prefs.heightPreset.id}|${prefs.bottomLift.id}|${toolbarPrefs.scale(floatingPrefs.enabled())}|${oneHandedLayout()}" +
            "|${toolbarPrefs.resizeLiftDp}|${floatingPrefs.enabled()}"
    }

    override fun onCreateInputView(): View {
        // A new input view starts on the keys: a search in progress ends (and restores the old keys'
        // Enter, which rebuildInputView carries over; a system rebuild restarts the input anyway).
        exitEmojiSearch(restoreEmojiPanel = false)
        theme = buildTheme()
        appliedAppearanceKey = appearanceKey()
        floating = floatingPrefs.load(landscape())
        val keyboard = KeyboardView(this, theme, this)
        val stripView = Strip(this, theme, this).apply { floatingOn = floating.enabled }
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
        keyboard.glide.listener = this
        keys = keyboard
        strip = stripView
        emojiSearchBar = searchBar
        clipPanel = clips
        quickPanel = quick
        emoji = emojiPanel
        // The emoji catalog loads in the background, once per process; the strip then gains its emoji.
        if (EmojiData.catalogOrNull() == null) EmojiData.prepare(this) { refreshStrip() }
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
        }
        // Password-manager chips sit on the strip's content row between left grid and right clipboard pill.
        val stripBox = FrameLayout(this).apply {
            addView(stripView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(autofillRow, AutofillRow.layoutParams(theme))
        }
        stripBoxRef = stripBox
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(stripBox, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(body, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        // One-handed mode narrows the whole column (bar, keys, panels) and adds Gboard's control rail.
        // It never combines with the floating keyboard.
        val frame = OneHandedFrame(this, theme, column, body, this).apply {
            side = if (floating.enabled) OneHandedSide.OFF else toolbarPrefs.oneHanded
        }
        oneHandedFrame = frame
        // The keyboard itself (the language popup covers only it, never the headroom band over the app).
        val panel = FrameLayout(this).apply {
            setBackgroundColor(theme.background)
            addView(frame, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(popup, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        }
        // Floating: the same keyboard on Gboard's rounded card, with the drag handle under it.
        val shown: View = if (floating.enabled) FloatingCard(this, theme, panel) else panel
        return KeyboardFrame(this, theme, shown, overlay, floating.takeIf { it.enabled }).apply {
            keyboardFrame = this
            floatingListener = floatingCallbacks
            searchView = searchBar
            above = menu
            menu.aboveHost = this
            // Resize lies over the live keyboard (bar and keys), so the frame holds it, not the body.
            resizeOverlay = resize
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
                if (isFloating) {
                    // The card floats above the navigation bar instead of padding the keyboard down to it.
                    bottomInset = maxOf(systemNav, theme.dp(48f).toInt())
                    if (panel.paddingBottom != 0) panel.setPadding(0, 0, 0, 0)
                    return
                }
                // OEM ROMs (e.g. OxygenOS/ColorOS Android 17) place the IME collapse chevron & keyboard
                // switcher in a ~48dp bar even when navigationBars inset only reports 16dp.
                val bottom = KeyboardLift.bottomPaddingPx(systemNav, theme.dp(48f).toInt(), theme.extraBottomPx)
                if (panel.paddingBottom != bottom) panel.setPadding(0, 0, 0, bottom)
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
            applyFloatingWindow()
        }
    }

    override fun onWindowShown() {
        super.onWindowShown()
        // Hiding the keyboard ended Resize, keeping its changes (Gboard): a leftover overlay goes.
        endResize()
        applySystemBarsAppearance()
        applyImeNavButtons()
    }

    private fun applySystemBarsAppearance() {
        val w = window?.window ?: return
        // Floating, the window spans the screen: its bar must not paint a keyboard band over the app.
        val bars = NavBarLook.of(keyboardFrame?.isFloating == true, theme.background, theme.dark, systemDark())
        @Suppress("DEPRECATION")
        w.navigationBarColor = bars.color
        if (Build.VERSION.SDK_INT >= 29) {
            w.isNavigationBarContrastEnforced = false
        }
        WindowInsetsControllerCompat(w, w.decorView).isAppearanceLightNavigationBars = bars.lightIcons
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (keys != null && appearanceKey(newConfig) != appliedAppearanceKey) {
            rebuildInputView(reopenPanel = strip?.activePanel ?: Strip.ActivePanel.NONE)
        }
    }

    private fun rebuildInputView(reopenPanel: Strip.ActivePanel = Strip.ActivePanel.NONE) {
        // End an emoji search first, so the field's Enter look (not the search key's) carries over.
        exitEmojiSearch(restoreEmojiPanel = false)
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
                    Strip.ActivePanel.EMOJI -> openEmoji(animate = false)
                    Strip.ActivePanel.MENU -> openMenu(animate = false, reopen = true)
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

    /**
     * The floating keyboard needs a window as tall as the screen, and so does emoji search (its scrim
     * dims the app); the docked one wraps the keyboard.
     */
    override fun onConfigureWindow(win: android.view.Window, isFullscreen: Boolean, isCandidatesOnly: Boolean) {
        super.onConfigureWindow(win, isFullscreen, isCandidatesOnly)
        if ((floating.enabled || emojiSearchActive) && !isFullscreen) {
            win.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        }
    }

    /** Emoji search starts or ends: the window spans the screen while it shows (see [onConfigureWindow]). */
    private fun applyEmojiSearchWindow() {
        val w = window?.window ?: return
        val tall = (floating.enabled || emojiSearchActive) && !isFullscreenMode
        val height = if (tall) ViewGroup.LayoutParams.MATCH_PARENT else ViewGroup.LayoutParams.WRAP_CONTENT
        if (w.attributes.height != height) w.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, height)
    }

    /**
     * The input view is taller than the keyboard (see [KeyboardFrame]): report the keyboard's own top
     * edge, so apps resize to it and taps in the transparent band above it reach the app. Floating,
     * the app keeps its whole window and only the card (and a popup outside it) takes touches.
     * The emoji panel's skin-tone popup takes touches where it rises over the app, and emoji search
     * takes the whole window (a tap on its scrim ends it), while apps keep laying out to the keyboard.
     */
    override fun onComputeInsets(outInsets: InputMethodService.Insets) {
        super.onComputeInsets(outInsets)
        if (isFullscreenMode) return
        val frame = keyboardFrame ?: return
        // While the search or the skin-tone popup shows, the whole window takes touches: a tap on the
        // scrim ends the search, and one anywhere off the popup (also over the app) only closes it.
        val modal = frame.searching || frame.popupBoundsInWindow(emojiPopupBounds)
        if (frame.isFloating) {
            computeFloatingInsets(frame, outInsets)
            if (modal) outInsets.touchableInsets = InputMethodService.Insets.TOUCHABLE_INSETS_FRAME
            return
        }
        val top = frame.keyboardTopInWindow()
        if (top < 0) return
        outInsets.contentTopInsets = top
        outInsets.visibleTopInsets = top
        if (modal) outInsets.touchableInsets = InputMethodService.Insets.TOUCHABLE_INSETS_FRAME
    }

    private fun computeFloatingInsets(frame: KeyboardFrame, outInsets: InputMethodService.Insets) {
        val windowBottom = if (frame.height > 0) frame.bottomInWindow() else window?.window?.decorView?.height ?: return
        val plan = floatingInsets
        plan.reset(windowBottom)
        if (frame.cardBoundsInWindow(floatingBox)) plan.addTouchable(floatingBox[0], floatingBox[1], floatingBox[2], floatingBox[3])
        val popup = languagePopup
        if (popup != null && popup.showing && popup.isShown) {
            popup.getLocationInWindow(floatingBox)
            plan.addTouchable(floatingBox[0], floatingBox[1], floatingBox[0] + popup.width, floatingBox[1] + popup.height)
        }
        outInsets.contentTopInsets = plan.contentTop
        outInsets.visibleTopInsets = plan.visibleTop
        outInsets.touchableInsets = InputMethodService.Insets.TOUCHABLE_INSETS_REGION
        outInsets.touchableRegion.setEmpty()
        for (i in 0 until plan.count) {
            outInsets.touchableRegion.op(plan.left(i), plan.top(i), plan.right(i), plan.bottom(i), android.graphics.Region.Op.UNION)
        }
    }

    /** Number and phone fields show only the pad, like Gboard, unless a clip or login is waiting. */
    private fun updatePadStrip() {
        val box = stripBoxRef ?: return
        val s = strip
        val padOnly = s != null && StripModeRules.collapses(s.mode, pad = keys?.layout?.standalonePad == true)
        val height = if (padOnly) 0 else ViewGroup.LayoutParams.WRAP_CONTENT
        keyboardFrame?.padShadow = padOnly
        val lp = box.layoutParams ?: return
        if (lp.height != height) {
            lp.height = height
            box.layoutParams = lp
        }
    }

    // region editor lifecycle

    override fun onStartInputView(info: EditorInfo, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        if (appearanceKey() != appliedAppearanceKey) {
            setInputView(onCreateInputView())
        }
        stripField = StripModeRules.FieldInfo(info.inputType)
        // The clip on offer follows into the new field (Gboard); an Undo stays with the old one.
        clipChip.onNewField()
        strip?.removeCallbacks(stripSettle)
        strip?.resetHold()
        demoLink = KeyboardDemo.status(this)
        KeyboardDemo.takeMacClip(this)?.let { clipChip.onMacClip(it, SystemClock.elapsedRealtime()) }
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
        beforeCursor.restart(selStart, selEnd)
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
        glideSession.clear()
        glideLive = emptyList()
        exitEmojiSearch(restoreEmojiPanel = false)

        keyLayout = prefs.keyLayout
        suggestionLanguages = prefs.suggestionLanguages
        startSuggestions(info)

        val enterLook = when {
            multiLine && enterAction in listOf(EditorInfo.IME_ACTION_NONE, EditorInfo.IME_ACTION_UNSPECIFIED) -> EnterLook.NEWLINE
            enterAction == EditorInfo.IME_ACTION_SEARCH -> EnterLook.SEARCH
            enterAction == EditorInfo.IME_ACTION_SEND -> EnterLook.SEND
            enterAction == EditorInfo.IME_ACTION_NEXT -> EnterLook.NEXT
            enterAction == EditorInfo.IME_ACTION_PREVIOUS -> EnterLook.PREVIOUS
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
        offerSystemClip()
        refreshStripNow()
    }

    private fun applyKeyboardConfig(layoutName: String, enterLook: EnterLook, shift: ShiftState) {
        theme.vibrateEnabled = prefs.vibrate
        keys?.apply {
            this.locale = primaryLanguage.locale
            this.vibrateEnabled = prefs.vibrate
            lettersLayout = lettersPage()
            layout = when (field) {
                FieldKind.NUMBER -> Layouts.numbers(phone = false)
                FieldKind.PHONE -> Layouts.numbers(phone = true)
                else -> when (layoutName) {
                    "symbols" -> emojiSearch.symbols(field, showLanguageKey)
                    "more" -> emojiSearch.moreSymbols(field, showLanguageKey)
                    "numbers" -> Layouts.numbers(phone = false, allowReturnToLetters = true)
                    else -> lettersPage()
                }
            }
            this.enterLook = enterLook
            spaceLabel = SuggestionLanguage.spaceLabel(suggestionLanguages)
            spaceLongPressAvailable = languageCardOnSpace
            this.shift = shift
            // A new field opens on the letters; a rebuilt view reopening a symbols page keeps its state.
            if (layout.name != "symbols" && layout.name != "more") symbolReturn.onLeaveSymbols()
        }
        updatePadStrip()
        updateGlide()
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        keys?.cancelAll()
        languagePopup?.dismiss()
        // The field's logins go with it; one still inflating is dropped when it arrives.
        autofillGeneration++
        showAutofill(emptyList())
        clipChip.endDeleteRun()
        composing.clear()
        lastCommittedWord = null
        shiftHeld = false
        suggestionEngine.flush()
        super.onFinishInputView(finishingInput)
    }

    override fun onUpdateSelection(oldSelStart: Int, oldSelEnd: Int, newSelStart: Int, newSelEnd: Int, candidatesStart: Int, candidatesEnd: Int) {
        super.onUpdateSelection(oldSelStart, oldSelEnd, newSelStart, newSelEnd, candidatesStart, candidatesEnd)
        // Whether the keyboard followed its own edits up to here, so a report elsewhere is someone else's move.
        val tracked = beforeCursor.tracking
        val report = beforeCursor.onSelection(newSelStart, newSelEnd, candidatesStart, candidatesEnd)
        if (report == SelectionReport.BELATED) {
            // The editor is still catching up with the keyboard's own edits (fast typing: "love " reported
            // after "p" started the next word). Nothing moved but them: the word being typed, the pick's
            // space, the predictions and a delete's Undo all stay, and the cursor is where they lead.
            selStart = beforeCursor.expectedStart
            selEnd = beforeCursor.expectedEnd
            if (textEditPanel?.visibility == View.VISIBLE) syncTextEdit()
            return
        }
        selStart = newSelStart
        selEnd = newSelEnd
        val foreign = report == SelectionReport.FOREIGN
        if (autoSpace && composing.isEmpty()) {
            // The space after a picked word stays replaceable only while the cursor stays after it. After
            // an edit the keyboard did not follow, the pick's own report is the only one expected.
            autoSpaceReports++
            if (if (tracked) foreign else autoSpaceReports > 1) autoSpace = false
        }
        if (tapDeleteCursor >= 0 && newSelEnd <= tapDeleteCursor) tapDeleteCursor = -1
        if (report.endsComposing(composing.isNotEmpty(), newSelStart, newSelEnd, candidatesStart, candidatesEnd)) {
            currentInputConnection?.finishComposingText()
            beforeCursor.composingFinished()
            composing.clear()
            glideSession.clear()
            lastCommittedWord = null
            correction = null
            doubleSpaceUndo = false
            autoSpace = false
            refreshStrip()
        } else if (foreign && (newSelStart != oldSelStart || newSelEnd != oldSelEnd)) {
            // The keyboard's own edits keep a double-space period's undo and already set the next word's
            // context; only a move elsewhere ends the one and re-reads the other.
            doubleSpaceUndo = false
            if (composing.isEmpty() && lastCommittedWord != null) recheckNextWordContext(newSelStart, newSelEnd)
        }
        // The cursor left where the deletes put it (a tap in the app, a selection, the field cleared):
        // their Undo goes. A swipe across Delete selects the words it takes, so it is left alone.
        if (swipeDeleteAnchorEnd < 0 && clipChip.deleteUndo.onSelection(newSelStart, newSelEnd, SystemClock.elapsedRealtime())) {
            refreshStrip()
        }
        // A glided word is finished text: only the session can tell the cursor has left it.
        if (composing.isEmpty() && glideSession.selectionChanged(newSelStart, newSelEnd)) refreshStrip()
        if (pendingRecomposeAfterDelete) {
            pendingRecomposeAfterDelete = false
            tryRecomposeWordBeforeCursor()
        }
        if (composing.isEmpty()) updateAutoShift()
        if (textEditPanel?.visibility == View.VISIBLE) syncTextEdit()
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
        val backToLetters = symbolReturn.onTyped(text)
        if (emojiSearchActive) {
            emojiQuery.append(text)
            refreshEmojiSearch()
            if (!shiftHeld && keys?.shift == ShiftState.ON) keys?.shift = ShiftState.OFF
            return
        }
        val ic = currentInputConnection ?: return
        strip?.toolbarForced = false
        val glideBatch = settleGlide(text)
        // Typing ends a paste's Undo; the clip on offer waits behind the suggestions, as on Gboard.
        clipChip.onInput()
        correction = null
        doubleSpaceUndo = false
        val isWord = text.length == 1 && TextRules.isWordChar(text[0]) && field != FieldKind.NUMBER && field != FieldKind.PHONE
        if (isWord && !suggestionsOff && field != FieldKind.PASSWORD) {
            if (composing.isEmpty()) startWord()
            lastCommittedWord = null
            composing.append(text)
            ic.setComposingText(composingText(composing), 1)
            beforeCursor.composing(composing.length)
        } else {
            if (composing.isEmpty()) beforeCursor.notComposing()
            if (TextRules.attachesToWord(text)) separatorAfterUncomposedWord(ic)
            ic.beginBatchEdit()
            // The mirror says whether the pick's space is still there; only when it knows nothing is one char read.
            if (autoSpace && TextRules.attachesToWord(text) &&
                (beforeCursor.known()?.endsWith(" ") ?: (ic.getTextBeforeCursor(1, 0)?.toString() == " "))
            ) {
                ic.deleteSurroundingText(1, 0)
                ic.commitText("$text ", 1)
                beforeCursor.committed("$text ", deletedBefore = 1)
                autoSpace = true
                autoSpaceReports = 0
            } else {
                if (composing.isNotEmpty()) {
                    val punctuation = TextRules.attachesToWord(text)
                    finishWord(autocorrect = punctuation, separator = "", readContext = false, endsOffer = punctuation)
                }
                ic.commitText(text, 1)
                beforeCursor.committed(text)
                autoSpace = false
            }
            ic.endBatchEdit()
            lastCommittedWord = null
        }
        if (glideBatch) ic.endBatchEdit()
        // Keep Shift ON while physically held (chorded typing); drop after 1 letter on tap.
        if (!shiftHeld && keys?.shift == ShiftState.ON) keys?.shift = ShiftState.OFF
        if (!isWord) updateAutoShift()
        refreshStrip()
        if (backToLetters) returnToLetters()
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
        clipChip.endDeleteRun()
        if (settleGlide(null)) ic.endBatchEdit()
        correction = null
        doubleSpaceUndo = false
        val now = SystemClock.elapsedRealtime()
        ic.beginBatchEdit()
        if (composing.isNotEmpty()) {
            finishWord(autocorrect = true, separator = " ")
        } else {
            beforeCursor.notComposing()
            // Read once when the mirror knows nothing; the mirror keeps the read for the keys after this one.
            val before = beforeCursor.known() ?: ic.getTextBeforeCursor(CONTEXT_CHARS, 0)
                ?.also { beforeCursor.remember(it, CONTEXT_CHARS, beforeCursor.expectedStart) } ?: ""
            separatorAfterUncomposedWord(ic, before)
            if (prefs.doubleSpacePeriod && !suggestionsOff && TouchRules.isDoubleSpace(now, lastSpaceAt) && TextRules.doubleSpaceMakesPeriod(before)) {
                ic.deleteSurroundingText(1, 0)
                ic.commitText(". ", 1)
                beforeCursor.committed(". ", deletedBefore = 1)
                doubleSpaceUndo = true
                doubleSpaceAt = beforeCursor.expectedStart
                lastCommittedWord = TypingContext.START
            } else {
                lastCommittedWord = TextRules.typingContext("$before ")
                ic.commitText(" ", 1)
                beforeCursor.committed(" ")
            }
        }
        ic.endBatchEdit()
        autoSpace = false
        lastSpaceAt = now
        // Gboard rule: Space on a symbols page returns to letters once a symbol was typed there.
        val k = keys
        if (symbolReturn.shouldReturnOnSeparator()) returnToLetters()
        if (!shiftHeld && k?.shift == ShiftState.ON) k.shift = ShiftState.OFF
        updateAutoShift()
        refreshStrip()
    }

    /**
     * Ends the word being typed: applies a confident correction, commits it and [separator]. [readContext]
     * false (on the key path) corrects only when the word's context is known without an editor read.
     * [endsOffer]: a separator follows the word (Space, punctuation, Enter), which ends the clip on offer
     * as on Gboard; a word only finished before something else (the emoji panel, a glide, a chip paste)
     * leaves the offer alone.
     */
    private fun finishWord(
        autocorrect: Boolean,
        separator: String,
        readContext: Boolean = true,
        endsOffer: Boolean = separator.isNotEmpty(),
    ) {
        val ic = currentInputConnection ?: return
        val typed = composing.toString()
        composing.clear()
        if (typed.isEmpty()) {
            if (separator.isNotEmpty()) {
                ic.commitText(separator, 1)
                beforeCursor.committed(separator)
            }
            return
        }
        val fix = if (autocorrect && prefs.autocorrect && !suggestionsOff) {
            computeAutoCorrection(typed, readContext)
        } else {
            null
        }
        val final = fix ?: typed
        ic.commitText(final + separator, 1)
        beforeCursor.committed(final + separator)
        if (endsOffer) clipChip.onWordCommitted()
        val context = composingContext ?: TypingContext.NONE
        lastCommittedWord = if (separator == " ") context.then(final) else null
        if (fix != null) correction = Correction(typed, fix, separator, context)
        learn(final, context)
    }

    override fun onDelete(repeat: Int) {
        // Delete takes one character (one whole emoji) per call, tap or held repeat: Gboard never speeds up to words.
        val first = TouchRules.isFirstOfPress(repeat)
        tapDeleteCursor = -1
        if (emojiSearchActive) {
            if (emojiQuery.isNotEmpty()) {
                emojiQuery.setLength((emojiQuery.length - Graphemes.lastLength(emojiQuery)).coerceAtLeast(0))
                refreshEmojiSearch()
            }
            return
        }
        val ic = currentInputConnection ?: return
        strip?.toolbarForced = false
        // The editor may not have reported the keyboard's latest edits yet (fast typing): delete where they
        // leave the cursor, not where the last report put it.
        if (beforeCursor.tracking) {
            selStart = beforeCursor.expectedStart
            selEnd = beforeCursor.expectedEnd
        }
        // A press's first delete (a tap, or a hold's first repeat) takes a glided word whole.
        if (deleteGlidedWord(if (first) 0 else repeat)) return
        autoSpace = false
        lastCommittedWord = null

        // Backspace right after a double-space period puts back the two spaces that were typed (Gboard, LatinIME).
        if (first && doubleSpaceUndo) {
            doubleSpaceUndo = false
            lastSpaceAt = 0L
            // Only with the cursor still right after the ". ": an edit since (a pasted clip) moved it.
            val still = !beforeCursor.tracking || beforeCursor.expectedStart == doubleSpaceAt
            if (still && (beforeCursor.at(selStart, selEnd)?.endsWith(". ") ?: (ic.getTextBeforeCursor(2, 0)?.toString() == ". "))) {
                ic.beginBatchEdit()
                ic.deleteSurroundingText(2, 0)
                ic.commitText(TouchRules.DOUBLE_SPACE_REVERT, 1)
                ic.endBatchEdit()
                beforeCursor.replaced(". ", TouchRules.DOUBLE_SPACE_REVERT)
                updateAutoShift()
                requestStripRefresh()
                return
            }
        }
        doubleSpaceUndo = false

        // Delete right after an autocorrection brings back what you typed (with its space, like Gboard),
        // counts it once and leaves that word alone for the rest of the session.
        val undo = correction
        correction = null
        if (first && undo != null) {
            val expected = undo.corrected + undo.separator
            val mirrored = beforeCursor.at(selStart, selEnd)
            if (mirrored?.endsWith(expected) ?: (ic.getTextBeforeCursor(expected.length, 0)?.toString() == expected)) {
                ic.beginBatchEdit()
                ic.deleteSurroundingText(expected.length, 0)
                ic.commitText(undo.typed + undo.separator, 1)
                ic.endBatchEdit()
                // Same length, so the cursor ends where it was: the mirror must learn the text changed.
                beforeCursor.replaced(expected, undo.typed + undo.separator)
                rejectedCorrections.add(UserHistory.keyOf(undo.typed))
                if (learning()) {
                    suggestionEngine.unlearn(undo.corrected, undo.context)
                    learn(undo.typed, undo.context)
                }
                requestStripRefresh()
                return
            }
        }
        if (composing.isNotEmpty()) {
            val end = composing.length
            val cut = end - Graphemes.lastLength(composing)
            // The word being typed went entirely: a whole word is gone.
            recordDelete(composing.substring(cut, end), held = repeat > 0, wordGone = cut == 0)
            composing.setLength(cut)
            ic.setComposingText(composingText(composing), 1)
            beforeCursor.composing(composing.length)
            if (composing.isEmpty()) {
                // Deleted back to nothing: the strip predicts the word after the text before it, as Gboard
                // does ("are you " -> I, doing, in), or shows its toolbar at a sentence start ("Hi. ").
                lastCommittedWord = contextBeforeEmptiedWord()
                updateAutoShift()
            }
            requestStripRefresh()
            return
        }
        beforeCursor.notComposing()
        if (selEnd > selStart) {
            tapDeleteCursor = selStart
            // A selection was cut, not deleted by the run: Gboard offers no Undo for it.
            clipChip.endDeleteRun()
            ic.commitText("", 1)
            beforeCursor.selectionDeleted()
        } else {
            // One whole emoji (👍🏽, 🇨🇭, 👨‍👩‍👧‍👦) or one character, deleted synchronously so the cursor and
            // selection stay in sync (no async KEYCODE_DEL race). The text before the cursor comes from
            // the mirror of the keyboard's own earlier reads while it is current, so a Delete tap rarely
            // waits on an editor read; otherwise it is read once here.
            val mirrored = beforeCursor.at(selStart, selEnd)
            val before = mirrored ?: ic.getTextBeforeCursor(GRAPHEME_LOOKBACK, 0)
            val count = if (before != null) Graphemes.lastLength(before) else 0
            // A swipe on the next press, before the editor reports this delete, anchors where it leaves the cursor.
            if (selStart > 0) tapDeleteCursor = (selStart - count.coerceAtLeast(1)).coerceAtLeast(0)
            if (before == null || count == 0 || !ic.deleteSurroundingText(count, 0)) {
                beforeCursor.clear()
                clipChip.endDeleteRun()
                sendDownUpKeyEvents(KeyEvent.KEYCODE_DEL)
            } else {
                recordDelete(
                    before.subSequence(before.length - count, before.length),
                    held = repeat > 0,
                    wordGone = DeleteUndo.reachesWordStart(before, count, atFieldStart = selStart - count <= 0),
                )
                if (mirrored != null) beforeCursor.deleted(count) else beforeCursor.deleted(before, count, GRAPHEME_LOOKBACK)
            }
        }
        updateAutoShift()
        requestStripRefresh()
    }

    /**
     * Keeps what a delete removed for Gboard's Undo chip ([DeleteUndo]): [held] says a repeat of a held
     * Delete took it (taps never offer Undo), [wordGone] that it reached a word's start. Never in
     * passwords (no copy of them is kept) or on the pads.
     */
    private fun recordDelete(
        removed: CharSequence,
        held: Boolean,
        wordGone: Boolean,
        cursorBefore: Int = selStart.takeIf { it == selEnd } ?: -1,
    ) {
        if (!deleteUndoAllowed()) return
        clipChip.deleteUndo.record(removed, SystemClock.elapsedRealtime(), held = held, wordGone = wordGone, cursorBefore = cursorBefore)
    }

    private fun deleteUndoAllowed(): Boolean = field != FieldKind.PASSWORD && StripModeRules.deleteUndoAllowed(stripField.inputType)

    override fun canDeleteBeforeCursor(): Boolean =
        if (emojiSearchActive) emojiQuery.isNotEmpty() else composing.isNotEmpty() || selEnd > selStart || selStart > 0

    /** Gboard-style non-destructive swipe-delete: highlights N words while dragging left/right. */
    override fun onDeleteSwipeUpdate(wordCount: Int) {
        val ic = currentInputConnection ?: return
        if (swipeDeleteAnchorEnd < 0) {
            // The press that started this swipe deleted nothing (Delete acts on release or from its
            // repeat), so the swipe takes exactly the highlighted words before the cursor: where the
            // keyboard's own edits leave it, even before the editor reports them.
            val anchor = when {
                beforeCursor.tracking -> beforeCursor.expectedEnd
                tapDeleteCursor >= 0 -> tapDeleteCursor
                else -> selEnd.coerceAtLeast(selStart)
            }
            tapDeleteCursor = -1
            if (composing.isNotEmpty()) {
                ic.finishComposingText()
                composing.clear()
            }
            swipeDeleteAnchorEnd = anchor
            swipeDeleteBeforeText = ic.getTextBeforeCursor(SWIPE_DELETE_LOOKBEHIND, 0)?.toString().orEmpty()
            swipeDeleteSpan = 0
        }
        // The swipe selects and deletes text the mirror does not follow.
        beforeCursor.clear()
        val span = TouchRules.spanForWordsFromEnd(swipeDeleteBeforeText, wordCount)
        swipeDeleteSpan = span
        val start = (swipeDeleteAnchorEnd - span).coerceAtLeast(0)
        ic.setSelection(start, swipeDeleteAnchorEnd)
    }

    override fun onDeleteSwipeCommit(commit: Boolean) {
        val ic = currentInputConnection
        val anchor = swipeDeleteAnchorEnd
        val span = swipeDeleteSpan
        val swiped = swipeDeleteBeforeText.let { if (commit && span in 1..it.length) it.substring(it.length - span) else null }
        swipeDeleteAnchorEnd = -1
        swipeDeleteBeforeText = ""
        swipeDeleteSpan = 0
        if (ic == null) return
        beforeCursor.clear()
        if (commit && span > 0) {
            if (anchor >= 0) {
                ic.commitText("", 1)
            } else {
                ic.deleteSurroundingText(span, 0)
            }
            lastCommittedWord = null
            autoSpace = false
            correction = null
            // The swiped words join the run: Gboard then offers Undo for all of them.
            if (swiped != null && deleteUndoAllowed()) {
                clipChip.deleteUndo.swiped(swiped, SystemClock.elapsedRealtime(), cursorBefore = if (anchor >= 0) anchor else selStart)
            }
        } else if (anchor >= 0) {
            ic.setSelection(anchor, anchor)
        }
        // The swipe was the press: a swipe called off ends it like a lift.
        clipChip.deleteUndo.released(SystemClock.elapsedRealtime())
        updateAutoShift()
        requestStripRefresh()
    }

    override fun onDeleteRelease() {
        // A held Delete's Undo shows once the finger is up and the deleting has settled: wake the strip for it.
        if (clipChip.deleteUndo.released(SystemClock.elapsedRealtime())) refreshStrip()
        // Defer recomposing until onUpdateSelection confirms the post-delete cursor position, preventing +1 offset bugs.
        if (suggestionsOff || composing.isNotEmpty()) return
        pendingRecomposeAfterDelete = true
    }

    private fun tryRecomposeWordBeforeCursor() {
        if (suggestionsOff || composing.isNotEmpty() || selStart != selEnd || selStart <= 0) return
        val ic = currentInputConnection ?: return
        val after = ic.getTextAfterCursor(1, 0)
        if (!after.isNullOrEmpty() && TextRules.isWordChar(after[0])) return
        val word = TextRules.wordBefore(beforeCursor.at(selStart, selEnd) ?: ic.getTextBeforeCursor(48, 0) ?: return)
        if (word.isEmpty() || word.length > 40) return
        if (ic.setComposingRegion(selStart - word.length, selStart)) {
            beforeCursor.recomposed(word.length)
            composing.append(word)
            composingContext = null
            composingAfterSpace = false
            composingResumed = true
            refreshStrip()
        }
    }

    override fun onEnter() {
        if (emojiSearchActive) {
            // Gboard's search key inserts the best match and stays in the search.
            emojiSearchBar?.topResult?.let(::onPickSearchEmoji)
            return
        }
        val ic = currentInputConnection ?: return
        strip?.toolbarForced = false
        clipChip.endDeleteRun()
        if (settleGlide(null)) ic.endBatchEdit()
        correction = null
        doubleSpaceUndo = false
        autoSpace = false
        lastCommittedWord = null
        separatorAfterUncomposedWord(ic)
        if (composing.isNotEmpty()) finishWord(autocorrect = true, separator = "", endsOffer = true)
        // Only "no action" types a newline; Previous, Next, Go… are performed (Previous used to type "\n").
        if (EditorActions.entersNewline(enterAction)) {
            sendKeyChar('\n')
        } else {
            ic.performEditorAction(enterAction)
        }
        // What the editor makes of Enter is its own: the next word reads its context.
        beforeCursor.clear()
        // Return to letters on Enter from a symbols page once a symbol was typed there.
        if (symbolReturn.shouldReturnOnSeparator()) returnToLetters()
        updateAutoShift()
        refreshStrip()
    }

    override fun onShift(state: ShiftState, held: Boolean) {
        // KeyTouchMachine decides tap, double-tap lock and chord; while held, typed letters keep Shift on.
        shiftHeld = held
        keys?.shift = state
    }

    override fun onSymbolChordEnd() {
        val k = keys ?: return
        val onSymbols = k.layout.name == "symbols" || k.layout.name == "more"
        returnToLetters()
        if (onSymbols) updateAutoShift()
    }

    /** The letters page: the field's, or the search keyboard while searching emoji ([EmojiSearchSession]). */
    private fun lettersPage(): KeyboardLayout =
        emojiSearch.letters(field, prefs.numberRow, keyLayout, suggestionLanguages, showLanguageKey)

    /** Space and Enter return from a symbols page only once a symbol was typed there (LatinIME's switch states). */
    private val symbolReturn = SymbolReturn(
        chordHeld = { keys?.isSymbolKeyHeld == true },
        showingSymbols = { keys?.layout?.name.let { it == "symbols" || it == "more" } },
    )

    /** Back to the letters from a symbols page: after a symbol and Space/Enter, a switch-back character, or a ?123 chord. */
    private fun returnToLetters() {
        symbolReturn.onLeaveSymbols()
        val k = keys ?: return
        if (k.layout.name == "symbols" || k.layout.name == "more") {
            k.layout = lettersPage()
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
            KeyType.TO_SYMBOLS -> k.setLayoutPreservingTouches(emojiSearch.symbols(field, showLanguageKey))
            KeyType.TO_MORE_SYMBOLS -> k.layout = emojiSearch.moreSymbols(field, showLanguageKey)
            KeyType.TO_NUMBERS -> k.layout = Layouts.numbers(phone = false, allowReturnToLetters = true)
            else -> k.layout = lettersPage()
        }
        if (type == KeyType.TO_SYMBOLS || type == KeyType.TO_MORE_SYMBOLS) symbolReturn.onEnterSymbols() else symbolReturn.onLeaveSymbols()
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
            beforeCursor.committed(composing)
            composing.clear()
        }
        val rotated = ordered
        suggestionLanguages = rotated
        prefs.suggestionLanguages = rotated
        syncLexicons()
        updateGlide()
        keys?.apply {
            locale = primaryLanguage.locale
            spaceLabel = SuggestionLanguage.spaceLabel(suggestionLanguages)
            if (layout.name == "letters") {
                layout = lettersPage()
            }
        }
        refreshStrip()
    }

    /** Loads the active languages' dictionaries ahead of the first keystroke. */
    private fun syncLexicons() {
        if (suggestionsOff) return
        suggestionEngine.prepare(suggestionLanguages.map { it.id }, keyLayout)
    }

    override fun onCursorDragStart() {
        // One read per trackpad drag instead of one per step: how far the cursor may still go right.
        cursorRoomAfter = currentInputConnection?.getTextAfterCursor(CURSOR_LOOKAHEAD, 0)?.length ?: -1
        // Gboard keeps the strip's words for the whole drag: no rebuild, and a late answer is dropped.
        strip?.removeCallbacks(stripSettle)
        strip?.holdForCursorDrag()
        stripQuery = null
    }

    override fun onCursorDragEnd() {
        cursorRoomAfter = -1
        // Then the strip for the new cursor position, in one frame: rebuilt now, it keeps the drag's
        // content only while words it needs are computed, at most until stripSettle.
        val s = strip ?: return
        if (s.releaseCursorDrag()) {
            s.postDelayed(stripSettle, StripModeRules.SETTLE_MS)
            refreshStripNow()
        }
    }

    override fun onCursor(delta: Int) {
        val ic = currentInputConnection ?: return
        clipChip.endDeleteRun()
        beforeCursor.clear()
        if (composing.isNotEmpty()) {
            ic.finishComposingText()
            composing.clear()
            requestStripRefresh()
        }
        lastCommittedWord = null
        correction = null
        doubleSpaceUndo = false
        autoSpace = false
        if (selStart >= 0 && selEnd >= 0) {
            val roomAfter = when {
                delta <= 0 -> 0
                cursorRoomAfter >= 0 -> cursorRoomAfter
                else -> ic.getTextAfterCursor(delta, 0)?.length ?: 0
            }
            val clamped = TouchRules.clampCursorStep(delta, roomBefore = selEnd, roomAfter = roomAfter)
            if (clamped == 0) return
            val target = (selEnd + clamped).coerceAtLeast(0)
            if (ic.setSelection(target, target)) {
                selStart = target
                selEnd = target
                if (cursorRoomAfter >= 0) cursorRoomAfter -= clamped
                return
            }
        }
        val code = if (delta < 0) KeyEvent.KEYCODE_DPAD_LEFT else KeyEvent.KEYCODE_DPAD_RIGHT
        repeat(kotlin.math.abs(delta)) { sendDownUpKeyEvents(code) }
    }

    /**
     * Long-press on space or the globe: Gboard's language switcher card, only with 2+ languages (with
     * one, Gboard's held space does nothing). The touch machine already gave the one long-press haptic.
     */
    override fun onSpaceLongPress() {
        if (!languageCardOnSpace()) return
        languagePopup?.show(suggestionLanguages, primaryLanguage)
    }

    /**
     * Whether a held space may open the language card: 2+ languages (Gboard's rule) and not while emoji
     * search owns the keys. The view asks on every touch-down, so a language toggled from the quick
     * panel or an emoji search opened since is never stale, and a held space that would open nothing
     * neither buzzes nor swallows its space.
     */
    private val languageCardOnSpace: () -> Boolean = { suggestionLanguages.size > 1 && !emojiSearchActive }

    /** The held space was dragged sideways after its long-press: the cursor drag wins, the card closes. */
    override fun onSpaceLongPressCancelled() {
        languagePopup?.dismiss()
    }

    /**
     * Recomputes the strip right after the current touch event instead of inside it, so the edit reaches
     * the app and the next touch is handled first; several requests in one event cost one refresh.
     */
    private fun requestStripRefresh() {
        if (stripRefreshPosted) return
        stripRefreshPosted = mainHandler.post(stripRefresh)
    }

    private fun updateAutoShift() {
        val k = keys ?: return
        if (shiftHeld || k.shift == ShiftState.LOCKED || k.layout.name != "letters") return
        val ic = currentInputConnection ?: return
        val caps = prefs.autoCapitalize && field == FieldKind.TEXT && composing.isEmpty() &&
            selStart == selEnd && capsModeAtCursor(ic) != 0
        k.shift = if (caps) ShiftState.ON else ShiftState.OFF
    }

    /** The editor's caps mode at the cursor, from the mirror when it knows the text (no editor read). */
    private fun capsModeAtCursor(ic: InputConnection): Int {
        val inputType = currentInputEditorInfo?.inputType ?: 0
        val before = beforeCursor.known() ?: return ic.getCursorCapsMode(inputType)
        return android.text.TextUtils.getCapsMode(before, before.length, inputType)
    }

    // endregion

    // region suggestions

    /** Resets what the suggestions know about the field that just got focus. */
    private fun startSuggestions(info: EditorInfo) {
        composingContext = null
        composingGlued = false
        composingResumed = false
        rejectedCorrections.clear()
        noLearning = info.imeOptions and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0
        syncLexicons()
    }

    /**
     * A new word starts: it follows the word just committed, or the text the mirror knows before the
     * cursor, without an editor read on the key path. Otherwise its context is read right after the key.
     */
    private fun startWord() {
        autoSpace = false
        beforeCursor.notComposing()
        val head = if (lastCommittedWord == null) beforeCursor.known() else null
        composingContext = lastCommittedWord ?: head?.let(TextRules::typingContext)
        composingGlued = head != null && TextRules.inhibitsAutocorrect(head)
        // A committed word's context always ends in a space; otherwise the text before says.
        composingAfterSpace = lastCommittedWord != null || (head != null && BeforeCursorMirror.startsWord(head))
        composingResumed = false
    }

    /**
     * The next word's context once the word being typed is deleted back to nothing: from the mirror's text
     * before it, else the word's own context when it followed a space; null mid-token ("me@").
     */
    private fun contextBeforeEmptiedWord(): TypingContext? {
        val head = beforeCursor.known()
        return if (head != null) BeforeCursorMirror.nextWordContext(head) else composingContext?.takeIf { composingAfterSpace }
    }

    /** Selection reports since the keyboard added [autoSpace]'s space (see onUpdateSelection). */
    private var autoSpaceReports = 0
    private var contextReadPosted = false
    /** Reads the word's context once the key that started it has been committed, then asks again. */
    private val contextRead = Runnable {
        contextReadPosted = false
        if (composing.isNotEmpty() && composingContext == null) {
            readComposingContext(composing.toString())
            refreshStrip()
        }
    }

    /**
     * The question to ask about [typed] (empty: the next word), or null when the strip shows no words: at
     * a sentence start with nothing typed it shows its toolbar, as Gboard. A word whose context is not
     * known yet asks without context and without correcting until [contextRead] has read it, unless
     * [readContext] reads it now.
     */
    private fun suggestionQuery(typed: String, readContext: Boolean = false): SuggestionEngine.Query? {
        if (suggestionsOff) return null
        val context = if (typed.isEmpty()) {
            lastCommittedWord?.takeUnless(TextRules::showsToolbarAt) ?: return null
        } else {
            composingContext ?: if (readContext) {
                readComposingContext(typed)
            } else {
                if (!contextReadPosted) contextReadPosted = mainHandler.post(contextRead)
                // Until then the strip completes the letters without context rather than blank for a frame,
                // and corrects nothing (the word may be glued to the text before it).
                return SuggestionEngine.Query(typed, TypingContext.NONE, suggestionLanguages.map { it.id }, keyLayout, autoCorrect = false)
            }
        }
        val autoCorrect = typed.isNotEmpty() && prefs.autocorrect && !composingGlued && !composingResumed &&
            UserHistory.keyOf(typed) !in rejectedCorrections
        return SuggestionEngine.Query(typed, context, suggestionLanguages.map { it.id }, keyLayout, autoCorrect)
    }

    /**
     * The cursor moved after a word was committed: by that commit, or because the person tapped elsewhere
     * (after "@" in an address, into another sentence). Re-reads what now precedes the cursor (once per
     * commit) so predictions and the next word's context follow it; mid-token or with a selection, the
     * next word reads its own context and the strip shows no predictions.
     */
    private fun recheckNextWordContext(selStart: Int, selEnd: Int) {
        val before = if (selStart != selEnd) {
            null
        } else {
            beforeCursor.at(selStart, selEnd) ?: currentInputConnection?.getTextBeforeCursor(CONTEXT_CHARS, 0)
                ?.also { beforeCursor.remember(it, CONTEXT_CHARS, selStart) }
        }
        val context = before?.let(BeforeCursorMirror::nextWordContext)
        if (context != lastCommittedWord) {
            lastCommittedWord = context
            refreshStrip()
        }
    }

    /**
     * The words before [typed], from the mirror or else read once per word (the mirror keeps the read), and
     * whether [typed] is glued to them ("me@gmail").
     */
    private fun readComposingContext(typed: String): TypingContext {
        val head = beforeCursor.known() ?: currentInputConnection?.getTextBeforeCursor(CONTEXT_CHARS, 0)?.let { before ->
            beforeCursor.readBeforeComposing(before, typed, CONTEXT_CHARS)
            if (before.endsWith(typed)) before.subSequence(0, before.length - typed.length) else before
        }
        val context = if (head == null) {
            composingGlued = false
            composingAfterSpace = false
            TypingContext.NONE
        } else {
            composingGlued = TextRules.inhibitsAutocorrect(head)
            composingAfterSpace = BeforeCursorMirror.startsWord(head)
            TextRules.typingContext(head)
        }
        composingContext = context
        return context
    }

    private fun showAnswer(answer: SuggestionEngine.Answer) {
        val slots = if (answer.query.typed.isEmpty()) {
            // "hello " -> my, I, how: never an emoji after a committed word, as on Gboard.
            TextRules.arrangePredictions(answer.predictions.map(::caseForShift))
        } else {
            val result = answer.result
            // A word typed right with nothing to correct gets Gboard's one centre emoji ("pizza | 🍕 | Pizza").
            val emoji = if (result.typedIsValid && result.autoCorrection == null) stripEmojiFor(result.typed, result.emoji) else null
            TextRules.arrangeStrip(result.typed, result.suggestions, result.autoCorrection, emoji, result.besideEmoji)
        }
        showSlots(slots)
    }

    private val emojiPaint = android.graphics.Paint()
    private val drawableEmoji = HashMap<String, Boolean>()

    private fun canDrawEmoji(emoji: String): Boolean = drawableEmoji.getOrPut(emoji) { emojiPaint.hasGlyph(emoji) }

    /**
     * The one emoji the strip shows for [word], typed or glided, from the dictionary's [lexicon] emoji and
     * the word's smiley faces ([StripEmoji]); none while the emoji catalog is still loading.
     */
    private fun stripEmojiFor(word: String, lexicon: List<String>): String? =
        StripEmoji.forWord(word, lexicon, EmojiData.stripFacesOrNull(), EmojiData.catalogOrNull(), ::canDrawEmoji)

    private fun showSlots(slots: TextRules.StripSlots) {
        val s = strip ?: return
        s.suggestions = slots.words
        s.autoIndex = slots.autoIndex
        s.emojiSuggestions = listOfNotNull(slots.emoji)
    }

    /** Predictions follow Shift like Gboard's: "The" with Shift on, "THE" with caps lock. */
    private fun caseForShift(word: String): String = when (keys?.shift) {
        ShiftState.ON -> word.replaceFirstChar { it.titlecase(primaryLanguage.locale) }
        ShiftState.LOCKED -> word.uppercase(primaryLanguage.locale)
        else -> word
    }

    /**
     * What Space commits instead of [typed]: the strip's answer, or the exact one waited for up to
     * [SuggestionEngine.AWAIT_MS], as LatinIME. [readContext] false leaves a word whose context is still
     * unknown as typed rather than read the editor.
     */
    private fun computeAutoCorrection(typed: String, readContext: Boolean = true): String? {
        val query = suggestionQuery(typed, readContext)?.takeIf { it.autoCorrect } ?: return null
        return suggestionEngine.await(query)?.result?.autoCorrection
    }

    override fun onPick(index: Int, word: String) {
        if (emojiSearchActive) {
            pickEmojiSearchWord(word)
            return
        }
        val ic = currentInputConnection ?: return
        clipChip.endDeleteRun()
        if (pickGlideAlternative(word)) return
        val typed = composing.toString()
        val context = (if (typed.isNotEmpty()) composingContext else lastCommittedWord) ?: TypingContext.NONE
        composing.clear()
        ic.beginBatchEdit()
        ic.commitText("$word ", 1)
        ic.endBatchEdit()
        beforeCursor.committed("$word ")
        // The picked word and its space: the clip on offer ends, as after Space.
        clipChip.onWordCommitted()
        // Tapping the word as typed keeps it: autocorrect leaves it alone from now on. A next-word
        // prediction picked counts more than a word typed.
        learn(word, context, if (typed.isNotEmpty() && word == typed) UserHistory.EXPLICIT else 1, picked = typed.isEmpty())
        lastCommittedWord = context.then(word)
        correction = null
        doubleSpaceUndo = false
        autoSpace = true
        autoSpaceReports = 0
        lastSpaceAt = 0
        if (!shiftHeld && keys?.shift == ShiftState.ON) keys?.shift = ShiftState.OFF
        updateAutoShift()
        refreshStrip()
    }

    /** An emoji from the strip follows the word being typed (corrected as on Space): "pizza 🍕". */
    override fun onPickEmojiSuggestion(emoji: String) {
        if (emojiSearchActive) {
            onPickSearchEmoji(emoji)
            return
        }
        val ic = currentInputConnection ?: return
        clipChip.endDeleteRun()
        // After a glide the emoji takes the pending space too: "world 🌎".
        val glideBatch = settleGlide(emoji, emoji = true)
        ic.beginBatchEdit()
        if (composing.isNotEmpty()) finishWord(autocorrect = true, separator = " ")
        ic.commitText(emoji, 1)
        beforeCursor.committed(emoji)
        ic.endBatchEdit()
        if (glideBatch) ic.endBatchEdit()
        if (learning()) prefs.recordEmoji(emoji)
        lastCommittedWord = null
        correction = null
        doubleSpaceUndo = false
        autoSpace = false
        if (!shiftHeld && keys?.shift == ShiftState.ON) keys?.shift = ShiftState.OFF
        updateAutoShift()
        refreshStrip()
    }

    override fun onRemoveSuggestion(word: String) {
        suggestionEngine.block(word)
        refreshStrip()
    }

    /** False in fields that must leave no trace: passwords, no-suggestion and incognito fields. */
    private fun learning(): Boolean = !suggestionsOff && !noLearning

    private fun learn(word: String, context: TypingContext, weight: Int = 1, picked: Boolean = false) {
        if (learning()) suggestionEngine.learn(word, context, weight, picked)
    }

    // endregion

    // region strip, clipboard, and inline quick panels

    /**
     * Asks for the strip to be rebuilt on the next frame, after the key's edit reached the app: any number
     * of requests in between cost one rebuild, and the key handler does no editor reads for it. What the
     * strip shows stays until then (and until a pending suggestion answer arrives). A refresh is not
     * input: the input handlers end a run of deletes themselves, and a cursor that moved away from
     * where the deletes left it ends it too ([DeleteUndo.onSelection]).
     */
    private fun refreshStrip() = stripRefresher.request()

    /** Rebuilds the strip before returning, for paths that show it at once (a new field, a panel). */
    private fun refreshStripNow() = stripRefresher.runNow()

    /**
     * Rebuilds the strip in one go, so it goes from one kind of content to the next in a single frame
     * (Gboard's recordings show nothing in between): chip, tools and words are applied together. Words
     * not computed yet are waited for briefly when the strip would otherwise show a frame of another
     * state ([StripModeRules.waitsForWords]); after a cursor drag the held content stays until they are
     * in ([arrived]) or [stripSettle] gives up on them.
     */
    private fun rebuildStrip(arrived: SuggestionEngine.Answer? = null) {
        val s = strip ?: return
        // While the space bar is a trackpad the strip keeps what it showed: nothing is rebuilt.
        if (s.hold == StripHold.FROZEN) return
        val settling = s.hold == StripHold.SETTLING
        val showing = s.mode
        val chip = stripChip()
        if (emojiSearchActive) {
            refreshToolbar(s, chip)
            updatePadStrip()
            showEmojiSearchSuggestions()
            settleStrip(s)
            return
        }

        val typed = composing.toString()
        if (typed.isEmpty()) composingContext = null
        val glided = glideStripSlots()
        // Next-word predictions hide a clip on offer (Gboard's nextword scene) but not an Undo chip.
        val query = if (glided == null && (typed.isNotEmpty() || chip?.kind != Strip.ChipKind.UNDO)) suggestionQuery(typed) else null
        stripQuery = query
        // A first letter after a chip, Undo or the toolbar shows its words in this frame, not that state.
        val words = StripModeRules.planWords(
            query = query,
            typed = typed.isNotEmpty(),
            showing = showing,
            settling = settling,
            ready = { q -> arrived?.takeIf { it.query == q } ?: suggestionEngine.latest(q) },
            await = { q -> suggestionEngine.await(q, StripModeRules.WORDS_WAIT_MS) },
        )
        if (query != null && (words == StripModeRules.Words.Pending || words == StripModeRules.Words.Hold)) {
            suggestionEngine.request(query) { if (it.query == stripQuery) onStripAnswer(it) }
        }
        // After a cursor drag the strip keeps the drag's content until these words are in.
        if (words == StripModeRules.Words.Hold) return
        refreshToolbar(s, chip)
        updatePadStrip()
        when {
            // Glide: the live guess while gliding, then the glided word's alternatives and emoji.
            glided != null -> showSlots(glided)
            query == null -> showSlots(TextRules.StripSlots.EMPTY)
            words is StripModeRules.Words.Ready -> showAnswer(words.answer)
        }
        settleStrip(s)
    }

    /** Words for the strip came in: shown now, or after a cursor drag they finish the rebuild that waited. */
    private fun onStripAnswer(answer: SuggestionEngine.Answer) {
        if (strip?.hold == StripHold.SETTLING) rebuildStrip(answer) else showAnswer(answer)
    }

    /** The strip's new content is applied: a cursor drag's hold ends in this same frame. */
    private fun settleStrip(s: Strip) {
        if (s.hold != StripHold.SETTLING) return
        s.removeCallbacks(stripSettle)
        s.settleCursorDrag()
    }

    /** The chip on offer now: a recent clip, or Undo ([ClipChipState.chip]). */
    private fun stripChip(): Strip.Chip? {
        // While a swipe across Delete selects its words, the selection is the swipe's own.
        val swiping = swipeDeleteAnchorEnd >= 0
        return clipChip.chip(
            SystemClock.elapsedRealtime(),
            password = field == FieldKind.PASSWORD,
            selStart = if (swiping) DeleteUndo.UNCHECKED else selStart,
            selEnd = if (swiping) DeleteUndo.UNCHECKED else selEnd,
        )
    }

    /**
     * The bar's own state: pinned tools for this field, the Mac button's tone, the number row of a
     * password field and the [chip] (a recent clip, or Undo), woken again when the chip changes by itself.
     */
    private fun refreshToolbar(s: Strip, chip: Strip.Chip?) {
        s.tools = toolbarConfig.visibleIn(field)
        s.linkTone = linkTone()
        s.passwordField = stripField.password
        s.chip = chip
        s.removeCallbacks(chipTimer)
        clipChip.msUntilChange(SystemClock.elapsedRealtime())?.let { s.postDelayed(chipTimer, it) }
    }

    /** Green while the paired Mac is connected, amber while Frog is looking for it. */
    private fun linkTone(): Strip.Tone {
        val link = demoLink ?: status
        return when {
            !link.paired -> Strip.Tone.OFF
            link.link == Link.WIFI || link.link == Link.BLUETOOTH -> Strip.Tone.GOOD
            link.link == Link.SEARCHING -> Strip.Tone.WAITING
            else -> Strip.Tone.OFF
        }
    }

    private fun onLocalCopy(copy: ClipSync.Copy) {
        val text = copy.text
        val historyOn = toolbarPrefs.clipboardHistory
        if (!text.isNullOrBlank() && historyOn) localClips.record(text)
        // The clipboard's stamp for this copy, so a field opening later knows it ([offerSystemClip]).
        val stamp = runCatching { clipboardManager()?.primaryClipDescription?.timestamp }.getOrNull()
        // A Mac clip or the Undo chip keeps waiting in the bar, also with clipboard history off.
        clipChip.onLocalCopy(text, historyOn, SystemClock.elapsedRealtime(), stamp ?: ClipChipState.ClipKey.UNKNOWN)
        // A clip the app marked sensitive comes without its text: offered masked, as when a field opens.
        if (text == null && !copy.image) offerSystemClip()
        refreshStrip()
        if (strip?.activePanel == Strip.ActivePanel.CLIPBOARD) refreshClipPanel()
    }

    private fun clipboardManager(): android.content.ClipboardManager? = getSystemService(android.content.ClipboardManager::class.java)

    /**
     * Offers the clip already on the system clipboard, as Gboard offers a copy made while another
     * keyboard was in use ([ClipChipState.onSystemClip]): young enough, not offered before, masked when
     * the app marked it sensitive. The keyboard in use may read the clipboard. Only the description is
     * read for a clip Frog already knows or will not offer; the clip itself when it may be offered.
     */
    private fun offerSystemClip() {
        if (!toolbarPrefs.clipboardHistory) return
        val cm = clipboardManager() ?: return
        val desc = runCatching { cm.primaryClipDescription }.getOrNull() ?: return
        // Frog put a clip from the Mac there itself: it is offered as the Mac's.
        val label = desc.label?.toString()
        if (label == ClipSync.FROM_MAC_LABEL || label == ClipSync.FROM_MAC_IMAGE_LABEL || !desc.hasMimeType("text/*")) return
        val stamp = desc.timestamp
        val now = SystemClock.elapsedRealtime()
        val age = ClipChipState.ageOf(stamp, System.currentTimeMillis(), now)
        if (age == null || age >= ClipChipState.CHIP_MS || clipChip.knows(stamp)) return
        // A text clip without text (a URI or an intent) is still passed to onSystemClip: it marks the copy
        // as read, so the next field opening does not read the whole clip again for nothing.
        val text = runCatching { cm.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text?.toString() }.getOrNull()
        // As ClipSync: one-time codes stay readable, anything else marked sensitive is masked.
        val sensitive = text != null && desc.extras?.getBoolean(ClipSync.EXTRA_IS_SENSITIVE, false) == true && !ClipRules.isOneTimeCode(text)
        clipChip.onSystemClip(text, stamp, age, sensitive, historyOn = true, now = now)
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
        val ic = currentInputConnection ?: return
        val now = SystemClock.elapsedRealtime()
        val tap = clipChip.tap(now, selStart, selEnd)
        if (tap == null) {
            // A delete's Undo whose cursor moved away was dropped instead: show what is left.
            refreshStrip()
            return
        }
        when (tap) {
            is ClipChipState.Tap.Undo -> {
                // Gboard's Undo chip: take the paste back if it is still right before the cursor.
                val n = ClipChipState.undoLength(tap.text, ic.getTextBeforeCursor(tap.text.length, 0))
                if (n > 0) ic.deleteSurroundingText(n, 0)
                beforeCursor.clear()
            }
            is ClipChipState.Tap.Paste -> {
                // A glided word stays as glided (no autocorrection) before the paste.
                endGlidedWord()
                if (composing.isNotEmpty()) finishWord(autocorrect = false, separator = "")
                ic.commitText(tap.text, 1)
                beforeCursor.committed(tap.text)
            }
            is ClipChipState.Tap.Restore -> {
                // Gboard's Undo after deleting: what the deletes took comes back at the cursor.
                ic.beginBatchEdit()
                if (composing.isNotEmpty()) {
                    ic.finishComposingText()
                    composing.clear()
                }
                ic.commitText(tap.text, 1)
                ic.endBatchEdit()
                // The restored text is not the mirror's to follow (it may hold several words).
                beforeCursor.clear()
            }
        }
        lastCommittedWord = null
        updateAutoShift()
        refreshStrip()
    }

    /** A digit of a password field's number row: typed like its key. */
    override fun onStripText(text: String) = onText(text)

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
        // Customised: the "Drag here to replace" tip has done its job.
        if (!toolbarPrefs.toolbarCustomized) toolbarPrefs.toolbarCustomized = true
        if (!toolbarPrefs.menuTipShown) toolbarPrefs.menuTipShown = true
        featuresMenu?.tipEnabled = false
    }

    private fun runTool(tool: ToolbarTool) {
        when (tool) {
            ToolbarTool.ONE_HANDED -> {
                setOneHanded(if (toolbarPrefs.oneHanded == OneHandedSide.OFF) toolbarPrefs.oneHandedLastSide else OneHandedSide.OFF)
                if (strip?.activePanel == Strip.ActivePanel.MENU) onBackFromPanel()
            }
            ToolbarTool.TEXT_EDITING -> openTextEdit()
            ToolbarTool.FLOATING -> setFloating(!floating.enabled)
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
            ToolbarTool.THEME -> openThemePage()
        }
    }

    /** Undo through the editor's own history (Ctrl+Z), which EditText and web editors honour. */
    private fun sendUndo() {
        val ic = currentInputConnection ?: return
        if (composing.isNotEmpty()) {
            ic.finishComposingText()
            composing.clear()
        }
        // The editor's own undo changes text and cursor the mirror cannot follow.
        beforeCursor.clear()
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
        val mode = KeyboardMode(floating.enabled, toolbarPrefs.oneHanded).withOneHanded(side)
        toolbarPrefs.oneHanded = side
        toolbarPrefs.oneHandedLastSide = side
        // One-handed docks a floating keyboard; the rebuild picks up the side.
        if (floating.enabled && !mode.floating) {
            setFloating(false)
        } else if (appearanceKey() != appliedAppearanceKey) {
            // On or off: the keyboard is laid out for another width, so it is rebuilt (in one frame).
            if (strip?.activePanel != Strip.ActivePanel.NONE) closePanel(animate = false)
            rebuildInputView()
        } else {
            oneHandedFrame?.side = side
        }
    }

    /** One-handed mode is on (it never combines with the floating keyboard). */
    private fun oneHandedLayout(): Boolean = toolbarPrefs.oneHanded != OneHandedSide.OFF && !floatingPrefs.enabled()

    override fun onOneHandedExpand() = setOneHanded(OneHandedSide.OFF)

    override fun onOneHandedSwitchSide() = setOneHanded(toolbarPrefs.oneHanded.other)

    override fun onOneHandedResize() = openResize()

    // Floating keyboard ------------------------------------------------------------------------------

    private val floatingPrefs by lazy { FloatingPrefs(this) }

    /** The floating keyboard's state for the current orientation, loaded by [onCreateInputView]. */
    private var floating = FloatingState()
    private val floatingInsets = FloatingInsets()
    private val floatingBox = IntArray(4)

    private val floatingCallbacks = object : KeyboardFrame.FloatingListener {
        override fun onFloatingMoved() = saveFloating()

        override fun onFloatingDock() {
            // Gboard docks a card dropped on the bottom edge; floating again starts from the default spot.
            floating.y = FloatingState.UNSET
            setFloating(false)
        }

        /** The card's ⌄ hides the keyboard, as Gboard's does. */
        override fun onFloatingHide() = requestHideSelf(0)
    }

    private fun landscape() = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE

    private fun systemDark() =
        (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

    private fun saveFloating() = floatingPrefs.save(floating, landscape())

    /** Turns the floating keyboard on or off (which turns one-handed off), rebuilding the keyboard. */
    private fun setFloating(on: Boolean) {
        val mode = KeyboardMode(floating.enabled, toolbarPrefs.oneHanded).withFloating(on)
        if (mode.oneHanded != toolbarPrefs.oneHanded) toolbarPrefs.oneHanded = mode.oneHanded
        if (mode.floating == floating.enabled) return
        floating.enabled = mode.floating
        saveFloating()
        if (strip?.activePanel != Strip.ActivePanel.NONE) closePanel(animate = false)
        rebuildInputView()
    }

    /** Sizes the IME window for the current mode: the whole screen while floating. */
    private fun applyFloatingWindow() {
        val w = window?.window ?: return
        val height = if (floating.enabled && !isFullscreenMode) ViewGroup.LayoutParams.MATCH_PARENT else ViewGroup.LayoutParams.WRAP_CONTENT
        if (w.attributes.height != height) w.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, height)
        applyImeNavButtons()
    }

    /** The IME navigation buttons this service hid itself, to show again when docking ([applyImeNavButtons]). */
    private var hiddenImeNav: View? = null
    private var imeCaptionHidden = false

    /**
     * Floating, Gboard draws no IME back and switcher buttons under the app (they would sit on the app,
     * far from the card). From API 36 the system reports that bar as the IME window's caption bar,
     * which the window's insets controller hides; on every level its button view, when found, is hidden
     * as well. Only what this service hid is shown again.
     */
    @SuppressLint("DiscouragedApi")
    private fun applyImeNavButtons() {
        val w = window?.window ?: return
        val hide = floating.enabled && !isFullscreenMode
        if (Build.VERSION.SDK_INT >= 36) {
            w.insetsController?.let { c ->
                val caption = android.view.WindowInsets.Type.captionBar()
                if (hide) c.hide(caption) else if (imeCaptionHidden) c.show(caption)
                imeCaptionHidden = hide
            }
        }
        // On every API level too, in case the caption bar's hide leaves the buttons drawn (unverified on
        // a device): the framework's button view, where there is one, is hidden directly.
        if (hide) {
            if (hiddenImeNav != null) return
            val id = resources.getIdentifier("input_method_nav_buttons", "id", "android")
            val v = if (id != 0) w.decorView.findViewById<View>(id) else null
            if (v != null && v.visibility == View.VISIBLE) {
                v.visibility = View.GONE
                hiddenImeNav = v
            }
        } else {
            hiddenImeNav?.visibility = View.VISIBLE
            hiddenImeNav = null
        }
    }

    // Features menu, Text editing and Resize ----------------------------------------------------------

    private fun finishComposingForPanel() {
        if (composing.isNotEmpty()) {
            currentInputConnection?.finishComposingText()
            beforeCursor.committed(composing)
            composing.clear()
        }
    }

    /** [reopen]: the same open, rebuilt (resize, theme, configuration); the tip stays as it was. */
    private fun openMenu(animate: Boolean = true, reopen: Boolean = false) {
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
        m.floatingOn = floating.enabled
        // Gboard's "Drag here to replace" tip greets the first open only (drags still show it).
        val shownBefore = toolbarPrefs.menuTipShown
        val tip = FeaturesMenuLayout.tipOnOpen(shownBefore, reopen, menuTipThisOpen)
        m.tipEnabled = tip.enabled
        menuTipThisOpen = tip.enabled
        if (tip.shown != shownBefore) toolbarPrefs.menuTipShown = tip.shown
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
        syncTextEdit()
        k.visibility = View.INVISIBLE
        showPanelAnimated(p, animate)
        strip?.activePanel = Strip.ActivePanel.TEXT_EDIT
        refreshStrip()
        syncAutofillVisibility()
    }

    /**
     * Greys out what the field can't do, as Gboard does: an empty field leaves only Paste (the panel
     * watches the clipboard itself), Copy needs a selection. Runs only while the panel is shown; the
     * text-after-cursor read happens only with the cursor at the very start.
     */
    private fun syncTextEdit() {
        val p = textEditPanel ?: return
        val hasSelection = selStart >= 0 && selEnd != selStart
        val hasText = hasSelection || selStart > 0 || selEnd > 0 || run {
            val ic = currentInputConnection ?: return@run false
            (selStart < 0 && !ic.getTextBeforeCursor(1, 0).isNullOrEmpty()) || !ic.getTextAfterCursor(1, 0).isNullOrEmpty()
        }
        textEditState.fieldChanged(hasText)
        p.selecting = textEditState.selecting
        p.setField(hasText, hasSelection)
    }

    override fun onTextEdit(action: TextEditAction) {
        val ic = currentInputConnection ?: return
        clipChip.endDeleteRun()
        finishComposingForPanel()
        // Cursor keys, selections, cut and paste: the mirror does not follow them.
        beforeCursor.clear()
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

    /**
     * Gboard's Resize: an overlay over the live bar and keys ([ResizePanel], held by [KeyboardFrame]),
     * whose drags resize the keyboard under it as they go. An open panel closes first; the keys stay
     * shown but take no touches. [animate] is kept for callers: Gboard shows the overlay at once.
     */
    @Suppress("UNUSED_PARAMETER")
    private fun openResize(animate: Boolean = true) {
        val k = keys ?: return
        val p = resizePanel ?: return
        val frame = keyboardFrame ?: return
        if (strip?.activePanel != Strip.ActivePanel.NONE) closePanel(animate = false)
        finishComposingForPanel()
        k.cancelAll()
        p.start(
            ResizeState(
                floating.enabled, toolbarPrefs.scale(floating.enabled), toolbarPrefs.resizeLiftDp, theme.density,
                if (floating.enabled) floating.widthFraction else Float.NaN,
            ),
            frame.width,
        )
        p.visibility = View.VISIBLE
    }

    override fun onResizeChange(scale: Float, liftDp: Float, settled: Boolean) {
        // Live: the theme's metrics change in place and the keyboard lays out again (once per frame,
        // as the overlay throttles its calls); the lift pads the keyboard above its navigation band.
        if (theme.applyResize(scale, liftDp)) {
            keys?.requestLayout()
            keyboardFrame?.requestApplyInsets()
        }
        if (settled) resizePanel?.state?.save(toolbarPrefs)
    }

    override fun resizeRowsPx(): Int = keys?.height ?: 0

    override fun onResizeDone() = endResize()

    /**
     * Leaves Resize keeping its changes (Done, hiding the keyboard). The keyboard was resized live, but
     * views sized once at build time (bar, panels) are rebuilt when the saved size differs from theirs.
     */
    private fun endResize() {
        val p = resizePanel ?: return
        if (p.visibility == View.GONE) return
        p.state?.save(toolbarPrefs)
        if (floating.enabled) saveFloating()
        p.visibility = View.GONE
        if (appearanceKey() != appliedAppearanceKey) rebuildInputView()
    }

    override fun onResizeWidth(fraction: Float, settled: Boolean) {
        val frame = keyboardFrame ?: return
        if (!floating.enabled) return
        floating.resize(fraction, frame.width)
        frame.requestLayout()
        if (settled) saveFloating()
    }

    override fun onResizeFloatingReset() {
        val frame = keyboardFrame ?: return
        if (!floating.enabled) return
        floating.resetPlacement()
        frame.requestLayout()
        saveFloating()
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
        // Nor emoji search: a chip there would fill the host field, not the query.
        val show = autofillCount > 0 && strip?.activePanel == Strip.ActivePanel.NONE && !emojiSearchActive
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

    override fun onAppearanceButton() = openThemePage()

    /** Gboard's palette opens its full-screen Theme page and the keyboard steps aside; so does Frog's. */
    private fun openThemePage() {
        if (strip?.activePanel != Strip.ActivePanel.NONE) closePanel(animate = false)
        openApp(theme = true)
    }

    /** Shows [target] in one frame: Gboard swaps panels without any fade, whatever [animate] asks. */
    @Suppress("UNUSED_PARAMETER")
    private fun showPanelAnimated(target: View, animate: Boolean) {
        target.alpha = 1f
        target.visibility = View.VISIBLE
    }

    private fun openClipPanel(animate: Boolean = true) {
        val k = keys ?: return
        val p = clipPanel ?: return
        hideSubPanels()
        stripBoxRef?.visibility = View.VISIBLE
        if (composing.isNotEmpty()) {
            currentInputConnection?.finishComposingText()
            beforeCursor.committed(composing)
            composing.clear()
        }
        p.fixedHeight = k.height
        strip?.activePanel = Strip.ActivePanel.CLIPBOARD
        refreshClipPanel(resetManage = true)
        k.visibility = View.INVISIBLE
        showPanelAnimated(p, animate)
        refreshStripNow()
        syncAutofillVisibility()
    }

    private fun openQuickPanel(mode: QuickPanel.Mode, animate: Boolean = true) {
        val k = keys ?: return
        val q = quickPanel ?: return
        hideSubPanels()
        stripBoxRef?.visibility = View.VISIBLE
        if (composing.isNotEmpty()) {
            currentInputConnection?.finishComposingText()
            beforeCursor.committed(composing)
            composing.clear()
        }
        q.fixedHeight = k.height
        when (mode) {
            QuickPanel.Mode.LANGUAGE -> q.showLanguage(keyLayout, suggestionLanguages)
            QuickPanel.Mode.MAC -> showMacPage(resetScroll = true)
        }
        k.visibility = View.INVISIBLE
        showPanelAnimated(q, animate)
        strip?.activePanel = when (mode) {
            QuickPanel.Mode.LANGUAGE -> Strip.ActivePanel.LANGUAGE
            QuickPanel.Mode.MAC -> Strip.ActivePanel.MAC
        }
        refreshStrip()
        syncAutofillVisibility()
    }

    /**
     * What the Mac page shows ([MacPageModel]): the link, the header switch, what "Send to Mac" would
     * send now and the clips the Mac sent (the clipboard's list, the Mac's clips only).
     */
    private fun macState(): MacPageModel.Page {
        val link = demoLink ?: status
        val paired = link.paired
        val clips = if (paired) {
            val now = System.currentTimeMillis()
            MacPageModel.macClips(localClips.history.mergedWith(history, now, clipRetention()))
        } else {
            emptyList()
        }
        return MacPageModel.Page(
            paired = paired,
            name = link.macName,
            connected = linkTone() == Strip.Tone.GOOD,
            sendCopies = prefs.sendCopies,
            clip = if (paired) clipPreview() else null,
            macClips = clips,
        )
    }

    /**
     * The Mac page's send tile: the clipboard's text (masked when the app marked it sensitive, unless it
     * is a one-time code, as [offerSystemClip] does), "Image" or "File" for a clip without text, or null
     * when there is nothing to send. Reads the clip's description and first item, never a stream.
     */
    private fun clipPreview(): String? {
        val cm = clipboardManager() ?: return null
        val desc = runCatching { cm.primaryClipDescription }.getOrNull()
        // The clip itself is read only when it changed ([MacPageModel.PreviewCache]).
        return macPreview.get(desc?.timestamp) { desc?.let { readClipPreview(cm, it) } }
    }

    private fun readClipPreview(cm: android.content.ClipboardManager, desc: android.content.ClipDescription): String? {
        val item = runCatching { cm.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0) }.getOrNull() ?: return null
        val text = item.text?.let { it.subSequence(0, minOf(it.length, MacPageModel.PREVIEW_CHARS * 2)) }
            ?.toString()?.trim()?.takeIf { it.isNotEmpty() }
        if (text != null) {
            val sensitive = desc.extras?.getBoolean(ClipSync.EXTRA_IS_SENSITIVE, false) == true && !ClipRules.isOneTimeCode(text)
            return if (sensitive) MacPageModel.MASKED else text.take(MacPageModel.PREVIEW_CHARS)
        }
        return when {
            item.uri == null -> null
            desc.hasMimeType("image/*") -> "Image"
            else -> "File"
        }
    }

    /** The send tile's preview, kept until the clipboard changes. */
    private val macPreview = MacPageModel.PreviewCache()

    /**
     * Any clipboard change (also a clip ClipSync skips: Frog's own Mac clip, a sensitive or unreadable
     * one) refreshes an open Mac page, so its send tile shows, and sends, what is on the clipboard now.
     */
    private val macClipListener = android.content.ClipboardManager.OnPrimaryClipChangedListener {
        if (strip?.activePanel == Strip.ActivePanel.MAC) showMacPage()
    }

    /** The Mac page and its header (title, send-copies switch), from the current link. */
    private fun showMacPage(resetScroll: Boolean = false) {
        val page = macState()
        quickPanel?.showMac(page, resetScroll)
        strip?.macPaired = page.paired
        strip?.macSendCopies = page.sendCopies
        strip?.macTitle = MacPageModel.title(page)
    }

    override fun onSendClipboardToMac() {
        // The whole read runs on IO: a URI clip means a ContentResolver binder call and maybe a
        // stream read (coerceToText). The focused IME may read the clipboard from any thread.
        sendToMac {
            ContentReader.primaryClip(this)?.let { ContentReader.fromSnapshot(this, it) }
        }
    }

    override fun onSendClipToMac(entry: ClipEntry) {
        val text = entry.text ?: return
        sendToMac { OutgoingItem.text(text) }
    }

    /** Reads the item on IO ([read] returns null for an empty clipboard), sends it and says how it went. */
    private fun sendToMac(read: () -> OutgoingItem?) {
        val controller = CompanionApp.controller(this)
        scope.launch {
            val item = runCatching { withContext(Dispatchers.IO) { read() } }
            if (item.isSuccess && item.getOrNull() == null) {
                Toast.makeText(this@FrogKeyboardService, "The clipboard is empty", Toast.LENGTH_SHORT).show()
                return@launch
            }
            val result = item.getOrNull()?.let { runCatching { controller.send(it) }.getOrNull() }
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
        showMacPage()
    }

    override fun onOpenFrog() {
        closePanel(animate = false)
        openApp(settings = false)
    }

    override fun onPickKeyLayout(layout: KeyLayout) {
        keyLayout = layout
        prefs.keyLayout = layout
        updateGlide()
        keys?.apply {
            if (this.layout.name == "letters") {
                this.layout = lettersPage()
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
        syncLexicons()
        updateGlide()
        keys?.apply {
            locale = primaryLanguage.locale
            spaceLabel = SuggestionLanguage.spaceLabel(suggestionLanguages)
            if (layout.name == "letters") {
                layout = lettersPage()
            }
        }
        quickPanel?.showLanguage(keyLayout, suggestionLanguages)
        refreshStrip()
    }

    override fun onSwitchSystemKeyboard() {
        languagePopup?.dismiss()
        FrogKeyboard.showPicker(this)
    }

    override fun onCloseQuickPanel() = onBackFromPanel()

    override fun onPickClip(entry: ClipEntry) {
        val ic = currentInputConnection ?: return
        clipChip.endDeleteRun()
        when {
            !entry.isImage && entry.text != null -> {
                ic.commitText(entry.text, 1)
                beforeCursor.committed(entry.text)
            }
            entry.isImage && entry.imageUri != null -> {
                beforeCursor.clear()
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
        clipChip.onDeleted(entry.text)
    }

    override fun onCloseClipPanel() = onBackFromPanel()

    override fun onClipboardHeader(action: Strip.ClipHeaderAction) {
        val p = clipPanel ?: return
        when (action) {
            Strip.ClipHeaderAction.TOGGLE -> {
                toolbarPrefs.clipboardHistory = !toolbarPrefs.clipboardHistory
                p.setEditing(false)
                refreshClipPanel()
                if (!toolbarPrefs.clipboardHistory) {
                    // History off: the copy on offer goes too, as a new copy would not be offered.
                    clipChip.onHistoryOff()
                    refreshStrip()
                }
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

    override fun onClipSelectionChanged(count: Int) {
        strip?.clipSelectedCount = count
        strip?.clipEditing = clipPanel?.editing == true
    }

    private fun hideSubPanels() {
        // Opening a panel from the strip (menu, clipboard, Mac) ends an emoji search.
        if (emojiSearchActive) exitEmojiSearch(restoreEmojiPanel = false)
        clipPanel?.visibility = View.GONE
        quickPanel?.visibility = View.GONE
        emoji?.visibility = View.GONE
        featuresMenu?.visibility = View.GONE
        textEditPanel?.visibility = View.GONE
        resizePanel?.visibility = View.GONE
    }

    /** Back to the keys in one frame, as Gboard does ([animate] is kept for callers, no fade runs). */
    @Suppress("UNUSED_PARAMETER")
    private fun closePanel(animate: Boolean = true) {
        hideSubPanels()
        keys?.apply {
            alpha = 1f
            visibility = View.VISIBLE
        }
        strip?.activePanel = Strip.ActivePanel.NONE
        strip?.toolbarForced = false
        if (clipPanel?.editing == true) clipPanel?.setEditing(false)
        strip?.clipEditing = false
        if (!emojiSearchActive) stripBoxRef?.visibility = View.VISIBLE
        syncAutofillVisibility()
    }

    private fun openEmoji(animate: Boolean = true) {
        if (emojiSearchActive) {
            // The emoji key on the search keyboard goes back to the panel, like Gboard; this hides the
            // search bar and shows the strip again before reopening the panel.
            exitEmojiSearch(restoreEmojiPanel = true)
            return
        }
        val k = keys ?: return
        val e = emoji ?: return
        hideSubPanels()
        endGlidedWord()
        if (composing.isNotEmpty()) finishWord(autocorrect = true, separator = "")
        val stripH = stripBoxRef?.height?.takeIf { it > 0 } ?: theme.stripHeight.toInt()
        stripBoxRef?.visibility = View.GONE
        // Like Gboard's, the panel rises above the keyboard (5.5 emoji rows); closing it hides it again.
        val m = theme.metrics
        val base = k.height + stripH
        e.fixedHeight = base + EmojiPanelLayout.extraHeight(
            m.density, m.rowScale, base, m.maxBodyPx / m.maxBodyFraction, m.landscape,
        )
        e.open()
        k.visibility = View.INVISIBLE
        showPanelAnimated(e, animate)
        strip?.activePanel = Strip.ActivePanel.EMOJI
    }

    override fun onEmoji(emoji: String) {
        val ic = currentInputConnection ?: return
        clipChip.endDeleteRun()
        correction = null
        doubleSpaceUndo = false
        autoSpace = false
        lastCommittedWord = null
        ic.commitText(emoji, 1)
        beforeCursor.committed(emoji)
    }

    override fun onEmojiClose() = onBackFromPanel()

    /**
     * Gboard's emoji search: the header and results card over the keyboard's top edge, the app dimmed
     * above, and under it the strip (completing the query's words) and the letters, without the emoji
     * key and with Enter as the search key.
     */
    override fun onEmojiSearchStart() {
        closePanel(animate = false)
        emojiQuery.clear()
        emojiSearchUsage = prefs.loadEmojiUsage()
        emojiSearchCounts = emojiSearchUsage.countsByBase()
        emojiSearchChoices = prefs.loadEmojiChoices()
        emojiSearchTone = prefs.emojiSkinTone
        // The search field is a plain text field of its own: its strip offers words even where the
        // host field turns suggestions off, so the dictionaries load if that field skipped them.
        if (suggestionsOff) suggestionEngine.prepare(suggestionLanguages.map { it.id }, keyLayout)
        val searchKey = EmojiSearchBar.searchKeyColors(this, theme)
        keys?.apply {
            enterLook = emojiSearch.start(enterLook)
            actionEnter = searchKey
            layout = lettersPage()
            shift = ShiftState.OFF
        }
        symbolReturn.onLeaveSymbols()
        stripBoxRef?.visibility = View.VISIBLE
        emojiSearchBar?.visibility = View.VISIBLE
        syncAutofillVisibility()
        applyEmojiSearchWindow()
        refreshEmojiSearch()
    }

    override fun onPickSearchEmoji(emoji: String) {
        emojiSearchUsage = prefs.recordEmoji(emoji)
        onEmoji(emoji)
    }

    override fun onClearEmojiSearch() {
        emojiQuery.clear()
        refreshEmojiSearch()
    }

    override fun onCloseEmojiSearch() = exitEmojiSearch(restoreEmojiPanel = true)

    private fun exitEmojiSearch(restoreEmojiPanel: Boolean) {
        if (!emojiSearchActive && emojiSearchBar?.visibility != View.VISIBLE) return
        val restoreEnter = emojiSearch.end()
        emojiQuery.clear()
        emojiSearchBar?.visibility = View.GONE
        stripBoxRef?.visibility = View.VISIBLE
        if (restoreEnter != null) {
            keys?.apply {
                // The field's own keys again: its letters (emoji key, globe) or symbol page, and Enter.
                when (layout.name) {
                    "letters" -> layout = lettersPage()
                    "symbols" -> layout = Layouts.symbols(field, showLanguageKey)
                    "more" -> layout = Layouts.moreSymbols(field, showLanguageKey)
                }
                enterLook = restoreEnter
                actionEnter = null
            }
        }
        syncAutofillVisibility()
        applyEmojiSearchWindow()
        if (restoreEmojiPanel) openEmoji(animate = true) else refreshStrip()
    }

    /** The strip while searching: completions of the query's last word, as Gboard's. */
    private fun showEmojiSearchSuggestions() {
        val word = TextRules.wordBefore(emojiQuery)
        val query = if (word.isEmpty()) {
            null
        } else {
            SuggestionEngine.Query(word, TypingContext.NONE, suggestionLanguages.map { it.id }, keyLayout, autoCorrect = false)
        }
        stripQuery = query
        if (query == null) {
            showSlots(TextRules.StripSlots.EMPTY)
            return
        }
        val ready = suggestionEngine.latest(query)
        if (ready != null) showAnswer(ready) else suggestionEngine.request(query) { if (it.query == stripQuery) showAnswer(it) }
    }

    /** A word picked from the strip while searching replaces the query's last word. */
    private fun pickEmojiSearchWord(word: String) {
        var start = emojiQuery.length
        while (start > 0 && TextRules.isWordChar(emojiQuery[start - 1])) start--
        emojiQuery.setLength(start)
        emojiQuery.append(word).append(' ')
        refreshEmojiSearch()
    }

    private fun refreshEmojiSearch() {
        // The strip follows the query too (coalesced to one rebuild per frame).
        refreshStrip()
        val q = emojiQuery.toString()
        val catalog = EmojiData.catalogOrNull()
        val index = EmojiData.searchOrNull(suggestionLanguages)
        if (catalog == null || index == null) {
            emojiSearchBar?.update(q, emptyList())
            EmojiData.prepare(this, suggestionLanguages) { if (emojiSearchActive) refreshEmojiSearch() }
            return
        }
        val matches = if (q.isBlank()) {
            emojiSearchUsage.recent(EMOJI_SEARCH_RESULTS).filter { catalog.cellOf(it) != null }
        } else {
            index.search(q, limit = EMOJI_SEARCH_RESULTS) { emojiSearchCounts[it] ?: 0 }.map { e ->
                val cell = catalog.cellOf(e)
                if (cell == null) e else emojiSearchChoices.displayForm(cell, e, emojiSearchTone)
            }
        }
        emojiSearchBar?.update(q, matches)
    }

    // Glide typing ---------------------------------------------------------------------------------

    /** Glide works on letters in every field but passwords, number pads and phone pads, as on Gboard. */
    private fun glideAllowed(): Boolean =
        prefs.glideTyping && field != FieldKind.PASSWORD && field != FieldKind.NUMBER && field != FieldKind.PHONE

    /** Switches glide on or off for this field and readies the words for the current layout and languages. */
    private fun updateGlide() {
        val k = keys ?: return
        val engine = glideEngine
        k.glide.showTrail = prefs.glideTrail
        if (!glideAllowed() || engine == null) {
            k.glide.enabled = false
            return
        }
        k.glide.enabled = engine.ready
        val letters = keyLayout.row1 + keyLayout.row2 + keyLayout.row3
        val languages = suggestionLanguages.map { it.id }
        // The words come from the dictionaries the suggestion worker loads (glide waits for them) and
        // from the words the person typed often enough.
        suggestionEngine.glideWords(languages, keyLayout, GLIDE_LEARNED_MIN) { lexicons, learned ->
            val current = glideEngine ?: return@glideWords
            current.prepare(letters, languages, { lexicons[it] }, learned) {
                keys?.glide?.enabled = glideAllowed() && glideEngine?.ready == true
            }
        }
    }

    override fun onGlideStart() {
        strip?.toolbarForced = false
        clipChip.onInput()
        glideLive = emptyList()
        glideLiveGuess.reset()
        requestGlideContext()
    }

    override fun onGlideUpdate(stroke: GlideStroke) {
        val engine = glideEngine ?: return
        val locale = primaryLanguage.locale
        engine.decodeLive(stroke, glideContext) { candidates ->
            if (keys?.glide?.isGliding != true) return@decodeLive
            // One centred guess; a rare word half the path happens to fit keeps the last guess instead.
            val guess = glideLiveGuess.next(candidates) ?: return@decodeLive
            glideLive = listOf(GlideRules.applyShift(guess, stroke.shift, locale))
            refreshStrip()
        }
    }

    override fun onGlideCancel() {
        glideEngine?.cancelLive()
        glideContext = null
        glideContextSeq++
        if (glideLive.isNotEmpty()) {
            glideLive = emptyList()
            refreshStrip()
        }
    }

    override fun onGlideEnd(stroke: GlideStroke): Boolean {
        val engine = glideEngine ?: return false
        engine.cancelLive()
        glideLive = emptyList()
        val locale = primaryLanguage.locale
        val candidates = engine.decode(stroke, glideContext)
            .map { GlideRules.applyShift(it.word, stroke.shift, locale) }
            .distinct()
        glideContext = null
        glideContextSeq++
        val word = candidates.firstOrNull()
        if (word == null) {
            // No word: the view types the key under the finger instead (a short slide) or nothing.
            refreshStrip()
            return false
        }
        if (emojiSearchActive) {
            if (emojiQuery.isNotEmpty() && !emojiQuery.endsWith(' ')) emojiQuery.append(' ')
            emojiQuery.append(word.lowercase(locale))
            refreshEmojiSearch()
            return true
        }
        val ic = currentInputConnection ?: return false
        // What precedes the glided word once the word before it is finished (a composing word ends in a
        // letter), and the words before it for the suggestion history.
        val raw = ic.getTextBeforeCursor(CONTEXT_CHARS, 0) ?: ""
        val before: CharSequence = if (composing.isNotEmpty()) composing.toString() else raw
        val space = GlideRules.needsLeadingSpace(before)
        ic.beginBatchEdit()
        glideSession.word?.let { learn(it, glideWordContext) }
        if (composing.isNotEmpty()) finishWord(autocorrect = true, separator = "")
        glideSession.clear()
        glideWordContext = TextRules.typingContext(if (space) "$raw " else raw)
        if (space) {
            ic.commitText(" ", 1)
            beforeCursor.committed(" ")
        }
        // Finished text, as Gboard types it (no underline); the session still knows it, so a strip pick
        // swaps it and one backspace takes it.
        glideSession.commit(glideEditor(ic), word, candidates)
        ic.endBatchEdit()
        correction = null
        doubleSpaceUndo = false
        autoSpace = false
        lastCommittedWord = null
        composingContext = glideWordContext
        if (!shiftHeld && keys?.shift == ShiftState.ON) keys?.shift = ShiftState.OFF
        refreshStrip()
        return true
    }

    /**
     * Next-word knowledge for the decoder: the words the suggestion engine predicts after the word
     * before the cursor (the word being typed, when there is one). The strip usually has them already;
     * otherwise they are asked for in the background and used once they come, for this glide only.
     */
    private fun requestGlideContext() {
        val seq = ++glideContextSeq
        glideContext = null
        if (suggestionsOff) return
        val context = if (composing.isNotEmpty()) {
            (composingContext ?: TypingContext.NONE).then(composing.toString())
        } else {
            lastCommittedWord ?: TextRules.typingContext(currentInputConnection?.getTextBeforeCursor(CONTEXT_CHARS, 0) ?: return)
        }
        if (context.previous == null) return
        val query = SuggestionEngine.Query("", context, suggestionLanguages.map { it.id }, keyLayout, autoCorrect = false)
        val ready = suggestionEngine.latest(query)
        if (ready != null) {
            glideContext = glideContextOf(ready.predictions)
        } else {
            suggestionEngine.request(query) { if (seq == glideContextSeq) glideContext = glideContextOf(it.predictions) }
        }
    }

    private fun glideContextOf(predictions: List<String>): GestureDecoder.Context? = GlideRules.contextOf(predictions)

    /** The editor as [GlideSession] sees it. */
    private fun glideEditor(ic: InputConnection): GlideEditor = object : GlideEditor {
        override fun textBeforeCursor(n: Int): CharSequence? = ic.getTextBeforeCursor(n, 0)
        override fun commit(text: String) {
            ic.commitText(text, 1)
            beforeCursor.committed(text)
        }
        override fun deleteBeforeCursor(n: Int) {
            ic.deleteSurroundingText(n, 0)
            // The session checked these n chars are the glided word right before the cursor.
            beforeCursor.committed("", deletedBefore = n)
        }
    }

    /**
     * Ends the glided word before [next] is typed (null: Space, Enter, or anything else that just
     * finishes it), putting the pending space in first when [next] is a letter or an opening bracket;
     * punctuation such as "," keeps the space pending for the word after it. The glided word itself is
     * kept as glided. Returns true when it opened a batch edit, which the caller closes after its own
     * edits so the editor reports one selection change for all of them.
     */
    private fun settleGlide(next: String?, emoji: Boolean = false, endsOffer: Boolean = true): Boolean {
        if (!glideSession.active) return false
        val word = glideSession.word
        val tail = glideSession.tail
        val space = if (emoji) glideSession.beforeEmoji() else glideSession.beforeTyping(next.orEmpty())
        val ic = currentInputConnection
        // The text may have changed under us (a cursor move, the app editing it): then nothing is owed.
        if (ic == null || ic.getTextBeforeCursor(tail.length, 0)?.toString() != tail) {
            glideSession.clear()
            return false
        }
        ic.beginBatchEdit()
        if (word != null) learn(word, glideWordContext)
        if (word != null && endsOffer) clipChip.onWordCommitted()
        if (space) {
            ic.commitText(" ", 1)
            beforeCursor.committed(" ")
        }
        // The next word follows the glided one (punctuation in between leaves no word context).
        lastCommittedWord = if (word != null && space) glideWordContext.then(word) else null
        return true
    }

    /**
     * Finishes a glided word exactly as glided before something other than typing (emoji panel, a pasted
     * chip). No separator follows it, so the clip on offer stays (and a chip paste keeps its Undo).
     */
    private fun endGlidedWord() {
        if (settleGlide(null, endsOffer = false)) currentInputConnection?.endBatchEdit()
    }

    /**
     * Space, punctuation or Enter right after a word in a field that does not compose words (a password
     * field, a field without suggestions) commits that word, as [finishWord] does a composed one: the clip
     * on offer ends. One character is read only while a clip is on offer and the mirror does not know it;
     * [before] is the text before the cursor when the caller already has it.
     */
    private fun separatorAfterUncomposedWord(ic: InputConnection, before: CharSequence? = null) {
        if (composing.isNotEmpty() || clipChip.recent == null) return
        val uncomposed = suggestionsOff || field == FieldKind.PASSWORD
        if (!uncomposed || field == FieldKind.NUMBER || field == FieldKind.PHONE) return
        val last = before ?: beforeCursor.known() ?: ic.getTextBeforeCursor(1, 0)
        if (ClipChipState.separatorCommitsWord(last)) clipChip.onWordCommitted()
    }

    /** The first backspace right after a glide removes the whole glided word (its leading space stays). */
    private fun deleteGlidedWord(repeat: Int): Boolean {
        if (!glideSession.active) return false
        val ic = currentInputConnection
        if (ic == null || composing.isNotEmpty()) {
            glideSession.clear()
            return false
        }
        if (!glideSession.deleteWord(glideEditor(ic), repeat)) return false
        correction = null
        autoSpace = false
        lastCommittedWord = null
        updateAutoShift()
        refreshStrip()
        return true
    }

    /**
     * A strip pick right after a glide swaps the glided word in place and keeps the pending space. When
     * the word is no longer right before the cursor the pick does nothing but put the strip right.
     */
    private fun pickGlideAlternative(word: String): Boolean {
        // The strip shows the live guess during a glide; a tap on it with another finger means nothing yet.
        if (glideLive.isNotEmpty() || keys?.glide?.isGliding == true) return true
        if (glideSession.word == null || composing.isNotEmpty()) return false
        val ic = currentInputConnection ?: return false
        ic.beginBatchEdit()
        glideSession.pick(glideEditor(ic), word)
        ic.endBatchEdit()
        refreshStrip()
        return true
    }

    /**
     * Strip slots while gliding (the live guess) or right after (the alternatives either side of the
     * word's emoji, or of the word itself); null otherwise.
     */
    private fun glideStripSlots(): TextRules.StripSlots? {
        glideLive.firstOrNull()?.let { return GlideRules.liveSlots(it) }
        val word = glideSession.word ?: return null
        if (suggestionsOff || composing.isNotEmpty()) return null
        val emoji = glideEngine?.let { stripEmojiFor(word, it.emojiFor(word)) }
        return GlideRules.afterGlideSlots(word, glideSession.alternatives, emoji)
    }

    // Password managers ----------------------------------------------------------------------------

    override fun onCreateInlineSuggestionsRequest(uiExtras: android.os.Bundle): android.view.inputmethod.InlineSuggestionsRequest? =
        if (Build.VERSION.SDK_INT >= 30) runCatching { AutofillRow.request(this, theme) }.getOrNull() else null

    override fun onInlineSuggestionsResponse(response: android.view.inputmethod.InlineSuggestionsResponse): Boolean {
        if (Build.VERSION.SDK_INT < 30) return false
        val generation = ++autofillGeneration
        AutofillRow.inflate(this, response.inlineSuggestions) { views -> if (generation == autofillGeneration) showAutofill(views) }
        return true
    }

    private fun showAutofill(views: List<View>) {
        autofill?.show(views)
        autofillCount = views.size
        syncAutofillVisibility()
        updatePadStrip()
    }

    private fun commitImage(ic: InputConnection, uri: Uri, mime: String, label: String): Boolean {
        val info = InputContentInfo(uri, ClipDescription(label, arrayOf(mime)), null)
        return runCatching { ic.commitContent(info, InputConnection.INPUT_CONTENT_GRANT_READ_URI_PERMISSION, null) }.getOrDefault(false)
    }

    /** Opens the app: its Settings, the keyboard's Theme page alone (no animation, like Gboard's), or Home. */
    private fun openApp(settings: Boolean = false, theme: Boolean = false) {
        val intent = Intent(this, MainActivity::class.java)
            .addFlags(MainRoute.launchFlags(theme))
            .putExtra(MainActivity.EXTRA_OPEN_SETTINGS, settings)
            .putExtra(MainActivity.EXTRA_OPEN_THEME, theme)
        startActivity(intent)
    }

    // endregion

    // region shortcuts

    /** A choice from the comma key's long-press panel: the same actions as the emoji key and the toolbar. */
    override fun onShortcut(kind: ShortcutKind) =
        Choice.dispatch(kind, emoji = { onEmojiButton() }, tool = { onTool(it) }, settings = { onSettings() })

    // endregion

    private companion object {
        /** Typed this often before a word the dictionary lacks glides too. */
        const val GLIDE_LEARNED_MIN = 3
        const val EMOJI_SEARCH_RESULTS = 60
        /** Enough text before the cursor to hold the longest emoji sequence (a 16-unit tag flag). */
        const val GRAPHEME_LOOKBACK = 64
        /** Text read once when a swipe-delete starts; enough for every word a swipe across the keyboard can reach. */
        const val SWIPE_DELETE_LOOKBEHIND = 1_000
        const val CURSOR_LOOKAHEAD = 2_000
        /** Text read before a new word for its context; enough for two words. */
        const val CONTEXT_CHARS = 64
    }
}
