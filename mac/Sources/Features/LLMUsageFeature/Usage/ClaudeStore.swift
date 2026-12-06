// One Claude account's limits: read its login, ask the endpoint on the polling schedule, fall back to what the
// Claude app saved, and ask Claude Code to renew a lapsed login rarely.
import Foundation
import Observation

/// How a store reads; the app's are real, tests hand in fakes.
struct ClaudeStoreIO: Sendable {
    var readAuth: @Sendable (ClaudeLoginSource, URL) -> ClaudeAuth?
    var fetchLimits: @Sendable (String) async throws -> Usage
    var readDesktop: @Sendable (URL) -> ClaudeDesktopReading?
    var renewLogin: @Sendable (URL, TimeInterval) -> ClaudeLoginRenewal
    var currentDate: @Sendable () -> Date

    static func live(http: any UsageHTTP = URLSessionUsageHTTP(), desktop: @escaping @Sendable (URL) -> ClaudeDesktopReading?) -> ClaudeStoreIO {
        ClaudeStoreIO(readAuth: { readClaudeAuth(source: $0, directory: $1) },
                      fetchLimits: { try await ClaudeUsageEndpoint.fetch(token: $0, http: http) },
                      readDesktop: desktop,
                      renewLogin: { ClaudeCodeCLI.renewLogin(directory: $0, deadline: $1) },
                      currentDate: { Date() })
    }

    /// Reads nothing and sends nothing.
    static let inert = ClaudeStoreIO(readAuth: { _, _ in nil }, fetchLimits: { _ in throw FetchError.noToken },
                                     readDesktop: { _ in nil }, renewLogin: { _, _ in .unavailable }, currentDate: { Date() })
}

@MainActor
@Observable
final class ClaudeStore {
    private(set) var usage: Usage?
    private(set) var lastGoodAt: Date?
    private(set) var lastError: String?
    private(set) var inFlight = false
    private(set) var loginSource: ClaudeLoginSource
    private(set) var authLabel: String?
    private(set) var authPlan: String?
    /// The newest reading the Claude app saved on this Mac, if any.
    private(set) var desktop: ClaudeDesktopReading?
    /// The user asked to sign in, and Frog is first finding out whether Claude Code's login can still be used or renewed.
    private(set) var checkingLogin = false
    /// The Claude account this store reads, when Frog shows each account on its own. Nil for the one account Frog
    /// reads otherwise, through the login source and folder chosen on the page.
    let account: ClaudeAccount?
    private(set) var configDirectory: URL
    /// Stores of several accounts start a little apart, so their first requests do not arrive together. Only the
    /// first start sets that time: a store started again after a pause keeps it.
    @ObservationIgnored var startDelay: TimeInterval = 0
    @ObservationIgnored private var startedBefore = false
    /// Told when the account the Claude app's folder is signed in to is no longer the one it was, or the Claude
    /// Code folder holds a new login of another account than when it was matched.
    @ObservationIgnored var onOrganizationChange: (() -> Void)?

    @ObservationIgnored private let local: UsageLocalStore
    @ObservationIgnored private let pollingKey: String
    @ObservationIgnored private var polling: ClaudePollingState
    var nextFetchAt: Date { polling.nextFetchAt }
    /// Claude Code rewrites the Keychain item when it refreshes the token. A read that lands in that window finds
    /// nothing, so the last token seen is used. In memory only.
    @ObservationIgnored private var cachedToken: String?
    @ObservationIgnored private var loginGeneration = 0
    @ObservationIgnored private let io: ClaudeStoreIO
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var desktopRead: Task<Void, Never>?
    /// Claude Code's run that renews its login. A poll and a sign-in share it, so Claude Code never runs twice at once.
    @ObservationIgnored private var renewal: Task<ClaudeLoginRenewal, Never>?
    /// A poll renews in the background; someone waiting to sign in has Terminal's sign-in to fall back on.
    static let renewalDeadline: TimeInterval = 90
    static let signInRenewalDeadline: TimeInterval = 30
    /// How often the schedule is looked at; it decides whether a request goes out.
    static let tickInterval: Duration = .seconds(15)
    /// The last check found no login at all, as opposed to a request that failed.
    private(set) var missingLogin = false
    /// The user was sent to sign in: look for the new login often, and leave Claude Code alone.
    @ObservationIgnored private var awaitingLoginUntil: Date?
    private var awaitingLogin: Bool { awaitingLoginUntil.map { io.currentDate() < $0 } ?? false }
    @ObservationIgnored private(set) var active = false
    @ObservationIgnored private var fetchesFrom = Date.distantPast
    @ObservationIgnored private var delayedStart: Task<Void, Never>?
    @ObservationIgnored private var knownOrganization: String?
    @ObservationIgnored private var knownProfileOrganization: String?

