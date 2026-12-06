public import Foundation
import Carbon
import CoreGraphics

/// One synthesised key event, as Frog would post it. Plain values, so tests can compare what would be posted.
public struct KeyStroke: Sendable, Equatable {
    public var keyCode: UInt16
    public var keyDown: Bool
    /// Only ⌘ for Copy and Paste. Set explicitly, so keys the person still holds never turn ⌘V into ⌥⌘V.
    public var command: Bool

    public init(keyCode: UInt16, keyDown: Bool, command: Bool = true) {
        self.keyCode = keyCode; self.keyDown = keyDown; self.command = command
    }

    /// `CGEventField.eventSourceUserData` on every event Frog posts, so Frog's own event tap can let them pass.
    public static let frogMarker: Int64 = 0x4652_4F47 // "FROG"
}

/// Posts key events. The live one uses `CGEvent`; tests capture what would have been posted.
public protocol KeyEventPoster: Sendable {
    func post(_ stroke: KeyStroke, route: KeyRoute, pid: pid_t) throws
}

public struct CGEventPoster: KeyEventPoster {
    public init() {}

    public func post(_ stroke: KeyStroke, route: KeyRoute, pid: pid_t) throws {
        // A private source carries no modifier state of its own, so the flags below are all the target sees. The
        // session route merges with the real keyboard, which is why the paster first waits for modifiers to be up.
        let state: CGEventSourceStateID = route == .process ? .privateState : .combinedSessionState
        guard let source = CGEventSource(stateID: state),
              let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(stroke.keyCode), keyDown: stroke.keyDown)
        else { throw PasteError.couldNotPost }
        event.flags = stroke.command ? .maskCommand : []
        event.setIntegerValueField(.eventSourceUserData, value: KeyStroke.frogMarker)
        switch route {
        case .process: event.postToPid(pid)
        case .session: event.post(tap: .cghidEventTap)
        }
    }
}

/// The key that types a letter on the current keyboard layout. Not every layout has V where QWERTY has it.
public enum CommandKey {
    /// Virtual key codes of the QWERTY positions Frog uses.
    public static let qwertyV: UInt16 = 9
    public static let qwertyC: UInt16 = 8

    /// `character` gives what a key types with or without ⌘ held, or nil for nothing. Apps match shortcuts against the
    /// ⌘ layer, which "Dvorak – QWERTY ⌘" and the layouts of other scripts fill with QWERTY letters, so that layer
    /// decides and plain typing comes second. `fallback` (the usual position) is tried first.
    public static func code(for letter: Character, fallback: UInt16,
                            character: (_ key: UInt16, _ command: Bool) -> String?) -> UInt16 {
        let keys = [fallback] + (0...50 as ClosedRange<UInt16>).filter { $0 != fallback }
        let letter = String(letter).lowercased()
        for command in [true, false] {
            if let key = keys.first(where: { character($0, command)?.lowercased() == letter }) { return key }
        }
        return fallback
    }

    /// The live layout's key. Text Input Sources must be asked on the main thread.
    @MainActor
    public static func liveCode(for letter: Character, fallback: UInt16) -> UInt16 {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return fallback }
        // `source` owns the layout data and outlives every translation below.
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return fallback }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        let keyboard = UInt32(LMGetKbdType())
        return withExtendedLifetime(source) {
            code(for: letter, fallback: fallback) { key, command in
                var deadKey: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 8)
                let status = UCKeyTranslate(layout, key, UInt16(kUCKeyActionDown), command ? UInt32(cmdKey >> 8) : 0,
                                            keyboard, OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                            &deadKey, characters.count, &length, &characters)
                return status == noErr && length > 0 ? String(utf16CodeUnits: characters, count: length) : nil
            }
        }
    }
}
