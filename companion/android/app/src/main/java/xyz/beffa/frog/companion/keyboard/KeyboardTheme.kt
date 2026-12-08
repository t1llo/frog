package xyz.beffa.frog.companion.keyboard

import android.content.Context
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Build
import androidx.core.content.ContextCompat
import androidx.core.content.res.ResourcesCompat
import xyz.beffa.frog.companion.R

/**
 * A keyboard theme, stored by [id] in [KeyboardPrefs.themeStyle]. [fixedDark] is null for themes that
 * follow the system's dark mode; the gallery's Default, Default Dark and solid colour themes keep one look.
 */
enum class KeyboardThemeStyle(val id: String, val label: String, val fixedDark: Boolean? = null) {
    DYNAMIC("dynamic", "Dynamic Color"),
    SYSTEM("system", "System Auto"),
    LIGHT("light", "Default", fixedDark = false),
    DARK("dark", "Default Dark", fixedDark = true),
    FROG("frog", "Frog"),
    CLEAN("clean", "Clean"),
    AMOLED("amoled", "AMOLED"),
    SAGE("sage", "Sage"),
    MIST("mist", "Mist", fixedDark = false),
    GRAPHITE("graphite", "Graphite", fixedDark = true),
    PAPER("paper", "Paper", fixedDark = false),
    CHARCOAL("charcoal", "Charcoal", fixedDark = true),
    CRIMSON("crimson", "Crimson", fixedDark = true),
    FOREST("forest", "Forest", fixedDark = true),
    OCEAN("ocean", "Ocean", fixedDark = true),
    VIOLET("violet", "Violet", fixedDark = true),

    // The first six colours of Gboard's Colors section, as Frog's own solid presets.
    SLATE("slate", "Slate", fixedDark = false),
    SLATE_DARK("slate_dark", "Slate Dark", fixedDark = true),
    CLOUD("cloud", "Cloud", fixedDark = false),
    STEEL("steel", "Steel", fixedDark = true),
    RED("red", "Red", fixedDark = true),
    GREEN("green", "Green", fixedDark = true),

    // "My themes": the user's own colours ([MyThemeStore]); dark or light follows their background.
    MY1("my1", "My theme 1"),
    MY2("my2", "My theme 2"),
    MY3("my3", "My theme 3"),
    MY4("my4", "My theme 4"),
    MY5("my5", "My theme 5"),
    MY6("my6", "My theme 6");

    /** One of the "My themes" slots. */
    val isMine: Boolean get() = this in MY_SLOTS

    companion object {
        fun byId(id: String?): KeyboardThemeStyle = entries.firstOrNull { it.id == id } ?: DYNAMIC

        /** The "My themes" slots, in slot order. */
        val MY_SLOTS: List<KeyboardThemeStyle> by lazy { listOf(MY1, MY2, MY3, MY4, MY5, MY6) }
    }
}

enum class KeyboardHeight(val id: String, val label: String, val rowDp: Float) {
    COMPACT("compact", "Compact", 51.5f),
    NORMAL("normal", "Normal", 58.9f),
    TALL("tall", "Tall", 65.5f);

    companion object {
        fun byId(id: String?): KeyboardHeight = entries.firstOrNull { it.id == id } ?: NORMAL
    }
}

enum class KeyboardLift(val id: String, val label: String, val extraBottomDp: Float) {
    // Low sits 4 dp closer to the navigation bar, still on top of the OEM 48 dp floor
    // ([bottomPaddingPx]); the 4 dp only reach into the space row's padding below its key face.
    LOW("low", "Low", -4f),
    NORMAL("normal", "Normal", 0f),
    RAISED("raised", "Raised", 16f);

    companion object {
        fun byId(id: String?): KeyboardLift = entries.firstOrNull { it.id == id } ?: NORMAL

        /**
         * The keyboard's bottom padding. OEM ROMs (e.g. OxygenOS/ColorOS on the OnePlus CPH2791) draw
         * the IME collapse chevron and keyboard switcher in a ~48 dp bar while the navigationBars
         * inset reports only 16 dp, so whenever there is a navigation inset at all it is at least
         * [oemFloorPx]. Every lift, Low included, is applied on top of that floor: dropping it would
         * put the space row under the system bar on those phones.
         */
        fun bottomPaddingPx(systemNavPx: Int, oemFloorPx: Int, extraPx: Int): Int {
            val floor = if (systemNavPx > 0) oemFloorPx else 0
            return (maxOf(systemNavPx, floor) + extraPx).coerceAtLeast(0)
        }
    }
}

/**
 * Keyboard design tokens matching Gboard's modern Material 3 flat surfaces, tonal containers,
 * pixel-snapped proportions, typography, and icon strokes 1:1.
 */
