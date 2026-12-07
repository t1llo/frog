// What every LLM usage surface reads: the Claude limits (one account or each), the ChatGPT limits, and the token
// activity, with the choices that pick among them.
import Foundation
import Observation
import FrogCore
import FrogStorage

/// Everything the model reads with. The app's reads this Mac; a fixture reads folders of a test and never a login.
struct LLMUsageEnvironment: Sendable {
    var home: URL
    var environment: [String: String]
    var folders: UsageLogFolders
    var openLog: @Sendable () async throws -> any UsageLogDatabase
    var scanPersistence: any ScanStatePersistence
    var claudeIO: ClaudeStoreIO
    /// The I/O of one Claude account's store, handed its Claude Code profile files.
    var accountIO: @Sendable ([URL]) -> ClaudeStoreIO
    var codexLive: CodexLiveIO?
    var clock: @Sendable () -> Date = { UsageClock.now }

    static func live(storage: StorageProvider) -> LLMUsageEnvironment {
        let home = ClaudePaths.home, environment = ProcessInfo.processInfo.environment
        let folders = UsageLogFolders.live(environment: environment, home: home)
        let http = URLSessionUsageHTTP()
        let desktopFiles = ClaudeDesktopFiles()
        return LLMUsageEnvironment(
            home: home, environment: environment, folders: folders,
            openLog: { try await storage.usage() },
            scanPersistence: ScanStateFolder.standard(),
            claudeIO: .live(http: http, desktop: { readClaudeDesktop(home: home, directory: $0, files: desktopFiles) }),
            accountIO: { profiles in
                let files = ClaudeDesktopFiles()
                return .live(http: http, desktop: { readClaudeDesktop(folder: $0, profiles: profiles, files: files) })
            },
            codexLive: .live(folders: folders, http: http))
    }

    /// The logs of `claude`, `codex`, `opencode` and `pi` under `root`; no login is read and nothing is sent.
    static func fixture(_ root: URL, log: @escaping @Sendable () async throws -> any UsageLogDatabase,
                        codexLive: CodexLiveIO? = nil, claudeIO: ClaudeStoreIO = .inert) -> LLMUsageEnvironment {
        LLMUsageEnvironment(home: root, environment: [:], folders: .fixture(root), openLog: log,
                            scanPersistence: ScanStateMemory(), claudeIO: claudeIO, accountIO: { _ in claudeIO }, codexLive: codexLive)
    }
}

/// The places that show usage on screen.
enum UsagePresenter: Hashable, Sendable { case page, popup, menuTab }

@MainActor
@Observable
final class LLMUsageModel {
    let settings: SettingsBox<LLMUsageSettings>
    @ObservationIgnored let local: UsageLocalStore
    /// The one Claude account Frog reads while it does not show each account.
    let claude: ClaudeStore
    /// Every Claude account on this Mac; it only looks for them while the switch is off.
    let accountsModel: ClaudeAccountsModel
    let tokens: TokenModel
    private(set) var active = false
    @ObservationIgnored private let environment: LLMUsageEnvironment
    @ObservationIgnored private var presenters: Set<UsagePresenter> = []
    @ObservationIgnored private var visibleTicker: Task<Void, Never>?
    @ObservationIgnored private var lastShownRefresh = Date.distantPast
    /// The settings as last applied to the stores.
    @ObservationIgnored private var applied: LLMUsageSettings
    /// Called when the first surface appears (true) or the last one goes (false).
    @ObservationIgnored var onPresentedChange: ((Bool) -> Void)?
    /// Opening a popup shows the last reading at once; a refresh starts only when it is older than this.
    static let openRefreshAge: TimeInterval = 45
    /// While something shows the readings, they are looked at this often (each source keeps its own gate).
    static let visibleRefresh: Duration = .seconds(10)

