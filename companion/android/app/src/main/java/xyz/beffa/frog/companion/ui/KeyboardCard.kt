package xyz.beffa.frog.companion.ui

import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import xyz.beffa.frog.companion.R
import xyz.beffa.frog.companion.keyboard.FrogKeyboard
import xyz.beffa.frog.companion.keyboard.KeyLayout
import xyz.beffa.frog.companion.keyboard.KeyboardHeight
import xyz.beffa.frog.companion.keyboard.KeyboardLift
import xyz.beffa.frog.companion.keyboard.KeyboardPrefs
import xyz.beffa.frog.companion.keyboard.KeyboardThemeStyle
import xyz.beffa.frog.companion.keyboard.SkinTone
import xyz.beffa.frog.companion.keyboard.SuggestionLanguage

/** Whether Frog Keyboard is turned on in Android's keyboard list, and whether it is the one in use. */
data class KeyboardState(val enabled: Boolean, val selected: Boolean)

/** Follows the keyboard settings live, so the card updates the moment you pick Frog Keyboard. */
@Composable
fun rememberKeyboardState(): KeyboardState {
    val context = LocalContext.current
    if (LocalInspectionMode.current) return KeyboardState(enabled = false, selected = false)
    fun read() = KeyboardState(
        enabled = runCatching { FrogKeyboard.isEnabled(context) }.getOrDefault(false),
        selected = runCatching { FrogKeyboard.isSelected(context) }.getOrDefault(false),
    )
    var state by remember { mutableStateOf(read()) }
    LifecycleResumeEffect(Unit) {
        state = read()
        onPauseOrDispose { }
    }
    DisposableEffect(Unit) {
        val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) { state = read() }
        }
        val resolver = context.contentResolver
        resolver.registerContentObserver(Settings.Secure.getUriFor(Settings.Secure.DEFAULT_INPUT_METHOD), false, observer)
        resolver.registerContentObserver(Settings.Secure.getUriFor(Settings.Secure.ENABLED_INPUT_METHODS), false, observer)
        onDispose { resolver.unregisterContentObserver(observer) }
    }
    return state
}

/** Turns Frog Keyboard on, or picks it, whichever step is next. */
fun keyboardNextStep(context: android.content.Context, state: KeyboardState) {
    if (!state.enabled) FrogKeyboard.openEnableSettings(context) else FrogKeyboard.showPicker(context)
}

@Composable
fun KeyboardCard(
    state: KeyboardState,
    onNext: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val frog = frogColors
    FrogCard(modifier) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SymbolTile(R.drawable.ic_bolt, size = 32.dp, tint = if (state.selected) frog.good else frog.ink)
            Spacer(Modifier.width(12.dp))
            Text("Frog Keyboard", style = FrogType.section, color = frog.ink, modifier = Modifier.weight(1f))
            if (state.selected) FrogBadge("In use", tone = frog.good)
        }
        Spacer(Modifier.height(10.dp))
        Text(
            if (state.selected) {
                "Everything you copy goes to your Mac on its own, in every app. Clips from your Mac wait above the keys."
            } else {
                "Type with Frog Keyboard and everything you copy goes to your Mac on its own, in every app. " +
                    "Clips from your Mac wait above the keys, one tap to paste."
            },
            style = FrogType.small,
            color = frog.muted,
        )
        if (!state.selected) {
            Spacer(Modifier.height(4.dp))
            FrogButton(
                if (!state.enabled) "Turn on Frog Keyboard" else "Switch to Frog Keyboard",
                onNext,
                kind = FrogButtonKind.Primary,
                fill = true,
            )
            if (!state.enabled) {
                Text(
                    "Switch on Frog Keyboard in the list, then come back for the second step.",
                    style = FrogType.caption,
                    color = frog.muted,
                    modifier = Modifier.padding(top = 6.dp),
                )
            }
        }
    }
}