class KeyboardTheme(
    context: Context,
    val style: KeyboardThemeStyle = KeyboardThemeStyle.DYNAMIC,
    val heightPreset: KeyboardHeight = KeyboardHeight.NORMAL,
    val bottomLift: KeyboardLift = KeyboardLift.NORMAL,
    /** Resize mode's factor on the key rows' height ([KeyboardResize]); [applyResize] changes it live. */
    heightScale: Float = 1f,
    /** One-handed mode: lay the keyboard out for this width (dp) and its rows [OneHandedGeometry.ROW_SCALE] shorter. */
    val widthDpOverride: Float? = null,
    /** Resize mode's lift (dp) of the docked keyboard on top of [bottomLift] ([ResizeState]); [applyResize] changes it live. */
    resizeLiftDp: Float = 0f,
    /** The floating keyboard: Gboard's smaller card ([FloatingGeometry]). */
    val floating: Boolean = false,
) {
    /** A "My themes" slot's saved colours; null for every other theme. */
    private val myTheme: MyTheme? = if (style.isMine) MyThemeStore(context).get(style) else null

    /**
     * Dark surfaces: the system's dark mode, unless the theme keeps one look ([KeyboardThemeStyle.fixedDark])
     * or is one of the user's own, whose background decides ([MyTheme.isDark]).
     */
    val dark = MyTheme.isDark(
        style,
        myTheme,
        systemNight = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES,
    )
    val density = context.resources.displayMetrics.density
    private val fontScale = context.resources.configuration.fontScale
    /** Synced from KeyboardPrefs.vibrate so every keyboard surface respects the user's haptic setting. */
    var vibrateEnabled: Boolean = false

    fun dp(v: Float) = v * density
    fun sp(v: Float) = v * density * fontScale

    /**
     * Key labels: the device's Google Sans Text when it has one (Pixel firmware, what Gboard draws
     * with), otherwise the bundled Google Sans Flex (SIL OFL 1.1), so keys look alike on every OEM.
     */
    val keyFace: Typeface = systemFace("google-sans-text") ?: bundledFace(context, R.font.google_sans_flex_regular) ?: Typeface.DEFAULT
    val keyMediumFace: Typeface = systemFace("google-sans-text-medium")
        ?: bundledFace(context, R.font.google_sans_flex_medium)
        ?: Typeface.create("sans-serif-medium", Typeface.NORMAL)
    /** The 12/34 key's heavier digits. */
    val keyBoldFace: Typeface = Typeface.create(keyMediumFace, Typeface.BOLD)

    /**
     * Key-face labels (letters, digits, symbols, previews and long-press panels): the device's Google
     * Sans Text when it has one, otherwise Frog Key Sans, Google Sans Flex (SIL OFL 1.1) fitted glyph by
     * glyph to Gboard's key labels (tools/key_font). The strip and panels keep [keyFace].
     */
    private val systemKeyLabelFace: Typeface? = systemFace("google-sans-text")
    private val fittedKeyLabelFace: Typeface? =
        if (systemKeyLabelFace == null) bundledFace(context, R.font.key_label_regular) else null
    val keyLabelFace: Typeface = systemKeyLabelFace ?: fittedKeyLabelFace ?: keyFace

    /**
     * Whether keys draw with Frog Key Sans, the face KeyLabels' per-glyph shifts and the vector ';'
     * were measured with; Gboard's own Google Sans Text (or a plain fallback) takes none of them.
     */
    val keyLabelsFitted: Boolean = fittedKeyLabelFace != null

    /** Page-switch labels (?123, ABC, =\<, 12/34) and corner hint digits, fitted like [keyLabelFace]. */
    val keyLabelMediumFace: Typeface = systemFace("google-sans-text-medium")
        ?: bundledFace(context, R.font.key_label_medium)
        ?: keyMediumFace

    private fun systemFace(family: String): Typeface? =
        Typeface.create(family, Typeface.NORMAL).takeIf { it != Typeface.DEFAULT }

    private fun bundledFace(context: Context, res: Int): Typeface? =
        runCatching { ResourcesCompat.getFont(context, res) }.getOrNull()

    private val palette: KeyboardPalettes.Palette =
        myTheme?.let(KeyboardPalettes::customPalette) ?: KeyboardPalettes.buildPalette(context, style, dark)

    val background = palette.background
    val stripBackground = palette.stripBackground
    val key = palette.key
    val specialKey = palette.specialKey
    val onSpecialKey = palette.onSpecialKey
    val enterKey = palette.enterKey
    val onEnterKey = palette.onEnterKey
    val pressedEnterKey = palette.pressedEnterKey
    val modeKey = palette.modeKey
    val onModeKey = palette.onModeKey
    val pressedModeKey = palette.pressedModeKey
    val padDeleteKey = palette.padDeleteKey
    val onPadDeleteKey = palette.onPadDeleteKey
    val pressedPadDeleteKey = palette.pressedPadDeleteKey
    val panelTonal = palette.panelTonal
    val onPanelTonal = palette.onPanelTonal
    val pressedPanelTonal = palette.pressedPanelTonal
    val pressedKey = palette.pressedKey
    val pressedSpecialKey = palette.pressedSpecialKey
    val card = palette.card
    val cardBorder = palette.cardBorder
    val ink = palette.ink
    val hintInk = palette.hintInk
    val muted = palette.muted
    val separator = palette.separator
    val accent = palette.accent
    val accentSoft = palette.accentSoft
    val onAccent = palette.onAccent
    val popup = palette.popup

    val good = if (dark) 0xFF4CC38A.toInt() else 0xFF2B8A57.toInt()
    val warning = if (dark) 0xFFE0A84A.toInt() else 0xFFB7791F.toInt()
    val danger = if (dark) 0xFFE56B6F.toInt() else 0xFFC83E43.toInt()

    /** Width scale against a 411 dp phone, used by the strip and panels for their own spacing. */
    val widthScale = ((widthDpOverride ?: context.resources.configuration.screenWidthDp.toFloat()).coerceIn(320f, 440f) / 411f)

    private val screenWidthDp = context.resources.configuration.screenWidthDp.toFloat()
    private val screenHeightDp = context.resources.configuration.screenHeightDp.toFloat()

    /** Gboard's px at 1080 px (360 dp) to px here: the floating card's measures ([FloatingGeometry]). */
    val referenceUnit = FloatingGeometry.unit(density, screenWidthDp)

    /** Resize mode's factor on the key rows' height ([KeyboardResize]), changed live by [applyResize]. */
    var heightScale: Float = KeyboardResize.clamp(heightScale)
        private set

    /** Resize mode's lift (dp) of the docked keyboard above its navigation band, changed live by [applyResize]. */
    var resizeLiftDp: Float = if (floating) 0f else ResizeState.clampLift(resizeLiftDp)
        private set

    /**
     * Gboard's key-area geometry for this window (see [KeyboardGeometry]): the floating card's own
     * ([FloatingGeometry.metrics]) while floating; resize mode scales the key rows, live through [applyResize].
     */
    var metrics: KeyboardMetrics = buildMetrics()
        private set

    private fun buildMetrics(): KeyboardMetrics {
        val rows = KeyboardGeometry.presetFactor(heightPreset) * heightScale
        if (floating) return FloatingGeometry.metrics(density, screenWidthDp, screenHeightDp, rows)
        return KeyboardMetrics(
            density = density,
            widthDp = widthDpOverride ?: screenWidthDp,
            heightDp = screenHeightDp,
            heightFactor = rows * (if (widthDpOverride != null) OneHandedGeometry.ROW_SCALE else 1f),
        )
    }

    /**
     * The bar's round buttons, icons and side anchors shrink by this: 96 of 102 px one-handed
     * ([OneHandedGeometry.STRIP_CONTROL_SCALE]), 80 floating ([FloatingGeometry.BAR_CONTROL_SCALE]).
     */
    val stripControlScale = when {
        floating -> FloatingGeometry.BAR_CONTROL_SCALE
        widthDpOverride != null -> OneHandedGeometry.STRIP_CONTROL_SCALE
        else -> 1f
    }
    val rowHeight: Float get() = metrics.keyRows.pitch

    /** The bar's height; floating, from the card's top to its first key row. */
    val stripHeight: Float
        get() = if (floating) FloatingGeometry.BAR_HEIGHT_REF * referenceUnit * metrics.capFactor else metrics.stripHeight

    /** Vertical centre of the strip's icons, suggestions and chips, from the strip top. */
    val stripRowCenter: Float
        get() = if (floating) FloatingGeometry.BAR_ROW_CENTER_REF * referenceUnit * metrics.capFactor else metrics.stripRowCenter

    val extraBottomPx: Int get() = dp(bottomLift.extraBottomDp + resizeLiftDp).toInt()

    val radius: Float
        get() = if (floating) {
            FloatingGeometry.keyRadius(referenceUnit, KeyboardGeometry.presetFactor(heightPreset) * heightScale) * metrics.capFactor
        } else {
            metrics.radius
        }

    /**
     * Resize mode, live: the key rows at [scale] and the docked keyboard [liftDp] higher. Views read
     * the new geometry on their next layout; true when anything changed.
     */
    fun applyResize(scale: Float, liftDp: Float): Boolean {
        val s = KeyboardResize.clamp(scale)
        val l = if (floating) 0f else ResizeState.clampLift(liftDp)
        if (s == heightScale && l == resizeLiftDp) return false
        resizeLiftDp = l
        if (s != heightScale) {
            heightScale = s
            metrics = buildMetrics()
        }
        return true
    }
}

