public import FrogCore

// The value types of the gesture pipeline: what a feature subscribes to, what it receives, and the plain key events
// the recognizer is fed. None of them touch CoreGraphics, so the recognizer is tested with literals.

/// Physical modifier keys, by side. A set means "any of these": `.command` is either Command key.
public struct ModifierKeys: OptionSet, Hashable, Sendable, Codable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    /// Fn, or the Globe key on newer keyboards.
    public static let function = ModifierKeys(rawValue: 1 << 0)
    public static let leftCommand = ModifierKeys(rawValue: 1 << 1)
    public static let rightCommand = ModifierKeys(rawValue: 1 << 2)
    public static let leftOption = ModifierKeys(rawValue: 1 << 3)
    public static let rightOption = ModifierKeys(rawValue: 1 << 4)
    public static let leftControl = ModifierKeys(rawValue: 1 << 5)
    public static let rightControl = ModifierKeys(rawValue: 1 << 6)
    public static let leftShift = ModifierKeys(rawValue: 1 << 7)
    public static let rightShift = ModifierKeys(rawValue: 1 << 8)

    public static let command: ModifierKeys = [.leftCommand, .rightCommand]
    public static let option: ModifierKeys = [.leftOption, .rightOption]
    public static let control: ModifierKeys = [.leftControl, .rightControl]
    public static let shift: ModifierKeys = [.leftShift, .rightShift]

    /// Every single key, in a fixed order.
    static let all: [ModifierKeys] = [.function, .leftCommand, .rightCommand, .leftOption, .rightOption,
                                      .leftControl, .rightControl, .leftShift, .rightShift]

    /// The modifier key a `flagsChanged` event's key code names, or nil (Caps Lock and anything else).
    static func key(forKeyCode code: UInt16) -> ModifierKeys? {
        switch code {
        case 55: .leftCommand
        case 54: .rightCommand
        case 58: .leftOption
        case 61: .rightOption
        case 59: .leftControl
        case 62: .rightControl
        case 56: .leftShift
        case 60: .rightShift
        case 63, 179: .function   // kVK_Function; 179 is the Globe key on some keyboards
        default: nil
        }
    }

    /// Index of a single key in `all`, for fixed-size per-key state.
    var index: Int { rawValue.trailingZeroBitCount }
}

/// The modifier bits of a key event, the same bits as `CGEventFlags` so the tap converts with no work.
/// The device bits tell left from right; synthetic events sometimes carry only the generic ones.
public struct EventFlags: OptionSet, Hashable, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }

    public static let deviceLeftControl = EventFlags(rawValue: 0x0000_0001)
    public static let deviceLeftShift = EventFlags(rawValue: 0x0000_0002)
    public static let deviceRightShift = EventFlags(rawValue: 0x0000_0004)
    public static let deviceLeftCommand = EventFlags(rawValue: 0x0000_0008)
    public static let deviceRightCommand = EventFlags(rawValue: 0x0000_0010)
    public static let deviceLeftOption = EventFlags(rawValue: 0x0000_0020)
    public static let deviceRightOption = EventFlags(rawValue: 0x0000_0040)
    public static let deviceRightControl = EventFlags(rawValue: 0x0000_2000)
    public static let capsLock = EventFlags(rawValue: 0x0001_0000)
    public static let shift = EventFlags(rawValue: 0x0002_0000)
    public static let control = EventFlags(rawValue: 0x0004_0000)
    public static let option = EventFlags(rawValue: 0x0008_0000)
    public static let command = EventFlags(rawValue: 0x0010_0000)
    public static let function = EventFlags(rawValue: 0x0080_0000)

    /// The flags a real keyboard sends while exactly `keys` are held.
    public init(holding keys: ModifierKeys) {
        var flags: EventFlags = []
        if keys.contains(.leftCommand) { flags.formUnion([.command, .deviceLeftCommand]) }
        if keys.contains(.rightCommand) { flags.formUnion([.command, .deviceRightCommand]) }
        if keys.contains(.leftOption) { flags.formUnion([.option, .deviceLeftOption]) }
        if keys.contains(.rightOption) { flags.formUnion([.option, .deviceRightOption]) }
        if keys.contains(.leftControl) { flags.formUnion([.control, .deviceLeftControl]) }
        if keys.contains(.rightControl) { flags.formUnion([.control, .deviceRightControl]) }
        if keys.contains(.leftShift) { flags.formUnion([.shift, .deviceLeftShift]) }
        if keys.contains(.rightShift) { flags.formUnion([.shift, .deviceRightShift]) }
        if keys.contains(.function) { flags.insert(.function) }
        self = flags
    }

    /// Whether one modifier key is down. Uses the side bits when the event has any for that family,
    /// the generic bit otherwise.
    func isDown(_ key: ModifierKeys) -> Bool {
        func sided(_ mine: EventFlags, _ other: EventFlags, _ generic: EventFlags) -> Bool {
            if !intersection([mine, other]).isEmpty { return contains(mine) }
            return contains(generic)
        }
        switch key {
        case .function: return contains(.function)
        case .leftCommand: return sided(.deviceLeftCommand, .deviceRightCommand, .command)
        case .rightCommand: return sided(.deviceRightCommand, .deviceLeftCommand, .command)
        case .leftOption: return sided(.deviceLeftOption, .deviceRightOption, .option)
        case .rightOption: return sided(.deviceRightOption, .deviceLeftOption, .option)
        case .leftControl: return sided(.deviceLeftControl, .deviceRightControl, .control)
        case .rightControl: return sided(.deviceRightControl, .deviceLeftControl, .control)
        case .leftShift: return sided(.deviceLeftShift, .deviceRightShift, .shift)
        case .rightShift: return sided(.deviceRightShift, .deviceLeftShift, .shift)
        default: return false
        }
    }

    /// The side-independent modifiers, as `KeyCombo` names them (Fn excluded).
    var comboModifiers: KeyCombo.Modifiers {
        var result: KeyCombo.Modifiers = []
        if contains(.command) { result.insert(.command) }
        if contains(.option) { result.insert(.option) }
        if contains(.control) { result.insert(.control) }
        if contains(.shift) { result.insert(.shift) }
        return result
    }
}

