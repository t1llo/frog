/// Decides, from change counts alone, when the watcher reads the pasteboard and when a read becomes a snapshot.
///
/// - Nothing is read while the count stays where it settled, which is nearly every tick.
/// - Several copies between two ticks collapse into the last one: the count is all that is compared.
/// - A count Frog wrote itself (a paste helper, a restore) is settled without a read.
/// - An app that clears the pasteboard and supplies the text a moment later gets `maxAttempts` ticks to finish.
/// - A copy that lands during a read is read again on the next tick, never reported half-read.
public struct ChangeTracker: Sendable, Equatable {
    public static let maxAttempts = 3

    public enum Outcome: Sendable, Equatable {
        /// Report the snapshot.
        case emit
        /// Look again next tick.
        case wait
        /// Settled without a report (own write, or an app that never finished).
        case drop
    }

    /// The count dealt with.
    public private(set) var settled: Int
    private var pending: Pending?
    /// Counts Frog produced. Kept small: only the latest few writes matter.
    private var ignored: [Int] = []

    private struct Pending: Sendable, Equatable { var count: Int; var attempts: Int }

    public init(current: Int) { settled = current }

    /// Whether a tick that sees `count` needs a read.
    public mutating func needsRead(_ count: Int) -> Bool {
        guard count != settled else { return false }
        if let index = ignored.firstIndex(of: count) {
            ignored.removeSubrange(...index)
            settle(count)
            return false
        }
        return true
    }

    /// Frog wrote and the pasteboard now has `count`; it is not a copy.
    public mutating func ignore(_ count: Int) {
        ignored.append(count)
        if ignored.count > 8 { ignored.removeFirst(ignored.count - 8) }
    }

    /// Starts over from `count`: what is on the pasteboard now was there before anyone subscribed.
    public mutating func reset(to count: Int) {
        settle(count)
        ignored.removeAll()
    }

    /// The read of `count` came back with `outcome`.
    public mutating func finish(count: Int, outcome: ReadOutcome) -> Outcome {
        switch outcome {
        case .snapshot:
            settle(count)
            return .emit
        case .ownWrite:
            settle(count)
            return .drop
        case .changedDuringRead:
            pending = nil
            return .wait
        case .incomplete:
            var attempt = pending?.count == count ? pending! : Pending(count: count, attempts: 0)
            attempt.attempts += 1
            guard attempt.attempts < Self.maxAttempts else {
                settle(count)
                return .drop
            }
            pending = attempt
            return .wait
        }
    }

    private mutating func settle(_ count: Int) {
        settled = count
        pending = nil
    }
}

/// Whether the watch timer runs: only while someone listens and the Mac is awake, unlocked and in this session.
public struct WatchGate: Sendable, Equatable {
    public var subscribers = 0
    public var asleep = false
    public var screenLocked = false
    public var sessionActive = true

    public init() {}

    public var shouldRun: Bool { subscribers > 0 && !asleep && !screenLocked && sessionActive }
}
