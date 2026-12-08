package xyz.beffa.frog.companion.ui

import android.content.res.Configuration
import android.os.Build
import android.widget.Toast
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import xyz.beffa.frog.companion.R
import xyz.beffa.frog.companion.service.CompanionController
import xyz.beffa.frog.companion.service.CompanionStatus
import xyz.beffa.frog.companion.service.Link
import xyz.beffa.frog.companion.service.MacSummary
import java.util.UUID

@Composable
fun SettingsScreen(
    controller: CompanionController,
    status: CompanionStatus,
    onBack: () -> Unit,
    onAddMac: () -> Unit = {},
    onOpenTheme: () -> Unit = {},
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var confirmUnpair by remember { mutableStateOf<MacSummary?>(null) }

    SettingsContent(
        status = status,
        deviceName = controller.deviceName(),
        keyboard = rememberKeyboardState(),
        onKeyboardNext = { keyboardNextStep(context, it) },
        backgroundReady = rememberBackgroundReady(),
        onBack = onBack,
        onSelectMac = { mac -> controller.selectMac(mac.id) },
        onAddMac = onAddMac,
        onUnpair = { mac -> confirmUnpair = mac },
        onOpenBatterySettings = { openBatterySettings(context) },
        onAddTile = { requestAddSendTile(context) },
        onOpenTheme = onOpenTheme,
    )

    confirmUnpair?.let { target ->
        FrogConfirmDialog(
            title = "Unpair ${target.name}?",
            message = "Frog Companion stops syncing with ${target.name} and forgets it. Pair again any time with a new code.",
            confirm = "Unpair",
            destructive = true,
            onDismiss = { confirmUnpair = null },
            onConfirm = {
                confirmUnpair = null
                scope.launch {
                    controller.unpair(target.id)
                    Toast.makeText(context, "Unpaired ${target.name}", Toast.LENGTH_SHORT).show()
                }
            },
        )
    }
}

@Composable
fun SettingsContent(
    status: CompanionStatus,
    deviceName: String,
    backgroundReady: Boolean,
    onBack: () -> Unit,
    onUnpair: (MacSummary) -> Unit,
    onOpenBatterySettings: () -> Unit,
    onAddTile: () -> Unit,
    onSelectMac: (MacSummary) -> Unit = {},
    onAddMac: () -> Unit = {},
    showAddTile: Boolean = canRequestTile,
    keyboard: KeyboardState = KeyboardState(enabled = false, selected = false),
    onKeyboardNext: (KeyboardState) -> Unit = {},
    onOpenTheme: () -> Unit = {},
) {
    val frog = frogColors
    val macs = status.macs.ifEmpty {
        status.macName?.let { listOf(MacSummary(status.macId ?: UUID(0, 0), it)) }.orEmpty()
    }
    FrogScreen(title = "Settings", navigation = { FrogBackButton(onBack) }) { padding ->
        LazyColumn(
            contentPadding = PaddingValues(
                start = FrogSize.pagePadding,
                end = FrogSize.pagePadding,
                top = padding.calculateTopPadding() + 8.dp,
                bottom = padding.calculateBottomPadding() + 32.dp,
            ),
            verticalArrangement = Arrangement.spacedBy(FrogSize.sectionSpacing),
            modifier = Modifier.fillMaxSize(),
        ) {
            item {
                FrogSection(
                    if (macs.size > 1) "Paired Macs" else "Paired Mac",
                    footer = "Pair more than one Mac to switch between them or connect automatically to whichever Mac is nearby.",
                ) {
                    for (mac in macs) {
                        val isActive = mac.id == status.macId || macs.size == 1
                        row {
                            FrogRow(
                                mac.name,
                                caption = if (isActive) linkText(status.link) else "Paired · Ready when in reach",
                                leading = { SymbolTile(R.drawable.ic_laptop, size = 36.dp, tint = frog.ink) },
                            ) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    if (!isActive) {
                                        FrogButton(
                                            "Switch",
                                            { onSelectMac(mac) },
                                            size = FrogButtonSize.Compact,
                                        )
                                        Spacer(Modifier.width(6.dp))
                                    }
                                    FrogButton(
                                        "Unpair",
                                        { onUnpair(mac) },
                                        kind = FrogButtonKind.Destructive,
                                        size = FrogButtonSize.Compact,
                                    )
                                }
                            }
                        }
                    }
                    row {
                        FrogRow(
                            "Pair another Mac",
                            caption = "Add a MacBook, Mac Mini, or iMac",
                        ) {
                            FrogButton("Add", onAddMac, size = FrogButtonSize.Compact)
                        }
                    }
                }
            }
            item { KeyboardSection(keyboard, onOpenTheme = onOpenTheme) { onKeyboardNext(keyboard) } }
            item { KeyboardLayoutSection() }
            item {
                FrogSection("Background") {
                    row {
                        FrogRow(
                            "Run in the background",
                            caption = if (backgroundReady) "Allowed. Copies arrive while the screen is off." else "Battery: choose Unrestricted.",
                        ) {
                            if (backgroundReady) {
                                FrogBadge("On", tone = frog.good)
                            } else {
                                FrogButton("Open", onOpenBatterySettings, size = FrogButtonSize.Compact)
                            }
                        }
                    }
                }
            }
            item {
                FrogSection("Send with one tap", footer = "Share text, photos or files to Send to Mac.") {
                    row {
                        FrogRow(
                            "Send to Mac tile",
                            caption = if (showAddTile) "In Quick Settings" else "Swipe down twice, tap the pencil, drag in Send to Mac.",
                        ) {
                            if (showAddTile) FrogButton("Add", onAddTile, size = FrogButtonSize.Compact)
                        }
                    }
                    row { FrogRow("App icon", caption = "Hold the Frog icon, then Send clipboard") }
                }
            }
            item {
                FrogSection("This phone") {
                    row { FrogRow(deviceName, caption = "Files from your Mac are saved to Downloads.") }
                }
            }
        }
    }
}

// Previews (placeholder data only) ----------------------------------------------------------------

@Composable
private fun SettingsPreview(dark: Boolean) = FrogTheme(dark = dark) {
    val mbp = UUID.fromString("11111111-1111-1111-1111-111111111111")
    val mini = UUID.fromString("22222222-2222-2222-2222-222222222222")
    SettingsContent(
        status = CompanionStatus(
            paired = true,
            macName = "MacBook Pro",
            link = Link.WIFI,
            macId = mbp,
            macs = listOf(MacSummary(mbp, "MacBook Pro"), MacSummary(mini, "Mac Mini")),
        ),
        deviceName = "Pixel 9 Pro",
        backgroundReady = false,
        onBack = {}, onUnpair = {}, onOpenBatterySettings = {}, onAddTile = {},
        showAddTile = Build.VERSION.SDK_INT >= 33,
    )
}

@Preview(name = "Settings, light", widthDp = 393, heightDp = 852, showBackground = true)
@Composable
fun SettingsPreviewLight() = SettingsPreview(dark = false)

@Preview(name = "Settings, dark", widthDp = 393, heightDp = 852, showBackground = true, uiMode = Configuration.UI_MODE_NIGHT_YES)
@Composable
fun SettingsPreviewDark() = SettingsPreview(dark = true)
