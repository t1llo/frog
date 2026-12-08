package xyz.beffa.frog.companion.keyboard

import android.content.Context

/**
 * Switches owned by the top bar and its panels, in the same "keyboard" preferences file as
 * [KeyboardPrefs]: the customised bar, one-handed mode, the Resize height and lift and the clipboard toggle.
 */
class ToolbarPrefs(context: Context) : ResizeState.Store {
    private val prefs = context.applicationContext.getSharedPreferences("keyboard", Context.MODE_PRIVATE)

    var toolbar: ToolbarConfig
        get() = ToolbarConfig.decode(prefs.getString("toolbar_tools", null))
        set(v) = prefs.edit().putString("toolbar_tools", v.encode()).apply()

    /**
     * The bar was customised from the features menu at least once, so the menu stops showing its
     * "Drag here to replace" tip. Someone who saved a bar before the flag existed already knows.
     */
    var toolbarCustomized: Boolean
        get() = prefs.getBoolean("toolbar_customized", prefs.contains("toolbar_tools"))
        set(v) = prefs.edit().putBoolean("toolbar_customized", v).apply()

    /**
     * The features menu has shown its "Drag here to replace" tip once. Gboard shows it on the first
     * open only (and again during drags); a bar customised before the flag existed counts as seen.
     */
    var menuTipShown: Boolean
        get() = FeaturesMenuLayout.tipSeen(
            if (prefs.contains("menu_tip_shown")) prefs.getBoolean("menu_tip_shown", false) else null,
            toolbarCustomized,
        )
        set(v) = prefs.edit().putBoolean("menu_tip_shown", v).apply()

    var oneHanded: OneHandedSide
        get() = OneHandedSide.byId(prefs.getString("one_handed", null))
        set(v) = prefs.edit().putString("one_handed", v.id).apply()

    /** The side one-handed mode last used, so turning it back on returns there (Gboard does). */
    var oneHandedLastSide: OneHandedSide
        get() = OneHandedSide.byId(prefs.getString("one_handed_last", null)).takeIf { it != OneHandedSide.OFF } ?: OneHandedSide.RIGHT
        set(v) { if (v != OneHandedSide.OFF) prefs.edit().putString("one_handed_last", v.id).apply() }

    /** Resize mode's key-row height factor, [KeyboardResize.MIN_SCALE]..[KeyboardResize.MAX_SCALE]. */
    override var heightScale: Float
        get() = KeyboardResize.clamp(prefs.getFloat("height_scale", KeyboardResize.DEFAULT_SCALE))
        set(v) = prefs.edit().putFloat("height_scale", KeyboardResize.clamp(v)).apply()

    /** Resize mode's key-row height factor for the floating card, kept apart from the docked one's. */
    override var floatingHeightScale: Float
        get() = KeyboardResize.clamp(prefs.getFloat("floating_height_scale", KeyboardResize.DEFAULT_SCALE))
        set(v) = prefs.edit().putFloat("floating_height_scale", KeyboardResize.clamp(v)).apply()

    /** Resize mode's lift (dp) of the docked keyboard above its navigation band, 0..[ResizeState.MAX_LIFT_DP]. */
    override var resizeLiftDp: Float
        get() = ResizeState.clampLift(prefs.getFloat("resize_lift_dp", 0f))
        set(v) = prefs.edit().putFloat("resize_lift_dp", ResizeState.clampLift(v)).apply()

    /** Gboard's clipboard on/off switch: when off, phone copies are not kept in the keyboard. */
    var clipboardHistory: Boolean
        get() = prefs.getBoolean("clipboard_history", true)
        set(v) = prefs.edit().putBoolean("clipboard_history", v).apply()

    /** Time of the last "Clear" in the clipboard panel; older unpinned clips stay hidden. */
    var clipsClearedAt: Long
        get() = prefs.getLong("clips_cleared_at", Long.MIN_VALUE)
        set(v) = prefs.edit().putLong("clips_cleared_at", v).apply()

    /** The clipboard panel's welcome tip was dismissed. */
    var clipTipDismissed: Boolean
        get() = prefs.getBoolean("clip_tip_dismissed", false)
        set(v) = prefs.edit().putBoolean("clip_tip_dismissed", v).apply()
}
