import Foundation
public import FrogCore
public import FrogInput
public import FrogIntelligence

/// Everything Dictation stores in `settings.json` under `"dictation"`.
///
/// Every field has a default and decodes on its own, so missing, partial, unknown or damaged values never reset the
/// rest of the settings.
public struct DictationSettings: FeatureSettings {
    /// How a dictation session is triggered from the keyboard.
    public enum TriggerKind: String, Codable, CaseIterable, Hashable, Sendable {
        /// A global shortcut (toggle or hold-to-talk, controlled by `recordingMode`).
        case shortcut
        /// Hold a modifier key on its own (for example Fn or Right Option).
        case holdModifier
        /// Double-tap a modifier key on its own to start and stop.
        case doubleTapModifier

        public var title: String {
            switch self {
            case .shortcut: "Shortcut"
            case .holdModifier: "Hold modifier"
            case .doubleTapModifier: "Double-tap modifier"
            }
        }
    }

    /// Physical modifier keys supported by `FrogInput` gestures.
    public enum ModifierKeyChoice: String, Codable, CaseIterable, Hashable, Sendable {
        case function
        case rightOption
        case leftOption
        case rightCommand
        case leftCommand
        case rightControl
        case leftControl
        case rightShift
        case leftShift

        public var modifierKeys: ModifierKeys {
            switch self {
            case .function: .function
            case .rightOption: .rightOption
            case .leftOption: .leftOption
            case .rightCommand: .rightCommand
            case .leftCommand: .leftCommand
            case .rightControl: .rightControl
            case .leftControl: .leftControl
            case .rightShift: .rightShift
            case .leftShift: .leftShift
            }
        }

        public var title: String {
            switch self {
            case .function: "Fn (Globe)"
            case .rightOption: "Right Option (⌥)"
            case .leftOption: "Left Option (⌥)"
            case .rightCommand: "Right Command (⌘)"
            case .leftCommand: "Left Command (⌘)"
            case .rightControl: "Right Control (⌃)"
            case .leftControl: "Left Control (⌃)"
            case .rightShift: "Right Shift (⇧)"
            case .leftShift: "Left Shift (⇧)"
            }
        }

        public var shortCap: String {
            switch self {
            case .function: "fn"
            case .rightOption, .leftOption: "⌥"
            case .rightCommand, .leftCommand: "⌘"
            case .rightControl, .leftControl: "⌃"
            case .rightShift, .leftShift: "⇧"
            }
        }
    }

    /// How `shortcut` behaves when `trigger == .shortcut`.
    public enum RecordingMode: String, Codable, CaseIterable, Hashable, Sendable {
        case toggle
        case hold

        public var title: String {
            switch self {
            case .toggle: "Press to toggle"
            case .hold: "Hold to talk"
            }
        }
    }

    /// Where a finished transcript goes.
    public enum TranscriptOutput: String, Codable, CaseIterable, Hashable, Sendable {
        case paste
        case copy

        public var title: String {
            switch self {
            case .paste: "Paste"
            case .copy: "Copy"
            }
        }
    }

    /// How the dictation overlay appears while active.
    public enum OverlayStyle: String, Codable, CaseIterable, Hashable, Sendable {
        /// Small capsule with dot, live waveform, and Escape-twice hint.
        case minimal
        /// Full floating panel with live transcript, timer, microphone menu, and footer.
        case full
        /// No overlay while recording (still shown if transcription fails so retry stays reachable).
        case off

        public var title: String {
            switch self {
            case .minimal: "Minimal"
            case .full: "Full"
            case .off: "Off"
            }
        }

        public var symbol: String {
            switch self {
            case .minimal: "capsule.fill"
            case .full: "rectangle.bottomhalf.filled"
            case .off: "eye.slash"
            }
        }
    }

    /// Default shortcut: Option-Space (`⌥Space`), matching the original Frog dictation preset.
    public static let defaultShortcut = KeyCombo(keyCode: 49, modifiers: .option)

    /// Supported spoken languages, matching the old app's list.
    public static let speechLanguages = [
        "auto", "en", "de", "fr", "es", "it", "pt", "nl", "pl", "uk", "ru", "ja", "zh", "ko", "ar", "hi", "tr",
    ]

