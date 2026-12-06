public import Foundation

/// Why Frog did not paste. In every case the content is on the clipboard, and the message says so.
public enum PasteError: Error, Equatable, Sendable, LocalizedError {
    /// Frog lacks Accessibility, which posting keys and pressing menus need.
    case notTrusted
    /// No app to paste into, or the app in front is Frog.
    case noTarget
    /// Secure keyboard entry is on (a password prompt somewhere): macOS hides the keyboard from Frog.
    case secureInput
    /// The focused field is a password field.
    case passwordField
    /// Another app or window came forward before the paste.
    case targetChanged
    /// The target did not come forward.
    case activationFailed
    /// The person still holds the shortcut's keys; ⌘V would become another shortcut.
    case modifiersHeld
    case couldNotPost
    case writeFailed

    public var errorDescription: String? {
        switch self {
        case .notTrusted:
            "Allow Frog in System Settings › Privacy & Security › Accessibility to paste. The text is copied."
        case .noTarget: "Click into a text field in another app first. The text is copied; paste it where you want it."
        case .secureInput:
            "A password prompt has secure keyboard entry on, so Frog cannot paste. The text is copied; paste it yourself."
        case .passwordField: "Frog never pastes into a password field. The text is copied; paste it yourself."
        case .targetChanged: "The app or window changed. The text is copied; paste it where you want it."
        case .activationFailed: "The app did not come forward. The text is copied; paste it where you want it."
        case .modifiersHeld: "Release the shortcut keys so Frog can paste. The text is copied."
        case .couldNotPost: "Could not send the paste shortcut. The text is copied."
        case .writeFailed: "Could not put the text on the clipboard."
        }
    }
}
