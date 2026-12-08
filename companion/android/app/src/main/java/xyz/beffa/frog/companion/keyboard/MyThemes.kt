package xyz.beffa.frog.companion.keyboard

import android.content.Context
import android.content.SharedPreferences

/**
 * One of the user's own themes from the Theme page's "My themes": a solid keyboard made of three
 * colours, drawn like the solid presets ([KeyboardPalettes.customPalette]).
 */
data class MyTheme(val background: Int, val key: Int, val accent: Int) {
    /** Light ink on a dark background, dark ink on a light one. */
    val dark: Boolean get() = KeyboardPalettes.luminance(background) < 0.5f

    fun encode(): String = listOf(background, key, accent).joinToString(",") { "%08X".format(it) }

    companion object {
        /**
         * Whether [style] draws dark surfaces: a theme with one look keeps it, a "My themes" slot with
         * colours ([saved]) follows its own background, and the rest follow the system's dark mode.
         * Everything that reads [KeyboardTheme.dark] (navigation bar buttons, panel tones) then agrees
         * with the palette.
         */
        fun isDark(style: KeyboardThemeStyle, saved: MyTheme?, systemNight: Boolean): Boolean =
            style.fixedDark ?: saved?.takeIf { style.isMine }?.dark ?: systemNight

        /** Reads [encode]'s form; anything else is null (the slot is then empty). */
        fun decode(raw: String?): MyTheme? {
            val parts = raw?.split(',') ?: return null
            if (parts.size != 3) return null
            val colours = parts.map { p -> p.trim().toLongOrNull(16)?.takeIf { it in 0..0xFFFFFFFFL } ?: return null }
            // Stored colours are opaque; a missing alpha (6 digits) is made opaque too.
            fun opaque(v: Long) = (v or 0xFF000000L).toInt()
            return MyTheme(opaque(colours[0]), opaque(colours[1]), opaque(colours[2]))
        }
    }
}

/**
 * The "My themes" slots, in the keyboard preferences file next to the chosen theme. Each slot is one
 * [KeyboardThemeStyle] ([KeyboardThemeStyle.MY_SLOTS]), so choosing a custom theme stores an id the
 * keyboard compares like any other: picking another slot rebuilds it in the new colours.
 */
class MyThemeStore internal constructor(private val prefs: SharedPreferences) {
    constructor(context: Context) : this(context.applicationContext.getSharedPreferences("keyboard", Context.MODE_PRIVATE))

    /** The saved themes, oldest first, as (slot, colours). */
    fun all(): List<Pair<KeyboardThemeStyle, MyTheme>> =
        order().mapNotNull { slot -> get(slot)?.let { slot to it } }

    fun get(slot: KeyboardThemeStyle): MyTheme? =
        if (slot in KeyboardThemeStyle.MY_SLOTS) MyTheme.decode(prefs.getString(key(slot), null)) else null

    /** Whether another theme fits. */
    val hasRoom: Boolean get() = freeSlot() != null

    /**
     * Saves [theme] in a free slot and returns it, or null when all are taken. Slots are handed out
     * round-robin, so a slot freed a moment ago is the last to be reused: a keyboard still drawn in
     * the deleted theme never mistakes a new one for it.
     */
    fun add(theme: MyTheme): KeyboardThemeStyle? {
        val slot = freeSlot() ?: return null
        prefs.edit()
            .putString(key(slot), theme.encode())
            .putString(KEY_ORDER, (order() + slot).joinToString(",") { it.id })
            .putString(KEY_LAST, slot.id)
            .apply()
        return slot
    }

    fun remove(slot: KeyboardThemeStyle) {
        if (slot !in KeyboardThemeStyle.MY_SLOTS) return
        prefs.edit()
            .remove(key(slot))
            .putString(KEY_ORDER, (order() - slot).joinToString(",") { it.id })
            .apply()
    }

    private fun freeSlot(): KeyboardThemeStyle? {
        val slots = KeyboardThemeStyle.MY_SLOTS
        val last = slots.indexOfFirst { it.id == prefs.getString(KEY_LAST, null) }
        return (1..slots.size).map { slots[(last + it).mod(slots.size)] }.firstOrNull { get(it) == null }
    }

    /** Saved slots in the order they were made; slots saved without an order entry go last. */
    private fun order(): List<KeyboardThemeStyle> {
        val listed = prefs.getString(KEY_ORDER, null).orEmpty().split(',')
            .mapNotNull { id -> KeyboardThemeStyle.MY_SLOTS.firstOrNull { it.id == id.trim() } }
            .distinct()
            .filter { get(it) != null }
        return listed + KeyboardThemeStyle.MY_SLOTS.filter { it !in listed && get(it) != null }
    }

    private fun key(slot: KeyboardThemeStyle) = "my_theme_${slot.id}"

    private companion object {
        const val KEY_ORDER = "my_themes_order"
        const val KEY_LAST = "my_themes_last"
    }
}
