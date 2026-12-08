package xyz.beffa.frog.companion.keyboard

import android.content.Context
import android.content.SharedPreferences
import xyz.beffa.frog.companion.service.CompanionStatus
import xyz.beffa.frog.companion.service.Link

/**
 * Debug builds only: a pretend Mac, so an emulator (which has no paired Mac) can show the keyboard's
 * Mac features in captures: the green Mac button, a Mac clip waiting in the strip and the Mac page.
 * The keyboard playground stores its extras here ([save]); the keyboard reads them when a field opens.
 *
 *     adb shell am start -n com.tillo.frogcompanion/xyz.beffa.frog.companion.debug.KeyboardPlaygroundActivity \
 *         --es field text --es mac_demo connected --es mac_clip 'Dinner at 8?'
 *
 * `--es mac_demo off` ends the demo, and it ends by itself [Rules.DEMO_MS] after the playground last set
 * it, so a debug build later used with a real Mac shows the real link. Release builds compile a twin of this object that always answers
 * null, so none of it ships.
 */
object KeyboardDemo {
    /** The pretend link, or null when the demo is off or has run out. */
    fun status(context: Context): CompanionStatus? {
        val p = prefs(context)
        if (!Rules.live(p.getLong(KEY_SET_AT, 0L), System.currentTimeMillis())) return null
        return Rules.status(p.getString(KEY_MAC, null))
    }

    /** A demo Mac clip the keyboard has not offered yet; each one is handed out once. */
    fun takeMacClip(context: Context): String? {
        val p = prefs(context)
        val token = p.getLong(KEY_TOKEN, 0L)
        val clip = Rules.clipToOffer(p.getString(KEY_CLIP, null), token, p.getLong(KEY_TAKEN, 0L)) ?: return null
        p.edit().putLong(KEY_TAKEN, token).apply()
        return clip
    }

    /**
     * The playground's `mac_demo` and `mac_clip` extras ([macDemo], [macClip]; null leaves a setting
     * as it is). Written with commit() so the keyboard reads them as soon as the field takes focus.
     */
    fun save(context: Context, macDemo: String?, macClip: String?, now: Long) {
        if (macDemo == null && macClip == null) return
        val e = prefs(context).edit()
        if (macDemo != null) {
            e.putString(KEY_MAC, macDemo)
            e.putLong(KEY_SET_AT, now)
        }
        if (Rules.status(macDemo) == null && macDemo != null) {
            // Demo off: no pretend clip either.
            e.remove(KEY_CLIP)
        } else if (macClip != null) {
            e.putString(KEY_CLIP, macClip)
            e.putLong(KEY_TOKEN, now)
        }
        e.commit()
    }

    private fun prefs(context: Context): SharedPreferences = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** The demo's rules, plain Kotlin for JVM tests. */
    object Rules {
        const val MAC_NAME = "My Mac"

        /** `connected` (Wi-Fi), `bluetooth`, `searching`, `offline` or `unpaired`; anything else is off. */
        fun status(mode: String?): CompanionStatus? = when (mode?.trim()?.lowercase()) {
            "connected", "wifi" -> CompanionStatus(paired = true, macName = MAC_NAME, link = Link.WIFI)
            "bluetooth" -> CompanionStatus(paired = true, macName = MAC_NAME, link = Link.BLUETOOTH)
            "searching" -> CompanionStatus(paired = true, macName = MAC_NAME, link = Link.SEARCHING)
            "offline" -> CompanionStatus(paired = true, macName = MAC_NAME, link = Link.OFFLINE)
            "unpaired" -> CompanionStatus(paired = false, macName = null, link = Link.OFFLINE)
            else -> null
        }

        /** The demo lasts this long after the playground set it ([live]). */
        const val DEMO_MS = 60 * 60_000L

        /** Whether a demo set at [setAt] (wall clock, 0 = never) still applies at [now]. */
        fun live(setAt: Long, now: Long): Boolean = setAt > 0L && now >= setAt && now - setAt < DEMO_MS

        /** The clip [text] stored with [token], unless it is empty or [taken] says it was offered already. */
        fun clipToOffer(text: String?, token: Long, taken: Long): String? =
            if (text.isNullOrBlank() || token == 0L || token == taken) null else text
    }

    private const val PREFS = "keyboard_demo"
    private const val KEY_MAC = "mac_demo"
    private const val KEY_CLIP = "mac_clip"
    private const val KEY_TOKEN = "token"
    private const val KEY_TAKEN = "taken"
    private const val KEY_SET_AT = "set_at"
}