/** The Keyboard section of Settings: layout, suggestion languages, theme, height, and switches. */
@Composable
fun KeyboardSection(state: KeyboardState, onNext: () -> Unit) {
    val context = LocalContext.current
    val prefs = remember { KeyboardPrefs(context) }
    var sendCopies by remember { mutableStateOf(prefs.sendCopies) }
    var autocorrect by remember { mutableStateOf(prefs.autocorrect) }
    var autoCapitalize by remember { mutableStateOf(prefs.autoCapitalize) }
    var doubleSpace by remember { mutableStateOf(prefs.doubleSpacePeriod) }
    var numberRow by remember { mutableStateOf(prefs.numberRow) }
    var vibrate by remember { mutableStateOf(prefs.vibrate) }
    var sound by remember { mutableStateOf(prefs.sound) }
    var glideTyping by remember { mutableStateOf(prefs.glideTyping) }
    var glideTrail by remember { mutableStateOf(prefs.glideTrail) }
    var skinTone by remember { mutableStateOf(prefs.emojiSkinTone) }
    var keyLayout by remember { mutableStateOf(prefs.keyLayout) }
    var suggestionLanguages by remember { mutableStateOf(prefs.suggestionLanguages) }
    var themeStyle by remember { mutableStateOf(prefs.themeStyle) }
    var heightPreset by remember { mutableStateOf(prefs.heightPreset) }
    var bottomLift by remember { mutableStateOf(prefs.bottomLift) }
    var editingLayout by remember { mutableStateOf(false) }
    var editingLanguages by remember { mutableStateOf(false) }
    var editingAppearance by remember { mutableStateOf(false) }
    val frog = frogColors

    FrogSection("Frog Keyboard", footer = "You can also switch layout, languages, theme, and height right from the keyboard toolbar.") {
        row {
            FrogRow(
                "Frog Keyboard",
                caption = when {
                    state.selected -> "In use. Every copy goes to your Mac."
                    state.enabled -> "On, but another keyboard is in use."
                    else -> "Off"
                },
            ) {
                if (state.selected) {
                    FrogBadge("In use", tone = frog.good)
                } else {
                    FrogButton(if (state.enabled) "Switch" else "Turn on", onNext, size = FrogButtonSize.Compact)
                }
            }
        }
        row {
            FrogRow("Key layout", caption = keyLayout.label) {
                FrogButton(if (editingLayout) "Done" else "Change", { editingLayout = !editingLayout }, size = FrogButtonSize.Compact)
            }
        }
        if (editingLayout) {
            for (layout in KeyLayout.entries) {
                val active = layout == keyLayout
                row {
                    FrogRow(layout.label, caption = layout.caption) {
                        if (active) {
                            FrogBadge("Active", tone = frog.good)
                        } else {
                            FrogButton("Use", { keyLayout = layout; prefs.keyLayout = layout }, size = FrogButtonSize.Compact)
                        }
                    }
                }
            }
        }
        row {
            FrogRow(
                "Word suggestions",
                caption = suggestionLanguages.joinToString(", ") { it.label },
            ) {
                FrogButton(if (editingLanguages) "Done" else "Edit", { editingLanguages = !editingLanguages }, size = FrogButtonSize.Compact)
            }
        }
        if (editingLanguages) {
            for (lang in SuggestionLanguage.entries) {
                val enabled = lang in suggestionLanguages
                row {
                    FrogSwitchRow(
                        lang.label,
                        checked = enabled,
                        onToggle = {
                            val next = if (enabled) {
                                if (suggestionLanguages.size <= 1) suggestionLanguages else suggestionLanguages - lang
                            } else {
                                suggestionLanguages + lang
                            }
                            suggestionLanguages = next
                            prefs.suggestionLanguages = next
                        },
                    )
                }
            }
        }
        row {
            FrogRow(
                "Theme & size",
                caption = "${themeStyle.label} · ${heightPreset.label} · ${bottomLift.label} spacing",
            ) {
                FrogButton(if (editingAppearance) "Done" else "Customize", { editingAppearance = !editingAppearance }, size = FrogButtonSize.Compact)
            }
        }
        if (editingAppearance) {
            row {
                FrogRow("Theme", caption = themeStyle.label) {
                    val styles = KeyboardThemeStyle.entries
                    FrogButton("Next", {
                        val next = styles[(styles.indexOf(themeStyle) + 1) % styles.size]
                        themeStyle = next
                        prefs.themeStyle = next
                    }, size = FrogButtonSize.Compact)
                }
            }
            row {
                FrogRow("Keyboard height", caption = heightPreset.label) {
                    val heights = KeyboardHeight.entries
                    FrogButton("Next", {
                        val next = heights[(heights.indexOf(heightPreset) + 1) % heights.size]
                        heightPreset = next
                        prefs.heightPreset = next
                    }, size = FrogButtonSize.Compact)
                }
            }
            row {
                FrogRow("Bottom spacing", caption = bottomLift.label) {
                    val lifts = KeyboardLift.entries
                    FrogButton("Next", {
                        val next = lifts[(lifts.indexOf(bottomLift) + 1) % lifts.size]
                        bottomLift = next
                        prefs.bottomLift = next
                    }, size = FrogButtonSize.Compact)
                }
            }
        }
        row {
            FrogSwitchRow(
                "Send copies to your Mac",
                checked = sendCopies,
                onToggle = { sendCopies = !sendCopies; prefs.sendCopies = sendCopies },
                caption = "Passwords marked private stay here; one-time codes still go.",
            )
        }
        row { FrogSwitchRow("Auto-correction", autocorrect, { autocorrect = !autocorrect; prefs.autocorrect = autocorrect }) }
        row { FrogSwitchRow("Capitalize sentences", autoCapitalize, { autoCapitalize = !autoCapitalize; prefs.autoCapitalize = autoCapitalize }) }
        row { FrogSwitchRow("Double space for a period", doubleSpace, { doubleSpace = !doubleSpace; prefs.doubleSpacePeriod = doubleSpace }) }
        row {
            FrogSwitchRow(
                "Glide typing",
                glideTyping,
                { glideTyping = !glideTyping; prefs.glideTyping = glideTyping },
                caption = "Slide through the letters of a word without lifting your finger.",
            )
        }
        if (glideTyping) row { FrogSwitchRow("Show glide trail", glideTrail, { glideTrail = !glideTrail; prefs.glideTrail = glideTrail }) }
        row { FrogSwitchRow("Number row", numberRow, { numberRow = !numberRow; prefs.numberRow = numberRow }) }
        row {
            FrogRow(
                "Emoji skin tone",
                caption = "${SkinTone.sample(skinTone)}  ${SKIN_TONE_LABELS[skinTone]}. Hold an emoji to pick one just for it.",
            ) {
                FrogButton("Next", {
                    skinTone = (skinTone + 1) % (SkinTone.COUNT + 1)
                    prefs.emojiSkinTone = skinTone
                }, size = FrogButtonSize.Compact)
            }
        }
        row { FrogSwitchRow("Vibrate on keypress", vibrate, { vibrate = !vibrate; prefs.vibrate = vibrate }) }
        row { FrogSwitchRow("Sound on keypress", sound, { sound = !sound; prefs.sound = sound }) }
    }
}

private val SKIN_TONE_LABELS = listOf("Default", "Light", "Medium-light", "Medium", "Medium-dark", "Dark")

// Previews (placeholder data only) ----------------------------------------------------------------

@Preview(name = "Frog Keyboard card", widthDp = 393, showBackground = true)
@Composable
fun KeyboardCardPreview() = FrogTheme {
    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        KeyboardCard(KeyboardState(enabled = false, selected = false), {})
        KeyboardCard(KeyboardState(enabled = true, selected = true), {})
    }
}