    /// The one account, read through `loginSource` and `directory`.
    init(loginSource: ClaudeLoginSource, directory: URL, local: UsageLocalStore, io: ClaudeStoreIO) {
        account = nil
        self.loginSource = loginSource
        configDirectory = directory
        self.local = local
        self.io = io
        pollingKey = ClaudePollingState.defaultsKey
        polling = ClaudePollingState.restored(local.state.polling[pollingKey], now: io.currentDate())
        adoptSaved()
    }

    /// One of several Claude accounts: its own Claude Code login, its own Claude app folder and its own request gate.
    /// An account known only from the Claude app reads that app's file and sends nothing.
    init(account: ClaudeAccount, local: UsageLocalStore, io: ClaudeStoreIO) {
        self.account = account
        loginSource = account.codeFolder == nil ? .claudeDesktop : .automatic
        configDirectory = account.codeFolder ?? account.appFolder ?? URL(fileURLWithPath: account.slotPath)
        self.local = local
        self.io = io
        pollingKey = account.pollingKey
        knownOrganization = account.appFolder == nil ? nil : account.organization
        knownProfileOrganization = account.profileOrganization
        polling = ClaudePollingState.restored(local.state.polling[pollingKey], now: io.currentDate())
        adoptSaved()
    }

    private func adoptSaved() {
        usage = polling.usage
        lastGoodAt = polling.lastGoodAt
        lastError = polling.lastFailure
        authLabel = polling.authLabel
        authPlan = polling.authPlan
    }

    private func save() {
        let state = polling, key = pollingKey
        local.update { $0.polling[key] = state }
    }

