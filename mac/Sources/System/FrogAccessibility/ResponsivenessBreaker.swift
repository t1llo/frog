/// A per-app circuit breaker. An app that did not answer in time is skipped for a cooldown, so one hung app (Chrome
/// busy, an Electron app stuck in a sync call) never slows every query: without it each call to that app would wait
/// the full messaging timeout, and calls run one at a time.
///
/// Closed (normal) → a timeout opens it for `cooldown` → after the cooldown one call goes through as a probe: an
/// answer closes it, another timeout opens it again for twice as long, up to `maxCooldown`.
public struct ResponsivenessBreaker: Sendable {
    public struct Policy: Sendable, Equatable {
        public var cooldown: Duration
        public var maxCooldown: Duration
        public init(cooldown: Duration = .seconds(2), maxCooldown: Duration = .seconds(30)) {
            self.cooldown = cooldown
            self.maxCooldown = maxCooldown
        }
    }

    struct State: Sendable, Equatable {
        var strikes: Int
        var until: ContinuousClock.Instant
    }

    public let policy: Policy
    private(set) var states: [Int32: State] = [:]

    public init(policy: Policy = Policy()) { self.policy = policy }

    /// Whether a call to `pid` should be skipped now. After the cooldown it lets calls through as probes.
    /// PID 0 (the system-wide element) is never skipped.
    public func shouldSkip(_ pid: Int32, at now: ContinuousClock.Instant) -> Bool {
        guard pid > 0, let state = states[pid] else { return false }
        return now < state.until
    }

    /// Whether `pid` timed out and has not answered since, even if its cooldown is over: for ordering work so
    /// that apps that answer come first.
    public func isSuspect(_ pid: Int32) -> Bool { pid > 0 && states[pid] != nil }

    /// The app did not answer in time. PID 0 is ignored so system-wide calls never open a circuit breaker.
    public mutating func recordTimeout(_ pid: Int32, at now: ContinuousClock.Instant) {
        guard pid > 0 else { return }
        let strikes = (states[pid]?.strikes ?? 0) + 1
        let factor = 1 << min(strikes - 1, 16)
        let cooldown = min(policy.cooldown * factor, policy.maxCooldown)
        states[pid] = State(strikes: strikes, until: now.advanced(by: cooldown))
    }

    /// The app answered (with a value or with an error that is not a timeout).
    public mutating func recordAnswer(_ pid: Int32) {
        guard pid > 0 else { return }
        states[pid] = nil
    }

    /// The app quit.
    public mutating func forget(_ pid: Int32) { states[pid] = nil }

    /// The apps skipped at `now`.
    public func skipped(at now: ContinuousClock.Instant) -> Set<Int32> {
        Set(states.filter { now < $0.value.until }.keys)
    }
}
