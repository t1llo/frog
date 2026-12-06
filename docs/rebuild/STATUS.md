# Rebuild status and handoff

Where the rebuild of Frog in `mac/` stands, and exactly what is left. Read with [architecture.md](architecture.md)
(the blueprint) and [feature-guide.md](feature-guide.md) (the contract every feature follows). Branch:
`rebuild/skeleton`. The old app in `native/` is the read-only reference until switch-over.

The owner's goal: finish the whole app, completely bug-free, then install it here, replacing `/Applications/Frog.app`
(confirm with the owner before moving the old app to the Trash).

## Done (built, unit-tested; nothing tried live against real apps yet)

| Module | Tests | Notes |
| --- | --- | --- |
| FrogCore | ✓ | Feature, FeatureHost, ActionRegistry (indexed), SettingsStore (lenient file), Services, Perf, Log, SecretText/SecretMarkers (shared by pasteboard and storage), AppNavigation |
| FrogKit | 34 | Design system port (17 themes), surfaces, controls, pages, `PrebuiltPanel`, `FrogFloatingPanel` |
| FrogStorage | 48 | GRDB, clipboard store with FTS5, usage log, run history, `StorageProvider`, legacy importer for `history.json` (old clipboard history was never on disk) |
| FrogInput | 60 | Carbon hotkeys + one lazy event tap, gestures (hold, double tap, switcher session, next Escape), `registeredShortcuts()`, Frog's own events (`eventSourceUserData` 0x46524F47) pass through |
| FrogAccessibility, FrogWindows | 62 | AX on its own thread with 250 ms timeouts and a per-app circuit breaker; warm window list; layouts; activation; Spaces |
| FrogPasteboard | 62 | Watcher (pausable via `beginOwnChanges`/`endOwnChanges`), secrets, per-app paste strategies (Chromium/Electron fix built in), restore |
| FrogSelection | 64 | Capture/replace selected text, ⌘C fallback with restore, watcher for a bubble |
| FrogCapture | 42 | Screenshot detection, ScreenCaptureKit captures |
| FrogPower | 31 | IOPM assertions, lid-closed sleep via pmset with crash recovery |
| FrogApps | — | `AppsService` (installed apps, open, icons); needs tests |
| FrogMenuBar | — | `MenuBarItem` (live SwiftUI label + popup); needs tests |
| FrogApp | 14 | Composition root, menu bar item, settings window (sidebar, General, Appearance, feature pages) |
| Build/CI | — | `mac/scripts/build-app.sh` (Frog Next.app, `xyz.beffa.frog.next`), `check-launch.py` (launch 120 ms, 16 MB, 0.2 % CPU measured), `.github/workflows/mac.yml`, FrogInference XPC skeleton + client (10 tests) |
| Shortcuts | 39 | Bindings to apps/actions, Mac commands, reference panel |
| Clipboard | 40 | Recording, ⇧⌘V panel, paste, pins, retention. Search is word-prefix (FTS), not substring like the old app |
| Window switcher | 85 | ⌘Tab-style held switcher + searchable list |
| Windows (management) | 96 | 23 layout actions with the old default keys, layout picker, cheat sheet, drag-to-snap |
| Stay awake | 50 | Sessions, typed durations, lid closed, menu bar cup |
| Screenshots | 21 | Off by default (as the old app) |
| App cleaner | 151 | Full port; Trash only, never deletes |

## Stopped mid-work (handoff was requested; check build, finish, test)

These agents were stopped before finishing. Their code is committed as it was; run `swift build --target <X>` to see
where each stands, then finish it to the brief in the feature guide:

- **CommandBarFeature** (+ additions in FrogApps for file/Mac-settings search): apps, actions, Mac settings, system
  commands, Spotlight files, calculator/conversions, frecency, ⌘-number picks, 16 ms keystroke budget.
- **SystemMonitorFeature + FrogSensors** (+ `FrogApp/LiveServices/Sensors.swift`): sampling only while visible,
  menu bar meters in the old styles, popup, page.
- **LLMUsageFeature**: port of `native/FrogUsage` (token log scanning into UsageLogStore, limits, accounts, menu bar).
- **HiddenBarFeature**: separator status items, auto-hide, never lose the user's items, preview via AX.
- **FrogIntelligence + FrogInference** (+ `LiveServices/Intelligence.swift`, build-app.sh MLX metallib bundling):
  LanguageModelService (Foundation Models, cloud providers with Keychain keys, MLX over XPC), SpeechService
  (SpeechAnalyzer, Parakeet via FluidAudio over XPC, recording), ModelManager + downloads, `ModelsPage`.
