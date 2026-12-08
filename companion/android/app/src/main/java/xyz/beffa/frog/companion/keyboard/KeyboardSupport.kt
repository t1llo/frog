package xyz.beffa.frog.companion.keyboard

import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import xyz.beffa.frog.companion.CompanionApp
import xyz.beffa.frog.companion.clipboard.ContentReader

/** The keyboard's switches, shared by the keyboard and the app's Settings screen. */
class KeyboardPrefs internal constructor(private val prefs: SharedPreferences) {
    constructor(context: Context) : this(context.applicationContext.getSharedPreferences("keyboard", Context.MODE_PRIVATE))

    var sendCopies: Boolean
        get() = prefs.getBoolean("send_copies", true)
        set(v) = prefs.edit().putBoolean("send_copies", v).apply()
    var autocorrect: Boolean
        get() = prefs.getBoolean("autocorrect", true)
        set(v) = prefs.edit().putBoolean("autocorrect", v).apply()
    var autoCapitalize: Boolean
        get() = prefs.getBoolean("auto_capitalize", false)
        set(v) = prefs.edit().putBoolean("auto_capitalize", v).apply()
    var doubleSpacePeriod: Boolean
        get() = prefs.getBoolean("double_space_period", true)
        set(v) = prefs.edit().putBoolean("double_space_period", v).apply()
    var numberRow: Boolean
        get() = prefs.getBoolean("number_row", false)
        set(v) = prefs.edit().putBoolean("number_row", v).apply()
    var vibrate: Boolean
        get() = prefs.getBoolean("vibrate", false)
        set(v) = prefs.edit().putBoolean("vibrate", v).apply()
    var sound: Boolean
        get() = prefs.getBoolean("sound", false)
        set(v) = prefs.edit().putBoolean("sound", v).apply()
    /** Glide typing: trace words without lifting the finger. On by default, like Gboard. */
    var glideTyping: Boolean
        get() = prefs.getBoolean("glide_typing", true)
        set(v) = prefs.edit().putBoolean("glide_typing", v).apply()
    var glideTrail: Boolean
        get() = prefs.getBoolean("glide_trail", true)
        set(v) = prefs.edit().putBoolean("glide_trail", v).apply()

    /** Most recent first (legacy). */
    var recentEmoji: List<String>
        get() = prefs.getString("recent_emoji", null)?.split(' ')?.filter { it.isNotEmpty() }.orEmpty()
        set(v) = prefs.edit().putString("recent_emoji", v.joinToString(" ")).apply()

    /** Emoji usage: recently used order and use counts. */
    var emojiUsageRaw: String?
        get() = prefs.getString("emoji_usage", null)
        set(v) = prefs.edit().putString("emoji_usage", v).apply()

    fun loadEmojiUsage(): EmojiUsage = EmojiUsage.decode(emojiUsageRaw, recentEmoji)

    fun recordEmoji(emoji: String): EmojiUsage {
        val usage = loadEmojiUsage()
        usage.record(emoji)
        emojiUsageRaw = usage.encode()
        return usage
    }

    /** Skin tone or gender last picked per emoji (long-press popup), sticky like Gboard. */
    fun loadEmojiChoices(): EmojiVariantChoices = EmojiVariantChoices.decode(prefs.getString("emoji_variants", null))

    fun saveEmojiChoices(choices: EmojiVariantChoices) = prefs.edit().putString("emoji_variants", choices.encode()).apply()

    /** Default skin tone for emoji without a sticky choice: 0 = default yellow, 1..5 = light..dark. */
    var emojiSkinTone: Int
        get() = prefs.getInt("emoji_skin_tone", SkinTone.NONE).coerceIn(SkinTone.NONE, SkinTone.COUNT)
        set(v) = prefs.edit().putInt("emoji_skin_tone", v.coerceIn(SkinTone.NONE, SkinTone.COUNT)).apply()

