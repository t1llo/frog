import AppKit
import Carbon
import FrogCore

/// Labels for key codes: the special keys by symbol, typing keys by what the current layout prints there
/// (code 9 is V on QWERTY and K on Dvorak).
enum KeyNames {
    static func name(for code: UInt16) -> String {
        if let special = special[code] { return special }
        // The input source APIs belong to the main thread.
        if Thread.isMainThread, let label = MainActor.assumeIsolated({ layoutLabel(code) }) { return label }
        return qwerty[code] ?? "Key \(code)"
    }

    @MainActor
    private static func layoutLabel(_ code: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKey: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKey, characters.count, &length,
                                    &characters)
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length).uppercased()
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    static let special: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 71: "Clear", 76: "⌤",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9",
        109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17",
        79: "F18", 80: "F19", 90: "F20", 114: "Help", 115: "↖", 116: "⇞", 117: "⌦", 119: "↘", 121: "⇟",
        123: "←", 124: "→", 125: "↓", 126: "↑",
    ]

    private static let qwerty: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q",
        13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5",
        24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I",
        35: "P", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M",
        47: ".", 50: "`",
    ]
}

/// The shortcuts macOS itself owns, as set in System Settings › Keyboard › Keyboard Shortcuts.
enum SystemShortcuts {
    /// The enabled symbolic hotkeys. Asked fresh each time: the person can change them while Frog runs.
    static func reserved() -> Set<KeyCombo> {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr, let array = unmanaged?.takeRetainedValue() as? [[String: Any]]
        else { return [] }
        var result = Set<KeyCombo>()
        for entry in array {
            guard (entry[kHISymbolicHotKeyEnabled] as? Bool) == true,
                  let code = entry[kHISymbolicHotKeyCode] as? Int, code >= 0, code < 0xFFFF,
                  let carbon = entry[kHISymbolicHotKeyModifiers] as? Int else { continue }
            result.insert(KeyCombo(keyCode: UInt16(code), modifiers: ShortcutRules.modifiers(carbon: UInt32(truncatingIfNeeded: carbon))))
        }
        return result
    }
}

/// macOS Secure Keyboard Entry: while an app holds it (normally for a focused password field) key events go to
/// that app only, so the event tap sees nothing. No public API lifts it; Frog can only say so.
public struct SecureInputState: Equatable, Sendable {
    public var holderPID: Int32?
    /// The app's name, for "Paused: 1Password wants a password".
    public var holderName: String?

    /// Whether Secure Input is on now. Cheap; safe to call on every refresh.
    public static var isEnabled: Bool { IsSecureEventInputEnabled() }

    /// Who holds it, or nil when it's off.
    @MainActor
    public static func current() -> SecureInputState? {
        guard IsSecureEventInputEnabled() else { return nil }
        guard let pid = holderPID() else { return SecureInputState() }
        let app = NSRunningApplication(processIdentifier: pid)
        let bundle = app?.bundleURL.map(owningApplication)
        let name = bundle.map { FileManager.default.displayName(atPath: $0.path) }.map {
            $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0
        } ?? app?.localizedName
        return SecureInputState(holderPID: pid, holderName: name)
    }

    /// The window server records the holding process in the console session.
    private static func holderPID() -> pid_t? {
        let key = "kCGSSessionSecureInputPID"
        if let pid = (CGSessionCopyCurrentDictionary() as? [String: Any])?[key] as? Int, pid > 0 { return pid_t(pid) }
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        let users = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [[String: Any]]
        return users?.compactMap { $0[key] as? Int }.first { $0 > 0 }.map { pid_t($0) }
    }

    /// A browser-based app takes Secure Input from a helper nested in its bundle; name the outer app.
    static func owningApplication(_ bundle: URL) -> URL {
        let path = bundle.path
        guard let end = path.range(of: ".app/")?.lowerBound else { return bundle.standardizedFileURL }
        return URL(fileURLWithPath: String(path[..<end]) + ".app").standardizedFileURL
    }
}
