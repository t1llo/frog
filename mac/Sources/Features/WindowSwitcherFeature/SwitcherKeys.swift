import Carbon.HIToolbox
import Foundation

/// What a key pressed during a held session does, beside the ones the input service names (step, arrows, Return,
/// Escape): Backspace takes a letter back, a key that types text searches, anything else is ignored.
enum SwitcherKey: Equatable {
    case deleteBackward
    case text(String)
    case ignore

    static let backspace: UInt16 = 51

    /// Pure: `text` is what the key types on the current layout, without modifiers.
    static func classify(keyCode: UInt16, text: String?) -> SwitcherKey {
        if keyCode == backspace { return .deleteBackward }
        guard let text, !text.isEmpty,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return .ignore }
        return .text(text)
    }
}

/// What a key types on the current keyboard layout, with no modifiers held: the input service reports keys of a
/// held session as virtual key codes, and the search needs letters. A few microseconds, on the main actor (the
/// Text Input Sources calls want it).
@MainActor
enum KeyboardLayoutText {
    static func text(forKeyCode code: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
                ?? TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let status = layout.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(base, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: characters, count: min(length, characters.count))
    }
}
