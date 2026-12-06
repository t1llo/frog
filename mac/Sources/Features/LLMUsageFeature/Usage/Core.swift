// The shared vocabulary of LLM usage: plan limits, providers and sources, numbers and times from JSON, and how
// they are written on screen. Ported from the old app's FrogUsage module.
import Foundation

/// Who serves the model.
enum Provider: String, CaseIterable, Identifiable, Sendable {
    case claude = "Claude", openai = "OpenAI"
    var id: String { rawValue }
}

/// What made the call.
enum Source: String, Sendable {
    case claudeCode = "Claude Code", codex = "Codex", opencode = "OpenCode", pi = "Pi"
    /// Daily totals from the ChatGPT account, split into token kinds by estimate.
    case chatgpt = "ChatGPT account"
}

/// One model call's token counts, as a log reported them.
struct TokenRecord: Sendable, Equatable {
    var date: Date
    var model: String
    var provider: Provider
    var source: Source
    /// Uncached input. Cache writes and reads are counted separately, for every provider.
    var input: Int
    var output: Int
    var cacheWrite: Int
    var cacheRead: Int
    /// API list-price equivalent in USD, nil when the model is not priced.
    var cost: Double?
    /// Part of cacheWrite, retained separately for accurate cache pricing.
    var cacheWrite1h: Int = 0
}

/// One plan window as an endpoint or a log reported it.
struct Limit: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let label: String
    let pct: Double
    let resetsAt: Date?
    /// Length of the rolling window, used for the even-pace marker. Nil hides the marker.
    let window: TimeInterval?
}

/// Claude's extra usage this month, in cents.
struct Credits: Codable, Equatable, Sendable {
    let usedCents: Double
    let limitCents: Double?
    var currency: String? = nil
}

struct Usage: Codable, Equatable, Sendable {
    var limits: [Limit] = []
    var credits: Credits?
}

/// JSON numeric fields can be integral or fractional, but booleans are not counts.
func usageNumber(_ any: Any?) -> Double? {
    guard let number = any as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    return number.doubleValue
}

enum FetchError: LocalizedError, Equatable {
    case noToken
    case http(Int, retryAfter: TimeInterval?, message: String?)
    case badJSON

    var errorDescription: String? {
        switch self {
        case .noToken: "no current Claude login in the selected tool; sign in there to renew it"
        case .http(401, _, _): "selected Claude login expired; renew it in the tool that owns it"
        case .http(429, _, _): "rate limited"
        case .http(let code, _, let message): "HTTP \(code)" + (message.map { " (\($0))" } ?? "")
        case .badJSON: "unexpected response"
        }
    }

    /// Throttling and server trouble: wait and try again later.
    var isTransient: Bool {
        if case .http(let code, _, _) = self { return code == 429 || code >= 500 }
        return false
    }

    var retryAfter: TimeInterval? {
        if case .http(_, let delay, _) = self { return delay }
        return nil
    }
}

/// Retry-After may be a delay in seconds or an HTTP date. Honor either form, including cooldowns longer than the
/// poller's normal maximum interval.
func retryAfterDelay(_ value: String?, now: Date = Date()) -> TimeInterval? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
    if let seconds = Double(value) { return seconds.isFinite && seconds >= 0 ? seconds : nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return formatter.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
}

/// An ISO 8601 time with or without fractional seconds. The formatters are never changed once made, so any thread
/// may use them.
func isoDate(_ any: Any?) -> Date? {
    guard let text = any as? String else { return nil }
    return isoFractionalSeconds.date(from: text) ?? isoWholeSeconds.date(from: text)
}

nonisolated(unsafe) private let isoFractionalSeconds = isoFormatter([.withInternetDateTime, .withFractionalSeconds])
nonisolated(unsafe) private let isoWholeSeconds = isoFormatter([.withInternetDateTime])

private func isoFormatter(_ options: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = options
    return formatter
}

/// The time limits, resets and charts are measured from. In a debug or test build `FROG_FIXED_NOW`
/// ("2026-11-07T13:40", local time, or seconds since 1970) pins it for pictures of the UI; a release build always
/// reads the real clock. Polling and scan schedules keep the real clock.
enum UsageClock {
    static var now: Date {
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment["FROG_FIXED_NOW"], let date = parse(value) { return date }
        #endif
        return Date()
    }

    static func parse(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let seconds = TimeInterval(trimmed) { return Date(timeIntervalSince1970: seconds) }
        let parts = trimmed.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard parts.count >= 5 else { return nil }
        let calendar = Calendar(identifier: .gregorian)
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3],
                                                  minute: parts[4], second: parts.count > 5 ? parts[5] : 0))
    }
}

// MARK: - Formatting

/// "15:40" today, "Thu 09:00" within six days before or after, "4 Oct" further away, each written the way the
/// person's locale and clock setting write it.
func resetClock(_ date: Date?, now: Date = UsageClock.now, locale: Locale = .autoupdatingCurrent,
                calendar: Calendar = .current) -> String {
    guard let date else { return "" }
    var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    if calendar.isDate(date, inSameDayAs: now) { return clock(date, locale: locale, calendar: calendar) }
    if abs(date.timeIntervalSince(now)) < 6 * 86_400 {
        style = style.weekday(.abbreviated).hour().minute()
        return date.formatted(style)
    }
    return date.formatted(style.month(.abbreviated).day())
}

