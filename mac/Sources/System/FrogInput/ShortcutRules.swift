public import FrogCore

/// Why a shortcut can't be used. `description` is a sentence to show under the recorder.
public enum ShortcutError: Error, Equatable, Sendable, CustomStringConvertible {
    /// A letter or other typing key with no Command, Option or Control.
    case needsModifier
    /// Carbon hotkeys can't include Fn; Fn works only as a gesture (`Gesture.hold(.function)`).
    case functionModifier
    /// A key that can't be a global shortcut (a modifier key itself, Caps Lock...).
    case unsupportedKey
    /// ⌘C, ⌘V, ⌘X, ⌘Z, ⌘A belong to the focused app.
    case reservedForEditing
    /// macOS uses it (Spotlight, input sources, screenshots, Mission Control...), as set in System Settings.
    case reservedBySystem
    /// Another Frog action has it.
    case takenByFrog(ActionID)
    /// Another app registered it first.
    case takenByAnotherApp
    /// Carbon refused for another reason.
    case registrationFailed(Int32)

    public var description: String {
        switch self {
        case .needsModifier: "Use Command, Option or Control with this key."
        case .functionModifier: "Fn can't be part of a shortcut. Use a hold or double tap of Fn instead."
        case .unsupportedKey: "This key can't be a global shortcut."
        case .reservedForEditing: "Copy, Cut, Paste, Undo and Select All belong to the app you're in. Choose another shortcut."
        case .reservedBySystem: "macOS already uses this shortcut. Choose another, or turn it off in System Settings › Keyboard › Keyboard Shortcuts."
        case .takenByFrog(let action): "Frog already uses this shortcut for \(action)."
        case .takenByAnotherApp: "Another app already uses this shortcut."
        case .registrationFailed(let status): "macOS could not register this shortcut (\(status)). Choose another."
        }
    }
}

/// The rules a shortcut must pass before it is registered. Pure, so it's tested without Carbon.
public enum ShortcutRules {
    /// F1–F20 and the navigation keys, which work alone as global shortcuts.
    static let functionKeys: Set<UInt16> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113,
                                            106, 64, 79, 80, 90]
    /// Codes that are modifier keys or Caps Lock, never the key of a shortcut.
    static let modifierCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 179]

    /// Checks a combo against the rules and the system's reserved shortcuts (`SystemShortcuts.reserved()`).
    public static func validate(_ combo: KeyCombo, reserved: Set<KeyCombo>) -> ShortcutError? {
        if combo.modifiers.contains(.function) { return .functionModifier }
        if modifierCodes.contains(combo.keyCode) || combo.keyCode > 127 { return .unsupportedKey }
        let strong: KeyCombo.Modifiers = [.command, .option, .control]
        if combo.modifiers.isDisjoint(with: strong) && !functionKeys.contains(combo.keyCode) { return .needsModifier }
        // A, X, C, V, Z by key position with Command alone.
        if combo.modifiers == .command && [0, 6, 7, 8, 9].contains(combo.keyCode) { return .reservedForEditing }
        if reserved.contains(combo) { return .reservedBySystem }
        return nil
    }

    // Carbon modifier bits (cmdKey, shiftKey, optionKey, controlKey).
    static let carbonCommand: UInt32 = 1 << 8
    static let carbonShift: UInt32 = 1 << 9
    static let carbonOption: UInt32 = 1 << 11
    static let carbonControl: UInt32 = 1 << 12

    public static func carbonModifiers(_ modifiers: KeyCombo.Modifiers) -> UInt32 {
        var result: UInt32 = 0
        if modifiers.contains(.command) { result |= carbonCommand }
        if modifiers.contains(.shift) { result |= carbonShift }
        if modifiers.contains(.option) { result |= carbonOption }
        if modifiers.contains(.control) { result |= carbonControl }
        return result
    }

    public static func modifiers(carbon: UInt32) -> KeyCombo.Modifiers {
        var result: KeyCombo.Modifiers = []
        if carbon & carbonCommand != 0 { result.insert(.command) }
        if carbon & carbonShift != 0 { result.insert(.shift) }
        if carbon & carbonOption != 0 { result.insert(.option) }
        if carbon & carbonControl != 0 { result.insert(.control) }
        return result
    }
}

extension KeyCombo {
    /// The way macOS menus write it: ⌃⌥⇧⌘ then the key.
    public var displayString: String {
        var result = ""
        if modifiers.contains(.function) { result += "fn " }
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        return result + KeyNames.name(for: keyCode)
    }
}
