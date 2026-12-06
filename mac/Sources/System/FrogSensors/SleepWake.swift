import AppKit
import CoreGraphics
import Synchronization

/// Whether the Mac is asleep, its displays are dark, the screen is locked or another user's session is in front:
/// true while none of Frog's UI can be seen, false once everything is awake and unlocked again.
enum SleepWake {
    /// Which flag a notification sets, and to what.
    enum Change: Sendable { case system(Bool), screens(Bool), locked(Bool), sessionInactive(Bool) }

    /// The combined pause flags; sampling pauses while any one of them is true.
    struct State: Equatable, Sendable {
        var system = false
        var screens = false
        var locked = false
        var sessionInactive = false

        var isAsleep: Bool { system || screens || locked || sessionInactive }

        mutating func apply(_ change: Change) -> Bool {
            switch change {
            case .system(let value): system = value
            case .screens(let value): screens = value
            case .locked(let value): locked = value
            case .sessionInactive(let value): sessionInactive = value
            }
            return isAsleep
        }
    }

    static func isScreenLockedNow() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return isScreenLocked(in: session)
    }

    static func isScreenLocked(in session: [String: Any]) -> Bool {
        (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }

    @Sendable static func events() -> AsyncStream<Bool> {
        events(workspace: NSWorkspace.shared.notificationCenter,
               distributed: DistributedNotificationCenter.default(),
               initialLocked: isScreenLockedNow)
    }

    static func events(
        workspace: NotificationCenter,
        distributed: NotificationCenter,
        initialLocked: @Sendable () -> Bool
    ) -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let state = Mutex(State(locked: initialLocked()))
            let receivedLockNotification = Mutex(false)
            state.withLock { current in
                if current.isAsleep { continuation.yield(true) }
            }
            func observe(_ center: NotificationCenter, _ pairs: [(Notification.Name, Change)]) -> [any NSObjectProtocol] {
                pairs.map { name, change in
                    center.addObserver(forName: name, object: nil, queue: nil) { _ in
                        if case .locked = change { receivedLockNotification.withLock { $0 = true } }
                        // Yield inside the lock so rapid notifications never arrive out of order.
                        state.withLock { current in
                            _ = continuation.yield(current.apply(change))
                        }
                    }
                }
            }
            let workspaceTokens = observe(workspace, [
                (NSWorkspace.willSleepNotification, .system(true)),
                (NSWorkspace.didWakeNotification, .system(false)),
                (NSWorkspace.screensDidSleepNotification, .screens(true)),
                (NSWorkspace.screensDidWakeNotification, .screens(false)),
                (NSWorkspace.sessionDidResignActiveNotification, .sessionInactive(true)),
                (NSWorkspace.sessionDidBecomeActiveNotification, .sessionInactive(false)),
            ])
            let distributedTokens = observe(distributed, [
                (Notification.Name("com.apple.screenIsLocked"), .locked(true)),
                (Notification.Name("com.apple.screenIsUnlocked"), .locked(false)),
            ])
            // Re-check once after observers are installed so a lock transition during registration isn't missed.
            let currentLocked = initialLocked()
            state.withLock { current in
                if !receivedLockNotification.withLock({ $0 }), current.locked != currentLocked {
                    _ = continuation.yield(current.apply(.locked(currentLocked)))
                }
            }
            let tokens = Tokens(workspaceCenter: workspace, distributedCenter: distributed,
                                workspace: workspaceTokens, distributed: distributedTokens)
            continuation.onTermination = { _ in
                tokens.workspace.forEach(tokens.workspaceCenter.removeObserver)
                tokens.distributed.forEach(tokens.distributedCenter.removeObserver)
            }
        }
    }

    private final class Tokens: @unchecked Sendable {
        let workspaceCenter: NotificationCenter
        let distributedCenter: NotificationCenter
        let workspace: [any NSObjectProtocol]
        let distributed: [any NSObjectProtocol]
        init(workspaceCenter: NotificationCenter, distributedCenter: NotificationCenter,
             workspace: [any NSObjectProtocol], distributed: [any NSObjectProtocol]) {
            self.workspaceCenter = workspaceCenter
            self.distributedCenter = distributedCenter
            self.workspace = workspace
            self.distributed = distributed
        }
    }
}