/**
 * Which of the theme's fills a key face takes, as Gboard colours them: letters and the space bar are
 * [KEY]; Shift, Delete, the bottom row's punctuation and the symbol pages' third-row page keys are
 * [FUNCTION]; Enter, the bottom row's ?123 / ABC ([MODE]) and the pads' Delete ([PAD_DELETE]) have
 * colours of their own. On the number and phone pads only the last column is a function key.
 */
enum class KeyRole {
    KEY, FUNCTION, ENTER, MODE, PAD_DELETE;

    companion object {
        /** The role of a [type] key on the bottom row ([bottomRow]) or in a pad's last column ([lastColumn]). */
        fun of(type: KeyType, padStyle: Boolean, bottomRow: Boolean, lastColumn: Boolean): KeyRole = when {
            type == KeyType.ENTER -> ENTER
            padStyle -> when {
                type == KeyType.DELETE -> PAD_DELETE
                lastColumn -> FUNCTION
                else -> KEY
            }
            bottomRow && (type == KeyType.TO_SYMBOLS || type == KeyType.TO_LETTERS) -> MODE
            // The bottom row's comma, period (and @ / < >) are function keys.
            type == KeyType.CHAR -> if (bottomRow) FUNCTION else KEY
            type == KeyType.SPACE || type == KeyType.EMOJI || type == KeyType.LANGUAGE || type == KeyType.TO_NUMBERS -> KEY
            else -> FUNCTION
        }
    }
}

/**
 * Every keyboard theme's colours. All but [dynamicPalette] are plain numbers, so the app's theme
 * gallery ([xyz.beffa.frog.companion.ui.ThemeCatalog]) and JVM tests read the palettes the keys use.
 */
internal object KeyboardPalettes {
    /**
     * One theme's colours; [KeyboardTheme] exposes each as a property. Function keys (Shift, Delete,
     * the bottom row's comma and period, the pads' last column) are [specialKey]; three keys have
     * roles of their own, as in Gboard's Material You themes: Enter ([enterKey]), the bottom row's
     * letters/symbols switch ?123 / ABC ([modeKey]) and the number and phone pads' Delete
     * ([padDeleteKey]). Themes without them draw those keys like the other function keys.
     * [panelTonal] is the panels' tonal fill (the text-editing panel's Select when on, the clipboard
     * card's pill, the Mac and language pages' selected chips and icon discs, resize mode's Reset):
     * the function keys' colour, except in Material You dark, where the keys turned neutral2 700 in
     * r4 and the panels keep the accent2 700 / 100 pair the r3 captures were judged on.
     */
    data class Palette(
        val background: Int,
        val stripBackground: Int,
        val key: Int,
        val specialKey: Int,
        val onSpecialKey: Int,
        val enterKey: Int,
        val onEnterKey: Int,
        val pressedKey: Int,
        val pressedSpecialKey: Int,
        val card: Int,
        val cardBorder: Int,
        val ink: Int,
        val hintInk: Int,
        val muted: Int,
        val separator: Int,
        val accent: Int,
        val accentSoft: Int,
        val onAccent: Int,
        val popup: Int,
        val pressedEnterKey: Int = pressedSpecialKey,
        val modeKey: Int = specialKey,
        val onModeKey: Int = onSpecialKey,
        val pressedModeKey: Int = pressedSpecialKey,
        val padDeleteKey: Int = specialKey,
        val onPadDeleteKey: Int = onSpecialKey,
        val pressedPadDeleteKey: Int = pressedSpecialKey,
        val panelTonal: Int = specialKey,
        val onPanelTonal: Int = onSpecialKey,
        val pressedPanelTonal: Int = pressedSpecialKey,
    )

    /** How far a pressed Enter, ?123 / ABC or pad Delete key moves from its fill towards its glyph's ink. */
    const val PRESSED_TONAL_MIX = 0.12f

    /**
     * A pressed function key (Shift, Delete, the bottom row's punctuation) in Material You dark:
     * neutral2 400, M3's outline tone. Gboard's held Delete reads #8C8D97-#8F9099 in the r04b
     * rec_delete_hold dark recording (its rest #44464F reads #3F444C there), far lighter than the
     * former 16% mix towards the ink (#5D5E67). Measured on video only: a still capture of a pressed
     * key may refine it. [CLEAN_DARK_PRESSED_FUNCTION] is the same tone on the baseline wallpaper.
     */
    const val DARK_PRESSED_FUNCTION = android.R.color.system_neutral2_400

    fun buildPalette(context: Context, style: KeyboardThemeStyle, dark: Boolean): Palette {
        if (style == KeyboardThemeStyle.DYNAMIC && Build.VERSION.SDK_INT >= 31) {
            return dynamicPalette(context, dark)
        }
        if (style.isMine) {
            MyThemeStore(context).get(style)?.let { return customPalette(it) }
        }
        return fixedPalette(style, dark)
    }

    /** A "My themes" keyboard: the solid presets' recipe, with ink for its own background. */
    fun customPalette(theme: MyTheme): Palette =
        solidPalette(theme.background.toLong() and 0xFFFFFFFFL, theme.key.toLong() and 0xFFFFFFFFL, theme.accent.toLong() and 0xFFFFFFFFL, theme.dark)

