package xyz.beffa.frog.companion.ui

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import xyz.beffa.frog.companion.CompanionApp
import xyz.beffa.frog.companion.service.CompanionService

class MainActivity : ComponentActivity() {
    /** What is showing; see [MainRoute]. Compose state, so a new intent swaps the page in place. */
    private var route by mutableStateOf(MainRoute.APP)
    /** Bumped when an intent asks for Settings, so the app's screens restart there. */
    private var rootGeneration by mutableIntStateOf(0)
    private var rootOpensSettings = false
    /** Back sent the task behind: show the app's screens again once it is out of sight. */
    private var restoreAppOnStop = false

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        route = if (savedInstanceState != null) {
            MainRoute(
                theme = savedInstanceState.getBoolean(STATE_THEME),
                appUnderneath = savedInstanceState.getBoolean(STATE_APP_UNDERNEATH),
            )
        } else {
            MainRoute.launch(openTheme = intent?.getBooleanExtra(EXTRA_OPEN_THEME, false) == true)
        }
        rootOpensSettings = intent?.getBooleanExtra(EXTRA_OPEN_SETTINGS, false) == true
        rootGeneration = savedInstanceState?.getInt(STATE_ROOT_GENERATION) ?: 0
        setContent { FrogTheme { MainContent() } }
    }

    @Composable
    private fun MainContent() {
        // Keeps the app screens' saved state (Settings, a pairing in progress) while the Theme page covers them.
        val holder = rememberSaveableStateHolder()
        if (route.theme) {
            ThemeScreen(onBack = ::onThemeBack)
        } else {
            val generation = rootGeneration
            key(generation) {
                holder.SaveableStateProvider(generation) { CompanionRoot(openSettings = rootOpensSettings) }
            }
            LaunchedEffect(generation) { if (generation > 0) holder.removeState(generation - 1) }
        }
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        restoreAppOnStop = false
        val openSettings = intent.getBooleanExtra(EXTRA_OPEN_SETTINGS, false)
        val before = route
        route = before.onNewIntent(openTheme = intent.getBooleanExtra(EXTRA_OPEN_THEME, false), openSettings = openSettings)
        if (openSettings && !route.theme) {
            rootOpensSettings = true
            rootGeneration++
        }
        // onStart ran while the Theme page was up and skipped the link; the app's screens want it.
        if (!before.startsLink && route.startsLink) CompanionService.start(this)
    }

    private fun onThemeBack() {
        when (route.back) {
            MainRoute.Back.FINISH -> finishAndRemoveTask()
            MainRoute.Back.SEND_TO_BACK ->
                // The app typed in comes back to the front; Frog's own screens wait behind it, untouched.
                if (moveTaskToBack(true)) restoreAppOnStop = true else route = route.afterThemeBack()
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(STATE_THEME, route.theme)
        outState.putBoolean(STATE_APP_UNDERNEATH, route.appUnderneath)
        outState.putInt(STATE_ROOT_GENERATION, rootGeneration)
    }

    companion object {
        /** Set by Frog Keyboard's gear button and the system keyboard settings. */
        const val EXTRA_OPEN_SETTINGS = "open_settings"
        /** Set by Frog Keyboard's palette button: the Theme page alone, like Gboard's. */
        const val EXTRA_OPEN_THEME = "open_theme"
        private const val STATE_THEME = "route_theme"
        private const val STATE_APP_UNDERNEATH = "route_app_underneath"
        private const val STATE_ROOT_GENERATION = "route_root_generation"
    }

    override fun onStart() {
        super.onStart()
        // Opening the app (re)starts the link if a Mac is paired; the keyboard's Theme page needs no link.
        if (route.startsLink) CompanionService.start(this)
    }

    override fun onStop() {
        super.onStop()
        if (restoreAppOnStop) {
            restoreAppOnStop = false
            route = route.afterThemeBack()
        }
    }
}

private enum class Screen { ONBOARDING, PAIR, HOME, SETTINGS, THEME }

@Composable
private fun CompanionRoot(openSettings: Boolean = false) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val controller = remember { CompanionApp.controller(context) }
    val status by controller.status.collectAsStateWithLifecycle()
    var onboarded by remember { mutableStateOf(controller.store.onboardingDone) }
    var showSettings by rememberSaveable { mutableStateOf(openSettings) }
    var addingMac by rememberSaveable { mutableStateOf(false) }
    var showTheme by rememberSaveable { mutableStateOf(false) }
    val reduced = LocalReducedMotion.current

    val screen = when {
        !onboarded -> Screen.ONBOARDING
        !status.paired || addingMac -> Screen.PAIR
        showSettings && showTheme -> Screen.THEME
        showSettings -> Screen.SETTINGS
        else -> Screen.HOME
    }
    BackHandler(enabled = addingMac) { addingMac = false }
    BackHandler(enabled = !addingMac && screen == Screen.SETTINGS) { showSettings = false }

    AnimatedContent(
        targetState = screen,
        transitionSpec = { fadeIn(motionSpec(reduced)) togetherWith fadeOut(motionSpec(reduced, 120)) },
        label = "screen",
    ) { target ->
        when (target) {
            Screen.ONBOARDING -> OnboardingScreen(onDone = {
                controller.store.onboardingDone = true
                onboarded = true
            })
            Screen.PAIR -> PairScreen(
                controller = controller,
                onPaired = {
                    addingMac = false
                    showSettings = false
                },
                onCancel = if (status.paired && addingMac) ({ addingMac = false }) else null,
            )
            Screen.HOME -> HomeScreen(
                controller = controller,
                status = status,
                onOpenSettings = { showSettings = true },
                onAddMac = { addingMac = true },
            )
            Screen.SETTINGS -> SettingsScreen(
                controller = controller,
                status = status,
                onBack = { showSettings = false },
                onAddMac = { addingMac = true },
                onOpenTheme = { showTheme = true },
            )
            // ThemeScreen handles its own back.
            Screen.THEME -> ThemeScreen(onBack = { showTheme = false })
        }
    }
}