    public var trigger: TriggerKind = .shortcut
    public var shortcut: KeyCombo? = DictationSettings.defaultShortcut
    public var modifierKey: ModifierKeyChoice = .function
    public var recordingMode: RecordingMode = .toggle
    /// Optional shortcut that cancels an active dictation immediately (registered only while active).
    public var cancelShortcut: KeyCombo? = nil
    /// Persistent Core Audio UID; nil records from the macOS default input.
    public var microphoneUID: String? = nil
    /// Spoken language code (`"auto"` lets the model detect it).
    public var language: String = "auto"
    /// Mutes the Mac's sound output while recording, restoring afterwards.
    public var muteOutput: Bool = false
    /// Whether to paste into the focused app or copy to the clipboard.
    public var output: TranscriptOutput = .paste
    /// When pasting, restores the user's previous clipboard afterwards.
    public var restoreClipboard: Bool = true
    /// Minimal bean, full popup, or off.
    public var overlayStyle: OverlayStyle = .minimal
    /// Optional speech model override; nil uses the dictation model chosen in Models.
    public var model: SpeechModelRef? = nil
    /// Optional post-processing pass through `LanguageModelService`.
    public var cleanupEnabled: Bool = false
    /// Instructions sent to the language model when `cleanupEnabled` is true.
    public var cleanupInstructions: String = DictationTranscript.defaultCleanupInstructions
    /// Optional language model override for cleanup; nil uses the Writing model from Models.
    public var cleanupModel: LanguageModelRef? = nil

    public init() {}

    /// Whether the current trigger uses hold-to-talk semantics.
    public var isHoldMode: Bool {
        switch trigger {
        case .shortcut: recordingMode == .hold
        case .holdModifier: true
        case .doubleTapModifier: false
        }
    }

    /// Language passed to `SpeechService` (`nil` for `"auto"`).
    public var effectiveLanguage: String? {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "auto" ? nil : trimmed
    }

    public static func languageName(_ code: String) -> String {
        if code == "auto" { return "Detect" }
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    private enum CodingKeys: String, CodingKey {
        case trigger, shortcut, modifierKey, recordingMode, cancelShortcut
        case microphoneUID, language, muteOutput, output, restoreClipboard
        case overlayStyle, model, cleanupEnabled, cleanupInstructions, cleanupModel
    }

    public init(from decoder: any Decoder) throws {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else { return }

        if let value = try? container.decodeIfPresent(TriggerKind.self, forKey: .trigger) {
            trigger = value
        }
        // Distinguish explicit JSON null (user cleared shortcut) from missing or invalid value (keep default).
        if container.contains(.shortcut) {
            if (try? container.decodeNil(forKey: .shortcut)) == true {
                shortcut = nil
            } else if let value = try? container.decode(KeyCombo.self, forKey: .shortcut) {
                shortcut = value
            }
        }
        if let value = try? container.decodeIfPresent(ModifierKeyChoice.self, forKey: .modifierKey) {
            modifierKey = value
        }
        if let value = try? container.decodeIfPresent(RecordingMode.self, forKey: .recordingMode) {
            recordingMode = value
        }
        if let value = try? container.decodeIfPresent(KeyCombo.self, forKey: .cancelShortcut) {
            cancelShortcut = value
        }
        if let value = try? container.decodeIfPresent(String.self, forKey: .microphoneUID) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            microphoneUID = trimmed.isEmpty ? nil : trimmed
        }
        if let value = try? container.decodeIfPresent(String.self, forKey: .language) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { language = trimmed }
        }
        if let value = try? container.decodeIfPresent(Bool.self, forKey: .muteOutput) {
            muteOutput = value
        }
        if let value = try? container.decodeIfPresent(TranscriptOutput.self, forKey: .output) {
            output = value
        }
        if let value = try? container.decodeIfPresent(Bool.self, forKey: .restoreClipboard) {
            restoreClipboard = value
        }
        if let value = try? container.decodeIfPresent(OverlayStyle.self, forKey: .overlayStyle) {
            overlayStyle = value
        }
        if let value = try? container.decodeIfPresent(SpeechModelRef.self, forKey: .model) {
            model = value
        }
        if let value = try? container.decodeIfPresent(Bool.self, forKey: .cleanupEnabled) {
            cleanupEnabled = value
        }
        if let value = try? container.decodeIfPresent(String.self, forKey: .cleanupInstructions) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { cleanupInstructions = trimmed }
        }
        if let value = try? container.decodeIfPresent(LanguageModelRef.self, forKey: .cleanupModel) {
            cleanupModel = value
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(trigger, forKey: .trigger)
        // Encode explicit JSON null when cleared so decoding does not fall back to `defaultShortcut`.
        try container.encode(shortcut, forKey: .shortcut)
        try container.encode(modifierKey, forKey: .modifierKey)
        try container.encode(recordingMode, forKey: .recordingMode)
        try container.encodeIfPresent(cancelShortcut, forKey: .cancelShortcut)
        try container.encodeIfPresent(microphoneUID, forKey: .microphoneUID)
        try container.encode(language, forKey: .language)
        try container.encode(muteOutput, forKey: .muteOutput)
        try container.encode(output, forKey: .output)
        try container.encode(restoreClipboard, forKey: .restoreClipboard)
        try container.encode(overlayStyle, forKey: .overlayStyle)
        try container.encodeIfPresent(model, forKey: .model)
        try container.encode(cleanupEnabled, forKey: .cleanupEnabled)
        try container.encode(cleanupInstructions, forKey: .cleanupInstructions)
        try container.encodeIfPresent(cleanupModel, forKey: .cleanupModel)
    }
}