    /**
     * [style]'s palette without wallpaper colours: Dynamic Color falls back to Clean, Material You's
     * baseline. [dark] is the system's dark mode; themes with [KeyboardThemeStyle.fixedDark] ignore it.
     */
    fun fixedPalette(style: KeyboardThemeStyle, dark: Boolean): Palette {
        val d = style.fixedDark ?: dark
        return when (style) {
            KeyboardThemeStyle.DYNAMIC, KeyboardThemeStyle.CLEAN -> cleanPalette(d)
            KeyboardThemeStyle.SYSTEM, KeyboardThemeStyle.LIGHT, KeyboardThemeStyle.DARK -> defaultPalette(d)
            KeyboardThemeStyle.FROG -> frogPalette(d)
            KeyboardThemeStyle.AMOLED -> amoledPalette(d)
            KeyboardThemeStyle.SAGE -> sagePalette(d)
            KeyboardThemeStyle.MIST -> solidPalette(0xFFE3E9EC, 0xFFF7F9FA, 0xFF1F7A70, d)
            KeyboardThemeStyle.GRAPHITE -> solidPalette(0xFF202629, 0xFF343C40, 0xFF7FCBBF, d)
            KeyboardThemeStyle.PAPER -> solidPalette(0xFFECECE6, 0xFFFFFFFF, 0xFF2F62D0, d)
            KeyboardThemeStyle.CHARCOAL -> solidPalette(0xFF2B2D30, 0xFF414448, 0xFF8AB4F8, d)
            KeyboardThemeStyle.CRIMSON -> solidPalette(0xFF9F2A26, 0xFFB8443F, 0xFFFFC9C2, d)
            KeyboardThemeStyle.FOREST -> solidPalette(0xFF2E6B43, 0xFF3F8257, 0xFFCDEFD5, d)
            KeyboardThemeStyle.OCEAN -> solidPalette(0xFF1C4F8A, 0xFF2F66A6, 0xFFCFE3FF, d)
            KeyboardThemeStyle.VIOLET -> solidPalette(0xFF4E3A86, 0xFF64509E, 0xFFE4D9FF, d)
            // Gboard's first Colors cards, sampled from its Theme page: background, space bar, enter.
            // Red and green keep keys of their own: Gboard's pale space bars (#DF8888, #97CA99) would
            // not carry white letters.
            KeyboardThemeStyle.SLATE -> solidPalette(0xFFECEFF1, 0xFFC9CED1, 0xFF4DB6AC, d)
            KeyboardThemeStyle.SLATE_DARK -> solidPalette(0xFF263238, 0xFF3B464C, 0xFF80CBC4, d)
            KeyboardThemeStyle.CLOUD -> solidPalette(0xFFF8F9FA, 0xFFE1E2E2, 0xFF1A73E8, d)
            KeyboardThemeStyle.STEEL -> solidPalette(0xFF363B40, 0xFF565A5E, 0xFF5E97F6, d)
            KeyboardThemeStyle.RED -> solidPalette(0xFFC62828, 0xFFD23E3E, 0xFFF44336, d)
            KeyboardThemeStyle.GREEN -> solidPalette(0xFF43A047, 0xFF56A95A, 0xFF2D7D32, d)
            // A "My themes" slot without colours in reach (no Context, or an empty slot).
            KeyboardThemeStyle.MY1, KeyboardThemeStyle.MY2, KeyboardThemeStyle.MY3,
            KeyboardThemeStyle.MY4, KeyboardThemeStyle.MY5, KeyboardThemeStyle.MY6 -> cleanPalette(d)
        }
    }

    /**
     * A solid colour theme from three colours: the keyboard [background], its letter [key]s and the
     * [accent] of the enter key. The rest is mixed from them, so every preset reads alike.
     */
    private fun solidPalette(background: Long, key: Long, accent: Long, dark: Boolean): Palette {
        val bg = background.toInt()
        val k = key.toInt()
        val a = accent.toInt()
        val ink = if (dark) 0xFFF1F3F4.toInt() else 0xFF1B1C1F.toInt()
        // White on mid blues such as #1A73E8 (0.41), dark ink on light accents.
        val onAccent = if (luminance(a) > 0.45f) 0xFF1B1C1F.toInt() else 0xFFFFFFFF.toInt()
        val special = mix(k, a, 0.18f)
        return Palette(
            background = bg,
            stripBackground = bg,
            key = k,
            specialKey = special,
            onSpecialKey = ink,
            enterKey = a,
            onEnterKey = onAccent,
            pressedKey = mix(k, ink, 0.14f),
            pressedSpecialKey = mix(special, ink, 0.14f),
            card = k,
            cardBorder = if (dark) 0x1AFFFFFF else 0x14000000,
            ink = ink,
            hintInk = mix(ink, bg, 0.22f),
            muted = mix(ink, bg, 0.36f),
            separator = mix(ink, bg, 0.75f),
            accent = a,
            accentSoft = (a and 0x00FFFFFF) or ((if (dark) 0x33 else 0x24) shl 24),
            onAccent = onAccent,
            popup = special,
        )
    }

    /** Per-channel mix of two opaque colours, [t] of the way from [a] to [b]. */
    fun mix(a: Int, b: Int, t: Float): Int {
        fun ch(shift: Int) = Math.round(((a shr shift) and 0xFF) * (1 - t) + ((b shr shift) and 0xFF) * t)
        return (0xFF shl 24) or (ch(16) shl 16) or (ch(8) shl 8) or ch(0)
    }

    /** Approximate relative luminance (0 black, 1 white), for choosing ink on a colour. */
    fun luminance(color: Int): Float =
        (0.2126f * ((color shr 16) and 0xFF) + 0.7152f * ((color shr 8) and 0xFF) + 0.0722f * (color and 0xFF)) / 255f

    /** Gboard's Material You keys, in the wallpaper's system colours. */
    fun dynamicPalette(context: Context, dark: Boolean): Palette =
        dynamicPalette(dark, Build.VERSION.SDK_INT) { ContextCompat.getColor(context, it) }

