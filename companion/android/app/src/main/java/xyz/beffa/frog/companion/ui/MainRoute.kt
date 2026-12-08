package xyz.beffa.frog.companion.ui

import android.content.Intent

/**
 * What [MainActivity] shows, as a pure state machine so its transitions can be unit-tested.
 *
 * MainActivity is singleTask, so the keyboard's palette can land on an activity that is already
 * showing the app (Settings, or the Pair screen mid-pairing). The Theme page then sits on top of
 * the app's screens instead of replacing them, and Back sends the task behind the app the user was
 * typing in rather than finishing it, so the app's screens and their state survive.
 */
internal data class MainRoute(
    /** The keyboard's Theme page is up on its own. */
    val theme: Boolean = false,
    /** The app's own screens are under the Theme page: Back keeps the task and only sends it behind. */
    val appUnderneath: Boolean = false,
) {
    enum class Back {
        /** The task exists only for the Theme page: close it and drop it from Recents. */
        FINISH,
        /** The app was open before the palette was tapped: keep it, just return to the app typed in. */
        SEND_TO_BACK,
    }

    /** What Back on the Theme page does. */
    val back: Back get() = if (appUnderneath) Back.SEND_TO_BACK else Back.FINISH

    /** The Mac link (re)starts only when the app's own screens are showing. */
    val startsLink: Boolean get() = !theme

    /** A new intent reached the running activity. */
    fun onNewIntent(openTheme: Boolean, openSettings: Boolean): MainRoute = when {
        openTheme -> if (theme) this else MainRoute(theme = true, appUnderneath = true)
        // Settings or the launcher: the app's own screens.
        else -> APP
    }

    /** Back on the Theme page, once [back] has been carried out: the app's screens show again. */
    fun afterThemeBack(): MainRoute = APP

    companion object {
        val APP = MainRoute()

        /** A fresh activity: the Theme page alone when the palette launched it. */
        fun launch(openTheme: Boolean): MainRoute = MainRoute(theme = openTheme)

        /** Flags for the keyboard's intent into the app; the Theme page opens without an animation, like Gboard's. */
        fun launchFlags(theme: Boolean): Int =
            Intent.FLAG_ACTIVITY_NEW_TASK or (if (theme) Intent.FLAG_ACTIVITY_NO_ANIMATION else 0)
    }
}