    init(settings: SettingsBox<LLMUsageSettings>, local: UsageLocalStore, environment: LLMUsageEnvironment) {
        self.settings = settings
        self.local = local
        self.environment = environment
        applied = settings.value.validated
        let directory = ClaudePaths.directory(configured: local.state.claudeFolder, environment: environment.environment)
        let source = ClaudeLoginSource(rawValue: settings.value.loginSource) ?? .automatic
        claude = ClaudeStore(loginSource: source, directory: directory, local: local, io: environment.claudeIO)
        let accountIO = environment.accountIO
        accountsModel = ClaudeAccountsModel(
            local: local, home: environment.home, environment: environment.environment,
            chosenFolder: { [local] in local.state.claudeFolder },
            makeStore: { account, delay in
                let store = ClaudeStore(account: account, local: local, io: accountIO([account.profileFile].compactMap { $0 }))
                store.startDelay = delay
                return store
            })
        tokens = TokenModel(openLog: environment.openLog, folders: environment.folders, claudeDirectory: directory,
                            scanPersistence: environment.scanPersistence, live: environment.codexLive, clock: environment.clock)
        // While each account is shown, the activity also counts the calls in their Claude Code folders.
        accountsModel.onFoldersChange = { [weak tokens] in tokens?.setClaudeAccountFolders($0) }
    }

    var preferences: LLMUsageSettings { settings.value }

    // MARK: Lifecycle

    func setActive(_ on: Bool) {
        guard on != active else { return }
        active = on
        if on {
            updateClaudeAccounts()
            if !accountsModel.enabled { claude.start() }
            accountsModel.start()
            tokens.start()
        } else {
            claude.stop(); accountsModel.stop(); tokens.stop()
        }
        updateVisiblePolling()
    }

    /// The Refresh button: also looks for Claude accounts again, and reads the logs now.
    func refresh() {
        guard active else { return }
        accountsModel.detect()
        refreshShown(force: true)
    }

    private func refreshShown(force: Bool = false) {
        guard active else { return }
        lastShownRefresh = Date()
        claude.tick()
        accountsModel.tick()
        // Only Refresh bypasses the scan gate; the timed refresh keeps its minute.
        tokens.refresh(forceLocal: force)
    }

    /// Visible readings update promptly; cloud polling keeps its own cooldowns.
    func setPresented(_ presented: Bool, for presenter: UsagePresenter) {
        guard presented != presenters.contains(presenter) else { return }
        let was = isPresented
        if presented { presenters.insert(presenter) } else { presenters.remove(presenter) }
        tokens.setShown(!presenters.isEmpty)
        if presented || presenters.isEmpty { updateVisiblePolling() }
        if isPresented != was { onPresentedChange?(isPresented) }
    }

    var isPresented: Bool { !presenters.isEmpty }

