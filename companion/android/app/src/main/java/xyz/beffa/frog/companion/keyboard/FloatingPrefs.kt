package xyz.beffa.frog.companion.keyboard

import android.content.Context

/**
 * The floating keyboard's saved state, in the "keyboard" preferences file: whether it floats (one
 * switch for both orientations) and, per orientation, where the card sits and how wide it is.
 */
class FloatingPrefs(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences("keyboard", Context.MODE_PRIVATE)

    /** The state for the current orientation. */
    fun load(landscape: Boolean): FloatingState = FloatingState(enabled = prefs.getBoolean(KEY_ENABLED, false)).apply {
        decodePlacement(prefs.getString(placementKey(landscape), null))
    }

    /** Whether the keyboard floats, without reading a placement. */
    fun enabled(): Boolean = prefs.getBoolean(KEY_ENABLED, false)

    fun save(state: FloatingState, landscape: Boolean) {
        prefs.edit()
            .putBoolean(KEY_ENABLED, state.enabled)
            .putString(placementKey(landscape), state.encodePlacement())
            .apply()
    }

    private fun placementKey(landscape: Boolean) = if (landscape) "floating_landscape" else "floating_portrait"

    private companion object {
        const val KEY_ENABLED = "floating"
    }
}