/// The time of day as `resetClock` writes it, so one sentence never mixes two clock formats.
func clock(_ date: Date, locale: Locale = .autoupdatingCurrent, calendar: Calendar = .current) -> String {
    date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute())
}

/// "15:40" today, else the weekday: "Thu".
func shortReset(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
    return calendar.isDate(date, inSameDayAs: now) ? date.formatted(style.hour().minute())
        : date.formatted(style.weekday(.abbreviated))
}

/// "Just now", "12 min ago", "3 h ago", "Yesterday", or the date: when a reading was made.
func readingAge(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let seconds = max(0, now.timeIntervalSince(date))
    if seconds < 60 { return "Just now" }
    if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
    if calendar.isDate(date, inSameDayAs: now) { return clock(date, calendar: calendar) }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
        return "Yesterday"
    }
    return date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day())
}

/// Cents as currency: dollars unless the API names the account's currency.
func money(_ cents: Double, currency: String? = nil) -> String {
    guard let currency else { return String(format: "$%.2f", cents / 100) }
    return (cents / 100).formatted(.currency(code: currency))
}

/// 950, 12.3K, 4.56M, 1.2B.
func compact(_ value: Double) -> String {
    guard value.isFinite else { return "0" }
    if value >= 1e9 { return String(format: "%.1fB", value / 1e9) }
    if value >= 1e6 { return String(format: value >= 1e8 ? "%.0fM" : "%.2fM", value / 1e6) }
    if value >= 1e3 { return String(format: value >= 1e5 ? "%.0fK" : "%.1fK", value / 1e3) }
    return String(Int(max(0, value)))
}

/// "claude-opus-5-5" -> "Opus 5.5", "claude-haiku-4-5-20251001" -> "Haiku 4.5", "gpt-6-sol" -> "GPT-6 Sol",
/// "gpt-5.3-codex" -> "GPT-5.3 Codex".
func modelName(_ id: String) -> String {
    if id.hasPrefix("gpt-") {
        let parts = id.dropFirst(4).split(separator: "-").map(String.init)
        guard let version = parts.first else { return id }
        return (["GPT-" + version] + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() })
            .joined(separator: " ")
    }
    var parts = id.split(separator: "-").map(String.init)
    if parts.first == "claude" { parts.removeFirst() }
    if let last = parts.last, last.count == 8, Int(last) != nil { parts.removeLast() }
    guard let family = parts.first else { return id }
    let version = parts.dropFirst().joined(separator: ".")
    return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " " + version)
}

// MARK: - Windows as shown

/// One plan window as every surface shows it.
struct UsageWindow: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    /// NaN for a window without a reading, such as a session that renewed after the last one.
    let percentage: Double
    let resetsAt: Date?
    let duration: TimeInterval?

    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.title == b.title && a.resetsAt == b.resetsAt && a.duration == b.duration
            && (a.percentage == b.percentage || (a.percentage.isNaN && b.percentage.isNaN))
    }

    /// "On pace", "Ahead of pace", "Under pace" or "Limit reached"; nil without a renewal time and length.
    func pace(at now: Date) -> String? {
        guard percentage.isFinite, let resetsAt, resetsAt > now,
              let duration, duration.isFinite, duration > 0,
              resetsAt.timeIntervalSince(now) <= duration else { return nil }
        let elapsed = 1 - resetsAt.timeIntervalSince(now) / duration
        let used = max(0, percentage / 100)
        return used >= 1 ? "Limit reached" : used > elapsed + 0.1 ? "Ahead of pace" : used < elapsed - 0.1 ? "Under pace" : "On pace"
    }

    /// Share of the window gone, 0 to 1, for the meter's tick.
    func elapsed(at now: Date) -> Double? {
        guard percentage.isFinite, let resetsAt, let duration, duration > 0 else { return nil }
        return min(1, max(0, 1 - resetsAt.timeIntervalSince(now) / duration))
    }

    /// "37%", rounded down so that 100% shows only once the limit is reached; "—" for a window without a reading.
    var usedText: String { usedPercent.map { String(format: "%.0f%%", $0) } ?? "—" }
    /// "63% left", what the shown share leaves, so the two always add up to 100.
    var leftText: String? { usedPercent.map { String(format: "%.0f%% left", max(0, 100 - $0)) } }
    private var usedPercent: Double? { percentage.isFinite ? max(0, percentage).rounded(.down) : nil }
    /// How full the meter is, 0 to 1; 0 without a reading.
    var fraction: Double { percentage.isFinite ? min(1, max(0, percentage / 100)) : 0 }
    /// "15:40" today, "Thu 09:00" within the week, else "12 Oct"; nil without a renewal time.
    func resetText(now: Date = UsageClock.now) -> String? { resetsAt.map { resetClock($0, now: now) } }

    /// "5h", "7d": the window's length for the menu bar; the first letter of its title without one.
    var shortTitle: String {
        guard let seconds = duration, seconds.isFinite, seconds > 0 else { return String(title.prefix(1)) }
        let divisor: Double = seconds >= 86_400 ? 86_400 : seconds >= 3600 ? 3600 : 60
        let unit = seconds >= 86_400 ? "d" : seconds >= 3600 ? "h" : "m"
        let value = seconds / divisor
        return (value == value.rounded() ? String(format: "%.0f", value) : String(format: "%.1f", value)) + unit
    }
}
