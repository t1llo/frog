@testable import AppCleanerFeature
import ClipboardFeature
import CommandBarFeature
import DictationFeature
import ExplainFeature
import Foundation
@testable import FrogApp
import FrogCore
import FrogIntelligence
import FrogKit
import FrogWindows
import HiddenBarFeature
@testable import LLMUsageFeature
import ScreenshotsFeature
import ShortcutsFeature
import StayAwakeFeature
import SystemMonitorFeature
import Testing
import WindowManagementFeature
import WindowSwitcherFeature
import WritingFeature

// MARK: - LegacyTOMLReader tests

struct LegacyTOMLReaderTests {
    @Test func parsesTablesNestedTablesArraysInlineTablesAndScalars() throws {
        let toml = """
        \u{FEFF}# Leading comment with BOM
        title = "Frog \\"Next\\"\\nLine 2\\t\\u0041\\U0001F438"
        literal = 'C:\\raw\\path'
        multiline = \"\"\"
        first line \\
            joined
        second "quoted" line\"\"\"
        raw-multi = '''
        keeps \\backslashes\\ literally
        '''
        int-dec = 1_000
        int-neg = -1
        int-hex = 0x1A
        int-oct = 0o10
        int-bin = 0b1010
        float-val = 0.65
        float-exp = 1.5e2
        flag-on = true
        flag-off = false
        dotted.key = "nested-value"

        [plugins]
        writing = true # trailing comment
        screenshots = false

        [writing.bubble]
        on = true
        max-characters = 2500
        excluded-apps = [
            "com.apple.Terminal", # comment inside array
            "com.1password.1password",
        ]

        [shortcuts]
        bindings = [
            { key = "ctrl+alt+t", action = "shortcuts.open-app", with = { app = "com.apple.Terminal" } },
            { key = "cmd+shift+l", action = "shortcuts.system", with = { command = "lockScreen" } },
        ]
        """

        let parsed = LegacyTOMLReader.parse(toml)
        #expect(parsed["title"]?.stringValue == "Frog \"Next\"\nLine 2\tA🐸")
        #expect(parsed["literal"]?.stringValue == #"C:\raw\path"#)
        #expect(parsed["multiline"]?.stringValue == "first line joined\nsecond \"quoted\" line")
        #expect(parsed["raw-multi"]?.stringValue == "keeps \\backslashes\\ literally\n")
        #expect(parsed["int-dec"]?.intValue == 1000)
        #expect(parsed["int-neg"]?.intValue == -1)
        #expect(parsed["int-hex"]?.intValue == 26)
        #expect(parsed["int-oct"]?.intValue == 8)
        #expect(parsed["int-bin"]?.intValue == 10)
        #expect(parsed["float-val"]?.doubleValue == 0.65)
        #expect(parsed["float-exp"]?.doubleValue == 150.0)
        #expect(parsed["flag-on"]?.boolValue == true)
        #expect(parsed["flag-off"]?.boolValue == false)
        #expect(TOMLValue.table(parsed).value(at: ["dotted", "key"])?.stringValue == "nested-value")
        #expect(TOMLValue.table(parsed).value(at: ["plugins", "writing"])?.boolValue == true)
        #expect(TOMLValue.table(parsed).value(at: ["plugins", "screenshots"])?.boolValue == false)
        #expect(TOMLValue.table(parsed).value(at: ["writing", "bubble", "on"])?.boolValue == true)
        #expect(TOMLValue.table(parsed).value(at: ["writing", "bubble", "max-characters"])?.intValue == 2500)
        #expect(TOMLValue.table(parsed).value(at: ["writing", "bubble", "excluded-apps"])?.stringArray
            == ["com.apple.Terminal", "com.1password.1password"])

        let bindings = try #require(TOMLValue.table(parsed).value(at: ["shortcuts", "bindings"])?.arrayValue)
        #expect(bindings.count == 2)
        #expect(bindings[0].value(at: ["key"])?.stringValue == "ctrl+alt+t")
        #expect(bindings[0].value(at: ["with", "app"])?.stringValue == "com.apple.Terminal")
        #expect(bindings[1].value(at: ["with", "command"])?.stringValue == "lockScreen")
    }

    @Test func parsesArrayOfTablesAndSubtables() throws {
        let toml = """
        [[shortcuts.bindings]]
        key = "ctrl+alt+a"
        action = "shortcuts.open-app"
        [shortcuts.bindings.with]
        app = "com.apple.Safari"

        [[shortcuts.bindings]]
        key = "ctrl+alt+b"
        action = "shortcuts.system"
        [shortcuts.bindings.with]
        command = "openDownloads"
        """

        let parsed = LegacyTOMLReader.parse(toml)
        let bindings = try #require(TOMLValue.table(parsed).value(at: ["shortcuts", "bindings"])?.arrayValue)
        #expect(bindings.count == 2)
        #expect(bindings[0].value(at: ["key"])?.stringValue == "ctrl+alt+a")
        #expect(bindings[0].value(at: ["with", "app"])?.stringValue == "com.apple.Safari")
        #expect(bindings[1].value(at: ["key"])?.stringValue == "ctrl+alt+b")
        #expect(bindings[1].value(at: ["with", "command"])?.stringValue == "openDownloads")
    }

    @Test func skipsMalformedLinesAndKeepsParsingValidSections() {
        let toml = """
        appearance = "dark"
        this line has no equals sign
        broken-string = "unterminated
        [broken header
        [clipboard]
        items = 450
        bad = ???
        shortcut = "cmd+shift+v"
        """

        let parsed = LegacyTOMLReader.parse(toml)
        #expect(parsed["appearance"]?.stringValue == "dark")
        #expect(TOMLValue.table(parsed).value(at: ["clipboard", "items"])?.intValue == 450)
        #expect(TOMLValue.table(parsed).value(at: ["clipboard", "shortcut"])?.stringValue == "cmd+shift+v")
    }

    @Test func rejectsTrailingGarbageWithoutMutatingRootOrCurrentTable() {
        let toml = """
        [clipboard]
        items = 450
        [broken] trailing-garbage
        [[broken-array]] trailing-garbage
        bad-key = 123 extra-tokens
        shortcut = "cmd+shift+v"
        """

        let parsed = LegacyTOMLReader.parse(toml)
        #expect(parsed["broken"] == nil)
        #expect(parsed["broken-array"] == nil)
        #expect(TOMLValue.table(parsed).value(at: ["clipboard", "bad-key"]) == nil)
        #expect(TOMLValue.table(parsed).value(at: ["clipboard", "items"])?.intValue == 450)
        #expect(TOMLValue.table(parsed).value(at: ["clipboard", "shortcut"])?.stringValue == "cmd+shift+v")
    }
}