- **Integration task (window + input)**: was started, unknown progress. Its list:
  1. FrogWindows reference-counted start/stop (leases), used by Window switcher, Windows and Shortcuts.
  2. FrogWindows `perform(...from: startFrame)`, `forget(id)`, set frame without history; Windows uses them so
     Restore after drag-snap returns to where the drag began.
  3. FrogInput: subscribed `.switcher` chords (and +Shift) count as taken in validate/owner/registeredShortcuts; the
     recorder pauses switcher gestures while recording.
  4. FrogKit `PrebuiltPanel`: content follows `resize(to:)`; switcher shrinks to its rows.
  5. FrogApps `open`: old ApplicationLauncher fix (unhide, activate, AX frontmost with 0.1 s timeout).
  6. `FrogApp/LiveServices/Windows.swift`: `AppWindowCycling` (lazy lease, released after ~5 min idle) and
     `ShortcutDirectory` (via `registeredShortcuts()` + an `infoLookup` set in AppDelegate); call `registerWindows`
     from `registerLiveServices`.
  7. Done: `RecorderInput` forwards `registeredShortcuts()`. At handoff `swift build` of the whole package is clean
     (no errors, no warnings); whole-package `swift test` was not re-run after the agents stopped.

## Still to do after that

1. **Composition root / AppDelegate**
   - Quit safety: `applicationShouldTerminate` → `.terminateLater`; `await features.stopAll()`; then
     `PowerService.prepareToQuit()`; if it fails, alert (Quit Anyway / Cancel) as the old app; then reply.
   - One-time Chromium accessibility reset (`ChromiumAccessibility.needsReset` + `resetAccessibilityMode(pid:)`,
     persisted "done" flag, skip when VoiceOver is on).
   - Add the Models page (from FrogIntelligence) to the sidebar's Frog group.
   - `MenuBarItem` should resize its popup when content changes (Stay awake's custom-length row).
   - Optional: FrogKit `FrogDropdown` accessory slot; feature `tint` in `FeatureInfo` (now `FeatureTints` in FrogApp).
2. **Wave 2 features:** Writing, Explain, Dictation (need FrogIntelligence + FrogSelection; FrogSelection README says
   how: Explain `capture(.init(includeContext: true))`, Writing `.standard` then `replace`, bubble via `changes(...)`).
   Port rules/history from the old app; run history goes to `RunHistoryStore`.
3. **Settings importer** from the old app (`~/Library/Application Support/Frog`: config.toml, config.json,
   history.json) into the new settings.json per feature, run once on first launch. The Shortcuts mapping is below.
4. **Switch-over:** Sparkle 2 (same feed and EdDSA key as `native/Info.plist`), bundle id `xyz.beffa.frog`, support
   folder `Frog`, App name `Frog`; then build, install to `/Applications/Frog.app` replacing the old one (ask first).
5. **Bug-free pass:** whole-package `swift test` and `swift test -c release` green with no warnings; independent
   review agents per module hunting bugs; `check-launch.py` budgets; live testing of every feature (the agents could
   not launch the app: real pastes in Chrome/Electron, ⌘Tab, drags, AX in Safari/Notes, screenshots, assertions).

## Decisions waiting for the owner

- Stay awake: the menu bar cup now shows even when no session runs (outline cup), because the main menu no longer has
  a Stay awake row. A setting "Also while the Mac can sleep" turns it off. Keep this default?
- Windows: the old app's suggested layout shortcuts are now on by default (the old app had none until you pressed
  "Suggested shortcuts").
- Shortcuts: new "when the app is already in front" behaviour defaults to cycling its windows (old app re-opened).

## Old Shortcuts settings → new (for the importer)

- `config.toml [shortcuts] bindings = [{ key = "ctrl+alt+t", action, with = {…} }]`: key via the old
  `ConfigShortcut.keys` table; ctrl→control, alt→option, shift→shift, cmd→command; `keycode-N` is code N.
- `action = "shortcuts.open-app"` → `{"app": {bundleID|path, name}}` (`with.app` is a bundle id unless it starts with
  "/"); `shortcuts.system` + `with.command` → `"action": "shortcuts.mac.<name>"` (drop undo/redo/cut/copy/paste/
  selectAll/find); other actions map old plugin ids to new ids (unknown stays, shown unavailable).
- No `bindings` table: seed from config.json `rules` with category application/system; `hotkey {keyCode,
  modifiers}` Carbon bits (cmd 256, shift 512, option 2048, control 4096); disabled rule keeps target without key.
- Reference key: config.json `preferences.workflows.shortcutPanelHotkey` → `referenceShortcut`.
- Write `"whenAppIsFrontmost": "stay"` to keep the old behaviour exactly.
- New format: `features.shortcuts = {"bindings":[{"id","key":{"keyCode","modifiers"},"app"|"action"}],
  "referenceShortcut", "whenAppIsFrontmost"}`; KeyCombo modifier bits: command 1, option 2, control 4, shift 8.

## Working notes

- Build: `cd mac && swift build`; tests: `swift test` (first build compiles MLX/FluidAudio for FrogInference, ~5 min).
- When parallel agents work in one checkout, each uses its own `--scratch-path` and `--target`; a module mid-edit
  can break whole-package `swift test`, so agents ran their tests in throwaway packages in the scratchpad.
- App bundle: `bash mac/scripts/build-app.sh`, then `python3 mac/scripts/check-launch.py "mac/dist/Frog Next.app"`.
