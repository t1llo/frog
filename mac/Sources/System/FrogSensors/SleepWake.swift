import AppKit
import Synchronization

/// Whether the Mac or its displays are asleep, as a stream: true when the Mac is about to sleep or every display went
/// dark, false once both are awake again. Nobody sees a menu bar meter then, so nothing is sampled.
enum SleepWake {
    /// Which flag a notification sets, and to what.
    enum Change: Sendable { case system(Bool), screens(Bool) }

    /// The combined state after `change`.
    static func asleep(after change: Change, system: inout Bool, screens: inout Bool) -> Bool {
        switch change {
        case .system(let value): system = value
        case .screens(let value): screens = value
        }
        return system || screens
    }

    @Sendable static func events() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let center = NSWorkspace.shared.notificationCenter
            let state = Mutex<(system: Bool, screens: Bool)>((false, false))
            let changes: [(Notification.Name, Change)] = [
                (NSWorkspace.willSleepNotification, .system(true)),
                (NSWorkspace.didWakeNotification, .system(false)),
                (NSWorkspace.screensDidSleepNotification, .screens(true)),
                (NSWorkspace.screensDidWakeNotification, .screens(false)),
            ]
            let observers = changes.map { name, change in
                center.addObserver(forName: name, object: nil, queue: nil) { _ in
                    let sleeping = state.withLock { asleep(after: change, system: &$0.system, screens: &$0.screens) }
                    continuation.yield(sleeping)
                }
            }
            let tokens = Tokens(observers)
            continuation.onTermination = { _ in tokens.observers.forEach(center.removeObserver) }
        }
    }

    private final class Tokens: @unchecked Sendable {
        let observers: [any NSObjectProtocol]
        init(_ observers: [any NSObjectProtocol]) { self.observers = observers }
    }
}
