public import FrogCore
public import Observation
import Foundation
import Synchronization

/// The keyboard, as every feature sees it. One implementation owns all global input: Carbon hotkeys for plain
/// shortcuts and the single event tap for gestures. Features never install their own monitors or taps.
///
/// Everything returns an `InputSubscription`: keep it while you want the input, cancel it (or let it go) to stop.
@MainActor
public protocol InputService: AnyObject {
    /// Registers a global shortcut for `action` through Carbon (`RegisterEventHotKey`): no permission needed,
    /// never disabled by the system. `onPress` runs when the combo goes down, `onRelease` when it comes up
    /// (for hold-to-talk on a regular shortcut). Throws when the combo breaks a rule, macOS reserves it, another
    /// Frog action has it, or another app registered it first.
    func register(_ combo: KeyCombo, for action: ActionID, onPress: @escaping @MainActor () -> Void,
                  onRelease: (@MainActor () -> Void)?) throws(ShortcutError) -> InputSubscription

    /// Why `combo` can't be `action`'s shortcut, or nil. For the settings UI, before registering.
    func validate(_ combo: KeyCombo, for action: ActionID?) -> ShortcutError?

    /// The Frog action that has `combo` registered now.
    func owner(of combo: KeyCombo) -> ActionID?

    /// Every shortcut registered now, with its action, for the shortcut reference.
    func registeredShortcuts() -> [(combo: KeyCombo, action: ActionID)]

    /// Takes every Frog shortcut and switcher gesture away until the token goes, so a recorder receives the keys
    /// without triggering shortcuts or the window switcher. Nests.
    func suspendShortcuts() -> InputSubscription

    /// Subscribes to a gesture that needs the event tap (holds, double taps, switcher sessions, Escape).
    /// `action`, when given for a `.switcher` gesture, names its owner in `owner(of:)`, `validate(_:for:)` and
    /// `registeredShortcuts()`. `handler` runs on the main actor, after the tap callback has returned. The tap
    /// exists only while at least one gesture subscription does.
    func subscribe(_ gesture: Gesture, for action: ActionID?, handler: @escaping @MainActor (GestureEvent) -> Void) -> InputSubscription

    /// Permission, tap and Secure Input state, observable.
    var status: InputStatus { get }

    /// Ends any active held switcher session silently (for example when the user clicks a row or dismisses via panel).
    func endSwitcherSession()

    /// Shows the system prompt for Accessibility, which the event tap needs.
    func requestPermission()
}

extension InputService {
    public func register(_ combo: KeyCombo, for action: ActionID,
                         onPress: @escaping @MainActor () -> Void) throws(ShortcutError) -> InputSubscription {
        try register(combo, for: action, onPress: onPress, onRelease: nil)
    }

    public func subscribe(_ gesture: Gesture, handler: @escaping @MainActor (GestureEvent) -> Void) -> InputSubscription {
        subscribe(gesture, for: nil, handler: handler)
    }

    public func endSwitcherSession() {}
}

/// A live registration or subscription. It ends on `cancel()` or when the last reference goes.
public final class InputSubscription: Sendable, Hashable {
    private let cancellation: Mutex<(@Sendable () -> Void)?>

    public init(onCancel: @escaping @Sendable () -> Void) {
        cancellation = Mutex(onCancel)
    }

    /// Ends it. Safe to call more than once and from any thread.
    public func cancel() {
        let action = cancellation.withLock { value -> (@Sendable () -> Void)? in
            defer { value = nil }
            return value
        }
        action?()
    }

    public var isCancelled: Bool { cancellation.withLock { $0 == nil } }

    deinit { cancel() }

    public static func == (lhs: InputSubscription, rhs: InputSubscription) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    /// Keeps the subscription alive in `set` until the set is emptied.
    public func store(in set: inout Set<InputSubscription>) { set.insert(self) }
}

/// Whether gestures can work right now, for a feature to show ("Frog needs Accessibility to hear Fn").
@MainActor
@Observable
public final class InputStatus {
    public enum Permission: Sendable, Equatable {
        /// Not asked yet: no gesture has been subscribed.
        case unknown
        case granted
        /// Accessibility is off for Frog; gestures don't work (Escape falls back to a registered key).
        case missing
    }

    public enum Tap: Sendable, Equatable {
        /// No gesture subscriptions, so no tap.
        case off
        case running
        /// Wanted but macOS refused it (see `permission`).
        case unavailable
    }

    public internal(set) var permission: Permission = .unknown
    public internal(set) var tap: Tap = .off
    /// Who holds Secure Keyboard Entry, or nil. While it is on, gestures receive nothing.
    public internal(set) var secureInput: SecureInputState?
    /// How often macOS disabled the tap since launch (timeouts or user input). Logged each time.
    public internal(set) var tapDisabledCount = 0

    public init() {}

    /// Gestures are being received.
    public var gesturesWork: Bool { tap == .running && secureInput == nil }
}

/// Runs `body` on the main actor: right away when already there, so a cancel followed by a new registration of
/// the same combo works in order.
func onMain(_ body: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated(body)
    } else {
        Task { @MainActor in body() }
    }
}