    func start() {
        guard !active else { return }
        active = true
        if !startedBefore { fetchesFrom = io.currentDate().addingTimeInterval(startDelay) }
        startedBefore = true
        let delay = max(0, fetchesFrom.timeIntervalSince(io.currentDate()))
        tick()
        if delay > 0 {
            delayedStart = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tickInterval, tolerance: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
    }

    /// The saved state again, after another store of the same account saved its own.
    func reloadPolling() {
        guard !active else { return }
        polling = ClaudePollingState.restored(local.state.polling[pollingKey], now: io.currentDate())
        adoptSaved()
    }

    func stop() {
        active = false
        loginGeneration += 1
        delayedStart?.cancel(); delayedStart = nil
        ticker?.cancel(); ticker = nil
        request?.cancel(); request = nil
        desktopRead?.cancel(); desktopRead = nil
        renewal?.cancel(); renewal = nil
        if inFlight { inFlight = false }
        cachedToken = nil
        awaitingLoginUntil = nil
        if checkingLogin { checkingLogin = false }
    }

    /// Fetch if the schedule says so. The timer, popup opens and the Refresh button all go through here, so none of
    /// them can exceed the current cadence. The Claude app's saved reading is a small local file, looked at every
    /// time and read again once it has changed.
    func tick() {
        guard active else { return }
        refreshDesktop()
        let now = io.currentDate()
        if loginSource != .claudeDesktop, now >= nextFetchAt, now >= fetchesFrom { fetch() }
    }

    private func refreshDesktop() {
        // An account known only from its Claude Code login has no Claude app folder to look in.
        guard desktopRead == nil, account == nil || account?.appFolder != nil else { return }
        let generation = loginGeneration, directory = account?.appFolder ?? configDirectory, reader = io.readDesktop
        desktopRead = Task {
            let reading = try? await usageWork { reader(directory) }
            guard !Task.isCancelled, generation == loginGeneration else { return }
            desktopRead = nil
            guard reading != desktop else { return }
            desktop = reading
            guard account != nil, let organization = reading?.organization else { return }
            defer { knownOrganization = organization }
            // The folder is signed in to another account now: what was read with the old one's login belongs to it.
            if let known = knownOrganization, known != organization {
                clearSelectedLogin()
                onOrganizationChange?()
            }
        }
    }

    func setLoginSource(_ source: ClaudeLoginSource) {
        guard account == nil, source != loginSource else { return }
        loginSource = source
        clearSelectedLogin()
    }

    func setConfigDirectory(_ directory: URL) {
        guard account == nil, directory.standardizedFileURL != configDirectory.standardizedFileURL else { return }
        configDirectory = directory.standardizedFileURL
        clearSelectedLogin()
    }

    private func clearSelectedLogin() {
        loginGeneration += 1
        request?.cancel(); request = nil
        if inFlight { inFlight = false }
        desktopRead?.cancel(); desktopRead = nil
        renewal?.cancel(); renewal = nil
        cachedToken = nil
        polling.clearReading()
        usage = nil; lastGoodAt = nil; lastError = nil; authLabel = nil; authPlan = nil; missingLogin = false
        save()
        tick()
    }

    /// The user asked to sign in to Claude Code. Reports whether that is really needed: a login that is current, or
    /// that Claude Code can still renew, is simply used. Asking again while this is being checked does nothing.
    func beginSignIn() async -> Bool {
        guard active, !checkingLogin else { return false }
        // An account known only from the Claude app has no Claude Code folder to look in yet.
        if let account, account.codeFolder == nil { return true }
        checkingLogin = true
        defer { checkingLogin = false }
        // Set before the first suspension, so a check already under way starts no second renewal.
        awaitingLoginUntil = io.currentDate().addingTimeInterval(600)
        let generation = loginGeneration, directory = configDirectory, reader = io.readAuth, underWay = renewal
        guard var usable = try? await usageWork({ reader(.claudeCode, directory) != nil }),
              active, generation == loginGeneration else { return false }
        if !usable {
            let result: ClaudeLoginRenewal
            if let underWay { result = await underWay.value } else { result = await renew(directory, deadline: Self.signInRenewalDeadline) }
            if result == .renewed {
                guard let found = try? await usageWork({ reader(.claudeCode, directory) != nil }) else { return false }
                usable = found
            }
        }
        guard active, generation == loginGeneration else { return false }
        if usable { awaitingLoginUntil = nil }
        // The last check found no login and sent nothing, so looking again now costs no request.
        if missingLogin { polling.retry(at: io.currentDate()) }
        // Automatic stays with the tool it resolved; let it find Claude Code's login instead.
        if loginSource == .automatic, let pinned = polling.authSource, pinned != .claudeCode { clearSelectedLogin() } else { save(); tick() }
        return !usable
    }

    /// Joins the renewal under way, or starts one. Only the run that started it records the result.
    private func renew(_ directory: URL, deadline: TimeInterval) async -> ClaudeLoginRenewal {
        if let renewal { return await renewal.value }
        let generation = loginGeneration, run = io.renewLogin
        let task = Task { (try? await usageWork { run(directory, deadline) }) ?? .failed }
        renewal = task
        let result = await task.value
        guard generation == loginGeneration else { return result }
        renewal = nil
        polling.renewalEnded(result, at: io.currentDate())
        return result
    }

    /// Limits cannot be read until the user signs in to Claude Code: its login is missing or can no longer be
    /// renewed, and the Claude app has saved nothing recent to show instead.
    var needsClaudeCodeLogin: Bool {
        let current = reading().map { $0.source == .desktop && io.currentDate().timeIntervalSince($0.at) <= ClaudeDesktopUsage.freshness } ?? false
        switch loginSource {
        case .opencode, .pi: return false
        case .claudeDesktop: return !current
        case .automatic, .claudeCode: return missingLogin && !current
        }
    }

    enum ReadingSource: Sendable { case account, desktop }
    struct Reading: Sendable {
        let usage: Usage
        let source: ReadingSource
        let at: Date
    }

    /// The reading on display: the selected login's, the Claude app's, or under Automatic the newer of the two. A
    /// saved reading stays until its window renews, for a day at most. Renewed windows are unknown, not a zero.
    func reading(now: Date? = nil) -> Reading? {
        let now = now ?? io.currentDate()
        let saved = desktop.flatMap { reading in
            reading.usage(at: now).map { Reading(usage: withAccountRenewals($0, reading: reading, now: now), source: .desktop, at: reading.observedAt) }
        }
        if loginSource == .claudeDesktop { return saved }
        var fromAccount: Reading?
        if var usage, let at = lastGoodAt, now.timeIntervalSince(at) <= 86_400 {
            usage.limits = usage.limits.filter { $0.resetsAt.map { $0 > now } ?? (now.timeIntervalSince(at) <= 3600) }
            if !usage.limits.isEmpty || usage.credits != nil { fromAccount = Reading(usage: usage, source: .account, at: at) }
        }
        guard loginSource == .automatic, let saved else { return fromAccount }
        guard let fromAccount, fromAccount.at >= saved.at else { return saved }
        return fromAccount
    }

    func displayUsage(now: Date? = nil) -> Usage? { reading(now: now)?.usage }

    /// The Claude app's file has no renewal times. The same account's last endpoint reading does, and they still
    /// hold while that window has not renewed.
    private func withAccountRenewals(_ usage: Usage, reading: ClaudeDesktopReading, now: Date) -> Usage {
        guard let organization = reading.organization, !organization.isEmpty,
              polling.authIdentity?.hasSuffix("|\(organization)") == true, let known = self.usage else { return usage }
        var usage = usage
        usage.limits = usage.limits.map { limit in
            guard limit.resetsAt == nil, let renewal = known.limits.first(where: { $0.id == limit.id })?.resetsAt,
                  renewal > now else { return limit }
            return Limit(id: limit.id, label: limit.label, pct: limit.pct, resetsAt: renewal, window: limit.window)
        }
        return usage
    }

    private func fetch() {
        guard !inFlight, polling.begin(at: io.currentDate()) else { return }
        inFlight = true
        // Save the request gate before starting, so quitting and relaunching cannot bypass it.
        save()
        let generation = loginGeneration
        // One of several accounts reads only its own Claude Code login: OpenCode and Pi name no account.
        let source: ClaudeLoginSource = account != nil ? .claudeCode : loginSource == .automatic ? polling.authSource ?? .automatic : loginSource
        let directory = configDirectory, reader = io.readAuth, fetchLimits = io.fetchLimits
        request = Task {
            defer {
                if generation == loginGeneration { save(); inFlight = false }
            }
            do {
                // Pin Automatic to its resolved tool after a successful read. A temporary Keychain failure must not
                // silently select someone else's OpenCode or Pi login.
                var auth = try await usageWork { reader(source, directory) }
                guard active, !Task.isCancelled, generation == loginGeneration else { return }
                // A login that ran out is Claude Code's to renew. Ask it to, rarely, and look again.
                if auth == nil, source == .automatic || source == .claudeCode, !awaitingLogin,
                   polling.beginRenewal(at: io.currentDate()) {
                    save()
                    let renewal = await renew(directory, deadline: Self.renewalDeadline)
                    guard active, !Task.isCancelled, generation == loginGeneration else { return }
                    // Unlike a Keychain item caught mid-rewrite, this login is known to be over.
                    if renewal != .unavailable { cachedToken = nil }
                    if renewal == .renewed {
                        auth = try await usageWork { reader(source, directory) }
                        guard active, !Task.isCancelled, generation == loginGeneration else { return }
                    }
                }
                if let auth {
                    // An unchanged token is the same login. A profile beside it that names another account was
                    // rewritten by another session sharing the folder, and says nothing about this login.
                    let sameLogin = cachedToken == auth.token
                    if !auth.hasAccountMetadata, !sameLogin {
                        // These tools don't report account IDs. A replaced token could mean a refresh or an account
                        // switch: don't reuse its old limits, also across launches.
                        polling.clearReading()
                    }
                    if !sameLogin || polling.authIdentity == auth.identity {
                        polling.selectIdentity(auth)
                        usage = polling.usage; lastGoodAt = polling.lastGoodAt
                        authLabel = auth.label
                        authPlan = auth.plan
                    }
                    cachedToken = auth.token
                    // Which folders are one account was decided by the account this profile named then.
                    if account != nil, !sameLogin, auth.organization != knownProfileOrganization {
                        knownProfileOrganization = auth.organization
                        onOrganizationChange?()
                    }
                }
                guard let token = cachedToken else { throw FetchError.noToken }
                let fresh = try await fetchLimits(token)
                guard active, !Task.isCancelled, generation == loginGeneration else { return }
                polling.succeeded(fresh, at: io.currentDate())
                usage = fresh
                lastGoodAt = polling.lastGoodAt
                lastError = nil; missingLogin = false; awaitingLoginUntil = nil
            } catch {
                guard active, !Task.isCancelled else { return }
                guard generation == loginGeneration else {
                    // Throttling belongs to the global gate, even after selecting a new login.
                    if let failure = error as? FetchError, failure.isTransient { polling.failed(failure, at: io.currentDate()); save() }
                    return
                }
                if case FetchError.http(401, _, _) = error { cachedToken = nil }
                lastError = error.localizedDescription
                polling.failed(error, at: io.currentDate())
                if case FetchError.noToken = error {
                    missingLogin = true
                    // Nothing was sent, so the request cadence learned from throttling does not apply.
                    polling.retry(at: io.currentDate().addingTimeInterval(awaitingLogin ? 10 : 60))
                } else {
                    missingLogin = false
                }
            }
        }
    }

    /// The plan the reading on display belongs to.
    var plan: String? { reading()?.source == .desktop ? desktop?.plan : authPlan }

    /// Nil while the reading on display is current.
    var warning: String? {
        guard let shown = reading() else { return lastError != nil || loginSource == .claudeDesktop ? status : nil }
        switch shown.source {
        case .desktop: return io.currentDate().timeIntervalSince(shown.at) > ClaudeDesktopUsage.freshness ? status : nil
        case .account: return lastError == nil ? nil : status
        }
    }

    /// The Claude app checks its limits only while its menu bar icon is on, and pauses a day after that icon was
    /// last opened. A login Frog can check with is the dependable source.
    private let signInHint = "The Claude app saves its limits only while its menu bar icon is on and was opened recently. Sign in to Claude Code and Frog checks them itself."

    var status: String {
        if checkingLogin { return "Checking Claude Code’s login…" }
        if let shown = reading(), shown.source == .desktop {
            let fresh = io.currentDate().timeIntervalSince(shown.at) <= ClaudeDesktopUsage.freshness
            return "Saved by the Claude app at \(dayClockForStatus(shown.at))."
                + (fresh ? "" : needsClaudeCodeLogin ? " \(signInHint)" : lastError.map { " Couldn’t refresh from your account: \($0)." } ?? "")
        }
        if loginSource == .claudeDesktop { return "No current reading from the Claude app. \(signInHint)" }
        if missingLogin, !inFlight, loginSource == .automatic || loginSource == .claudeCode {
            return "Claude Code is not signed in on this Mac, or its login can no longer be renewed. Sign in to Claude Code and Frog checks your limits itself."
                + (lastGoodAt.map { " Last account check: \(dayClockForStatus($0))." } ?? "")
        }
        var text: String
        if inFlight { text = "Refreshing…" }
        else if lastError == "rate limited" {
            text = "Anthropic’s usage endpoint is throttling checks (HTTP 429). This is not your session or weekly limit."
            if let at = lastGoodAt {
                text += displayUsage() == nil ? " Current limits are unknown. Last successful check: \(resetClock(at))." : " Showing saved limits from \(resetClock(at))."
            }
        }
        else if let error = lastError, let at = lastGoodAt { text = "Couldn’t refresh: \(error). Last successful check: \(resetClock(at))." }
        else if let error = lastError { text = "Couldn’t load usage: \(error)." }
        else if let at = lastGoodAt, displayUsage() == nil { text = "Current limits are unknown. Last successful check: \(resetClock(at))." }
        else if let at = lastGoodAt { text = "Updated \(dayClockForStatus(at))" }
        else { text = "Loading…" }
        if lastError != nil, !inFlight {
            if let at = polling.lastAttemptAt { text += " Last attempt: \(dayClockForStatus(at))." }
            text += " Next automatic check: \(resetClock(nextFetchAt))."
        } else if usage == nil, !inFlight, io.currentDate() < nextFetchAt {
            text += " Waiting for the saved request cooldown until \(resetClock(nextFetchAt))."
        }
        return text
    }

    private func dayClockForStatus(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? clock(date) : resetClock(date)
    }
}