    private func updateVisiblePolling() {
        visibleTicker?.cancel(); visibleTicker = nil
        guard active, !presenters.isEmpty else { return }
        if Date().timeIntervalSince(lastShownRefresh) > Self.openRefreshAge { refreshShown() }
        visibleTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.visibleRefresh, tolerance: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.refreshShown()
            }
        }
    }

    /// Stops everything; the model holds nothing running after it.
    func shutdown() {
        setActive(false)
        visibleTicker?.cancel(); visibleTicker = nil
        presenters = []
    }

    // MARK: Choices

    /// A choice made on a surface; saved, then applied like any other change of the settings.
    func update(_ change: (inout LLMUsageSettings) -> Void) {
        var next = settings.value
        change(&next)
        next = next.validated
        if next != settings.value { settings.value = next }
        settingsChanged()
    }

    /// Applies what changed since the settings were last applied, wherever the change came from.
    func settingsChanged() {
        let next = settings.value.validated
        let before = applied
        applied = next
        if before.loginSource != next.loginSource, let source = ClaudeLoginSource(rawValue: next.loginSource), source != claude.loginSource {
            claude.setLoginSource(source)
        }
        if before.claudeAccounts != next.claudeAccounts { updateClaudeAccounts() }
    }

    func selectProvider(_ provider: String) { update { $0.provider = provider } }

    var providers: [String] { LLMUsageSettings.providers }
    var ranges: [String] { preferences.provider == "OpenAI" ? ["7d", "30d"] : LLMUsageSettings.ranges }
    var loginSource: String { claude.loginSource.rawValue }
    var accountLabel: String? { primary.authLabel }
    var claudeConfigDirectory: URL { claude.configDirectory }

    /// The Claude Code folder for the one account's login and lifetime stats; reading it means reading Claude Code.
    func selectClaudeConfigDirectory(_ directory: URL) {
        let directory = directory.standardizedFileURL
        local.update { $0.claudeFolder = directory.path }
        claude.setConfigDirectory(directory)
        tokens.setClaudeDirectory(directory)
        update { $0.loginSource = ClaudeLoginSource.claudeCode.rawValue }
    }

    /// Each account's store takes over from the one store, which shares the default account's saved request gate,
    /// so only one of them runs at a time.
    private func updateClaudeAccounts() {
        let on = preferences.claudeAccounts
        guard on != accountsModel.enabled else { return }
        if on { claude.stop() }
        accountsModel.setEnabled(on)
        if !on {
            claude.reloadPolling()
            if active { claude.start() }
        }
    }

    /// The store the single-account surfaces read: while each account is shown, the default account's.
    private var primary: ClaudeStore {
        guard accountsModel.enabled else { return claude }
        let accounts = accountsModel.accounts
        guard let account = accounts.first(where: { $0.pollingKey == ClaudePollingState.defaultsKey }) ?? accounts.first,
              let store = accountsModel.stores[account.id] else { return claude }
        return store
    }

    // MARK: Limits

    func windows(provider: String, now: Date = UsageClock.now) -> [UsageWindow] {
        let isClaude = provider == Provider.claude.rawValue
        let source = isClaude ? primary.displayUsage(now: now) : tokens.codexLimits?.current(now: now)
        return Self.windows(source, claude: isClaude, plan: isClaude ? primary.plan : nil, now: now)
    }

    static func windows(_ source: Usage?, claude: Bool, plan: String?, now: Date) -> [UsageWindow] {
        let session = !claude || claudePlanHasSession(plan)
        var windows = (source?.limits ?? []).filter { ($0.resetsAt.map { $0 > now } ?? true) && (session || !$0.id.hasPrefix("five_hour")) }.map {
            UsageWindow(id: $0.id, title: $0.label, percentage: $0.pct, resetsAt: $0.resetsAt, duration: $0.window)
        }
        // A Claude plan always has a session and a week. A session that renewed after the last reading keeps its
        // row, marked unknown, instead of leaving the week on its own.
        if claude, session, !windows.isEmpty, !windows.contains(where: { $0.id == "five_hour" }) {
            windows.insert(UsageWindow(id: "five_hour", title: "Session", percentage: .nan, resetsAt: nil, duration: 5 * 3600), at: 0)
        }
        return windows
    }

    /// The status while Frog reads no limits and has none to show: short, one clause.
    static let notReading = "Not reading limits now"
    static let newestCodex = "Newest available plan limits"

    func status(provider: String) -> String {
        if !active, windows(provider: provider).isEmpty { return Self.notReading }
        if provider == Provider.claude.rawValue { return primary.status }
        if let error = tokens.liveError { return error }
        if tokens.checkingLive { return "Refreshing plan limits…" }
        if let limits = tokens.codexLimits, limits.current(now: UsageClock.now).limits.isEmpty, limits.credits == nil {
            return "Current limits are unknown. Last reading: \(resetClock(limits.asOf))."
        }
        return tokens.codexLimits == nil ? "Sign in to Codex or OpenCode to read plan limits." : Self.newestCodex
    }

    func planWarning(provider: String) -> String? {
        provider == Provider.claude.rawValue ? primary.warning : tokens.liveError
    }

    func credits(provider: String) -> String? {
        if provider == Provider.claude.rawValue {
            guard let extra = extraUsage(provider: provider) else { return nil }
            return "Extra usage: \(extra.used)" + (extra.limit.map { " of \($0)" } ?? "")
        }
        return tokens.codexCredits.map { "Additional usage: \($0.displayBalance) credits" }
    }

    /// Claude's extra usage this month, only while it is enabled.
    func extraUsage(provider: String) -> UsageExtra? {
        guard provider == Provider.claude.rawValue, let credits = primary.displayUsage()?.credits else { return nil }
        let fraction = credits.limitCents.flatMap { $0 > 0 && credits.usedCents.isFinite ? min(1, max(0, credits.usedCents / $0)) : nil }
        return UsageExtra(used: money(credits.usedCents, currency: credits.currency),
                          limit: credits.limitCents.map { money($0, currency: credits.currency) }, fraction: fraction)
    }

    func planName(provider: String) -> String? {
        if provider == Provider.claude.rawValue { return primary.plan }
        guard provider == Provider.openai.rawValue, let plan = tokens.codexLimits?.plan, !plan.isEmpty else { return nil }
        return Self.chatGPTPlanName(plan)
    }

    static func chatGPTPlanName(_ plan: String) -> String {
        switch plan {
        case "prolite": "Pro Lite"
        case "promax": "Pro Max"
        case "edu_plus": "Edu Plus"
        case "edu_pro": "Edu Pro"
        case let value where value.contains("business"): "Business"
        case let value where value.hasPrefix("ent"): "Enterprise"
        default: plan.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    func planSource(provider: String) -> String? {
        if provider == Provider.claude.rawValue { return primary.reading().map { $0.source == .desktop ? "Claude app" : "Anthropic account" } }
        guard let limits = tokens.codexLimits else { return nil }
        return limits.live ? "OpenAI account" : "Local Codex log"
    }

    func planUpdatedAt(provider: String) -> Date? {
        provider == Provider.claude.rawValue ? primary.reading()?.at ?? primary.lastGoodAt : tokens.codexLimits?.asOf
    }

    /// Claude limits cannot be read until the user signs in to Claude Code.
    var needsClaudeSignIn: Bool {
        let store = primary
        if let account = store.account, account.codeFolder == nil { return false }
        return active && store.needsClaudeCodeLogin
    }

    var checkingClaudeSignIn: Bool { primary.checkingLogin }

    /// The shell command for Claude Code's own sign-in; nil when Claude Code is not installed.
    var claudeSignInCommand: String? {
        ClaudeCodeCLI.executable(home: environment.home, environment: environment.environment)
            .map { ClaudeCodeCLI.signInCommand(executable: $0, directory: primary.configDirectory, home: environment.home) }
    }

    /// The user asked to sign in. The result says whether they still have to.
    func beginClaudeSignIn() async -> Bool {
        if !accountsModel.enabled, claude.loginSource == .claudeDesktop { update { $0.loginSource = ClaudeLoginSource.automatic.rawValue } }
        return await primary.beginSignIn()
    }

    // MARK: Activity

    func chart(provider: String, range: String, metric: String) -> UsageChart {
        let metric = TokenMetric(rawValue: metric) ?? .cost
        // The account counts by UTC day. Until it answers, only this Mac's logs are shown, by its own days.
        let account = provider == Provider.openai.rawValue && tokens.activity != nil
        let range = provider == Provider.openai.rawValue && range == "24h" ? TokenRange.week : TokenRange(rawValue: range) ?? .week
        let summary = tokens.summary(Provider(rawValue: provider) ?? .claude, account: account, range: range, metric: metric)
        return UsageChart(points: summary.buckets.map { UsageChartPoint(date: $0.start, value: $0.value) },
                          models: summary.byModel.map { UsageTotal(name: $0.name, value: $0.value) },
                          total: metric.format(summary.totals[metric] ?? 0), unpricedModels: summary.unpriced.sorted(),
                          sources: summary.bySource.map { UsageTotal(name: $0.name, value: $0.value) },
                          totalTokens: summary.totalTokens,
                          totals: TokenMetric.allCases.map { UsageMetricTotal(name: $0.rawValue, label: $0.label, value: summary.totals[$0] ?? 0) },
                          range: range.rawValue, account: account)
    }

    var loaded: Bool { tokens.loaded }
    var readingOlderActivity: Bool { tokens.readingOlder }
    var activityWarning: String? { tokens.activityWarning ?? tokens.storageError }
    var hasAccountActivity: Bool { tokens.activity != nil }
    var accountEstimateBasis: String { tokens.mixFromLogs ? "this Mac’s token mix" : "a typical Codex token mix" }

    func lifetime(provider: String) -> UsageLifetime? {
        provider == Provider.claude.rawValue ? tokens.claudeActivity.map(UsageLifetime.init) : tokens.activity.map(UsageLifetime.init)
    }

    var planHistory: [PlanPeriod] { tokens.planHistory?.periods ?? [] }
    var planHistoryUpdatedAt: Date? { tokens.planHistory?.asOf }

    func format(_ value: Double, metric: String) -> String { (TokenMetric(rawValue: metric) ?? .cost).format(value) }

    /// Chart scale labels: whole dollars lose their cents, "$100" instead of "$100.00".
    func axisLabel(_ value: Double, metric: String) -> String {
        let metric = TokenMetric(rawValue: metric) ?? .cost
        guard metric == .cost, value < 1000, value == value.rounded() else { return metric.format(value) }
        return String(format: "$%.0f", value)
    }

    /// Shown in place of plan windows: the selected period and its API-equivalent value, from 50 cents.
    func estimate(provider: String) -> (range: String, value: String)? {
        let chart = chart(provider: provider, range: preferences.range, metric: TokenMetric.cost.rawValue)
        guard chart.hasActivity, let cost = chart.totals.first(where: { $0.name == TokenMetric.cost.rawValue })?.value, cost >= 0.5 else { return nil }
        return (chart.range, axisLabel(cost.rounded(), metric: TokenMetric.cost.rawValue))
    }
}

// MARK: - Several Claude accounts

extension LLMUsageModel {
    /// The limit windows an account's row shows, in this order.
    static let accountWindowIDs = ["five_hour", "seven_day", "seven_day_sonnet", "seven_day_opus"]

    var claudeAccountsEnabled: Bool { accountsModel.enabled }

    /// Each account and its reading, in slot order; empty while the switch is off.
    func accounts(now: Date = UsageClock.now) -> [UsageAccountSummary] {
        guard accountsModel.enabled else { return [] }
        let model = accountsModel
        return model.accounts.map { account in
            let store = model.stores[account.id], label = model.label(account)
            let reading = store?.reading(now: now)
            let windows = Self.windows(reading?.usage, claude: true, plan: store?.plan, now: now).filter { Self.accountWindowIDs.contains($0.id) }
            return UsageAccountSummary(
                id: account.id, label: label, shortLabel: ClaudeAccountLabels.shortLabel(label), windows: windows,
                plan: store?.plan, sources: sources(of: account), age: reading?.at,
                readingSource: reading.map { $0.source == .desktop ? "Claude app" : "Anthropic account" },
                stale: reading.map { now.timeIntervalSince($0.at) > ClaudeDesktopUsage.freshness } ?? true,
                status: store?.status, included: model.isIncluded(account),
                needsLiveSetup: model.needsLiveSetup(account, now: now), mergedNote: account.mergedDescription,
                // A login that is gone is worth saying also before the first reading.
                warning: store.flatMap { $0.warning ?? ($0.needsClaudeCodeLogin ? $0.status : nil) },
                needsSignIn: active && account.codeFolder != nil && store?.needsClaudeCodeLogin == true,
                checkingSignIn: store?.checkingLogin ?? false)
        }
    }

    /// The accounts the popup and menu bar show one by one or combined: only while Frog reads each and finds two.
    func shownAccounts(now: Date = UsageClock.now) -> [UsageAccountSummary] {
        guard preferences.provider == Provider.claude.rawValue, accountsModel.enabled else { return [] }
        let accounts = accounts(now: now)
        return accounts.count >= 2 ? accounts : []
    }

    /// Session, Week and the model weeks over the included accounts, for each kind any of them has.
    func combinedWindows(now: Date = UsageClock.now) -> [ClaudeAccountsCombination.Combined] {
        let accounts = accounts(now: now)
        let inputs = accounts.map { ClaudeAccountsCombination.Account(label: $0.label, included: $0.included, plan: $0.plan, windows: $0.windows) }
        let kinds = Self.accountWindowIDs.filter { id in accounts.contains { $0.included && $0.windows.contains { $0.id == id } } }
        return kinds.map { ClaudeAccountsCombination.combine(inputs, window: $0, now: now) }
    }

    var searchingClaudeAccounts: Bool { accountsModel.searching }
    var detectedAccountCount: Int { accountsModel.detectedCount }

    /// Offers once to show each account, until it is accepted or declined.
    var accountsNoticeVisible: Bool {
        !preferences.claudeAccounts && !accountsModel.noticeDismissed && accountsModel.detectedCount >= 2
    }

    /// "Frog found 2 Claude accounts on this Mac: the Claude app’s “Claude” and “Claude-Account-B” folders. Show
    /// usage for each? Frog reads their saved limits locally."
    var accountsNoticeText: String {
        let found = accountsModel.detectedFolders
        let names = found.names.map { "“\($0)”" }
        let list = names.count <= 2 ? names.joined(separator: " and ")
            : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        return "Frog found \(accountsModel.detectedCount) Claude accounts on this Mac: \(found.app ? "the Claude app’s" : "Claude Code’s") \(list) folders. Show usage for each? Frog reads their saved limits locally."
    }

    /// "Show both", or "Show all 3" for more.
    var accountsNoticeAction: String {
        accountsModel.detectedCount > 2 ? "Show all \(accountsModel.detectedCount)" : "Show both"
    }

    func showAllAccounts() { update { $0.claudeAccounts = true } }
    func dismissAccountsNotice() { accountsModel.dismissNotice() }
    func renameAccount(_ id: String, to label: String) { accountsModel.rename(id, to: label) }
    func setAccountIncluded(_ id: String, _ on: Bool) { accountsModel.setIncluded(id, on) }
    func addClaudeAccountFolder(_ url: URL) { accountsModel.addFolder(url) }
    func liveSetupCommand(for id: String) -> String? { accountsModel.liveSetupCommand(for: id) }
    func claudeSignInCommand(for id: String) -> String? { accountsModel.signInCommand(for: id) }

    func beginClaudeSignIn(for id: String) async -> Bool {
        guard let store = accountsModel.stores[id] else { return false }
        return await store.beginSignIn()
    }

    /// The Claude Code login an account's readings use, with its e-mail address: only for hover help.
    func accountLogin(for id: String) -> String? { accountsModel.stores[id]?.authLabel }

    /// "Claude app · Claude-Account-B", "Claude Code · ~/.claude"; the home folder written as `~`.
    private func sources(of account: ClaudeAccount) -> [String] {
        let home = accountsModel.home.standardizedFileURL.path
        let support = home + "/Library/Application Support/"
        func shown(_ url: URL) -> String {
            let path = url.standardizedFileURL.path
            if path.hasPrefix(support) { return String(path.dropFirst(support.count)) }
            return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        }
        var sources = account.appFolder.map { ["Claude app · \(shown($0))"] } ?? []
        sources += account.mergedFolders.filter { ClaudeAccountDiscovery.isAppFolderName($0.lastPathComponent) }
            .map { "Claude app · \(shown($0))" }
        sources += account.codeFolders.map { "Claude Code · \(shown($0))" }
        return sources
    }
}

// MARK: - What the views show

struct UsageChartPoint: Identifiable, Sendable {
    let date: Date
    let value: Double
    var id: Date { date }
}

struct UsageTotal: Identifiable, Sendable {
    let name: String
    let value: Double
    var id: String { name }
}

struct UsageMetricTotal: Identifiable, Sendable {
    let name: String
    let label: String
    let value: Double
    var id: String { name }
}

struct UsageChart: Sendable {
    let points: [UsageChartPoint]
    let models: [UsageTotal]
    let total: String
    let unpricedModels: [String]
    /// Local tools (including OpenCode), or reconciled ChatGPT account estimates.
    let sources: [UsageTotal]
    let totalTokens: Double
    let totals: [UsageMetricTotal]
    let range: String
    let account: Bool
    var hasActivity: Bool { totalTokens > 0 }
}

/// Extra usage as shown on the popup and the page: "$12.34" of "$50.00", with the share used.
struct UsageExtra: Equatable, Sendable {
    let used: String
    let limit: String?
    /// 0 to 1 against the monthly limit; nil without one.
    let fraction: Double?
}

struct UsageStatistic: Identifiable, Sendable {
    let name: String
    let value: String
    var id: String { name }
}

struct UsageLifetime: Sendable {
    let title: String
    let detail: String
    let statistics: [UsageStatistic]
    let note: String

    init(_ activity: ClaudeActivity) {
        title = "Claude Code lifetime"
        detail = "Local /stats cache · \(activity.profile)" + (activity.computedThrough.map { " · through \($0)" } ?? "")
        var rows = [UsageStatistic(name: "Total tokens", value: compact(activity.totalTokens)),
                    UsageStatistic(name: "Cache reads", value: compact(activity.cacheRead)),
                    UsageStatistic(name: "Active days", value: String(activity.activeDays))]
        if let sessions = activity.sessions { rows.append(UsageStatistic(name: "Sessions", value: String(sessions))) }
        if let first = activity.firstSession { rows.append(UsageStatistic(name: "First session", value: first.formatted(date: .abbreviated, time: .omitted))) }
        if let last = activity.lastActive { rows.append(UsageStatistic(name: "Last active", value: last)) }
        statistics = rows
        note = "Reported by Claude Code /stats; may lag or count repeated response blocks. This is local profile history, not an account-wide total, and is never added to the chart."
    }

    init(_ activity: AccountActivity) {
        title = "OpenAI all-time activity"
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = usageUTCCalendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        detail = "All devices" + (activity.asOf.map { " · through \(formatter.string(from: $0)) UTC" } ?? "")
        var rows = [UsageStatistic(name: "Lifetime tokens", value: compact(activity.lifetime)),
                    UsageStatistic(name: "Peak day", value: compact(activity.peakDay)),
                    UsageStatistic(name: "Current streak", value: "\(activity.currentStreak)d"),
                    UsageStatistic(name: "Best streak", value: "\(activity.longestStreak)d")]
        if let chats = activity.chats { rows.append(UsageStatistic(name: "Chats", value: compact(Double(chats)))) }
        if let effort = activity.effort { rows.append(UsageStatistic(name: "Reasoning", value: "\(effort.name) · \(Int(effort.share.rounded()))%")) }
        statistics = rows
        note = "Account-reported lifetime totals are separate from the selected chart period. Daily reports can lag current activity."
    }
}

/// One Claude account while Frog shows each: its limits as its own store reads them.
struct UsageAccountSummary: Identifiable, Sendable {
    /// The account's slot path; stable while its folders stay where they are.
    let id: String
    let label: String
    /// The first six characters, for the menu bar.
    let shortLabel: String
    /// Session, Week, Week · Sonnet and Week · Opus, as far as the reading has them.
    let windows: [UsageWindow]
    let plan: String?
    /// "Claude app · Claude-Account-B", "Claude Code · ~/.claude".
    let sources: [String]
    /// When the reading on display was made.
    let age: Date?
    /// Where that reading came from: "Claude app" or "Anthropic account".
    let readingSource: String?
    /// No reading, or one older than 30 minutes.
    let stale: Bool
    let status: String?
    /// Counts in the menu bar and in combined values.
    let included: Bool
    /// Known only from the Claude app, which saved nothing recent, while Claude Code could sign in.
    let needsLiveSetup: Bool
    /// "Claude and Claude-2 are signed in to the same account".
    let mergedNote: String?
    var warning: String? = nil
    /// Has a Claude Code folder whose login is gone, and no current Claude app reading.
    var needsSignIn = false
    var checkingSignIn = false

    /// A default label is one letter, which the menu bar fits; written out, "A" reads as "Account A".
    var title: String { label.count == 1 && label.first?.isLetter == true ? "Account \(label)" : label }
}