/// One keyboard event as the recognizer sees it.
public struct KeyEvent: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case keyDown, keyUp, flagsChanged }
    public var kind: Kind
    /// The virtual key code (`kVK_*`).
    public var keyCode: UInt16
    /// The modifier state after this event.
    public var flags: EventFlags
    /// An auto-repeat of a held key.
    public var isRepeat: Bool
    /// Monotonic nanoseconds.
    public var time: UInt64

    public init(_ kind: Kind, keyCode: UInt16, flags: EventFlags = [], isRepeat: Bool = false, time: UInt64) {
        self.kind = kind
        self.keyCode = keyCode
        self.flags = flags
        self.isRepeat = isRepeat
        self.time = time
    }
}

/// What a feature can subscribe to. Each needs the event tap; plain shortcuts go through `InputService.register`.
public enum Gesture: Sendable, Hashable {
    /// Hold one of `keys` on its own (no other modifier down when it goes down). Sends `.holdBegan` on press,
    /// `.holdEnded(duration)` on release, and `.holdCancelled` when another key joins it (Option-E typing é,
    /// Command-C) or the tap lost track. Modifier events are never swallowed.
    case hold(ModifierKeys)
    /// Tap one of `keys` twice on its own: each tap no longer than `interval`, the second press within `interval`
    /// of the first release. Sends `.doubleTapped` on the second release.
    case doubleTap(ModifierKeys, interval: Duration = .milliseconds(350))
    /// A ⌘-Tab-style session: hold `modifiers`, press `keyCode` to begin, press it again (or let it repeat) to
    /// step, Shift to step backwards, arrows to move, Return or releasing the modifiers to commit, Escape to
    /// cancel. Every key pressed during the session is swallowed and reported.
    case switcher(keyCode: UInt16, modifiers: KeyCombo.Modifiers)
    /// The next Escape press, once. Swallowed so the focused app doesn't also see it. When several are armed,
    /// the newest gets it (the innermost modal thing closes first). The subscription ends after it fires.
    case nextEscape
}

public enum ArrowDirection: Sendable, Equatable { case left, right, up, down }

public enum SwitcherEvent: Sendable, Equatable {
    case began(backwards: Bool)
    case step(backwards: Bool)
    case move(ArrowDirection)
    /// Another key pressed during the session (Q to quit the app, W to close the window...).
    case key(UInt16)
    case commit
    case cancel
}

public enum GestureEvent: Sendable, Equatable {
    case holdBegan
    case holdEnded(Duration)
    case holdCancelled
    case doubleTapped
    case switcher(SwitcherEvent)
    case escape
}

enum KeyCode {
    static let escape: UInt16 = 53
    static let returnKey: UInt16 = 36
    static let enter: UInt16 = 76
    static let tab: UInt16 = 48
    static let left: UInt16 = 123
    static let right: UInt16 = 124
    static let down: UInt16 = 125
    static let up: UInt16 = 126
}

extension Duration {
    /// Whole nanoseconds, saturating; used to precompile intervals so the tap callback compares integers.
    var nanoseconds: UInt64 {
        let (seconds, attoseconds) = components
        guard seconds >= 0 else { return 0 }
        let (whole, overflow) = UInt64(seconds).multipliedReportingOverflow(by: 1_000_000_000)
        return overflow ? .max : whole &+ UInt64(attoseconds / 1_000_000_000)
    }
}
