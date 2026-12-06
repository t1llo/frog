import AppKit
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

    @Sendable static func events() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let workspace = NSWorkspace.shared.notificationCenter
            let distributed = DistributedNotificationCenter.default()
            let state = Mutex(State())
            func observe(_ center: NotificationCenter, _ pairs: [(Notification.Name, Change)]) -> [any NSObjectProtocol] {
                pairs.map { name, change in
                    center.addObserver(forName: name, object: nil, queue: nil) { _ in
                        let sleeping = state.withLock { $0.apply(change) }
                        continuation.yield(sleeping)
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
            let tokens = Tokens(workspace: workspaceTokens, distributed: distributedTokens)
            continuation.onTermination = { _ in
                tokens.workspace.forEach(workspace.removeObserver)
                tokens.distributed.forEach(distributed.removeObserver)
            }
        }
    }

    private final class Tokens: @unchecked Sendable {
        let workspace: [any NSObjectProtocol]
        let distributed: [any NSObjectProtocol]
        init(workspace: [any NSObjectProtocol], distributed: [any NSObjectProtocol]) {
            self.workspace = workspace
            self.distributed = distributed
        }
    }
}
