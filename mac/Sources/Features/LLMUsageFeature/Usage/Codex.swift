// ChatGPT plan limits and account usage: the endpoints Codex's /status and /usage call (live
// limits, past windows, daily tokens), authenticated with the access token Codex CLI
// ($CODEX_HOME/auth.json) or OpenCode (~/.local/share/opencode/auth.json) stored for the ChatGPT
// login. Strictly read-only: refresh tokens are single-use, so refreshing here
// would log those tools out. When both tokens have expired the panel falls back to the last
// snapshot in Codex's logs until one of them refreshes its token on its next run.
import Foundation

struct CodexAuth: Sendable { let token: String; let account: String? }

/// Codex keeps its logs and login here: `$CODEX_HOME`, else `~/.codex`.
func codexHome(environment: [String: String] = ProcessInfo.processInfo.environment, home: URL = ClaudePaths.home) -> URL {
    if let path = environment["CODEX_HOME"], !path.isEmpty { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
    return home.appendingPathComponent(".codex")
}


enum CodexAuthError: LocalizedError {
    case expired
    var errorDescription: String? { "ChatGPT login expired, run Codex or OpenCode once" }
}

/// The first unexpired ChatGPT token, Codex's before OpenCode's. Nil when neither is signed in
/// with ChatGPT (API-key logins have no plan limits) or Codex keeps its login in the Keychain.
func readCodexAuth(codexFolder: URL = codexHome(), openCodeFolder: URL = openCodeDataDirectory(), now: Date = Date()) throws -> CodexAuth? {
    let soon = now.addingTimeInterval(60)
    var sawExpired = false
    for (token, account, expires) in [codexToken(codexFolder), openCodeToken(openCodeFolder)].compactMap({ $0 }) {
        if (expires ?? jwtExpiry(token) ?? .distantFuture) < soon { sawExpired = true; continue }
        return CodexAuth(token: token, account: account)
    }
    if sawExpired { throw CodexAuthError.expired }
    return nil
}

private func json(at url: URL) -> [String: Any]? {
    (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
}

/// {"tokens": {"access_token", "account_id"}}.
private func codexToken(_ folder: URL) -> (String, String?, Date?)? {
    guard let t = json(at: folder.appendingPathComponent("auth.json"))?["tokens"] as? [String: Any],
          let access = t["access_token"] as? String else { return nil }
    return (access, t["account_id"] as? String, nil)
}

/// {"openai": {"type": "oauth", "access", "expires" (ms), "accountId"}}.
private func openCodeToken(_ folder: URL) -> (String, String?, Date?)? {
    guard let o = json(at: folder.appendingPathComponent("auth.json"))?["openai"] as? [String: Any],
          o["type"] as? String == "oauth", let access = o["access"] as? String else { return nil }
    return (access, o["accountId"] as? String, usageNumber(o["expires"]).map { Date(timeIntervalSince1970: $0 / 1000) })
}

/// The `exp` claim of a JWT, without verifying it; only used to avoid a request bound to fail.
func jwtExpiry(_ jwt: String) -> Date? {
    let parts = jwt.split(separator: ".")
    guard parts.count == 3 else { return nil }
    var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
    guard let data = Data(base64Encoded: b64),
          let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let exp = claims["exp"] as? Double else { return nil }
    return Date(timeIntervalSince1970: exp)
}

/// GET chatgpt.com/backend-api/wham/<path> with the ChatGPT login, as Codex sends it.
func chatGPTRequest(_ path: String, _ auth: CodexAuth) -> URLRequest {
    var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/" + path)!)
    request.timeoutInterval = 10
    request.setValue("Bearer \(auth.token)", forHTTPHeaderField: "Authorization")
    if let account = auth.account { request.setValue(account, forHTTPHeaderField: "ChatGPT-Account-ID") }
    request.setValue("Frog/1.0", forHTTPHeaderField: "User-Agent")
    return request
}

/// The answer as JSON, or why there is none: an expired login, throttling, an outage, garbage.
func chatGPTDecode(_ data: Data, status: Int, retryAfter: String?, now: Date = Date()) throws -> [String: Any] {
    if status != 200 {
        if status == 401 { throw CodexAuthError.expired }
        throw FetchError.http(status, retryAfter: retryAfterDelay(retryAfter, now: now), message: nil)
    }
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw FetchError.badJSON }
    return json
}

private func chatGPTGet(_ path: String, _ auth: CodexAuth, http: any UsageHTTP) async throws -> [String: Any] {
    let (data, response) = try await http.send(chatGPTRequest(path, auth))
    return try chatGPTDecode(data, status: response.statusCode, retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
}

func fetchCodexLimits(_ auth: CodexAuth, http: any UsageHTTP) async throws -> CodexLimits {
    parseCodexUsage(try await chatGPTGet("usage", auth, http: http))
}

/// OpenAI usage credits, not dollars or Claude's extra-usage cents. Keep their own
/// capture time because a newer rate-limit snapshot can omit the credit balance.
struct CodexCredits: Codable, Equatable, Sendable {
    let asOf: Date
    let live: Bool
    let hasCredits: Bool
    let unlimited: Bool
    let balance: Double?

    var displayBalance: String {
        if unlimited { return "Unlimited" }
        guard let balance else { return hasCredits ? "Available" : "Unavailable" }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 2
        return f.string(from: NSNumber(value: balance)) ?? String(balance)
    }
}

func parseCodexCredits(_ any: Any?, asOf: Date, live: Bool) -> CodexCredits? {
    guard let c = any as? [String: Any], let has = c["has_credits"] as? Bool,
          let unlimited = c["unlimited"] as? Bool else { return nil }
    let balance: Double?
    if let text = c["balance"] as? String {
        balance = Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
    } else if let number = c["balance"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
        balance = number.doubleValue
    } else {
        balance = nil
    }
    return CodexCredits(asOf: asOf, live: live, hasCredits: has, unlimited: unlimited,
                        balance: balance.flatMap { $0.isFinite ? $0 : nil })
}

func parseCodexUsage(_ json: [String: Any], now: Date = UsageClock.now) -> CodexLimits {
    var usage = Usage()
    usage.limits = codexWindows(json["rate_limit"] as? [String: Any], prefix: "codex", now: now)
    // Model/feature-specific allowances are separate from the main plan's windows.
    for (index, group) in (json["additional_rate_limits"] as? [[String: Any]] ?? []).enumerated() {
        let name = group["limit_name"] as? String ?? group["metered_feature"] as? String ?? "Additional limit"
        let id = group["metered_feature"] as? String ?? name
        usage.limits += codexWindows(group["rate_limit"] as? [String: Any], prefix: "codex_\(id)_\(index)",
                                     label: name, now: now)
    }
    return CodexLimits(asOf: now, usage: usage, plan: json["plan_type"] as? String, live: true,
                       credits: parseCodexCredits(json["credits"], asOf: now, live: true))
}

/// Keep primary/secondary first for the menu bar, then any other server-defined windows.
func codexWindows(_ json: [String: Any]?, prefix: String, label: String? = nil,
                  logged: Bool = false, now: Date) -> [Limit] {
    guard let json else { return [] }
    let first = logged ? ["primary", "secondary"] : ["primary_window", "secondary_window"]
    let extra = json.keys.filter { !first.contains($0) && $0.hasSuffix("_window") }.sorted()
    return (first + extra).compactMap { key in
        guard let w = json[key] as? [String: Any], let pct = usageNumber(w["used_percent"]),
              pct.isFinite, pct >= 0 else { return nil }
        let seconds = logged ? usageNumber(w["window_minutes"]).map { $0 * 60 } : usageNumber(w["limit_window_seconds"])
        let duration = seconds.flatMap { $0.isFinite && $0 > 0 && $0 < Double(Int.max / 60) ? $0 : nil }
        let minutes = duration.map { Int(($0 + 59) / 60) }
        let timestamp = usageNumber(w[logged ? "resets_at" : "reset_at"])
        let reset = timestamp.flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
            ?? usageNumber(w["reset_after_seconds"]).flatMap {
                $0.isFinite && $0 > 0 ? now.addingTimeInterval($0) : nil
            }
        let name = windowLabel(minutes)
        return Limit(id: "\(prefix)_\(key)", label: label.map { "\($0) · \(name)" } ?? name,
                     pct: pct, resetsAt: reset, window: duration)
    }
}

// MARK: - Plan history

/// One past or current window of the ChatGPT plan, as Codex's /usage shows it.
struct PlanPeriod: Identifiable, Sendable {
    let id: String
    let start: Date
    let end: Date
    /// Share of the window's limit used, 0-100.
    let used: Double
    /// Same unit as `used`, largest first.
    let byModel: [(name: String, value: Double)]
}

struct PlanHistory: Sendable {
    /// The server aggregates daily, so the current window lags the live limit by up to a day.
    let asOf: Date?
    /// Newest first.
    let periods: [PlanPeriod]
}

func fetchPlanHistory(_ auth: CodexAuth, http: any UsageHTTP) async throws -> PlanHistory {
    parsePlanHistory(try await chatGPTGet("usage/plan_limit_history?days=30", auth, http: http))
}

/// Usage comes in basis points (1971.5 = 19.715% of the window's limit).
func parsePlanHistory(_ json: [String: Any]) -> PlanHistory {
    let periods: [PlanPeriod] = (json["periods"] as? [[String: Any]] ?? []).compactMap { p in
        guard let start = isoDate(p["starts_at"]), let end = isoDate(p["ends_at"]),
              end > start, let bp = usageNumber(p["used_basis_points"]), bp.isFinite, bp >= 0 else { return nil }
        let breakdowns = p["breakdowns"] as? [[String: Any]] ?? []
        let rows = breakdowns.first { $0["dimension"] as? String == "model" }?["rows"] as? [[String: Any]] ?? []
        let byModel = rows.compactMap { r -> (String, Double)? in
            guard let key = r["key"] as? String, let v = usageNumber(r["basis_points"]), v.isFinite, v >= 0 else { return nil }
            return (modelName(key), v / 100)
        }
        return PlanPeriod(id: p["id"] as? String ?? "\(start)", start: start, end: end, used: bp / 100,
                          byModel: byModel.sorted { $0.1 > $1.1 }.map { (name: $0.0, value: $0.1) })
    }
    return PlanHistory(asOf: isoDate(json["data_as_of"]), periods: periods.sorted { $0.start > $1.start })
}

// MARK: - Account activity

/// Token totals across every Codex surface, the overview in Codex's /usage.
struct AccountActivity: Sendable {
    /// The day the server last aggregated; today is missing until it does.
    let asOf: Date?
    let lifetime: Double
    let peakDay: Double
    let currentStreak: Int
    let longestStreak: Int
    let chats: Int?
    /// The reasoning effort used most, with its share of turns (0-100).
    let effort: (name: String, share: Double)?
    /// Tokens per UTC calendar day. An explicit zero marks a reported day up to `asOf`; a zero
    /// after it is not yet aggregated.
    let daily: [Date: Double]
    /// Each day's usage per model id. The server sends it relative to the busiest day, so only
    /// the shares mean anything.
    let modelDays: [Date: [String: Double]]
}

func fetchAccountActivity(_ auth: CodexAuth, http: any UsageHTTP) async throws -> AccountActivity? {
    let (profileData, profileResponse) = try await http.send(chatGPTRequest("profiles/me", auth))
    let profile = try chatGPTDecode(profileData, status: profileResponse.statusCode,
                                    retryAfter: profileResponse.value(forHTTPHeaderField: "Retry-After"))
    // Optional: without it the card just has no model split.
    let breakdown = try? await chatGPTGet("usage/daily-token-usage-breakdown", auth, http: http)
    return parseAccountActivity(profile, breakdown: breakdown)
}

/// profiles/me: {"stats": {"lifetime_tokens", "daily_usage_buckets": [{"start_date", "tokens"}], ...},
/// "metadata": {"stats_as_of"}}. The breakdown: {"data": [{"date", "models": [{"model", "credits"}]}]}.
func parseAccountActivity(_ json: [String: Any], breakdown: [String: Any]?) -> AccountActivity? {
    guard let s = json["stats"] as? [String: Any], let lifetime = usageNumber(s["lifetime_tokens"]),
          lifetime.isFinite, lifetime >= 0 else { return nil }
    func count(_ key: String) -> Int? {
        guard let number = usageNumber(s[key]), number >= 0 else { return nil }
        return Int(exactly: number)
    }
    var daily: [Date: Double] = [:]
    for b in s["daily_usage_buckets"] as? [[String: Any]] ?? [] {
        if let d = calendarDay(b["start_date"]), let n = usageNumber(b["tokens"]),
           n.isFinite, n >= 0, n < Double(Int.max) { daily[d, default: 0] += n }
    }
    var modelDays: [Date: [String: Double]] = [:]
    for day in breakdown?["data"] as? [[String: Any]] ?? [] {
        guard let d = calendarDay(day["date"]) else { continue }
        for m in day["models"] as? [[String: Any]] ?? [] {
            // One row per model and speed; the speeds are summed.
            guard let id = m["model"] as? String, let v = usageNumber(m["credits"]), v.isFinite, v > 0 else { continue }
            modelDays[d, default: [:]][id, default: 0] += v
        }
    }
    let effort = (s["most_used_reasoning_effort"] as? String).map {
        (name: $0, share: min(100, max(0, usageNumber(s["most_used_reasoning_effort_percentage"]).flatMap { $0.isFinite ? $0 : nil } ?? 0)))
    }
    return AccountActivity(
        asOf: calendarDay((json["metadata"] as? [String: Any])?["stats_as_of"]),
        lifetime: lifetime, peakDay: usageNumber(s["peak_daily_tokens"]).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 0,
        currentStreak: count("current_streak_days") ?? 0, longestStreak: count("longest_streak_days") ?? 0,
        chats: count("total_threads"), effort: effort, daily: daily, modelDays: modelDays)
}

let usageUTCCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}()

/// Account dates and leaderboard days have the same UTC boundary, independent of this Mac.
/// Fixed and never changed after this, so the scanners can share it.
private let calendarDayFormatter: DateFormatter = {
    let f = DateFormatter()
    f.calendar = usageUTCCalendar
    f.timeZone = f.calendar.timeZone
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

private func calendarDay(_ any: Any?) -> Date? {
    guard let s = any as? String else { return nil }
    let f = calendarDayFormatter
    guard let date = f.date(from: s), f.string(from: date) == s else { return nil }
    return date
}

/// How a token total divides into kinds, as fractions that add up to 1. The account only
/// reports totals, and the API price depends on the split, so the cost needs one.
struct TokenMix: Sendable {
    let input, cacheRead, cacheWrite, output: Double

    /// A typical Codex session: each turn re-reads the conversation from the prompt cache, so
    /// about nine in ten tokens are cache reads and only a few percent are output.
    static let codex = TokenMix(input: 0.098, cacheRead: 0.882, cacheWrite: 0, output: 0.02)

    /// The split in these records; nil when there are too few tokens to go by.
    init?(_ records: [TokenRecord]) {
        let i = Double(records.reduce(0) { $0 + $1.input }), r = Double(records.reduce(0) { $0 + $1.cacheRead })
        let w = Double(records.reduce(0) { $0 + $1.cacheWrite }), o = Double(records.reduce(0) { $0 + $1.output })
        let total = i + r + w + o
        guard total >= 1_000_000 else { return nil }
        self.init(input: i / total, cacheRead: r / total, cacheWrite: w / total, output: o / total)
    }

    init(input: Double, cacheRead: Double, cacheWrite: Double, output: Double) {
        self.input = input; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.output = output
    }
}

/// One record per day and model: the day's tokens divided by each model's share of that day's
/// usage (all to "unknown" without a breakdown), then into kinds by `mix`.
func estimatedRecords(_ a: AccountActivity, mix: TokenMix) -> [TokenRecord] {
    a.daily.flatMap { day, tokens -> [TokenRecord] in
        guard tokens.isFinite, tokens >= 0, tokens < Double(Int.max) else { return [] }
        let models = a.modelDays[day] ?? [:]
        let names = models.isEmpty ? ["unknown"] : models.keys.sorted()
        let counts = apportionedTokens(Int(tokens), weights: names.map { models[$0] ?? 1 })
        return zip(names, counts).map { name, count in
            let split = apportionedTokens(count, weights: [mix.input, mix.cacheRead, mix.cacheWrite, mix.output])
            let (input, read, write, output) = (split[0], split[1], split[2], split[3])
            return TokenRecord(date: day, model: name, provider: .openai, source: .chatgpt,
                               input: input, output: output, cacheWrite: write, cacheRead: read,
                               cost: openAICost(model: name, input: input, output: output, cacheWrite: write, cacheRead: read))
        }
    }
}

/// Largest remainders keep the reported total exact after estimating model and token-kind splits.
private func apportionedTokens(_ total: Int, weights: [Double]) -> [Int] {
    let sum = weights.reduce(0, +)
    guard sum > 0 else { return weights.indices.map { $0 == 0 ? total : 0 } }
    let shares = weights.map { Double(total) * ($0 / sum) }
    var counts = shares.map { Int($0) }
    let order = shares.indices.sorted {
        let a = shares[$0] - Double(counts[$0]), b = shares[$1] - Double(counts[$1])
        return a == b ? $0 < $1 : a > b
    }
    for i in order.prefix(max(0, total - counts.reduce(0, +))) { counts[i] += 1 }
    return counts
}

/// Account totals already include Codex and OpenCode using that subscription. Replace whole
/// reported UTC days, not individual models; local logs fill only days not yet reported. A day
/// after `asOf`, the day the server last aggregated, is reported only once it holds tokens.
func reconciledOpenAIRecords(local: [TokenRecord], account: [TokenRecord], asOf: Date? = nil) -> [TokenRecord] {
    let calendar = usageUTCCalendar
    let reported = Set(account.compactMap { record -> Date? in
        let day = calendar.startOfDay(for: record.date)
        let empty = record.input + record.output + record.cacheWrite + record.cacheRead == 0
        return empty && asOf.map({ day > $0 }) == true ? nil : day
    })
    return account + local.filter {
        $0.provider == .openai && $0.source != .chatgpt && !reported.contains(calendar.startOfDay(for: $0.date))
    }
}

// MARK: - Limits

/// ChatGPT plan limits, fetched live or taken from the newest snapshot in Codex's logs. Codex
/// only logs them from response headers, so a logged one is as old as the last Codex request.
struct CodexLimits: Sendable {
    let asOf: Date
    let usage: Usage
    let plan: String?
    let live: Bool
    let credits: CodexCredits?

    var hasData: Bool { !usage.limits.isEmpty || credits != nil }
}

func parseCodexLogLimits(_ json: [String: Any], asOf: Date, lastCredits: CodexCredits? = nil) -> CodexLimits? {
    var usage = Usage()
    usage.limits = codexWindows(json, prefix: "codex", logged: true, now: asOf)
    let limits = CodexLimits(asOf: asOf, usage: usage, plan: json["plan_type"] as? String, live: false,
                             credits: parseCodexCredits(json["credits"], asOf: asOf, live: false) ?? lastCredits)
    return limits.hasData ? limits : nil
}

/// Codex's windows are set by the server; name them by length the way Codex's own TUI does.
func windowLabel(_ minutes: Int?) -> String {
    switch minutes ?? 0 {
    case 0: return "Limit"
    case ..<360: return "Session"
    case 1380...1500: return "Day"
    case 10000...10200: return "Week"
    case 43000...45000: return "Month"
    case let m where m % 1440 == 0: return "\(m / 1440) days"
    case let m: return "\(m / 60) hours"
    }
}

extension CodexLimits {
    /// A passed reset says nothing about usage in the new window, including use elsewhere.
    /// Keep the original snapshot internally, but omit unknown windows from the readout.
    func current(now: Date) -> Usage {
        var u = usage
        u.limits = u.limits.filter { $0.resetsAt.map { $0 > now } ?? true }
        return u
    }
}
