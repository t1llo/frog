// When Claude's limits may be asked for. Every minute; a 429 doubles that up to 10 minutes, and the slower pace eases
// back a step for every hour without one. A 5xx only delays the next attempt. Never faster than the server's
// Retry-After, and popup opens cannot bypass it.
import Foundation

/// Only displayable usage and scheduling state are saved. OAuth credentials stay in memory.
struct ClaudePollingState: Codable, Equatable, Sendable {
    static let defaultsKey = "claudePollingState.v1"
    var usage: Usage?
    var lastGoodAt: Date?
    private(set) var interval: TimeInterval = 60
    private(set) var nextFetchAt = Date.distantPast
    private(set) var lastFailure: String?
    private(set) var lastAttemptAt: Date?
    private(set) var authIdentity: String?
    private(set) var authSource: ClaudeLoginSource?
    private(set) var authLabel: String?
    /// Persisted so plan-specific layout (such as Ultra having no session window) survives relaunch and 429 cooldowns.
    private(set) var authPlan: String?
    /// Optional so state saved by earlier versions still loads.
    private(set) var nextRenewalAt: Date?
    private(set) var renewalInterval: TimeInterval?
    static let renewalFloor: TimeInterval = 1800
    /// When throttling last slowed the poll, or when it last eased; nil at the usual pace.
    private(set) var slowedAt: Date?
    /// Server errors in a row. They delay the next attempt without changing the pace.
    private(set) var outages: Int?
    /// How long throttling has to stay away before the poll takes one step back towards a minute.
    static let quietPeriod: TimeInterval = 3600

    init() {}

    mutating func begin(at now: Date) -> Bool {
        guard now >= nextFetchAt else { return false }
        nextFetchAt = now.addingTimeInterval(interval)
        lastAttemptAt = now
        return true
    }

    /// The last attempt found no login and sent nothing, so looking again sooner costs no request.
    mutating func retry(at date: Date) { nextFetchAt = min(nextFetchAt, date) }

    /// Asking Claude Code to renew its login launches it and costs one small request: do it rarely, and ever more
    /// rarely while it keeps failing.
    mutating func beginRenewal(at now: Date) -> Bool {
        guard now >= nextRenewalAt ?? .distantPast else { return false }
        nextRenewalAt = now.addingTimeInterval(renewalInterval ?? Self.renewalFloor)
        return true
    }

    mutating func renewalEnded(_ result: ClaudeLoginRenewal, at now: Date) {
        switch result {
        case .renewed: renewalInterval = nil; nextRenewalAt = now.addingTimeInterval(Self.renewalFloor)
        // Nothing to renew is a cheap local finding; a login may lapse soon after.
        case .unavailable: nextRenewalAt = now.addingTimeInterval(300)
        case .failed:
            let interval = min((renewalInterval ?? Self.renewalFloor) * 2, 8 * 3600)
            renewalInterval = interval; nextRenewalAt = now.addingTimeInterval(interval)
        }
    }

    mutating func clearReading() {
        usage = nil; lastGoodAt = nil; lastFailure = nil
        authIdentity = nil; authSource = nil; authLabel = nil; authPlan = nil
        // A profile change must not erase the global request gate or learned backoff.
    }

    mutating func selectIdentity(_ auth: ClaudeAuth) {
        if authIdentity != auth.identity { clearReading() }
        authIdentity = auth.identity
        authSource = auth.source
        authLabel = auth.label
        authPlan = auth.plan
    }

    mutating func succeeded(_ usage: Usage, at now: Date) {
        self.usage = usage
        lastGoodAt = now
        lastFailure = nil
        // A working login makes earlier renewal failures history.
        renewalInterval = nil; nextRenewalAt = nil
        outages = nil
        ease(at: now)
    }