    /**
     * Gboard's Material You keys from the system colours [sys] resolves (android.R.color ids) on API
     * [sdk]. Both themes: Enter is accent1 200 with accent1 900 ink, ?123 / ABC accent2 200 with
     * accent2 900, the pads' Delete accent3 100 with accent3 900. The other function keys are
     * accent2 100 with accent2 700 ink in light, neutral2 700 with neutral1 100 in dark.
     */
    fun dynamicPalette(dark: Boolean, sdk: Int, sys: (Int) -> Int): Palette {
        val enter = sys(android.R.color.system_accent1_200)
        val onEnter = sys(android.R.color.system_accent1_900)
        val mode = sys(android.R.color.system_accent2_200)
        val onMode = sys(android.R.color.system_accent2_900)
        val padDelete = sys(android.R.color.system_accent3_100)
        val onPadDelete = sys(android.R.color.system_accent3_900)
        return if (dark) {
            val n1_900 = sys(android.R.color.system_neutral1_900)
            val n1_800 = sys(android.R.color.system_neutral1_800)
            val n1_700 = sys(android.R.color.system_neutral1_700)
            val n2_800 = sys(android.R.color.system_neutral2_800)
            val bg = if (sdk >= 34) {
                sys(android.R.color.system_surface_container_dark)
            } else {
                blendArgb(n1_900, n2_800, 0.22f)
            }
            val keyColor = if (sdk >= 34) {
                sys(android.R.color.system_surface_container_highest_dark)
            } else {
                blendArgb(n1_800, n1_700, 0.20f)
            }
            val special = sys(android.R.color.system_neutral2_700)
            val panelTonal = sys(android.R.color.system_accent2_700)
            val inkColor = sys(android.R.color.system_neutral1_100)
            val accentColor = sys(android.R.color.system_accent1_200)
            Palette(
                background = bg,
                stripBackground = bg,
                key = keyColor,
                specialKey = special,
                onSpecialKey = inkColor,
                enterKey = enter,
                onEnterKey = onEnter,
                // Gboard's pressed letter key takes the function keys' tone.
                pressedKey = special,
                pressedSpecialKey = sys(DARK_PRESSED_FUNCTION),
                card = keyColor,
                cardBorder = 0x1AFFFFFF,
                ink = inkColor,
                hintInk = sys(android.R.color.system_neutral2_200),
                muted = sys(android.R.color.system_neutral2_300),
                separator = sys(android.R.color.system_neutral2_700),
                accent = accentColor,
                accentSoft = withAlpha(accentColor, 0x33),
                onAccent = sys(android.R.color.system_accent1_900),
                // The clipboard's popup keeps its tone from before the function keys turned neutral.
                popup = blendArgb(panelTonal, keyColor, 0.30f),
                pressedEnterKey = blendArgb(enter, onEnter, PRESSED_TONAL_MIX),
                modeKey = mode,
                onModeKey = onMode,
                pressedModeKey = blendArgb(mode, onMode, PRESSED_TONAL_MIX),
                padDeleteKey = padDelete,
                onPadDeleteKey = onPadDelete,
                pressedPadDeleteKey = blendArgb(padDelete, onPadDelete, PRESSED_TONAL_MIX),
                panelTonal = panelTonal,
                onPanelTonal = sys(android.R.color.system_accent2_100),
                pressedPanelTonal = blendArgb(panelTonal, inkColor, 0.16f),
            )
        } else {
            val bg = if (sdk >= 34) {
                sys(android.R.color.system_surface_container_light)
            } else {
                blendArgb(
                    sys(android.R.color.system_neutral1_50),
                    sys(android.R.color.system_neutral1_100),
                    0.20f,
                )
            }
            val keyColor = sys(android.R.color.system_neutral1_0)
            val special = sys(android.R.color.system_accent2_100)
            val onSpecial = sys(android.R.color.system_accent2_700)
            val inkColor = sys(android.R.color.system_neutral1_900)
            val accentColor = sys(android.R.color.system_accent1_600)
            Palette(
                background = bg,
                stripBackground = bg,
                key = keyColor,
                specialKey = special,
                onSpecialKey = onSpecial,
                enterKey = enter,
                onEnterKey = onEnter,
                // Gboard's pressed letter key is the highest surface container tone (#E2E2E9 on the baseline palette).
                pressedKey = if (sdk >= 34) sys(android.R.color.system_surface_container_highest_light) else sys(android.R.color.system_neutral1_100),
                pressedSpecialKey = blendArgb(special, inkColor, 0.12f),
                card = keyColor,
                cardBorder = 0x14000000,
                ink = inkColor,
                hintInk = sys(android.R.color.system_neutral2_700),
                muted = sys(android.R.color.system_neutral2_600),
                separator = sys(android.R.color.system_neutral2_200),
                accent = accentColor,
                accentSoft = withAlpha(accentColor, 0x22),
                onAccent = keyColor,
                popup = special,
                pressedEnterKey = blendArgb(enter, onEnter, PRESSED_TONAL_MIX),
                modeKey = mode,
                onModeKey = onMode,
                pressedModeKey = blendArgb(mode, onMode, PRESSED_TONAL_MIX),
                padDeleteKey = padDelete,
                onPadDeleteKey = onPadDelete,
                pressedPadDeleteKey = blendArgb(padDelete, onPadDelete, PRESSED_TONAL_MIX),
            )
        }
    }

    /** androidx ColorUtils.blendARGB without Android: every channel (alpha too) [t] of the way from [a] to [b], truncated. */
    fun blendArgb(a: Int, b: Int, t: Float): Int {
        fun ch(shift: Int) = (((a ushr shift) and 0xFF) * (1 - t) + ((b ushr shift) and 0xFF) * t).toInt()
        return (ch(24) shl 24) or (ch(16) shl 16) or (ch(8) shl 8) or ch(0)
    }

    private fun withAlpha(color: Int, alpha: Int): Int = (color and 0x00FFFFFF) or (alpha shl 24)

    /** The gallery's Default and Default Dark: Material's baseline blues with a filled enter key. */
    private fun defaultPalette(dark: Boolean) = if (dark) {
        Palette(
            background = 0xFF1E1F20.toInt(),
            stripBackground = 0xFF1E1F20.toInt(),
            key = 0xFF444746.toInt(),
            specialKey = 0xFF35425A.toInt(),
            onSpecialKey = 0xFFD3E3FD.toInt(),
            enterKey = 0xFFA8C7FA.toInt(),
            onEnterKey = 0xFF062E6F.toInt(),
            pressedKey = 0xFF5A5D5C.toInt(),
            pressedSpecialKey = 0xFF46546E.toInt(),
            card = 0xFF2D2F31.toInt(),
            cardBorder = 0x1AFFFFFF,
            ink = 0xFFE3E3E3.toInt(),
            hintInk = 0xFFC4C7C5.toInt(),
            muted = 0xFF9AA0A6.toInt(),
            separator = 0xFF444746.toInt(),
            accent = 0xFFA8C7FA.toInt(),
            accentSoft = 0x33A8C7FA,
            onAccent = 0xFF062E6F.toInt(),
            popup = 0xFF35425A.toInt(),
        )
    } else {
        Palette(
            background = 0xFFF0F4F9.toInt(),
            stripBackground = 0xFFF0F4F9.toInt(),
            key = 0xFFFFFFFF.toInt(),
            specialKey = 0xFFD3E3FD.toInt(),
            onSpecialKey = 0xFF041E49.toInt(),
            enterKey = 0xFF0B57D0.toInt(),
            onEnterKey = 0xFFFFFFFF.toInt(),
            pressedKey = 0xFFDDE3EA.toInt(),
            pressedSpecialKey = 0xFFBCCFEF.toInt(),
            card = 0xFFFFFFFF.toInt(),
            cardBorder = 0x14000000,
            ink = 0xFF1F1F1F.toInt(),
            hintInk = 0xFF444746.toInt(),
            muted = 0xFF5F6368.toInt(),
            separator = 0xFFC4C7C5.toInt(),
            accent = 0xFF0B57D0.toInt(),
            accentSoft = 0x220B57D0,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFFD3E3FD.toInt(),
        )
    }

