// Claude logins: read the OAuth token Claude Code (or OpenCode, or Pi) saved, never change it, and call the usage
// endpoint Claude Code's `/usage` uses. Tokens stay in the tools' own Keychain items and files; Frog keeps them in
// memory only and never saves a token or anything derived from one.
import Foundation
import CryptoKit

enum ClaudeLoginSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case automatic = "Automatic", claudeCode = "Claude Code", claudeDesktop = "Claude Desktop", opencode = "OpenCode", pi = "Pi"
    var id: String { rawValue }
}

struct ClaudeAuth: Sendable {
    let token: String
    let source: ClaudeLoginSource
    /// Non-secret identity metadata only. Never save the token or a token-derived identifier.
    let identity: String
    let label: String
    var hasAccountMetadata = false
    var plan: String?
    /// The organization the profile beside the login names; non-secret, held in memory only.
    var organization: String?
}

enum ClaudePaths {
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static var defaultDirectory: URL { defaultDirectory(home: home) }
    static func defaultDirectory(home: URL) -> URL { home.appendingPathComponent(".claude") }

    /// The folder chosen on the page, else `CLAUDE_CONFIG_DIR`, else `~/.claude`.
    static func directory(configured: String?, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let path = configured.flatMap { $0.isEmpty ? nil : $0 } ?? environment["CLAUDE_CONFIG_DIR"]
        guard let path, !path.isEmpty else { return defaultDirectory }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    /// `projects` of `~/.claude`, `~/.config/claude` and the chosen folder, each once, also through a link.
    static func transcriptRoots(home: URL, configured: URL) -> [URL] {
        let directories = [home.appendingPathComponent(".claude"), home.appendingPathComponent(".config/claude"), configured]
        var seen = Set<String>()
        return directories.map { $0.appendingPathComponent("projects").standardizedFileURL }
            .filter { seen.insert($0.resolvingSymlinksInPath().path).inserted }
    }
}

func piAgentDirectory(environment: [String: String] = ProcessInfo.processInfo.environment,
                      home: URL = ClaudePaths.home) -> URL {
    if let path = environment["PI_CODING_AGENT_DIR"], !path.isEmpty {
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }
    return home.appendingPathComponent(".pi/agent")
}

/// A relative `XDG_DATA_HOME` names a place in whatever folder Frog happens to run in, so only an absolute one is
/// followed, as when Frog starts OpenCode itself.
func openCodeDataDirectory(environment: [String: String] = ProcessInfo.processInfo.environment,
                           home: URL = ClaudePaths.home) -> URL {
    let base = environment["XDG_DATA_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
        ?? home.appendingPathComponent(".local/share")
    return base.appendingPathComponent("opencode")
}

/// A custom Claude Code profile has its own Keychain service, not the personal profile's item.
func claudeKeychainServices(directory: URL, home: URL = ClaudePaths.home) -> [String] {
    let path = directory.standardizedFileURL.path.precomposedStringWithCanonicalMapping
    let suffix = SHA256.hash(data: Data(path.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    let hashed = "Claude Code-credentials-\(suffix)"
    return directory.standardizedFileURL == ClaudePaths.defaultDirectory(home: home).standardizedFileURL
        ? ["Claude Code-credentials", hashed] : [hashed]
}

/// Reads the token through `/usr/bin/security` instead of SecItemCopyMatching.
///
/// Claude Code writes its "Claude Code-credentials" item with the `security` tool, so that tool is on the item's
/// access list. It rewrites the item every time it refreshes the token, which resets the list and throws away any
/// "Always Allow" granted to this app. Asking `security` to read it avoids both the first prompt and the prompt that
/// used to come back after every token refresh. Blocking; call it off the main actor.
private func readKeychainCredentials(service: String) -> [String: Any]? {
    guard let result = usageProcess(URL(fileURLWithPath: "/usr/bin/security"),
                                    arguments: ["find-generic-password", "-s", service, "-w"], timeout: 5),
          result.status == 0,
          let text = String(data: result.output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
          let oauth = root["claudeAiOauth"] as? [String: Any]
    else { return nil }
    return oauth
}

private func credentialJSON(_ url: URL) -> [String: Any]? {
    guard !Task.isCancelled, let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

/// Blocking, read-only. Call off the main actor. Explicit selections never fall through to a different tool or
/// account; an HTTP 429 must not cause account switching or extra requests.
func readClaudeAuth(source: ClaudeLoginSource, directory: URL, environment: [String: String] = ProcessInfo.processInfo.environment,
                    home: URL = ClaudePaths.home) -> ClaudeAuth? {
    // Claude Desktop keeps its login to itself; its saved readings are read separately.
    let candidates: [ClaudeLoginSource] = source == .automatic ? [.claudeCode, .opencode, .pi] : [source]
    for candidate in candidates where candidate != .claudeDesktop {
        guard !Task.isCancelled else { return nil }
        if candidate == .claudeCode {
            var token: String?
            for service in claudeKeychainServices(directory: directory, home: home) {
                if let oauth = readKeychainCredentials(service: service), let access = claudeOAuthToken(oauth) {
                    token = access; break
                }
            }
            // Claude Code also writes this fallback when the Keychain is unavailable. Never modify it.
            if token == nil, let oauth = credentialJSON(directory.appendingPathComponent(".credentials.json"))?["claudeAiOauth"] as? [String: Any] {
                token = claudeOAuthToken(oauth)
            }
            guard let token else { continue }
            let account = claudeProfile(directory: directory, home: home)
            let accountID = account["accountUuid"] as? String ?? ""
            let orgID = account["organizationUuid"] as? String ?? ""
            let details = [account["emailAddress"] as? String, account["organizationName"] as? String].compactMap { $0 }
            let label = (["Claude Code (\(directory.lastPathComponent))"] + details).joined(separator: " · ")
            return ClaudeAuth(token: token, source: candidate, identity: "claudeCode|\(directory.path)|\(accountID)|\(orgID)",
                              label: label, hasAccountMetadata: !accountID.isEmpty && !orgID.isEmpty,
                              plan: claudePlanName(account), organization: orgID.isEmpty ? nil : orgID)
        }
        let folder = candidate == .pi ? piAgentDirectory(environment: environment, home: home)
            : openCodeDataDirectory(environment: environment, home: home)
        guard let oauth = credentialJSON(folder.appendingPathComponent("auth.json"))?["anthropic"] as? [String: Any],
              oauth["type"] as? String == "oauth", let token = claudeOAuthToken(oauth, openCode: true) else { continue }
        return ClaudeAuth(token: token, source: candidate, identity: "\(candidate.rawValue)|\(folder.path)",
                          label: "\(candidate.rawValue) saved Claude login (account identity not reported)")
    }
    return nil
}

/// Claude Code holds a login for this profile whose access token has run out, and the means to renew it. Only the
/// presence of its renewal token is checked: renewing stays Claude Code's job. Blocking, read-only.
func claudeCodeLoginLapsed(directory: URL, now: Date = Date()) -> Bool {
    var logins = claudeKeychainServices(directory: directory).compactMap(readKeychainCredentials)
    if let oauth = credentialJSON(directory.appendingPathComponent(".credentials.json"))?["claudeAiOauth"] as? [String: Any] {
        logins.append(oauth)
    }
    return claudeCodeLoginLapsed(logins, now: now)
}

func claudeCodeLoginLapsed(_ logins: [[String: Any]], now: Date) -> Bool {
    !logins.contains { claudeOAuthToken($0, now: now) != nil }
        && logins.contains { ($0["refreshToken"] as? String)?.isEmpty == false }
}

/// The account profile Claude Code caches beside its settings: names, plan tier and ids, no tokens.
func claudeProfile(directory: URL, home: URL = ClaudePaths.home) -> [String: Any] {
    claudeProfile(at: claudeProfileURL(directory: directory, home: home))
}

func claudeProfile(at url: URL) -> [String: Any] {
    credentialJSON(url)?["oauthAccount"] as? [String: Any] ?? [:]
}

/// The default folder keeps its profile in the home folder, any other one inside itself.
func claudeProfileURL(directory: URL, home: URL = ClaudePaths.home) -> URL {
    directory.standardizedFileURL == ClaudePaths.defaultDirectory(home: home).standardizedFileURL
        ? home.appendingPathComponent(".claude.json")
        : directory.appendingPathComponent(".claude.json")
}

/// Ultra has no session limit, so its rows leave the Session window out.
func claudePlanHasSession(_ plan: String?) -> Bool { plan != "Ultra" }

/// Profile metadata only; never infer a subscription from token volume or quota percentages.
func claudePlanName(_ account: [String: Any]) -> String? {
    let type = (account["organizationType"] as? String ?? "").lowercased()
    let tier = ((account["organizationRateLimitTier"] as? String) ?? (account["userRateLimitTier"] as? String) ?? "").lowercased()
    if type.contains("enterprise") { return "Enterprise" }
    if type.contains("team") { return "Team" }
    if type.contains("ultra") || tier.contains("ultra") { return "Ultra" }
    if tier.contains("max_20x") { return "Max 20×" }
    if tier.contains("max_5x") { return "Max 5×" }
    if type.contains("max") || tier.contains("max") { return "Max" }
    if type.contains("pro") || tier.contains("pro") { return "Pro" }
    return nil
}

/// The access token while it is current. Both tools store expiry in milliseconds. Never consume their refresh tokens.
func claudeOAuthToken(_ json: [String: Any], openCode: Bool = false, now: Date = Date()) -> String? {
    if let expiry = usageNumber(json[openCode ? "expires" : "expiresAt"]),
       !expiry.isFinite || Date(timeIntervalSince1970: expiry / 1000) <= now { return nil }
    guard let token = json[openCode ? "access" : "accessToken"] as? String, !token.isEmpty else { return nil }
    return token
}

// MARK: - The endpoint

/// Sends one request. The app uses `URLSession`; tests hand back recorded answers.
protocol UsageHTTP: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionUsageHTTP: UsageHTTP {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw FetchError.badJSON }
        return (data, http)
    }
}

enum ClaudeUsageEndpoint {
    static let url = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    static func request(token: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Frog/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func fetch(token: String, http: any UsageHTTP) async throws -> Usage {
        let (data, response) = try await http.send(request(token: token))
        return try decode(data, status: response.statusCode, retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
    }

    static func decode(_ data: Data, status: Int, retryAfter: String?, now: Date = Date()) throws -> Usage {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        if status != 200 {
            let message = (json?["error"] as? [String: Any])?["message"] as? String
            throw FetchError.http(status, retryAfter: retryAfterDelay(retryAfter, now: now), message: message)
        }
        guard let json else { throw FetchError.badJSON }
        let usage = parseClaudeUsage(json)
        guard !usage.limits.isEmpty || usage.credits != nil else { throw FetchError.badJSON }
        return usage
    }
}

/// `five_hour`, `seven_day`, the model weeks, and any further `seven_day_*` or `five_hour_*` window the endpoint
/// adds, named from its key; extra usage while it is on.
func parseClaudeUsage(_ json: [String: Any]) -> Usage {
    var usage = Usage()
    let week: TimeInterval = 7 * 86_400
    var keys: [(String, String, TimeInterval)] = [
        ("five_hour", "Session", 5 * 3600),
        ("seven_day", "Week", week),
        ("seven_day_sonnet", "Week · Sonnet", week),
        ("seven_day_opus", "Week · Opus", week),
    ]
    let known = Set(keys.map { $0.0 })
    for key in json.keys.sorted() where !known.contains(key) && (key.hasPrefix("seven_day_") || key.hasPrefix("five_hour_")) {
        let weekly = key.hasPrefix("seven_day_")
        let name = String(key.dropFirst(weekly ? 10 : 10)).replacingOccurrences(of: "_", with: " ").capitalized
        keys.append((key, "\(weekly ? "Week" : "Session") · \(name)", weekly ? week : 5 * 3600))
    }
    for (key, label, window) in keys {
        guard let entry = json[key] as? [String: Any], let pct = usageNumber(entry["utilization"]),
              pct.isFinite, pct >= 0 else { continue }
        usage.limits.append(Limit(id: key, label: label, pct: pct, resetsAt: isoDate(entry["resets_at"]), window: window))
    }
    if let extra = json["extra_usage"] as? [String: Any], extra["is_enabled"] as? Bool == true,
       let used = usageNumber(extra["used_credits"]), used.isFinite {
        usage.credits = Credits(usedCents: used, limitCents: usageNumber(extra["monthly_limit"]).flatMap { $0.isFinite ? $0 : nil },
                                currency: (extra["currency"] as? String).flatMap { $0.count == 3 ? $0.uppercased() : nil })
    }
    return usage
}

// MARK: - Claude Code's own renewal and sign-in

enum ClaudeLoginRenewal: Equatable, Sendable {
    /// Nothing to renew, or no Claude Code to ask.
    case unavailable
    case renewed, failed
}

/// Renewing Claude Code's login stays Claude Code's job: Frog never uses its renewal token. When the saved login has
/// run out, Frog runs Claude Code the way its user would, with one minimal request, during which Claude Code renews
/// and saves the login itself. Nothing of the answer is kept.
enum ClaudeCodeCLI {
    static let renewalArguments = ["-p", "OK", "--model", "haiku", "--tools", "", "--no-session-persistence",
                                   "--strict-mcp-config", "--safe-mode", "--system-prompt", "Reply with OK.",
                                   "--output-format", "json"]

    /// Where its installers put it, then the search path Frog was started with, then where tool managers put it,
    /// which that path lacks when Frog was started from Finder. A relative entry of the search path is skipped.
    static func executable(home: URL = ClaudePaths.home,
                           environment: [String: String] = ProcessInfo.processInfo.environment,
                           isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        let installed = [".local/bin/claude", ".claude/local/claude"].map { home.appendingPathComponent($0).path }
            + ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        let searched = (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map { "\($0)/claude" }
        let managed = [".bun/bin/claude", ".npm-global/bin/claude", ".volta/bin/claude", ".asdf/shims/claude"]
            .map { home.appendingPathComponent($0).path }
        return (installed + searched + managed).first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    /// Only what Claude Code needs to find its own login and reach the network. Another session's host
    /// credentials, API keys or model overrides must not reach it.
    static func environment(_ inherited: [String: String], directory: URL, home: URL = ClaudePaths.home) -> [String: String] {
        let kept: Set<String> = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "SSL_CERT_FILE", "NODE_EXTRA_CA_CERTS",
                                 "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy"]
        var result = inherited.filter { kept.contains($0.key) }
        result["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        if let profile = profile(directory, home: home) { result["CLAUDE_CONFIG_DIR"] = profile }
        return result
    }

    /// Blocking; call it off the main actor. Claude Code is stopped at `deadline` seconds.
    static func renewLogin(directory: URL, deadline: TimeInterval) -> ClaudeLoginRenewal {
        guard claudeCodeLoginLapsed(directory: directory), let executable = executable() else { return .unavailable }
        let result = usageProcess(executable, arguments: renewalArguments,
                                  environment: environment(ProcessInfo.processInfo.environment, directory: directory),
                                  directory: FileManager.default.temporaryDirectory, timeout: deadline)
        // A request answered some other way, such as with an API key, renewed nothing.
        return result?.status == 0 && !claudeCodeLoginLapsed(directory: directory) ? .renewed : .failed
    }

    /// The shell command for Claude Code's own interactive sign-in to this profile.
    static func signInCommand(executable: URL, directory: URL, home: URL = ClaudePaths.home) -> String {
        let command = (profile(directory, home: home).map { ["/usr/bin/env", "CLAUDE_CONFIG_DIR=\($0)"] } ?? []) + [executable.path, "auth", "login"]
        return "exec " + command.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    }

    /// Nil for the personal profile, which Claude Code finds without being told.
    private static func profile(_ directory: URL, home: URL) -> String? {
        directory.standardizedFileURL == ClaudePaths.defaultDirectory(home: home).standardizedFileURL ? nil : directory.standardizedFileURL.path
    }
}

// MARK: - Claude Code's local /stats cache

/// A local Claude Code /stats snapshot, not an account-wide API total. Its lifetime counts include older sessions
/// outside the chart horizon and may lag current transcripts.
struct ClaudeActivity: Equatable, Sendable {
    let totalTokens: Double
    let cacheRead: Double
    let sessions: Int?
    let activeDays: Int
    let firstSession: Date?
    let lastActive: String?
    let computedThrough: String?
    let profile: String
}

func readClaudeActivity(directory: URL) -> ClaudeActivity? {
    guard let data = try? Data(contentsOf: directory.appendingPathComponent("stats-cache.json")),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return parseClaudeActivity(json, profile: directory.lastPathComponent)
}

func parseClaudeActivity(_ json: [String: Any], profile: String) -> ClaudeActivity? {
    guard let models = json["modelUsage"] as? [String: [String: Any]], !models.isEmpty else { return nil }
    func sum(_ key: String) -> Double {
        models.values.reduce(0) { total, model in
            guard let value = usageNumber(model[key]), value.isFinite, value >= 0 else { return total }
            return total + value
        }
    }
    let read = sum("cacheReadInputTokens")
    let days = Set((json["dailyActivity"] as? [[String: Any]] ?? []).compactMap { day -> String? in
        guard (usageNumber(day["messageCount"]) ?? 0) > 0 || (usageNumber(day["sessionCount"]) ?? 0) > 0 else { return nil }
        return day["date"] as? String
    })
    let sessions = usageNumber(json["totalSessions"]).flatMap { $0 >= 0 ? Int(exactly: $0) : nil }
    return ClaudeActivity(totalTokens: sum("inputTokens") + sum("outputTokens") + read + sum("cacheCreationInputTokens"),
                          cacheRead: read, sessions: sessions, activeDays: days.count,
                          firstSession: isoDate(json["firstSessionDate"]), lastActive: days.max(),
                          computedThrough: json["lastComputedDate"] as? String, profile: profile)
}
