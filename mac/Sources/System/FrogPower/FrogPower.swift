import FrogCore
import Foundation
import Synchronization

/// The Mac's power, as every feature sees it: holds that keep the Mac and its screen awake, the system-wide
/// "sleep disabled" setting that keeps it awake with the lid closed, its power sources, and sleep and wake.
///
/// Holds are IOPM assertions: they need no setup, and macOS releases them when Frog quits or crashes. The lid-closed
/// setting is different: it survives Frog, so `LidClosedSleep` records that Frog turned it on and restores sleep at
/// quit or at the next launch (`recoverAtLaunch()`).
@MainActor
public protocol PowerService: AnyObject {
    /// Keeps the Mac from idle sleep until the hold is released or dropped. With `screen` the display stays on too
    /// (and the screen does not lock), as `caffeinate -d -i` does.
    func holdAwake(screen: Bool, reason: String) -> AwakeHold

    /// The "Stay awake with the lid closed" system setting (`pmset disablesleep`) and its one-time setup.
    var lidClosedSleep: LidClosedSleep { get }

    /// What the Mac draws power from now and the internal battery's charge. A few system calls, read off the main actor.
    func powerSources() async -> PowerSources?

    /// Calls `handler` when the power source or the battery's charge changes. Nothing is watched while no
    /// observation exists.
    func observePowerSources(_ handler: @escaping @MainActor (PowerSources?) -> Void) -> PowerObservation

    /// Calls `handler` when the Mac is about to sleep and when it wakes.
    func observeSleepWake(_ handler: @escaping @MainActor (SleepWakeEvent) -> Void) -> PowerObservation

    /// Restores everything Frog changed outside its own process (the lid-closed setting). False when sleep could not
    /// be restored; the caller should then not quit silently.
    func prepareToQuit() async -> Bool
}

public enum SleepWakeEvent: Sendable, Equatable {
    case willSleep, didWake
}

/// A live observation. It ends on `cancel()` or when the last reference goes.
public final class PowerObservation: Sendable, Hashable {
    private let cancellation: Mutex<(@Sendable () -> Void)?>

    public init(onCancel: @escaping @Sendable () -> Void) {
        cancellation = Mutex(onCancel)
    }

    public func cancel() {
        let action = cancellation.withLock { value -> (@Sendable () -> Void)? in
            defer { value = nil }
            return value
        }
        action?()
    }

    public var isCancelled: Bool { cancellation.withLock { $0 == nil } }

    deinit { cancel() }

    public static func == (lhs: PowerObservation, rhs: PowerObservation) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    public func store(in set: inout Set<PowerObservation>) { set.insert(self) }
}

/// Handlers keyed by a token, for services that watch something only while someone listens.
@MainActor
final class Observers<Value> {
    private var handlers: [Int: @MainActor (Value) -> Void] = [:]
    private var next = 0
    var isEmpty: Bool { handlers.isEmpty }

    /// Adds `handler`; `changed` runs after the count went from 0 to 1 or from 1 to 0.
    func add(_ handler: @escaping @MainActor (Value) -> Void, changed: @escaping @MainActor @Sendable () -> Void) -> PowerObservation {
        let id = next
        next += 1
        let wasEmpty = handlers.isEmpty
        handlers[id] = handler
        if wasEmpty { changed() }
        let remove: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.handlers.removeValue(forKey: id) != nil else { return }
            if self.handlers.isEmpty { changed() }
        }
        return PowerObservation {
            // Cancelled on the main thread (the usual case, and every test) it is gone at once.
            if Thread.isMainThread { MainActor.assumeIsolated { remove() } } else { Task { @MainActor in remove() } }
        }
    }

    func send(_ value: Value) {
        for handler in handlers.values { handler(value) }
    }
}
