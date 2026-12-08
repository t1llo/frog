package xyz.beffa.frog.companion.ui

import android.content.Intent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MainRouteTest {

    @Test
    fun paletteLaunchShowsTheThemePageAloneAndBackFinishes() {
        val route = MainRoute.launch(openTheme = true)
        assertTrue(route.theme)
        assertEquals(MainRoute.Back.FINISH, route.back)
        assertFalse("the Theme page needs no Mac link", route.startsLink)
    }

    @Test
    fun launcherStartShowsTheAppAndStartsTheLink() {
        val route = MainRoute.launch(openTheme = false)
        assertEquals(MainRoute.APP, route)
        assertTrue(route.startsLink)
    }

    @Test
    fun paletteOverTheRunningAppKeepsItUnderneathAndBackOnlySendsTheTaskBehind() {
        val route = MainRoute.APP.onNewIntent(openTheme = true, openSettings = false)
        assertTrue(route.theme)
        assertTrue(route.appUnderneath)
        assertEquals(MainRoute.Back.SEND_TO_BACK, route.back)
        assertEquals("the app's screens come back after Back", MainRoute.APP, route.afterThemeBack())
    }

    @Test
    fun paletteAgainWhileTheThemePageIsUpKeepsHowBackBehaves() {
        val cold = MainRoute.launch(openTheme = true)
        assertEquals(cold, cold.onNewIntent(openTheme = true, openSettings = false))
        val warm = MainRoute.APP.onNewIntent(openTheme = true, openSettings = false)
        assertEquals(warm, warm.onNewIntent(openTheme = true, openSettings = false))
    }

    @Test
    fun launcherOrSettingsIntentWhileTheThemePageIsUpShowsTheApp() {
        val theme = MainRoute.launch(openTheme = true)
        val launcher = theme.onNewIntent(openTheme = false, openSettings = false)
        assertEquals(MainRoute.APP, launcher)
        assertTrue("the link starts once the app's screens show", !theme.startsLink && launcher.startsLink)
        assertEquals(MainRoute.APP, theme.onNewIntent(openTheme = false, openSettings = true))
    }

    @Test
    fun paletteAfterLauncherOverAColdThemeTaskKeepsTheApp() {
        val route = MainRoute.launch(openTheme = true)
            .onNewIntent(openTheme = false, openSettings = false)
            .onNewIntent(openTheme = true, openSettings = false)
        assertEquals(MainRoute.Back.SEND_TO_BACK, route.back)
    }

    @Test
    fun keyboardIntentFlags() {
        val theme = MainRoute.launchFlags(theme = true)
        assertEquals(Intent.FLAG_ACTIVITY_NEW_TASK, theme and Intent.FLAG_ACTIVITY_NEW_TASK)
        assertEquals(Intent.FLAG_ACTIVITY_NO_ANIMATION, theme and Intent.FLAG_ACTIVITY_NO_ANIMATION)
        assertEquals(Intent.FLAG_ACTIVITY_NEW_TASK, MainRoute.launchFlags(theme = false))
    }

    @Test
    fun intentExtrasKeepTheirNames() {
        // The keyboard and the system keyboard settings send these; renaming them breaks both entry points.
        assertEquals("open_theme", MainActivity.EXTRA_OPEN_THEME)
        assertEquals("open_settings", MainActivity.EXTRA_OPEN_SETTINGS)
    }
}
