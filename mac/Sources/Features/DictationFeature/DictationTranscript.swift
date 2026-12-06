import Foundation

/// Transcript normalization, CJK-aware joining, cleanup defaults and duration formatting for dictation runs.
public enum DictationTranscript {
    /// Default instructions when optional LLM cleanup is enabled (ported from `native/` dictation preset).
    public static let defaultCleanupInstructions =
        "Clean up this transcript. Fix punctuation, spelling and obvious speech recognition mistakes. Preserve meaning and language. Return only the corrected text, without commentary."

    /// Normalizes a completed transcript: standardizes line endings, collapses repeated inline spaces/tabs,
    /// strips trailing spaces per line, and trims surrounding whitespace.
    public static func clean(_ raw: String) -> String {
        let unified = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = unified.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var result = ""
            var lastWasSpace = false
            for scalar in line.unicodeScalars {
                if scalar == " " || scalar == "\t" {
                    if !lastWasSpace {
                        result.append(" ")
                        lastWasSpace = true
                    }
                } else {
                    result.unicodeScalars.append(scalar)
                    lastWasSpace = false
                }
            }
            return result.trimmingCharacters(in: .whitespaces)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Joins recognised pieces with a space, except where both sides are in a script written without spaces
    /// (Chinese, Japanese, Thai, Lao, Myanmar, Khmer). Ported faithfully from `native/`.
    public static func join(_ pieces: [String]) -> String {
        var text = ""
        for piece in pieces.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !piece.isEmpty {
            if let last = text.unicodeScalars.last, let first = piece.unicodeScalars.first,
               !(writtenWithoutSpaces(last) && writtenWithoutSpaces(first)) {
                text += " "
            }
            text += piece
        }
        return text
    }

    /// Formats a recorded duration as `m:ss` (for example `0:05`, `1:23`) for `RunRecord.input` and UI.
    public static func durationSummary(_ seconds: Double) -> String {
        let clamped = max(0, Int(seconds.rounded()))
        let minutes = clamped / 60
        let remaining = clamped % 60
        return String(format: "%d:%02d", minutes, remaining)
    }

    /// Presentation bound for live transcript views: keeps glyph layout bounded for very long recordings.
    public static func displayTail(_ text: String, maxCharacters: Int = 2048) -> String {
        guard text.count > maxCharacters else { return text }
        return String(text.suffix(maxCharacters))
    }

    private static func writtenWithoutSpaces(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF: true // Thai, Lao, Myanmar, Khmer
        case 0x3000...0x312F, 0x31F0...0x31FF: true // CJK punctuation, kana, Bopomofo
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: true // Han
        case 0xFF00...0xFF9F: true // Full-width punctuation and half-width kana
        default: false
        }
    }
}

/// Optional JSON details stored alongside a dictation `RunRecord`.
struct DictationRunDetails: Codable, Equatable, Sendable {
    var durationSeconds: Double
    var rawTranscript: String?
    var output: DictationSettings.TranscriptOutput
    var cleanedUp: Bool
}

/// Pure trigger state-machine decision for shortcut press/release events (ported from `native/FrogCore/RecordingShortcut.swift`).
public enum DictationTriggerDecision: Equatable, Sendable {
    case start
    case stop
    case discard
    case busy
}

public enum DictationTriggerLogic {
    /// Decides how a press or release of a dictation shortcut acts on the current phase.
    public static func shortcutAction(
        mode: DictationSettings.RecordingMode,
        pressed: Bool,
        phase: DictationPhase,
        holdDuration: Duration? = nil,
        minimumHold: Duration = .milliseconds(200)
    ) -> DictationTriggerDecision? {
        if pressed, phase.isFinishing { return .busy }

        switch mode {
        case .hold:
            if pressed {
                return phase.canStartNew ? .start : nil
            }
            if phase == .preparing { return .discard }
            guard phase == .recording else { return nil }
            if let holdDuration, holdDuration < minimumHold { return .discard }
            return .stop

        case .toggle:
            guard pressed else { return nil }
            if phase == .preparing { return .discard }
            if phase == .recording { return .stop }
            return phase.canStartNew ? .start : nil
        }
    }

    /// Decides how a modifier-hold gesture event acts on the current phase.
    public static func holdGestureAction(
        phase: DictationPhase,
        event: HoldGestureInput,
        minimumHold: Duration = .milliseconds(200)
    ) -> DictationTriggerDecision? {
        switch event {
        case .began:
            if phase.isFinishing { return .busy }
            return phase.canStartNew ? .start : nil
        case .ended(let duration):
            if phase == .preparing { return .discard }
            guard phase == .recording else { return nil }
            return duration < minimumHold ? .discard : .stop
        case .cancelled:
            if phase == .preparing || phase == .recording { return .discard }
            return nil
        }
    }

    public enum HoldGestureInput: Equatable, Sendable {
        case began
        case ended(Duration)
        case cancelled
    }
}

/// Lifecycle phases of a dictation session.
public enum DictationPhase: Equatable, Sendable {
    case idle
    case preparing
    case recording
    case transcribing
    case cleaningUp
    /// Transcription failed in a way that keeps the recorded audio for retry.
    case failed(message: String, canRetry: Bool)
    /// Brief transient confirmation or non-retryable notice shown in the bean.
    case notice(message: String, isError: Bool)

    public var isActive: Bool {
        switch self {
        case .idle, .notice: false
        case .preparing, .recording, .transcribing, .cleaningUp, .failed: true
        }
    }

    public var isFinishing: Bool {
        self == .transcribing || self == .cleaningUp
    }

    public var canStartNew: Bool {
        switch self {
        case .idle, .notice: true
        case .preparing, .recording, .transcribing, .cleaningUp, .failed: false
        }
    }

    public var acceptsEscapeCancel: Bool {
        switch self {
        case .preparing, .recording, .transcribing, .cleaningUp: true
        case .idle, .failed, .notice: false
        }
    }

    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}