// MARK: - LegacySettingsImporter tests

@MainActor
struct LegacySettingsImporterTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("frog-legacy-import-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func importsFullTOMLAndJSONAndRoundTripsEveryFeatureSettings() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let legacyDir = temp.appendingPathComponent("legacy", isDirectory: true)
        let newDir = temp.appendingPathComponent("new", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let settingsURL = newDir.appendingPathComponent("settings.json")

        let openAIID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let claudeCLIID = UUID(uuidString: "99999999-2222-3333-4444-555555555555")!
        let proofreadID = UUID(uuidString: "aaaaaaaa-1111-2222-3333-444444444444")!
        let customWriteID = UUID(uuidString: "bbbbbbbb-1111-2222-3333-444444444444")!
        let explainRuleID = UUID(uuidString: "cccccccc-1111-2222-3333-444444444444")!
        let audioRuleID = UUID(uuidString: "dddddddd-1111-2222-3333-444444444444")!

        let tomlText = """
        appearance = "dark"
        theme = "tokyoNight"
        theme-accent = false
        accent = "#3366FF"
        transparency = 0.45
        popup-transparency = 0.6
        glow = "aurora"
        glow-strength = 0.75
        glow-motion = false
        history-enabled = true
        history-limit = 150
        model-idle-seconds = 900
        speech-model-idle-seconds = -1

        [palette.light]
        background = "#FAFAFA"
        ignored-key = "#123456"

        [palette.dark]
        accent = "#FF00AA"

        [plugins]
        writing = true
        explain = true
        dictation = true
        command-bar = true
        shortcuts = true
        clipboard = true
        window-switcher = false
        windows = true
        system-monitor = true
        llm-usage = true
        stay-awake = true
        hidden-bar = true
        screenshots = true
        app-cleaner = false
        notes = true
        phone = true
        scripts = true
        documents = true
        onboarding = true
        agent = true
        plugins = true

        [writing.bubble]
        on = true
        max-characters = 6000
        excluded-apps = ["com.apple.Terminal", "com.apple.dt.Xcode"]

        [explain]
        context = false

        [dictation]
        microphone = "BuiltInMicUID"
        mute-audio = true
        cancel-shortcut = "ctrl+alt+x"

        [command-bar]
        shortcut = "cmd+space"
        learn-choices = true

        [shortcuts]
        bindings = [
            { key = "ctrl+alt+t", action = "shortcuts.open-app", with = { app = "com.apple.Terminal" } },
            { key = "ctrl+alt+x", action = "shortcuts.open-app", with = { app = "com.apple.dt.Xcode", path = "/Applications/Xcode-beta.app" } },
            { key = "ctrl+alt+s", action = "shortcuts.open-app", with = { app = "/Applications/Safari.app" } },
            { key = "ctrl+shift+l", action = "shortcuts.system", with = { command = "lockScreen" } },
            { key = "ctrl+alt+z", action = "shortcuts.system", with = { command = "undo" } },
            { key = "ctrl+alt+c", action = "shortcuts.system", with = { command = "copy" } },
            { key = "ctrl+alt+k", action = "command-bar.show" },
            { key = "ctrl+alt+v", action = "clipboard.show" },
            { key = "ctrl+alt+b", action = "writing.bubble" },
            { key = "ctrl+alt+u", action = "app-cleaner.uninstall" },
            { key = "ctrl+alt+p", action = "writing.selection", with = { rule = "proofread" } },
            { key = "ctrl+keycode-10", action = "notes.add" },
        ]

        [clipboard]
        shortcut = "cmd+shift+v"
        items = 500

        [window-switcher]
        shortcut = "alt+tab"

        [windows]
        gap = 12
        cycle-sizes = true
        portrait-thirds = false
        respect-stage-manager = false
        drag-to-snap = true
        restore-on-drag = false
        zone-overlay = true
        zones = "main-side"
        layout-picker = true
        layout-picker-shortcut = "ctrl+alt+w"
        cheat-sheet-shortcut = "ctrl+alt+slash"

        [system-monitor]
        menu-bar-item = true
        menu-bar-readings = "cpu-gpu-memory"
        menu-bar-style = "bars"
        menu-bar-palette = "level"
        interval = 5

        [llm-usage]
        provider = "openai"
        range = "30d"
        metric = "cache-read"
        login-source = "claude-code"
        claude-accounts = true
        claude-accounts-view = "combined"
        claude-accounts-menu-bar = "week"
        menu-bar-item = false
        menu-bar-style = "columns"
        menu-bar-palette = "spectrum"

        [stay-awake]
        duration = "until-time"
        until = "21:30"
        custom-minutes = 45
        keep-screen-on = false
        lid-closed = true
        menu-bar-item = true
        menu-bar-style = "time"

        [hidden-bar]
        auto-hide = false
        auto-hide-seconds = 25
        start-hidden = true
        show-on-hover = true
        always-hidden-section = true
        shortcut = "ctrl+alt+h"

        [screenshots]
        copy-file = true

        [app-cleaner]
        possible-matches = true
        """

        let jsonText = """
        {
          "version": 1,
          "defaultProviderID": "\(openAIID.uuidString)",
          "providers": [
            {
              "id": "\(openAIID.uuidString)",
              "name": "My OpenAI",
              "kind": "openAI",
              "endpoint": "https://api.openai.com/v1",
              "model": "gpt-6-luna",
              "models": [
                { "id": "gpt-6-luna", "name": "GPT-6 Luna", "category": "text" },
                { "id": "gpt-4o-transcribe", "name": "GPT-4o Transcribe", "category": "audio" }
              ]
            },
            {
              "id": "\(claudeCLIID.uuidString)",
              "name": "Claude Code CLI",
              "kind": "claudeCode",
              "endpoint": "",
              "model": "default",
              "models": []
            }
          ],
          "rules": [
            {
              "id": "\(proofreadID.uuidString)",
              "name": "Proofread",
              "instructions": "Fix grammar only.",
              "providerID": "\(openAIID.uuidString)",
              "model": "gpt-6-luna",
              "targetLanguage": "",
              "hotkey": { "keyCode": 8, "modifiers": 4608 },
              "enabled": true,
              "preset": true,
              "action": { "category": "text", "textOutput": "replace", "bubble": true, "commandBar": true }
            },
            {
              "id": "\(customWriteID.uuidString)",
              "name": "Summarize",
              "instructions": "Summarize into 3 bullets.",
              "model": "",
              "targetLanguage": "German",
              "hotkey": { "keyCode": 1, "modifiers": 4608 },
              "enabled": false,
              "preset": false,
              "action": {
                "category": "text",
                "textOutput": "copy",
                "localTextModelID": "qwen3.5-2b",
                "bubble": false,
                "commandBar": false
              }
            },
            {
              "id": "\(explainRuleID.uuidString)",
              "name": "Explain",
              "instructions": "Explain like I am a senior Swift engineer.",
              "providerID": "\(openAIID.uuidString)",
              "model": "gpt-6-luna",
              "targetLanguage": "",
              "hotkey": { "keyCode": 14, "modifiers": 2560 },
              "enabled": true,
              "preset": true,
              "action": { "category": "text", "textOutput": "panel", "explain": true }
            },
            {
              "id": "\(audioRuleID.uuidString)",
              "name": "Dictation",
              "instructions": "Clean transcript.",
              "targetLanguage": "",
              "hotkey": { "keyCode": 49, "modifiers": 2048 },
              "enabled": true,
              "preset": true,
              "action": {
                "category": "audio",
                "audioModelID": "parakeet-ultra",
                "transcriptionLanguage": "de",
                "recordingMode": "hold",
                "output": "paste",
                "showRecordingPopup": true,
                "recordingPopupStyle": "full",
                "cleanupRuleID": "\(proofreadID.uuidString)"
              }
            },
            {
              "id": "eeeeeeee-1111-2222-3333-444444444444",
              "name": "Left half",
              "instructions": "",
              "targetLanguage": "",
              "hotkey": { "keyCode": 123, "modifiers": 6144 },
              "enabled": true,
              "preset": false,
              "action": { "category": "window", "windowAction": "leftHalf" }
            },
            {
              "id": "ffffffff-1111-2222-3333-444444444444",
              "name": "Right half (disabled)",
              "instructions": "",
              "targetLanguage": "",
              "hotkey": { "keyCode": 124, "modifiers": 6144 },
              "enabled": false,
              "preset": false,
              "action": { "category": "window", "windowAction": "rightHalf" }
            }
          ],
          "preferences": {
            "historyEnabled": false,
            "historyLimit": 200,
            "historyRetentionDays": 30,
            "showProcessingIndicator": false,
            "workflows": {
              "shortcutPanelHotkey": { "keyCode": 44, "modifiers": 6144 }
            }
          }
        }
        """

        let tomlURL = legacyDir.appendingPathComponent("config.toml")
        let jsonURL = legacyDir.appendingPathComponent("config.json")
        let originalTOMLData = Data(tomlText.utf8)
        let originalJSONData = Data(jsonText.utf8)
        try originalTOMLData.write(to: tomlURL)
        try originalJSONData.write(to: jsonURL)

        let imported = LegacySettingsImporter.importIfNeeded(from: legacyDir, to: settingsURL)
        #expect(imported == true)

        // Legacy files are never modified or deleted.
        #expect(try Data(contentsOf: tomlURL) == originalTOMLData)
        #expect(try Data(contentsOf: jsonURL) == originalJSONData)

        // Load through the real SettingsStore and verify every feature's actual Codable Settings struct!
        let store = SettingsStore(persistence: FileSettingsPersistence(url: settingsURL))

        // Enabled map: 15 rebuilt features only, retired ones dropped.
        #expect(store.enabled.count == 15)
        #expect(store.enabled["writing"] == true)
        #expect(store.enabled["explain"] == true)
        #expect(store.enabled["dictation"] == true)
        #expect(store.enabled["command-bar"] == true)
        #expect(store.enabled["shortcuts"] == true)
        #expect(store.enabled["clipboard"] == true)
        #expect(store.enabled["window-switcher"] == false)
        #expect(store.enabled["windows"] == true)
        #expect(store.enabled["system-monitor"] == true)
        #expect(store.enabled["llm-usage"] == true)
        #expect(store.enabled["stay-awake"] == true)
        #expect(store.enabled["hidden-bar"] == true)
        #expect(store.enabled["screenshots"] == true)
        #expect(store.enabled["app-cleaner"] == false)
        for retired in ["notes", "scripts", "documents", "onboarding", "agent", "plugins"] {
            #expect(store.enabled[FeatureID(rawValue: retired)] == nil)
        }
        #expect(store.enabled["phone"] == true)

        // Appearance
        let appearance = store.box(for: Appearance.id, Appearance.self).value
        #expect(appearance.mode == .dark)
        #expect(appearance.theme == .tokyoNight)
        #expect(appearance.useThemeAccent == false)
        #expect(appearance.accentHex == "3366FF")
        #expect(appearance.transparency == 0.45)
        #expect(appearance.popupTransparency == 0.6)
        #expect(appearance.glow == .aurora)
        #expect(appearance.glowStrength == 0.75)
        #expect(appearance.glowMotion == false)
        #expect(appearance.lightPalette == ["background": "FAFAFA"])
        #expect(appearance.darkPalette == ["accent": "FF00AA"])

        // Models
        let models = store.box(for: ModelsSettings.id, ModelsSettings.self).value
        #expect(models.providers.count == 1)
        #expect(models.providers[0].id == openAIID)
        #expect(models.providers[0].name == "My OpenAI")
        #expect(models.providers[0].kind == .openAI)
        #expect(models.providers[0].models.contains { $0.id == "gpt-4o-transcribe" && $0.category == .speech })
        #expect(models.writing == .provider(id: openAIID, model: "gpt-6-luna"))
        #expect(models.explain == .provider(id: openAIID, model: "gpt-6-luna"))
        #expect(models.dictation == .local(id: "parakeet-ultra"))
        #expect(models.unloadDelay == 900)
        #expect(models.speechUnloadDelay == ModelsSettings.keepLoaded)

        // Writing
        let writing = store.box(for: "writing", WritingSettings.self).value
        #expect(writing.rules.count == 2)
        #expect(writing.rules[0].id == proofreadID)
        #expect(writing.rules[0].shortcut == KeyCombo(keyCode: 8, modifiers: [.control, .shift]))
        #expect(writing.rules[0].output == .replace)
        #expect(writing.rules[0].model == .provider(id: openAIID, model: "gpt-6-luna"))
        #expect(writing.rules[1].id == customWriteID)
        #expect(writing.rules[1].output == .copy)
        #expect(writing.rules[1].model == .local(id: "qwen3.5-2b"))
        #expect(writing.rules[1].enabled == false)
        #expect(writing.rules[1].showsInBubble == false)
        #expect(writing.rules[1].showsInCommandBar == false)
        #expect(writing.bubble.enabled == true)
        #expect(writing.bubble.maxCharacters == 6000)
        #expect(writing.bubble.excludedApps == ["com.apple.Terminal", "com.apple.dt.Xcode"])
        #expect(writing.showIndicator == false)
        #expect(writing.recordHistory == true)

        // Explain
        let explain = store.box(for: "explain", ExplainSettings.self).value
        #expect(explain.shortcut == KeyCombo(keyCode: 14, modifiers: [.option, .shift]))
        #expect(explain.includeContext == false)
        #expect(explain.style == .custom)
        #expect(explain.customInstructions == "Explain like I am a senior Swift engineer.")
        #expect(explain.model == .provider(id: openAIID, model: "gpt-6-luna"))
        #expect(explain.saveHistory == true)
        #expect(explain.historyLimit == 150)

        // Dictation
        let dictation = store.box(for: "dictation", DictationSettings.self).value
        #expect(dictation.microphoneUID == "BuiltInMicUID")
        #expect(dictation.muteOutput == true)
        #expect(dictation.cancelShortcut == KeyCombo(keyCode: 7, modifiers: [.control, .option]))
        #expect(dictation.shortcut == KeyCombo(keyCode: 49, modifiers: .option))
        #expect(dictation.recordingMode == .hold)
        #expect(dictation.language == "de")
        #expect(dictation.output == .paste)
        #expect(dictation.overlayStyle == .full)
        #expect(dictation.model == .local(id: "parakeet-ultra"))
        #expect(dictation.cleanupEnabled == true)
        #expect(dictation.cleanupInstructions == "Fix grammar only.")
        #expect(dictation.cleanupModel == .provider(id: openAIID, model: "gpt-6-luna"))

        // Command bar
        let commandBar = store.box(for: "command-bar", CommandBarSettings.self).value
        #expect(commandBar.shortcut == KeyCombo(keyCode: 49, modifiers: .command))
        #expect(commandBar.learnChoices == true)

        // Shortcuts
        let shortcuts = store.box(for: "shortcuts", ShortcutsSettings.self).value
        // Owner's decision #3: keep new default `.nextWindow` (cycling windows), NOT `.stay`.
        #expect(shortcuts.whenAppIsFrontmost == .nextWindow)
        #expect(shortcuts.referenceShortcut == KeyCombo(keyCode: 44, modifiers: [.control, .option]))
        // 12 bindings in TOML minus 2 dropped (undo, copy) = 10 bindings.
        #expect(shortcuts.bindings.count == 10)
        #expect(shortcuts.bindings[0].key == KeyCombo(keyCode: 17, modifiers: [.control, .option]))
        #expect(shortcuts.bindings[0].app == AppTarget(bundleID: "com.apple.Terminal", path: nil, name: "com.apple.Terminal"))
        #expect(shortcuts.bindings[1].app == AppTarget(bundleID: "com.apple.dt.Xcode", path: "/Applications/Xcode-beta.app", name: "Xcode-beta"))
        #expect(shortcuts.bindings[2].app == AppTarget(bundleID: nil, path: "/Applications/Safari.app", name: "Safari"))
        #expect(shortcuts.bindings[3].key == KeyCombo(keyCode: 37, modifiers: [.control, .shift]))
        #expect(shortcuts.bindings[3].actionID == ActionID("shortcuts.mac.lockScreen"))
        #expect(shortcuts.bindings[4].actionID == ActionID("command-bar.open"))
        #expect(shortcuts.bindings[5].actionID == ActionID("clipboard.open"))
        #expect(shortcuts.bindings[6].actionID == ActionID("writing.bubble.toggle"))
        #expect(shortcuts.bindings[7].actionID == ActionID("app-cleaner.remove"))
        #expect(shortcuts.bindings[8].actionID == ActionID(rawValue: "writing.rule.\(proofreadID.uuidString.lowercased())"))
        #expect(shortcuts.bindings[9].key == KeyCombo(keyCode: 10, modifiers: .control))
        #expect(shortcuts.bindings[9].actionID == ActionID("notes.add"))

        // Clipboard
        let clipboard = store.box(for: "clipboard", ClipboardSettings.self).value
        #expect(clipboard.shortcut == KeyCombo(keyCode: 9, modifiers: [.command, .shift]))
        #expect(clipboard.maxItems == 500)

        // Window switcher
        let switcher = store.box(for: "window-switcher", WindowSwitcherSettings.self).value
        #expect(switcher.shortcut == KeyCombo(keyCode: 48, modifiers: .option))

        // Windows (Owner's decision #2: only user's enabled layout bindings preserved, NOT suggested scheme!)
        let windows = store.box(for: "windows", WindowsSettings.self).value
        #expect(windows.shortcuts == [.leftHalf: KeyCombo(keyCode: 123, modifiers: [.control, .option])])
        #expect(windows.gap == 12)
        #expect(windows.cycleSizes == true)
        #expect(windows.portraitThirds == false)
        #expect(windows.respectStageManager == false)
        #expect(windows.dragToSnap == true)
        #expect(windows.restoreOnDrag == false)
        #expect(windows.zoneOverlay == true)
        #expect(windows.zones == .mainSide)
        #expect(windows.layoutPicker == true)
        #expect(windows.layoutPickerShortcut == KeyCombo(keyCode: 13, modifiers: [.control, .option]))
        #expect(windows.cheatSheetShortcut == KeyCombo(keyCode: 44, modifiers: [.control, .option]))

        // System monitor
        let monitor = store.box(for: "system-monitor", SystemMonitorSettings.self).value
        #expect(monitor.menuBarItem == true)
        #expect(monitor.menuBarReadings == .cpuGpuMemory)
        #expect(monitor.menuBarStyle == .bars)
        #expect(monitor.menuBarPalette == .level)
        #expect(monitor.interval == 5)

        // LLM usage
        let llmUsage = store.box(for: "llm-usage", LLMUsageSettings.self).value
        #expect(llmUsage.provider == "OpenAI")
        #expect(llmUsage.range == "30d")
        #expect(llmUsage.metric == "Cache read")
        #expect(llmUsage.loginSource == "Claude Code")
        #expect(llmUsage.claudeAccounts == true)
        #expect(llmUsage.claudeAccountsView == "combined")
        #expect(llmUsage.claudeAccountsMenuBar == "week")
        #expect(llmUsage.menuBarItem == false)
        #expect(llmUsage.menuBarStyle == "columns")
        #expect(llmUsage.menuBarPalette == "spectrum")

        // Stay awake (Owner's decision #1: keep new default `menuBarWhileOff == true`)
        let stayAwake = store.box(for: "stay-awake", StayAwakeSettings.self).value
        #expect(stayAwake.duration == .untilTime)
        #expect(stayAwake.until == "21:30")
        #expect(stayAwake.customMinutes == 45)
        #expect(stayAwake.keepScreenOn == false)
        #expect(stayAwake.lidClosed == true)
        #expect(stayAwake.menuBarItem == true)
        #expect(stayAwake.menuBarWhileOff == true)
        #expect(stayAwake.menuBarStyle == .time)

        // Hidden bar
        let hiddenBar = store.box(for: "hidden-bar", HiddenBarSettings.self).value
        #expect(hiddenBar.autoHide == false)
        #expect(hiddenBar.autoHideSeconds == 25)
        #expect(hiddenBar.startHidden == true)
        #expect(hiddenBar.showOnHover == true)
        #expect(hiddenBar.alwaysHiddenSection == true)
        #expect(hiddenBar.shortcut == KeyCombo(keyCode: 4, modifiers: [.control, .option]))

        // Screenshots
        let screenshots = store.box(for: "screenshots", ScreenshotsSettings.self).value
        #expect(screenshots.copyFile == true)

        // App cleaner
        let cleaner = store.box(for: "app-cleaner", AppCleanerSettings.self).value
        #expect(cleaner.possibleMatches == true)
    }

    @Test func importsConfigJSONFallbackWhenTOMLIsAbsent() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let legacyDir = temp.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let settingsURL = temp.appendingPathComponent("settings.json")

        let appRuleID = UUID(uuidString: "12345678-1111-2222-3333-444444444444")!
        let disabledAppRuleID = UUID(uuidString: "22345678-1111-2222-3333-444444444444")!
        let systemRuleID = UUID(uuidString: "32345678-1111-2222-3333-444444444444")!
        let droppedSystemID = UUID(uuidString: "42345678-1111-2222-3333-444444444444")!

        let jsonText = """
        {
          "version": 1,
          "providers": [],
          "rules": [
            {
              "id": "\(appRuleID.uuidString)",
              "name": "Finder",
              "instructions": "",
              "targetLanguage": "",
              "hotkey": { "keyCode": 3, "modifiers": 6144 },
              "enabled": true,
              "preset": false,
              "action": {
                "category": "application",
                "applicationBundleID": "com.apple.finder",
                "applicationPath": "/System/Library/CoreServices/Finder.app"
              }
            },
            {
              "id": "\(disabledAppRuleID.uuidString)",
              "name": "Notes",
              "instructions": "",
              "targetLanguage": "",
              "hotkey": { "keyCode": 45, "modifiers": 6144 },
              "enabled": false,
              "preset": false,
              "action": { "category": "application", "applicationBundleID": "com.apple.Notes" }
            },
            {
              "id": "\(systemRuleID.uuidString)",
              "name": "Downloads",
              "instructions": "",
              "targetLanguage": "",
              "hotkey": { "keyCode": 2, "modifiers": 2560 },
              "enabled": true,
              "preset": false,
              "action": { "category": "system", "systemAction": "openDownloads" }
            },
            {
              "id": "\(droppedSystemID.uuidString)",
              "name": "Find",
              "instructions": "",
              "targetLanguage": "",
              "hotkey": { "keyCode": 3, "modifiers": 2560 },
              "enabled": true,
              "preset": false,
              "action": { "category": "system", "systemAction": "find" }
            }
          ],
          "preferences": {
            "historyEnabled": true,
            "historyLimit": 80,
            "historyRetentionDays": 14,
            "showProcessingIndicator": true,
            "windowSwitcherEnabled": true,
            "applicationShortcutsEnabled": true,
            "appearance": {
              "mode": "light",
              "theme": "nord",
              "accentHex": "AABBCC",
              "transparency": 0.25,
              "popupTransparency": 0.35,
              "glow": "halo",
              "glowStrength": 0.5,
              "glowMotion": true
            },
            "workflows": {
              "idleUnloadSeconds": 300,
              "speechIdleUnloadSeconds": 600,
              "clipboardHistoryEnabled": true,
              "clipboardHistoryHotkey": { "keyCode": 9, "modifiers": 768 },
              "microphoneID": "USB-Mic",
              "muteWhileRecording": true,
              "cancelRecordingHotkey": { "keyCode": 7, "modifiers": 6144 },
              "recordingMode": "hold",
              "output": "copy",
              "showDictationPopup": false
            },
            "toolkit": {
              "enabled": {
                "writing": true,
                "explain": true,
                "commandBar": true,
                "windows": true,
                "usage": true,
                "systemMonitor": true,
                "menuBar": true,
                "cleaner": true,
                "screenshots": false,
                "scratchpad": true
              },
              "commandBarHotkey": { "keyCode": 49, "modifiers": 256 },
              "windowSwitcherHotkey": { "keyCode": 48, "modifiers": 2048 },
              "commandBar": { "learnChoices": false },
              "explain": {
                "includeContext": false,
                "selectionBubble": true,
                "bubbleMaxCharacters": 3000,
                "bubbleExcludedApps": ["com.apple.Terminal"]
              },
              "windows": {
                "gap": 8,
                "dragToSnap": true,
                "zoneGrid": "halves",
                "shortcuts": { "layoutPicker": { "keyCode": 13, "modifiers": 6144 } }
              },
              "systemMonitor": { "menuBarItem": true, "menuBarStyle": "numbers", "menuBarPalette": "clean" },
              "usage": {
                "provider": "Claude",
                "range": "24h",
                "metric": "Output",
                "loginSource": "Pi",
                "claudeAccounts": true,
                "claudeAccountsView": "each",
                "claudeAccountsMenuBar": "session",
                "menuBarStyle": "segments",
                "menuBarPalette": "level"
              },
              "stayAwake": { "menuBarItem": false, "menuBarStyle": "icon" },
              "menuBar": {
                "autoHide": false,
                "autoHideSeconds": 15,
                "startCollapsed": true,
                "hoverToReveal": true,
                "permanentlyHiddenSection": true,
                "hotkey": { "keyCode": 11, "modifiers": 6144 }
              },
              "cleaner": { "possibleMatches": true }
            }
          }
        }
        """

        try Data(jsonText.utf8).write(to: legacyDir.appendingPathComponent("config.json"))
        #expect(LegacySettingsImporter.importIfNeeded(from: legacyDir, to: settingsURL) == true)

        let store = SettingsStore(persistence: FileSettingsPersistence(url: settingsURL))

        // Enabled flags from config.json (scratchpad dropped).
        #expect(store.enabled["command-bar"] == true)
        #expect(store.enabled["clipboard"] == true)
        #expect(store.enabled["hidden-bar"] == true)
        #expect(store.enabled["app-cleaner"] == true)
        #expect(store.enabled["screenshots"] == false)
        #expect(store.enabled["scratchpad"] == nil)

        // Shortcuts seeded from application + system rules (disabled rule keeps target without key; `find` dropped).
        let shortcuts = store.box(for: "shortcuts", ShortcutsSettings.self).value
        #expect(shortcuts.whenAppIsFrontmost == .nextWindow)
        #expect(shortcuts.bindings.count == 3)
        #expect(shortcuts.bindings[0].id == appRuleID)
        #expect(shortcuts.bindings[0].key == KeyCombo(keyCode: 3, modifiers: [.control, .option]))
        #expect(shortcuts.bindings[0].app == AppTarget(bundleID: "com.apple.finder", path: "/System/Library/CoreServices/Finder.app", name: "Finder"))
        #expect(shortcuts.bindings[1].id == disabledAppRuleID)
        #expect(shortcuts.bindings[1].key == nil)
        #expect(shortcuts.bindings[1].app?.bundleID == "com.apple.Notes")
        #expect(shortcuts.bindings[2].id == systemRuleID)
        #expect(shortcuts.bindings[2].key == KeyCombo(keyCode: 2, modifiers: [.option, .shift]))
        #expect(shortcuts.bindings[2].actionID == ActionID("shortcuts.mac.openDownloads"))

        // Windows: NO window rules in config.json -> preserves empty bindings `[:]` (NOT suggested scheme)!
        let windows = store.box(for: "windows", WindowsSettings.self).value
        #expect(windows.shortcuts.isEmpty)
        #expect(windows.gap == 8)
        #expect(windows.dragToSnap == true)
        #expect(windows.zones == .halves)
        #expect(windows.layoutPickerShortcut == KeyCombo(keyCode: 13, modifiers: [.control, .option]))

        // Appearance fallback
        let appearance = store.box(for: Appearance.id, Appearance.self).value
        #expect(appearance.mode == .light)
        #expect(appearance.theme == .nord)
        #expect(appearance.accentHex == "AABBCC")
        #expect(appearance.useThemeAccent == false)

        // Writing bubble fallback from toolkit.explain
        let writing = store.box(for: "writing", WritingSettings.self).value
        #expect(writing.bubble.enabled == true)
        #expect(writing.bubble.maxCharacters == 3000)

        // Dictation fallback from workflows
        let dictation = store.box(for: "dictation", DictationSettings.self).value
        #expect(dictation.microphoneUID == "USB-Mic")
        #expect(dictation.muteOutput == true)
        #expect(dictation.cancelShortcut == KeyCombo(keyCode: 7, modifiers: [.control, .option]))
        #expect(dictation.recordingMode == .hold)
        #expect(dictation.output == .copy)
        #expect(dictation.overlayStyle == .off)

        // Hidden bar fallback
        let hiddenBar = store.box(for: "hidden-bar", HiddenBarSettings.self).value
        #expect(hiddenBar.autoHide == false)
        #expect(hiddenBar.autoHideSeconds == 15)
        #expect(hiddenBar.startHidden == true)
        #expect(hiddenBar.showOnHover == true)
        #expect(hiddenBar.alwaysHiddenSection == true)
        #expect(hiddenBar.shortcut == KeyCombo(keyCode: 11, modifiers: [.control, .option]))

        // Stay awake fallback keeps new `menuBarWhileOff == true` default.
        let stayAwake = store.box(for: "stay-awake", StayAwakeSettings.self).value
        #expect(stayAwake.menuBarItem == true)
        #expect(stayAwake.menuBarWhileOff == true)
        #expect(stayAwake.menuBarStyle == .icon)

        // LLM usage fallback
        let usage = store.box(for: "llm-usage", LLMUsageSettings.self).value
        #expect(usage.provider == "Claude")
        #expect(usage.range == "24h")
        #expect(usage.metric == "Output")
        #expect(usage.loginSource == "Pi")
        #expect(usage.menuBarStyle == "segments")
        #expect(usage.menuBarPalette == "level")

        // App cleaner fallback
        let cleaner = store.box(for: "app-cleaner", AppCleanerSettings.self).value
        #expect(cleaner.possibleMatches == true)
    }

    @Test func skipsWhenSettingsAlreadyExistAndWhenNoLegacyFilesExist() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let legacyDir = temp.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let settingsURL = temp.appendingPathComponent("settings.json")

        // Neither config.toml nor config.json -> returns false, creates nothing.
        #expect(LegacySettingsImporter.importIfNeeded(from: legacyDir, to: settingsURL) == false)
        #expect(!FileManager.default.fileExists(atPath: settingsURL.path))

        // Add legacy config.toml and pre-existing settings.json -> returns false and leaves settings.json untouched.
        try Data("appearance = \"dark\"\n".utf8).write(to: legacyDir.appendingPathComponent("config.toml"))
        let existingData = Data(#"{"version":1,"enabled":{"writing":false},"features":{}}"#.utf8)
        try existingData.write(to: settingsURL)

        #expect(LegacySettingsImporter.importIfNeeded(from: legacyDir, to: settingsURL) == false)
        #expect(try Data(contentsOf: settingsURL) == existingData)
    }

    @Test func corruptLegacyFilesNeverCrash() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let legacyDir = temp.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let settingsURL = temp.appendingPathComponent("settings.json")

        // Corrupt config.json alone -> returns false without crashing.
        try Data("{ not valid json !!!".utf8).write(to: legacyDir.appendingPathComponent("config.json"))
        #expect(LegacySettingsImporter.importIfNeeded(from: legacyDir, to: settingsURL) == false)
        #expect(!FileManager.default.fileExists(atPath: settingsURL.path))

        // Corrupt config.json alongside partially broken config.toml -> still imports valid TOML keys.
        let partialTOML = """
        appearance = "dark"
        broken = [unclosed
        [clipboard]
        items = 333
        """
        try Data(partialTOML.utf8).write(to: legacyDir.appendingPathComponent("config.toml"))
        #expect(LegacySettingsImporter.importIfNeeded(from: legacyDir, to: settingsURL) == true)

        let store = SettingsStore(persistence: FileSettingsPersistence(url: settingsURL))
        #expect(store.box(for: Appearance.id, Appearance.self).value.mode == .dark)
        #expect(store.box(for: "clipboard", ClipboardSettings.self).value.maxItems == 333)
        // Untouched Windows from legacy config keeps empty layout bindings.
        #expect(store.box(for: "windows", WindowsSettings.self).value.shortcuts.isEmpty)
    }

    @Test func shortcutStringAndCarbonHotkeyConversionCoversModifierBitsAndKeycodes() {
        // KeyCombo modifier bits: command 1, option 2, control 4, shift 8.
        let combo = LegacySettingsImporter.parseShortcutString("ctrl+alt+shift+cmd+t")
        #expect(combo == KeyCombo(keyCode: 17, modifiers: KeyCombo.Modifiers(rawValue: 1 | 2 | 4 | 8)))

        // keycode-N fallback
        #expect(LegacySettingsImporter.parseShortcutString("ctrl+keycode-10") == KeyCombo(keyCode: 10, modifiers: .control))

        // Reserved editing combos rejected
        #expect(LegacySettingsImporter.parseShortcutString("cmd+c") == nil)
        #expect(LegacySettingsImporter.parseShortcutString("cmd+v") == nil)
        #expect(LegacySettingsImporter.parseShortcutString("cmd+x") == nil)
        #expect(LegacySettingsImporter.parseShortcutString("cmd+alt+shift+v") == nil)
        // Clipboard cmd+shift+v allowed
        #expect(LegacySettingsImporter.parseShortcutString("cmd+shift+v") == KeyCombo(keyCode: 9, modifiers: [.command, .shift]))

        // Carbon bits: cmd=256, shift=512, option=2048, control=4096
        let carbon = JSONValue.object(["keyCode": .number(49), "modifiers": .number(Double(256 | 512 | 2048 | 4096))])
        #expect(LegacySettingsImporter.parseCarbonHotkey(carbon) == KeyCombo(keyCode: 49, modifiers: [.command, .option, .control, .shift]))

        // Out-of-range modifiers / keyCodes return nil without trapping on integer overflow.
        let overflowMods = JSONValue.object(["keyCode": .number(49), "modifiers": .number(Double(UInt32.max) + 1)])
        #expect(LegacySettingsImporter.parseCarbonHotkey(overflowMods) == nil)
        let hugeMods = JSONValue.object(["keyCode": .number(49), "modifiers": .number(1e12)])
        #expect(LegacySettingsImporter.parseCarbonHotkey(hugeMods) == nil)
        let negativeMods = JSONValue.object(["keyCode": .number(49), "modifiers": .number(-1)])
        #expect(LegacySettingsImporter.parseCarbonHotkey(negativeMods) == nil)
        let overflowKey = JSONValue.object(["keyCode": .number(70_000), "modifiers": .number(256)])
        #expect(LegacySettingsImporter.parseCarbonHotkey(overflowKey) == nil)
    }

    @Test func customPanelWritingRuleImportsAsNonDestructiveCopy() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let legacyDir = temp.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let settingsURL = temp.appendingPathComponent("settings.json")

        let customPanelID = UUID(uuidString: "11111111-aaaa-bbbb-cccc-111111111111")!
        let jsonText = """
        {
          "version": 1,
          "rules": [
            {
              "id": "\(customPanelID.uuidString)",
              "name": "Analyze Tone",
              "instructions": "Describe the tone of the selected text.",
              "enabled": true,
              "preset": false,
              "action": { "category": "text", "textOutput": "panel", "bubble": true, "commandBar": true }
            }
          ]
        }
        """
        try Data(jsonText.utf8).write(to: legacyDir.appendingPathComponent("config.json"))
        #expect(LegacySettingsImporter.importIfNeeded(from: legacyDir, to: settingsURL) == true)

        let store = SettingsStore(persistence: FileSettingsPersistence(url: settingsURL))
        let writing = store.box(for: "writing", WritingSettings.self).value
        let rule = try #require(writing.rules.first { $0.id == customPanelID })
        #expect(rule.output == .copy)
    }

    @Test func systemMonitorKeepsTrueDefaultForLegacyJSONFalseButHonorsExplicitTOMLFalse() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }

        // Legacy config.json only with default menuBarItem: false -> keeps new default `true`.
        let legacyJSONOnly = temp.appendingPathComponent("legacy-json", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyJSONOnly, withIntermediateDirectories: true)
        let jsonSettingsURL = temp.appendingPathComponent("json-only/settings.json")
        let jsonText = """
        {
          "version": 1,
          "preferences": {
            "toolkit": {
              "systemMonitor": { "menuBarItem": false, "menuBarStyle": "bars" }
            }
          }
        }
        """
        try Data(jsonText.utf8).write(to: legacyJSONOnly.appendingPathComponent("config.json"))
        #expect(LegacySettingsImporter.importIfNeeded(from: legacyJSONOnly, to: jsonSettingsURL) == true)
        let jsonStore = SettingsStore(persistence: FileSettingsPersistence(url: jsonSettingsURL))
        let monitorFromJSON = jsonStore.box(for: "system-monitor", SystemMonitorSettings.self).value
        #expect(monitorFromJSON.menuBarItem == true)
        #expect(monitorFromJSON.menuBarStyle == .bars)

        // Explicit config.toml `menu-bar-item = false` -> honored as `false`.
        let legacyTOML = temp.appendingPathComponent("legacy-toml", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyTOML, withIntermediateDirectories: true)
        let tomlSettingsURL = temp.appendingPathComponent("toml/settings.json")
        let tomlText = """
        [system-monitor]
        menu-bar-item = false
        """
        try Data(tomlText.utf8).write(to: legacyTOML.appendingPathComponent("config.toml"))
        #expect(LegacySettingsImporter.importIfNeeded(from: legacyTOML, to: tomlSettingsURL) == true)
        let tomlStore = SettingsStore(persistence: FileSettingsPersistence(url: tomlSettingsURL))
        let monitorFromTOML = tomlStore.box(for: "system-monitor", SystemMonitorSettings.self).value
        #expect(monitorFromTOML.menuBarItem == false)
    }

    @Test func importEnforcesRestrictivePosixPermissionsOnSupportDirectoryAndSettingsFile() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let legacyDir = temp.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try Data("appearance = \"dark\"\n".utf8).write(to: legacyDir.appendingPathComponent("config.toml"))

        let supportDir = temp.appendingPathComponent("fresh-support", isDirectory: true)
        let settingsURL = supportDir.appendingPathComponent("settings.json")
        #expect(LegacySettingsImporter.importIfNeeded(from: legacyDir, to: settingsURL) == true)

        let dirPerms = try #require(
            (FileManager.default.attributesOfItem(atPath: supportDir.path)[.posixPermissions] as? NSNumber)?.intValue
        )
        let filePerms = try #require(
            (FileManager.default.attributesOfItem(atPath: settingsURL.path)[.posixPermissions] as? NSNumber)?.intValue
        )
        #expect((dirPerms & 0o777) == 0o700)
        #expect((filePerms & 0o777) == 0o600)

        // Pre-existing 0o755 support directory is tightened to 0o700 on import as well.
        let existingDir = temp.appendingPathComponent("existing-support", isDirectory: true)
        try FileManager.default.createDirectory(at: existingDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: existingDir.path)
        let existingSettingsURL = existingDir.appendingPathComponent("settings.json")
        #expect(LegacySettingsImporter.importIfNeeded(from: legacyDir, to: existingSettingsURL) == true)
        let tightenedPerms = try #require(
            (FileManager.default.attributesOfItem(atPath: existingDir.path)[.posixPermissions] as? NSNumber)?.intValue
        )
        #expect((tightenedPerms & 0o777) == 0o700)
    }
}