    /**
     * Material You's baseline: [dynamicPalette] on the default wallpaper colours, as plain numbers
     * (Gboard's keys measured on the r03 captures, the same in both themes for Enter, ?123 / ABC and
     * the pads' Delete).
     */
    private fun cleanPalette(dark: Boolean) = if (dark) {
        Palette(
            background = 0xFF1E1F25.toInt(),
            stripBackground = 0xFF1E1F25.toInt(),
            key = 0xFF33343A.toInt(),
            specialKey = 0xFF44464F.toInt(),
            onSpecialKey = 0xFFE2E2E9.toInt(),
            enterKey = 0xFFB0C6FF.toInt(),
            onEnterKey = 0xFF001945.toInt(),
            pressedKey = 0xFF44464F.toInt(),
            pressedSpecialKey = CLEAN_DARK_PRESSED_FUNCTION,
            card = 0xFF2B2D33.toInt(),
            cardBorder = 0x1AFFFFFF,
            ink = 0xFFE2E2E9.toInt(),
            hintInk = 0xFFC5C6D0.toInt(),
            muted = 0xFFA1A4AE.toInt(),
            separator = 0xFF44464F.toInt(),
            accent = 0xFFB8C4FF.toInt(),
            accentSoft = 0x33B8C4FF,
            onAccent = 0xFF1E2952.toInt(),
            popup = 0xFF4D546B.toInt(),
            pressedEnterKey = CLEAN_PRESSED_ENTER,
            modeKey = CLEAN_MODE,
            onModeKey = CLEAN_ON_MODE,
            pressedModeKey = CLEAN_PRESSED_MODE,
            padDeleteKey = CLEAN_PAD_DELETE,
            onPadDeleteKey = CLEAN_ON_PAD_DELETE,
            pressedPadDeleteKey = CLEAN_PRESSED_PAD_DELETE,
            panelTonal = 0xFF404659.toInt(),
            onPanelTonal = 0xFFDCE2F9.toInt(),
            pressedPanelTonal = 0xFF545B73.toInt(),
        )
    } else {
        Palette(
            background = 0xFFEEEDF4.toInt(),
            stripBackground = 0xFFEEEDF4.toInt(),
            key = 0xFFFFFFFF.toInt(),
            specialKey = 0xFFDCE2F9.toInt(),
            onSpecialKey = 0xFF404659.toInt(),
            enterKey = 0xFFB0C6FF.toInt(),
            onEnterKey = 0xFF001945.toInt(),
            pressedKey = 0xFFE2E2E9.toInt(),
            pressedSpecialKey = 0xFFC5CEE8.toInt(),
            card = 0xFFFFFFFF.toInt(),
            cardBorder = 0x14000000,
            ink = 0xFF1A1B20.toInt(),
            hintInk = 0xFF44464F.toInt(),
            muted = 0xFF5F626D.toInt(),
            separator = 0xFFC5C6D0.toInt(),
            accent = 0xFF3E5AA9.toInt(),
            accentSoft = 0x223E5AA9,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFFDCE2F9.toInt(),
            pressedEnterKey = CLEAN_PRESSED_ENTER,
            modeKey = CLEAN_MODE,
            onModeKey = CLEAN_ON_MODE,
            pressedModeKey = CLEAN_PRESSED_MODE,
            padDeleteKey = CLEAN_PAD_DELETE,
            onPadDeleteKey = CLEAN_ON_PAD_DELETE,
            pressedPadDeleteKey = CLEAN_PRESSED_PAD_DELETE,
        )
    }

    // Clean's Enter (accent1 200 / 900), ?123 / ABC (accent2 200 / 900) and pad Delete (accent3 100 /
    // 900) in both themes, pressed [PRESSED_TONAL_MIX] of the way to their ink.
    private val CLEAN_PRESSED_ENTER = 0xFF9AB1E8.toInt()
    private val CLEAN_MODE = 0xFFC0C6DC.toInt()
    private val CLEAN_ON_MODE = 0xFF151B2C.toInt()
    private val CLEAN_PRESSED_MODE = 0xFFABB1C6.toInt()
    private val CLEAN_PAD_DELETE = 0xFFFDD7FA.toInt()
    private val CLEAN_ON_PAD_DELETE = 0xFF2A122C.toInt()
    private val CLEAN_PRESSED_PAD_DELETE = 0xFFE3BFE1.toInt()

    /** [DARK_PRESSED_FUNCTION] on the baseline wallpaper (neutral2 400). */
    val CLEAN_DARK_PRESSED_FUNCTION = 0xFF8F9099.toInt()

    private fun frogPalette(dark: Boolean) = if (dark) {
        Palette(
            background = 0xFF1B1E1C.toInt(),
            stripBackground = 0xFF1B1E1C.toInt(),
            key = 0xFF2F3430.toInt(),
            specialKey = 0xFF38473B.toInt(),
            onSpecialKey = 0xFFD6ECD9.toInt(),
            enterKey = 0xFF4E895B.toInt(),
            onEnterKey = 0xFFFFFFFF.toInt(),
            pressedKey = 0xFF444C46.toInt(),
            pressedSpecialKey = 0xFF4A5E4E.toInt(),
            card = 0xFF272C28.toInt(),
            cardBorder = 0x1AFFFFFF,
            ink = 0xFFECEFE9.toInt(),
            hintInk = 0xFFC1CDC3.toInt(),
            muted = 0xFF9AA59B.toInt(),
            separator = 0xFF414C43.toInt(),
            accent = 0xFF79B37A.toInt(),
            accentSoft = 0x3379B37A,
            onAccent = 0xFF0E2510.toInt(),
            popup = 0xFF435747.toInt(),
        )
    } else {
        Palette(
            background = 0xFFEBF0EC.toInt(),
            stripBackground = 0xFFEBF0EC.toInt(),
            key = 0xFFFFFFFF.toInt(),
            specialKey = 0xFFD5E6D7.toInt(),
            onSpecialKey = 0xFF2E4931.toInt(),
            enterKey = 0xFF4E895B.toInt(),
            onEnterKey = 0xFFFFFFFF.toInt(),
            pressedKey = 0xFFC5DAC8.toInt(),
            pressedSpecialKey = 0xFFBDD5C0.toInt(),
            card = 0xFFFFFFFF.toInt(),
            cardBorder = 0x14000000,
            ink = 0xFF1A201B.toInt(),
            hintInk = 0xFF455247.toInt(),
            muted = 0xFF5B665D.toInt(),
            separator = 0xFFC0CEC2.toInt(),
            accent = 0xFF4E8250.toInt(),
            accentSoft = 0x244E8250,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFFD5E6D7.toInt(),
        )
    }

    private fun amoledPalette(dark: Boolean) = if (dark) {
        Palette(
            background = 0xFF000000.toInt(),
            stripBackground = 0xFF000000.toInt(),
            key = 0xFF1D1E22.toInt(),
            specialKey = 0xFF2D313B.toInt(),
            onSpecialKey = 0xFFE2E6F2.toInt(),
            enterKey = 0xFF2D313B.toInt(),
            onEnterKey = 0xFFE2E6F2.toInt(),
            pressedKey = 0xFF363942.toInt(),
            pressedSpecialKey = 0xFF3F4554.toInt(),
            card = 0xFF151619.toInt(),
            cardBorder = 0x22FFFFFF,
            ink = 0xFFF2F3F6.toInt(),
            hintInk = 0xFFB8BDC7.toInt(),
            muted = 0xFF9095A0.toInt(),
            separator = 0xFF383C46.toInt(),
            accent = 0xFF8AB4F8.toInt(),
            accentSoft = 0x338AB4F8,
            onAccent = 0xFF0E2447.toInt(),
            popup = 0xFF383D4A.toInt(),
        )
    } else {
        Palette(
            background = 0xFFF4F5F7.toInt(),
            stripBackground = 0xFFF4F5F7.toInt(),
            key = 0xFFFFFFFF.toInt(),
            specialKey = 0xFFE3E6EC.toInt(),
            onSpecialKey = 0xFF3A3F4B.toInt(),
            enterKey = 0xFFE3E6EC.toInt(),
            onEnterKey = 0xFF3A3F4B.toInt(),
            pressedKey = 0xFFD4D8E0.toInt(),
            pressedSpecialKey = 0xFFC9CFD9.toInt(),
            card = 0xFFFFFFFF.toInt(),
            cardBorder = 0x14000000,
            ink = 0xFF16181C.toInt(),
            hintInk = 0xFF454A54.toInt(),
            muted = 0xFF60656F.toInt(),
            separator = 0xFFC5C9D2.toInt(),
            accent = 0xFF1F2329.toInt(),
            accentSoft = 0x1C1F2329,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFFE3E6EC.toInt(),
        )
    }