    /// The slower pace learned from throttling is kept while the throttling is recent, so one good answer does not
    /// send the poll straight back into it, and halves for every quiet hour after that, also hours in which nothing
    /// was asked or Frog was not running. State that says nothing about when it was learned counts as long ago.
    private mutating func ease(at now: Date) {
        guard interval > 60 else { slowedAt = nil; return }
        let quiet = now.timeIntervalSince(slowedAt ?? .distantPast)
        // A time ahead of the clock means the clock was set back: the hour starts over.
        if quiet < 0 { slowedAt = now; return }
        let hours = (quiet / Self.quietPeriod).rounded(.down)
        guard hours >= 1 else { return }
        // Four steps bring even ten minutes back to one.
        interval = max(60, interval / pow(2, min(hours, 4)))
        // The part of an hour since the last whole one counts towards the next step.
        slowedAt = interval > 60 ? slowedAt?.addingTimeInterval(hours * Self.quietPeriod) : nil
    }

    mutating func failed(_ error: any Error, at now: Date) {
        guard let error = error as? FetchError, error.isTransient else {
            lastFailure = "couldn't refresh the last reading"
            return
        }
        let wait: TimeInterval
        if case .http(429, _, _) = error {
            interval = min(interval * 2, 600)
            slowedAt = now
            outages = nil
            wait = interval
            lastFailure = "rate limited"
        } else {
            // An outage is not an answer about how often to ask: wait longer while it lasts, and go on at the pace
            // from before once the service is back.
            let count = min((outages ?? 0) + 1, 4)
            outages = count
            wait = min(interval * pow(2, Double(count)), 600)
            lastFailure = "service temporarily unavailable"
        }
        nextFetchAt = max(nextFetchAt, now.addingTimeInterval(max(wait, error.retryAfter ?? 0)))
    }

    /// A saved state as it may be used now: an impossible pace starts over, and Frog may have been closed for longer
    /// than the throttling is worth remembering.
    static func restored(_ saved: ClaudePollingState?, now: Date = Date()) -> ClaudePollingState {
        guard var state = saved, state.interval.isFinite, (60...600).contains(state.interval) else { return Self() }
        state.ease(at: now)
        return state
    }
}

/// When the live ChatGPT limits may be asked for again: every two minutes at most, doubling up to ten after a 429 or
/// 5xx until an answer comes.
struct LiveFetchSchedule: Sendable {
    static let pace: TimeInterval = 120
    private(set) var interval = pace
    private(set) var nextAt = Date.distantPast

    mutating func begin(at now: Date) -> Bool {
        guard now >= nextAt else { return false }
        nextAt = now.addingTimeInterval(interval)
        return true
    }

    /// The slower pace lasts as long as the trouble: an answer ends it.
    mutating func succeeded() { interval = Self.pace }

    mutating func failed(_ error: any Error, at now: Date) {
        guard let error = error as? FetchError, error.isTransient else { return }
        interval = min(interval * 2, 600)
        nextAt = now.addingTimeInterval(max(interval, error.retryAfter ?? 0))
    }
}

/// When ChatGPT's daily plan history and account activity may be asked for again: every ten minutes on success,
/// backing off exponentially up to an hour while failing, and never sooner than a 429's Retry-After.
struct HistoryFetchSchedule: Sendable {
    static let successPace: TimeInterval = 600
    static let initialBackoff: TimeInterval = 300
    static let maxBackoff: TimeInterval = 3600
    private(set) var backoff: TimeInterval = initialBackoff
    private(set) var nextAt = Date.distantPast

    func isDue(at now: Date) -> Bool { now >= nextAt }

    mutating func record(succeeded: Bool, errors: [any Error], at now: Date) {
        let retryAfter = errors.compactMap { ($0 as? FetchError)?.retryAfter }.max() ?? 0
        if errors.isEmpty {
            backoff = Self.initialBackoff
            nextAt = now.addingTimeInterval(Self.successPace)
        } else if succeeded {
            nextAt = now.addingTimeInterval(max(Self.successPace, retryAfter))
        } else {
            let wait = max(backoff, retryAfter)
            backoff = min(backoff * 2, Self.maxBackoff)
            nextAt = now.addingTimeInterval(wait)
        }
    }
}
