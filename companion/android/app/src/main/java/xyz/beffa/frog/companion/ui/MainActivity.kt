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
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import xyz.beffa.frog.companion.CompanionApp
import xyz.beffa.frog.companion.service.CompanionService

class MainActivity : ComponentActivity() {
    /** Showing only the keyboard's Theme page, opened from the keyboard: back returns to the app typed in. */
    private var themeOnly = false

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        if (intent?.getBooleanExtra(EXTRA_OPEN_THEME, false) == true) {
            showThemeOnly()
        } else {
            setContent {
                FrogTheme { CompanionRoot(openSettings = intent?.getBooleanExtra(EXTRA_OPEN_SETTINGS, false) == true) }
            }
        }
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        when {
            intent.getBooleanExtra(EXTRA_OPEN_THEME, false) -> showThemeOnly()
            intent.getBooleanExtra(EXTRA_OPEN_SETTINGS, false) -> {
                themeOnly = false
                setContent { FrogTheme { CompanionRoot(openSettings = true) } }
            }
            themeOnly -> {
                // Opened from the launcher while the keyboard's Theme page was up: show the app.
                themeOnly = false
                setContent { FrogTheme { CompanionRoot() } }
            }
        }
    }

    private fun showThemeOnly() {
        themeOnly = true
        setContent { FrogTheme { ThemeScreen(onBack = { finish() }) } }
    }

    companion object {
        /** Set by Frog Keyboard's gear button and the system keyboard settings. */
        const val EXTRA_OPEN_SETTINGS = "open_settings"
        /** Set by Frog Keyboard's palette button: the Theme page alone, like Gboard's. */
        const val EXTRA_OPEN_THEME = "open_theme"
    }

    override fun onStart() {
        super.onStart()
        // Opening the app (re)starts the link if a Mac is paired; the keyboard's Theme page needs no link.
        if (!themeOnly) CompanionService.start(this)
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