    /** Recently used emoticons (:-) tab), newest first. */
    var recentEmoticons: List<String>
        get() = prefs.getString("recent_emoticons", null)?.split('\n')?.filter { it.isNotEmpty() }.orEmpty()
        set(v) = prefs.edit().putString("recent_emoticons", v.joinToString("\n")).apply()

    /** The person's words, word pairs and removed suggestions ([UserHistory]'s storage format). */
    var learnedWords: String?
        get() = prefs.getString("learned_words", null)
        set(v) = prefs.edit().putString("learned_words", v).apply()
    var learnedPairs: String?
        get() = prefs.getString("learned_pairs", null)
        set(v) = prefs.edit().putString("learned_pairs", v).apply()
    var blockedWords: String?
        get() = prefs.getString("blocked_words", null)
        set(v) = prefs.edit().putString("blocked_words", v).apply()

    /** Physical key layout, independent of [suggestionLanguages]. */
    var keyLayout: KeyLayout
        get() {
            val saved = prefs.getString("key_layout", null)?.let(KeyLayout::byId)
            if (saved != null) return saved
            // Migrate from older single-enum active_language pref if present.
            val legacy = prefs.getString("active_language", null)
            return when (legacy) {
                "de_umlaut" -> KeyLayout.QWERTZ_UMLAUT
                "de", "de_ch" -> KeyLayout.QWERTZ
                "fr" -> KeyLayout.AZERTY
                "es" -> KeyLayout.QWERTY_ES
                "en", "it", "pt", "nl" -> KeyLayout.QWERTY
                else -> KeyLayout.defaultFor()
            }
        }
        set(v) = prefs.edit().putString("key_layout", v.id).apply()

    /** Active word-suggestion languages in priority order (first wins ties); never empty. */
    var suggestionLanguages: List<SuggestionLanguage>
        get() {
            val raw = prefs.getString("suggestion_languages", null)
            if (raw != null) {
                val parsed = raw.split(',').mapNotNull(SuggestionLanguage::byId).distinct()
                if (parsed.isNotEmpty()) return parsed
            }
            // Migrate from older "languages" pref if present.
            val legacy = prefs.getString("languages", null)
            if (legacy != null) {
                val mapped = legacy.split(',').mapNotNull { id ->
                    when (id) {
                        "de_umlaut", "de_ch" -> SuggestionLanguage.DE
                        else -> SuggestionLanguage.byId(id)
                    }
                }.distinct()
                if (mapped.isNotEmpty()) return mapped
            }
            return SuggestionLanguage.defaultsFor()
        }
        set(v) {
            val clean = v.distinct().ifEmpty { listOf(SuggestionLanguage.EN) }
            prefs.edit().putString("suggestion_languages", clean.joinToString(",") { it.id }).apply()
        }

    /** The Theme page's card, by [KeyboardThemeStyle.id]. */
    var themeStyle: KeyboardThemeStyle
        get() = KeyboardThemeStyle.byId(prefs.getString(KEY_THEME_STYLE, null))
        set(v) = prefs.edit().putString(KEY_THEME_STYLE, v.id).apply()

    /** Settings > Layout > Keyboard height. */
    var heightPreset: KeyboardHeight
        get() = KeyboardHeight.byId(prefs.getString(KEY_HEIGHT_PRESET, null))
        set(v) = prefs.edit().putString(KEY_HEIGHT_PRESET, v.id).apply()

    /** Settings > Layout > Bottom spacing. */
    var bottomLift: KeyboardLift
        get() = KeyboardLift.byId(prefs.getString(KEY_BOTTOM_LIFT, null))
        set(v) = prefs.edit().putString(KEY_BOTTOM_LIFT, v.id).apply()

    companion object {
        const val KEY_THEME_STYLE = "theme_style"
        const val KEY_HEIGHT_PRESET = "height_preset"
        const val KEY_BOTTOM_LIFT = "bottom_lift"
    }
}

