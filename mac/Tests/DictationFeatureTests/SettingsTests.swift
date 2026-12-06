import Foundation
import FrogCore
import FrogInput
import FrogIntelligence
import Testing
@testable import DictationFeature

@Suite
struct SettingsTests {
    @Test func defaultsMatchExpectedValues() {
        let settings = DictationSettings()
        #expect(settings.trigger == .shortcut)
        #expect(settings.shortcut == DictationSettings.defaultShortcut)
        #expect(settings.shortcut == KeyCombo(keyCode: 49, modifiers: .option))
        #expect(settings.modifierKey == .function)
        #expect(settings.recordingMode == .toggle)
        #expect(settings.cancelShortcut == nil)
        #expect(settings.microphoneUID == nil)
        #expect(settings.language == "auto")
        #expect(settings.effectiveLanguage == nil)
        #expect(settings.muteOutput == false)
        #expect(settings.output == .paste)
        #expect(settings.restoreClipboard == true)
        #expect(settings.overlayStyle == .minimal)
        #expect(settings.model == nil)
        #expect(settings.cleanupEnabled == false)
        #expect(settings.cleanupInstructions == DictationTranscript.defaultCleanupInstructions)
        #expect(settings.cleanupModel == nil)
        #expect(settings.isHoldMode == false)
    }

    @Test func roundTripPreservesAllFields() throws {
        let providerID = UUID()
        var settings = DictationSettings()
        settings.trigger = .holdModifier
        settings.shortcut = KeyCombo(keyCode: 2, modifiers: [.command, .shift])
        settings.modifierKey = .rightOption
        settings.recordingMode = .hold
        settings.cancelShortcut = KeyCombo(keyCode: 7, modifiers: [.control, .option])
        settings.microphoneUID = "BuiltInMic-1"
        settings.language = "de"
        settings.muteOutput = true
        settings.output = .copy
        settings.restoreClipboard = false
        settings.overlayStyle = .full
        settings.model = .provider(id: providerID, model: "whisper-1")
        settings.cleanupEnabled = true
        settings.cleanupInstructions = "Make concise bullet points."
        settings.cleanupModel = .local(id: "qwen3.5-2b")

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(DictationSettings.self, from: data)
        #expect(decoded == settings)
        #expect(decoded.effectiveLanguage == "de")
        #expect(decoded.isHoldMode == true)
    }

    @Test func emptyObjectDecodesToDefaults() throws {
        let decoded = try JSONDecoder().decode(DictationSettings.self, from: Data("{}".utf8))
        #expect(decoded == DictationSettings())
    }

    @Test func partialJSONOverridesOnlySpecifiedFields() throws {
        let json = """
        {
          "language": "fr",
          "muteOutput": true,
          "overlayStyle": "full",
          "restoreClipboard": false
        }
        """
        let decoded = try JSONDecoder().decode(DictationSettings.self, from: Data(json.utf8))
        #expect(decoded.language == "fr")
        #expect(decoded.muteOutput == true)
        #expect(decoded.overlayStyle == .full)
        #expect(decoded.restoreClipboard == false)
        #expect(decoded.shortcut == DictationSettings.defaultShortcut)
        #expect(decoded.trigger == .shortcut)
        #expect(decoded.output == .paste)
    }

    @Test func explicitNullShortcutClearsDefaultWhileMissingKeepsDefault() throws {
        let cleared = try JSONDecoder().decode(DictationSettings.self, from: Data(#"{"shortcut": null}"#.utf8))
        #expect(cleared.shortcut == nil)

        let missing = try JSONDecoder().decode(DictationSettings.self, from: Data(#"{"language": "en"}"#.utf8))
        #expect(missing.shortcut == DictationSettings.defaultShortcut)
    }

    @Test func roundTripPreservesExplicitNilShortcut() throws {
        var settings = DictationSettings()
        settings.shortcut = nil
        let data = try JSONEncoder().encode(settings)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"shortcut\":null"))
        let decoded = try JSONDecoder().decode(DictationSettings.self, from: data)
        #expect(decoded.shortcut == nil)
    }

    @Test func garbageFieldTypesAndUnknownKeysKeepValidFields() throws {
        let json = """
        {
          "trigger": "nonexistent-mode",
          "shortcut": 12345,
          "modifierKey": ["wrong"],
          "recordingMode": 99,
          "cancelShortcut": "not-a-combo",
          "microphoneUID": "   ",
          "language": "es",
          "muteOutput": "yes",
          "output": "telepathy",
          "restoreClipboard": false,
          "overlayStyle": 42,
          "model": {"broken": true},
          "cleanupEnabled": true,
          "cleanupInstructions": "   ",
          "unknownFutureField": {"nested": [1, 2, 3]}
        }
        """
        let decoded = try JSONDecoder().decode(DictationSettings.self, from: Data(json.utf8))
        // Valid fields survive:
        #expect(decoded.language == "es")
        #expect(decoded.restoreClipboard == false)
        #expect(decoded.cleanupEnabled == true)
        // Invalid or blank fields fall back to defaults:
        #expect(decoded.trigger == .shortcut)
        #expect(decoded.shortcut == DictationSettings.defaultShortcut)
        #expect(decoded.modifierKey == .function)
        #expect(decoded.recordingMode == .toggle)
        #expect(decoded.cancelShortcut == nil)
        #expect(decoded.microphoneUID == nil)
        #expect(decoded.muteOutput == false)
        #expect(decoded.output == .paste)
        #expect(decoded.overlayStyle == .minimal)
        #expect(decoded.model == nil)
        #expect(decoded.cleanupInstructions == DictationTranscript.defaultCleanupInstructions)
    }

    @Test func nonObjectJSONDecodesToDefaultsLeniently() throws {
        let arrayDecoded = try JSONDecoder().decode(DictationSettings.self, from: Data("[1,2,3]".utf8))
        #expect(arrayDecoded == DictationSettings())
        let stringDecoded = try JSONDecoder().decode(DictationSettings.self, from: Data(#""garbage""#.utf8))
        #expect(stringDecoded == DictationSettings())
    }

    @Test func modifierChoicesMapToDistinctModifierKeys() {
        let mapped = DictationSettings.ModifierKeyChoice.allCases.map(\.modifierKeys)
        #expect(Set(mapped).count == DictationSettings.ModifierKeyChoice.allCases.count)
        #expect(DictationSettings.ModifierKeyChoice.function.modifierKeys == .function)
        #expect(DictationSettings.ModifierKeyChoice.rightOption.modifierKeys == .rightOption)
        #expect(DictationSettings.ModifierKeyChoice.rightCommand.modifierKeys == .rightCommand)
    }
}