    private fun sagePalette(dark: Boolean) = if (dark) {
        Palette(
            background = 0xFF171D19.toInt(),
            stripBackground = 0xFF171D19.toInt(),
            key = 0xFF2A332D.toInt(),
            specialKey = 0xFF34473A.toInt(),
            onSpecialKey = 0xFFD6EBD9.toInt(),
            enterKey = 0xFF34473A.toInt(),
            onEnterKey = 0xFFD6EBD9.toInt(),
            pressedKey = 0xFF3D4E42.toInt(),
            pressedSpecialKey = 0xFF465F4E.toInt(),
            card = 0xFF222B25.toInt(),
            cardBorder = 0x1EFFFFFF,
            ink = 0xFFE7F0E9.toInt(),
            hintInk = 0xFFC0D1C4.toInt(),
            muted = 0xFF97AA9C.toInt(),
            separator = 0xFF3F4F44.toInt(),
            accent = 0xFF95D5A0.toInt(),
            accentSoft = 0x3395D5A0,
            onAccent = 0xFF0E2914.toInt(),
            popup = 0xFF405647.toInt(),
        )
    } else {
        Palette(
            background = 0xFFE8F0EA.toInt(),
            stripBackground = 0xFFE8F0EA.toInt(),
            key = 0xFFFCFEFC.toInt(),
            specialKey = 0xFFD1E4D6.toInt(),
            onSpecialKey = 0xFF2D4934.toInt(),
            enterKey = 0xFFD1E4D6.toInt(),
            onEnterKey = 0xFF2D4934.toInt(),
            pressedKey = 0xFFC0D8C6.toInt(),
            pressedSpecialKey = 0xFFB5D1BC.toInt(),
            card = 0xFFFCFEFC.toInt(),
            cardBorder = 0x14000000,
            ink = 0xFF19241C.toInt(),
            hintInk = 0xFF415447.toInt(),
            muted = 0xFF536658.toInt(),
            separator = 0xFFBDD0C2.toInt(),
            accent = 0xFF3A7842.toInt(),
            accentSoft = 0x243A7842,
            onAccent = 0xFFFFFFFF.toInt(),
            popup = 0xFFD1E4D6.toInt(),
        )
    }
}

/** Keyboard glyphs drawn with fixed physical stroke weight and Gboard-matched Material geometry. */
object Icons {
    enum class Kind {
        SHIFT, SHIFT_ON, SHIFT_LOCKED, DELETE, ENTER, SEARCH, SEND, NEXT, DONE,
        CLIPBOARD, GEAR, BACK, EMOJI, GLOBE, PIN, PIN_FILLED, TRASH, EDIT, GRID, PALETTE,
    }

    private val path = Path()