/** Keeps the keyboard's [UserHistory] in [KeyboardPrefs]; called on the suggestion thread. */
class PrefsHistoryStore(private val prefs: KeyboardPrefs) : SuggestionEngine.HistoryStore {
    override fun load(): UserHistory = UserHistory.decode(prefs.learnedWords, prefs.learnedPairs, prefs.blockedWords)

    override fun save(history: UserHistory) {
        prefs.learnedWords = history.encodeWords()
        prefs.learnedPairs = history.encodePairs()
        prefs.blockedWords = history.encodeBlocked()
    }
}

/** Whether Frog Keyboard is turned on and chosen, and the system screens that change it. */
object FrogKeyboard {
    private fun id(context: Context) = ComponentName(context, FrogKeyboardService::class.java)

    fun isEnabled(context: Context): Boolean {
        val imm = context.getSystemService(InputMethodManager::class.java) ?: return false
        return imm.enabledInputMethodList.any { it.component == id(context) }
    }

    /** True when Frog Keyboard is the keyboard in use: then it alone reads and sends every copy. */
    fun isSelected(context: Context): Boolean {
        val current = Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD) ?: return false
        return ComponentName.unflattenFromString(current) == id(context)
    }

    fun openEnableSettings(context: Context) {
        runCatching { context.startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    fun showPicker(context: Context) {
        context.getSystemService(InputMethodManager::class.java)?.showInputMethodPicker()
    }
}

/**
 * Sends every copy on this phone to the Mac. Android 10+ lets only the focused app and the keyboard in
 * use read the clipboard, so this works while Frog Keyboard is the chosen keyboard, in every app, with no
 * accessibility service and no flashing window.
 *
 * Clips an app marks sensitive (passwords from a password manager) stay on the phone, except short
 * numeric one-time codes, which are what you'd want on the Mac.
 */
class ClipSync(private val context: Context, private val onCopy: (Copy) -> Unit) {
    data class Copy(val text: String?, val image: Boolean, val sent: Boolean)

    private val clipboard = context.getSystemService(ClipboardManager::class.java)
    private val prefs = KeyboardPrefs(context)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val listener = ClipboardManager.OnPrimaryClipChangedListener { changed() }

    fun start() = clipboard?.addPrimaryClipChangedListener(listener)

    fun stop() = clipboard?.removePrimaryClipChangedListener(listener)

    private fun changed() {
        val clip = runCatching { clipboard?.primaryClip }.getOrNull() ?: return
        val label = clip.description?.label?.toString()
        // Frog itself just put this clip from the Mac on the clipboard.
        if (label == FROM_MAC_LABEL || label == FROM_MAC_IMAGE_LABEL) return
        val sensitive = clip.description?.extras?.getBoolean(EXTRA_IS_SENSITIVE, false) == true
        val snapshot = runCatching { ContentReader.primaryClip(context) }.getOrNull() ?: return
        val text = (snapshot as? ContentReader.ClipSnapshot.Text)?.text
        if (sensitive && (text == null || !ClipRules.isOneTimeCode(text))) {
            onCopy(Copy(null, image = false, sent = false))
            return
        }
        val controller = CompanionApp.controller(context)
        val send = prefs.sendCopies && controller.status.value.paired
        onCopy(Copy(text, image = snapshot is ContentReader.ClipSnapshot.Image, sent = send))
        if (!send) return
        scope.launch {
            runCatching { controller.send(ContentReader.fromSnapshot(context, snapshot), automatic = true) }
        }
    }

    companion object {
        /** ClipDescription.EXTRA_IS_SENSITIVE, which password managers also set before Android 13. */
        const val EXTRA_IS_SENSITIVE = "android.content.extra.IS_SENSITIVE"
        const val FROM_MAC_LABEL = "From Mac"
        const val FROM_MAC_IMAGE_LABEL = "Image from Mac"
    }
}

object ClipRules {
    private val code = Regex("^\\d{3,4}[ -]?\\d{2,4}$")

    /** "123456", "123 456", "1234-5678": a verification code, fine to send even when marked sensitive. */
    fun isOneTimeCode(text: String): Boolean = code.matches(text.trim())
}