    fun draw(
        canvas: Canvas,
        kind: Kind,
        cx: Float,
        cy: Float,
        size: Float,
        color: Int,
        paint: Paint,
        strokePx: Float = 0f,
    ) {
        val s = size / 24f
        canvas.save()
        canvas.translate(cx - size / 2, cy - size / 2)
        canvas.scale(s, s)
        paint.color = color
        paint.style = Paint.Style.STROKE
        // Keep stroke optically consistent across 20dp toolbar icons and 31dp key icons.
        paint.strokeWidth = if (strokePx > 0f) (strokePx / s).coerceIn(1.45f, 2.3f) else 1.75f
        paint.strokeCap = Paint.Cap.ROUND
        paint.strokeJoin = Paint.Join.ROUND
        path.reset()
        when (kind) {
            Kind.SHIFT, Kind.SHIFT_ON, Kind.SHIFT_LOCKED -> {
                // Tall, balanced Material shift arrow matching Gboard's 58x56 aspect.
                path.moveTo(12f, 3.4f)
                path.lineTo(20.2f, 12.1f)
                path.lineTo(15.6f, 12.1f)
                path.lineTo(15.6f, 19.6f)
                path.lineTo(8.4f, 19.6f)
                path.lineTo(8.4f, 12.1f)
                path.lineTo(3.8f, 12.1f)
                path.close()
                if (kind != Kind.SHIFT) paint.style = Paint.Style.FILL_AND_STROKE
                canvas.drawPath(path, paint)
                if (kind == Kind.SHIFT_LOCKED) {
                    paint.style = Paint.Style.STROKE
                    canvas.drawLine(8.2f, 22f, 15.8f, 22f, paint)
                }
            }
            Kind.DELETE -> {
                // Rounded-right-corner Material backspace outline matching Gboard's 67x54 silhouette.
                path.moveTo(7.8f, 4.8f)
                path.lineTo(19.6f, 4.8f)
                path.quadTo(21.4f, 4.8f, 21.4f, 6.6f)
                path.lineTo(21.4f, 17.4f)
                path.quadTo(21.4f, 19.2f, 19.6f, 19.2f)
                path.lineTo(7.8f, 19.2f)
                path.lineTo(2.4f, 12f)
                path.close()
                canvas.drawPath(path, paint)
                canvas.drawLine(11.3f, 9.1f, 16.9f, 14.9f, paint)
                canvas.drawLine(16.9f, 9.1f, 11.3f, 14.9f, paint)
            }
            Kind.ENTER -> {
                path.moveTo(19.2f, 5.2f); path.lineTo(19.2f, 13.2f); path.lineTo(5.2f, 13.2f)
                path.moveTo(9.4f, 9f); path.lineTo(5.2f, 13.2f); path.lineTo(9.4f, 17.4f)
                canvas.drawPath(path, paint)
            }
            Kind.SEARCH -> {
                canvas.drawCircle(10.3f, 10.3f, 6.3f, paint)
                canvas.drawLine(15.0f, 15.0f, 20.2f, 20.2f, paint)
            }
            Kind.SEND -> {
                path.moveTo(3.8f, 4.8f); path.lineTo(20.4f, 12f); path.lineTo(3.8f, 19.2f); path.lineTo(6.5f, 12f); path.close()
                path.moveTo(6.5f, 12f); path.lineTo(12.2f, 12f)
                canvas.drawPath(path, paint)
            }
            Kind.NEXT, Kind.BACK -> {
                if (kind == Kind.BACK) canvas.scale(-1f, 1f, 12f, 12f)
                path.moveTo(4.8f, 12f); path.lineTo(19.2f, 12f)
                path.moveTo(13f, 5.8f); path.lineTo(19.2f, 12f); path.lineTo(13f, 18.2f)
                canvas.drawPath(path, paint)
            }
            Kind.DONE -> {
                path.moveTo(4.6f, 12.6f); path.lineTo(9.8f, 17.8f); path.lineTo(19.8f, 6.8f)
                canvas.drawPath(path, paint)
            }
            Kind.EMOJI -> {
                // Gboard's joyful emoji face: crisp circle, vertical oval eyes, filled D-shaped grin.
                canvas.drawCircle(12f, 12f, 9.2f, paint)
                paint.style = Paint.Style.FILL
                canvas.drawOval(RectF(7.8f, 7.6f, 10.1f, 10.8f), paint)
                canvas.drawOval(RectF(13.9f, 7.6f, 16.2f, 10.8f), paint)
                path.moveTo(7.4f, 13.3f)
                path.lineTo(16.6f, 13.3f)
                path.arcTo(RectF(7.4f, 8.9f, 16.6f, 17.7f), 0f, 180f, false)
                path.close()
                canvas.drawPath(path, paint)
            }
            Kind.GLOBE -> {
                canvas.drawCircle(12f, 12f, 9f, paint)
                canvas.drawOval(RectF(8.1f, 3f, 15.9f, 21f), paint)
                canvas.drawLine(3.3f, 9.1f, 20.7f, 9.1f, paint)
                canvas.drawLine(3.3f, 14.9f, 20.7f, 14.9f, paint)
            }
            Kind.GRID -> {
                // Gboard's bold 4 rounded-square features menu icon (filling 2.5..21.5).
                paint.style = Paint.Style.FILL
                val r = 2.6f
                canvas.drawRoundRect(RectF(2.5f, 2.5f, 10.8f, 10.8f), r, r, paint)
                canvas.drawRoundRect(RectF(13.2f, 2.5f, 21.5f, 10.8f), r, r, paint)
                canvas.drawRoundRect(RectF(2.5f, 13.2f, 10.8f, 21.5f), r, r, paint)
                canvas.drawRoundRect(RectF(13.2f, 13.2f, 21.5f, 21.5f), r, r, paint)
            }
            Kind.PALETTE -> {
                // Gboard's painter's palette icon with 4 cut-out paint wells.
                paint.style = Paint.Style.FILL
                path.fillType = Path.FillType.EVEN_ODD
                path.addArc(RectF(2.5f, 2.5f, 21.5f, 21.5f), 90f, 270f)
                path.quadTo(21.5f, 15.3f, 17.4f, 15.3f)
                path.quadTo(15.1f, 15.3f, 15.3f, 17.8f)
                path.quadTo(15.5f, 21.5f, 12f, 21.5f)
                path.close()
                path.addCircle(7.4f, 12.2f, 1.55f, Path.Direction.CW)
                path.addCircle(9.7f, 7.6f, 1.55f, Path.Direction.CW)
                path.addCircle(14.5f, 7.6f, 1.55f, Path.Direction.CW)
                path.addCircle(16.9f, 11.4f, 1.55f, Path.Direction.CW)
                canvas.drawPath(path, paint)
                path.fillType = Path.FillType.WINDING
            }
            Kind.CLIPBOARD -> {
                // Bold Gboard-style clipboard with 3 content lines and top clip clasp.
                paint.strokeWidth = (paint.strokeWidth * 1.1f).coerceAtLeast(2.0f)
                canvas.drawRoundRect(RectF(4.8f, 4.8f, 19.2f, 21f), 2.2f, 2.2f, paint)
                canvas.drawRoundRect(RectF(8.6f, 2.6f, 15.4f, 6.6f), 1.4f, 1.4f, paint)
                canvas.drawLine(8.2f, 10.6f, 15.8f, 10.6f, paint)
                canvas.drawLine(8.2f, 14.0f, 15.8f, 14.0f, paint)
                canvas.drawLine(8.2f, 17.4f, 13.4f, 17.4f, paint)
            }
            Kind.PIN, Kind.PIN_FILLED -> {
                canvas.rotate(45f, 12f, 12f)
                path.moveTo(9f, 4f); path.lineTo(15f, 4f); path.lineTo(14f, 10f); path.lineTo(17f, 13f)
                path.lineTo(7f, 13f); path.lineTo(10f, 10f); path.close()
                if (kind == Kind.PIN_FILLED) paint.style = Paint.Style.FILL_AND_STROKE
                canvas.drawPath(path, paint)
                paint.style = Paint.Style.STROKE
                canvas.drawLine(12f, 13f, 12f, 20.5f, paint)
            }
            Kind.TRASH -> {
                canvas.drawLine(5f, 6.5f, 19f, 6.5f, paint)
                path.moveTo(9f, 6.5f); path.lineTo(9.8f, 4f); path.lineTo(14.2f, 4f); path.lineTo(15f, 6.5f)
                canvas.drawPath(path, paint)
                path.reset()
                path.moveTo(6.8f, 6.5f); path.lineTo(7.8f, 19.5f); path.lineTo(16.2f, 19.5f); path.lineTo(17.2f, 6.5f)
                canvas.drawPath(path, paint)
                canvas.drawLine(10.2f, 10.5f, 10.5f, 16f, paint)
                canvas.drawLine(13.8f, 10.5f, 13.5f, 16f, paint)
            }
            Kind.EDIT -> {
                path.moveTo(15.5f, 4.5f); path.lineTo(19.5f, 8.5f); path.lineTo(8.5f, 19.5f)
                path.lineTo(4.5f, 19.5f); path.lineTo(4.5f, 15.5f); path.close()
                canvas.drawPath(path, paint)
            }
            Kind.GEAR -> {
                // Smooth Material 6-tooth settings gear with wider center hole matching Gboard.
                paint.style = Paint.Style.FILL_AND_STROKE
                paint.strokeWidth = 1.6f
                path.fillType = Path.FillType.EVEN_ODD
                val teeth = 6
                for (i in 0 until teeth * 4) {
                    val a = Math.toRadians(i * 360.0 / (teeth * 4) - 90 + 360.0 / (teeth * 8))
                    val r = if ((i / 2) % 2 == 0) 9.4f else 7.1f
                    val x = 12f + r * Math.cos(a).toFloat()
                    val y = 12f + r * Math.sin(a).toFloat()
                    if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
                }
                path.close()
                path.addCircle(12f, 12f, 3.9f, Path.Direction.CW)
                canvas.drawPath(path, paint)
                path.fillType = Path.FillType.WINDING
            }
        }
        canvas.restore()
        paint.style = Paint.Style.FILL
    }
}
