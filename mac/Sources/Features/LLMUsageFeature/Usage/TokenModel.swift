// Token activity: scans the coding tools' logs into the usage log, sums the log into the charts, and reads the
// ChatGPT plan's live limits, history and account activity.
import Foundation
import Observation
import FrogStorage

/// Where the coding tools keep their logs.
struct UsageLogFolders: Sendable {
    var home: URL
    var codex: URL
    var openCode: URL
    var piSessions: URL
    /// Set for a fixture: the only Claude Code transcript folder read.
    var claudeFixture: URL?

    static func live(environment: [String: String] = ProcessInfo.processInfo.environment, home: URL = ClaudePaths.home) -> UsageLogFolders {
        UsageLogFolders(home: home, codex: codexHome(environment: environment, home: home),
                        openCode: openCodeDataDirectory(environment: environment, home: home),
                        piSessions: piAgentDirectory(environment: environment, home: home).appendingPathComponent("sessions"))
    }

    /// `claude`, `codex`, `opencode` and `pi` under one folder.
    static func fixture(_ root: URL) -> UsageLogFolders {
        UsageLogFolders(home: root, codex: root.appendingPathComponent("codex"), openCode: root.appendingPathComponent("opencode"),
                        piSessions: root.appendingPathComponent("pi"), claudeFixture: root.appendingPathComponent("claude"))
    }

    /// The usual folders' `projects`, then each account folder's that is not one of them, also through a link, so
    /// no transcript is read twice.
    func claudeRoots(configured: URL, accountFolders: [URL]) -> [URL] {
        let usual = claudeFixture.map { [$0] } ?? ClaudePaths.transcriptRoots(home: home, configured: configured)
        var seen = Set(usual.map { $0.resolvingSymlinksInPath().path })
        return usual + accountFolders.map { $0.appendingPathComponent("projects").standardizedFileURL }
            .filter { seen.insert($0.resolvingSymlinksInPath().path).inserted }
    }
}

/// The usage log as the token model uses it.
protocol UsageLogDatabase: UsageRecordSink {
    func records(from start: Date, to end: Date, provider: String?) async throws -> [UsageRecord]
    @discardableResult func deleteRecords(before date: Date) async throws -> Int
}

extension UsageLogStore: UsageLogDatabase {}

/// How the token model reaches the ChatGPT account. Tests hand in recorded answers.
struct CodexLiveIO: Sendable {
    var readAuth: @Sendable () throws -> CodexAuth?
    var http: any UsageHTTP

    static func live(folders: UsageLogFolders, http: any UsageHTTP = URLSessionUsageHTTP()) -> CodexLiveIO {
        CodexLiveIO(readAuth: { try readCodexAuth(codexFolder: folders.codex, openCodeFolder: folders.openCode) }, http: http)
    }
}

@MainActor
@Observable
final class TokenModel {
    /// The live ChatGPT limits when the fetch works, else the newest logged snapshot.
    var codexLimits: CodexLimits? {
        guard let live = liveLimits else { return loggedLimits }
        return (loggedLimits?.asOf ?? .distantPast) > live.asOf ? loggedLimits : live
    }
    /// A rate-limit snapshot can omit credits; the newest balance that is actually present.
    var codexCredits: CodexCredits? { [liveCredits, loggedLimits?.credits].compactMap { $0 }.max { $0.asOf < $1.asOf } }
    private var liveCredits: CodexCredits?
    private(set) var liveLimits: CodexLimits?
    private(set) var loggedLimits: CodexLimits?
    /// Why the live fetch is not working. Nil when it works or when Codex is not signed in with ChatGPT at all.
    private(set) var liveError: String?
    /// Past windows of the ChatGPT plan, from the endpoint behind Codex's /usage.
    private(set) var planHistory: PlanHistory?
    /// Lifetime and daily tokens across every Codex surface, the overview in Codex's /usage.
    private(set) var activity: AccountActivity?
    /// Claude Code's local, lifetime stats cache, never added to the logged records.
    private(set) var claudeActivity: ClaudeActivity?
    /// Whether the account's tokens are split into kinds the way this Mac's OpenAI logs split them.
    private(set) var mixFromLogs = false
    private(set) var checkingLive = false
    /// The charts have been summed once.
    private(set) var loaded = false
    /// Why some activity may be missing, such as an OpenCode database that could not be read.
    private(set) var activityWarning: String?
    /// Claude Code's transcripts are not read to their ends yet, after a launch or a new folder.
    private(set) var readingOlder = true
    /// The usage log could not be opened.
    private(set) var storageError: String?
    private var summaries: [SummaryKey: TokenSummary] = [:]

    struct SummaryKey: Hashable, Sendable {
        let provider: Provider, account: Bool, range: TokenRange, metric: TokenMetric
    }

    @ObservationIgnored private let openLog: @Sendable () async throws -> any UsageLogDatabase
    @ObservationIgnored private let folders: UsageLogFolders
    @ObservationIgnored private let scanPersistence: any ScanStatePersistence
    @ObservationIgnored private let live: CodexLiveIO?
    /// The time the charts end at. A test moves it to see them roll over.
    @ObservationIgnored private let clock: @Sendable () -> Date
    /// The real clock for scan/live polling schedules; injectable in tests.
    @ObservationIgnored private let scheduleClock: @Sendable () -> Date
    @ObservationIgnored private let scanSliceDuration: TimeInterval
    @ObservationIgnored private var log: (any UsageLogDatabase)?
    @ObservationIgnored private var scanners: Scanners?
    @ObservationIgnored private var claudeDirectory: URL
    @ObservationIgnored private var accountFolders: [URL] = []
    @ObservationIgnored private var claudeRoots: [URL]
    @ObservationIgnored private var active = false
    @ObservationIgnored private var lifecycle = 0
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private(set) var scanTask: Task<Void, Never>?
    @ObservationIgnored private(set) var liveTask: Task<Void, Never>?
    @ObservationIgnored private(set) var aggregationTask: Task<Void, Never>?
    @ObservationIgnored private var scanning = false
    @ObservationIgnored private var pendingScan = false
    @ObservationIgnored private var nextScanAt = Date.distantPast
    @ObservationIgnored private var aggregating = false
    @ObservationIgnored private var needsAggregate = false
    @ObservationIgnored private var aggregationGeneration = 0
    @ObservationIgnored private var summarizedBuckets: [Date?]?
    @ObservationIgnored private var liveSchedule = LiveFetchSchedule()
    @ObservationIgnored private var fetchingLive = false
    @ObservationIgnored private var historySchedule = HistoryFetchSchedule()
    @ObservationIgnored private var shown = false

    /// How long one scan reads Claude Code's transcripts before what it found is shown.
    static let scanSlice: TimeInterval = 2
    /// How often the logs are read again while the feature collects.
    static let scanInterval: TimeInterval = 60

    private struct Scanners: Sendable {
        let claude: ClaudeCodeScanner
        let codex: CodexScanner
        let openCode: OpenCodeReader
        let pi: PiScanner
    }

    init(openLog: @escaping @Sendable () async throws -> any UsageLogDatabase, folders: UsageLogFolders,
         claudeDirectory: URL, scanPersistence: any ScanStatePersistence, live: CodexLiveIO?,
         clock: @escaping @Sendable () -> Date = { UsageClock.now },
         scheduleClock: @escaping @Sendable () -> Date = { Date() },
         scanSlice: TimeInterval = TokenModel.scanSlice) {
        self.openLog = openLog
        self.folders = folders
        self.claudeDirectory = claudeDirectory
        self.scanPersistence = scanPersistence
        self.live = live
        self.clock = clock
        self.scheduleClock = scheduleClock
        self.scanSliceDuration = scanSlice
        claudeRoots = folders.claudeRoots(configured: claudeDirectory, accountFolders: [])
    }

    // MARK: Lifecycle

    func start() {
        guard !active else { return }
        active = true
        if needsAggregate, log != nil { aggregate() }
        refresh()
        // Incremental readers keep their places across stop and start.
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.scanInterval), tolerance: .seconds(10))
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }

    func stop() {
        active = false
        lifecycle += 1
        aggregationGeneration += 1
        ticker?.cancel(); ticker = nil
        scanTask?.cancel(); liveTask?.cancel(); aggregationTask?.cancel()
        scanTask = nil; liveTask = nil; aggregationTask = nil
        if scanning { nextScanAt = .distantPast }
        if aggregating { needsAggregate = true }
        scanning = false; fetchingLive = false; aggregating = false; pendingScan = false
        if checkingLive { checkingLive = false }
    }

    /// Someone looking at the charts while the logs are still being read waits for them, so the reading goes at the
    /// priority of what they do; otherwise it stays in the background.
    func setShown(_ shown: Bool) {
        guard shown != self.shown else { return }
        self.shown = shown
        guard shown else { return }
        if readingOlder {
            for task in [scanTask, aggregationTask].compactMap({ $0 }) {
                Task(priority: .userInitiated) { await task.value }
            }
        }
        refresh(forceLocal: readingOlder)
    }

    private var workPriority: TaskPriority { shown && readingOlder ? .userInitiated : .utility }

    func setClaudeDirectory(_ directory: URL) {
        let directory = directory.standardizedFileURL
        guard directory != claudeDirectory else { return }
        claudeDirectory = directory
        claudeRoots = folders.claudeRoots(configured: directory, accountFolders: accountFolders)
        readingOlder = true
        if claudeActivity != nil { claudeActivity = nil }
        refresh(forceLocal: true)
    }

    /// The Claude Code folders of the accounts shown one by one, such as `~/.claude-work`, whose calls count beside
    /// those of the usual folders.
    func setClaudeAccountFolders(_ folders: [URL]) {
        let folders = folders.map(\.standardizedFileURL)
        guard folders != accountFolders else { return }
        accountFolders = folders
        claudeRoots = self.folders.claudeRoots(configured: claudeDirectory, accountFolders: folders)
        readingOlder = true
        refresh(forceLocal: true)
    }

    /// Reads the logs again unless that happened less than a minute ago; `forceLocal` reads them now. The ChatGPT
    /// limits follow their own schedule. Local log scanning runs only while the popup or page is visible (or forced)
    /// so idle CPU stays near zero when only the menu bar limits readout is shown.
    func refresh(forceLocal: Bool = false) {
        guard active else { return }
        if live != nil { fetchLive() }
        guard shown || forceLocal else { return }
        if scanning { pendingScan = pendingScan || forceLocal; return }
        guard forceLocal || scheduleClock() >= nextScanAt else { return }
        scanning = true
        nextScanAt = scheduleClock().addingTimeInterval(Self.scanInterval)
        let generation = lifecycle, roots = claudeRoots, statsDirectory = claudeDirectory
        scanTask = Task(priority: workPriority) { [weak self] in
            guard let self else { return }
            await self.scan(generation: generation, roots: roots, statsDirectory: statsDirectory)
        }
    }

    private func current(_ generation: Int) -> Bool { active && generation == lifecycle && !Task.isCancelled }

    private func scan(generation: Int, roots: [URL], statsDirectory: URL) async {
        defer {
            if generation == lifecycle {
                scanning = false
                if pendingScan, active { pendingScan = false; refresh(forceLocal: true) }
            }
        }
        guard let scanners = await prepare(generation: generation) else { return }
        guard current(generation) else { return }
        // The other tools are read beside Claude Code: an OpenCode database of gigabytes takes minutes on a busy Mac.
        async let codexScan = scanners.codex.scan()
        async let openCodeScan = scanners.openCode.scan()
        async let piScan = scanners.pi.scan()
        async let stats = try? usageWork(priority: .utility) { readClaudeActivity(directory: statsDirectory) }
        var changed = false
        var complete = false
        // Claude Code's calls are summed slice by slice as they are read: today's first, the rest of the month after.
        while !complete {
            let slice = await scanners.claude.scan(roots: roots, until: Date().addingTimeInterval(scanSliceDuration))
            guard current(generation) else { return }
            complete = slice.complete
            if !slice.records.isEmpty { changed = true; aggregate() }
            if readingOlder == complete { readingOlder = !complete }
            if slice.failed {
                // Writing to the usage log failed; stop this pass and try again on the next one.
                break
            }
        }
        let (codex, openCode, pi, lifetime) = await (codexScan, openCodeScan, piScan, stats)
        guard current(generation) else { return }
        if loggedLimits?.asOf != codex.limits?.asOf || loggedLimits?.usage != codex.limits?.usage
            || loggedLimits?.credits != codex.limits?.credits { loggedLimits = codex.limits }
        if activityWarning != openCode.warning { activityWarning = openCode.warning }
        if claudeActivity != lifetime ?? nil { claudeActivity = lifetime ?? nil }
        if !codex.records.isEmpty || !openCode.records.isEmpty || !pi.isEmpty {
            aggregate()
        } else if !changed, !aggregating, bucketStarts(clock()) != summarizedBuckets {
            // The same records belong to other hours and days once the clock has moved on.
            aggregate()
        }
    }

    /// Opens the usage log and makes the readers once. A log emptied since the readers last read (deleted, or a
    /// new database) has them read everything again.
    private func prepare(generation: Int) async -> Scanners? {
        if let scanners { return scanners }
        do {
            let log = try await openLog()
            let persistence = scanPersistence, folders = folders, clock = clock
            let made = await Task.detached(priority: .utility) {
                Scanners(claude: ClaudeCodeScanner(sink: log, persistence: persistence, clock: clock),
                         codex: CodexScanner(root: folders.codex, sink: log, persistence: persistence, clock: clock),
                         openCode: OpenCodeReader(root: folders.openCode, sink: log, persistence: persistence, clock: clock),
                         pi: PiScanner(root: folders.piSessions, sink: log, persistence: persistence, clock: clock))
            }.value
            let now = clock()
            try await log.deleteRecords(before: now.addingTimeInterval(-usageHorizon - 86_400))
            let kept = try await log.records(from: now.addingTimeInterval(-usageHorizon), to: .distantFuture, provider: nil)
            if kept.isEmpty {
                await made.claude.reset(); await made.codex.reset(); await made.openCode.reset(); await made.pi.reset()
            }
            guard generation == lifecycle else { return nil }
            if storageError != nil { storageError = nil }
            self.log = log
            scanners = made
            return made
        } catch {
            guard generation == lifecycle else { return nil }
            storageError = "The usage log could not be opened."
            nextScanAt = scheduleClock().addingTimeInterval(Self.scanInterval)
            return nil
        }
    }

    // MARK: ChatGPT

    /// Every two minutes at most, doubling up to ten after a 429 or 5xx until an answer comes.
    private func fetchLive() {
        let now = scheduleClock()
        guard let live, !fetchingLive, liveSchedule.begin(at: now) else { return }
        fetchingLive = true
        checkingLive = true
        let generation = lifecycle, readAuth = live.readAuth, http = live.http
        liveTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == lifecycle { fetchingLive = false; checkingLive = false }
            }
            do {
                let auth = try await usageWork { try readAuth() }
                guard current(generation) else { return }
                guard let auth else {
                    liveError = liveLimits == nil ? nil : "ChatGPT login unavailable"
                    return
                }
                let wantsHistory = historySchedule.isDue(at: scheduleClock())
                // Limits first; the optional history must not delay their display.
                async let historyResult: Result<PlanHistory, any Error>? = wantsHistory ? {
                    do { return .success(try await fetchPlanHistory(auth, http: http)) }
                    catch { return .failure(error) }
                }() : nil
                async let accountResult: Result<AccountActivity?, any Error>? = wantsHistory ? {
                    do { return .success(try await fetchAccountActivity(auth, http: http)) }
                    catch { return .failure(error) }
                }() : nil
                let fresh = try await fetchCodexLimits(auth, http: http)
                guard current(generation) else { return }
                liveSchedule.succeeded()
                if let credits = fresh.credits { liveCredits = credits }
                if fresh.hasData { liveLimits = fresh }
                liveError = fresh.hasData ? nil : "no limits or credits for this account"
                // Both are aggregated daily on the server, so every ten minutes is plenty; failures back off.
                if wantsHistory {
                    let (hResult, aResult) = await (historyResult, accountResult)
                    guard current(generation) else { return }
                    var errors: [any Error] = []
                    var succeeded = false
                    switch hResult {
                    case .success(let h):
                        succeeded = true
                        planHistory = h.periods.isEmpty ? nil : h
                    case .failure(let error):
                        errors.append(error)
                    case nil: break
                    }
                    switch aResult {
                    case .success(let a):
                        succeeded = true
                        if let a {
                            activity = a
                            aggregate()
                        }
                    case .failure(let error):
                        errors.append(error)
                    case nil: break
                    }
                    historySchedule.record(succeeded: succeeded, errors: errors, at: scheduleClock())
                }
            } catch {
                guard current(generation) else { return }
                liveError = error.localizedDescription
                liveSchedule.failed(error, at: scheduleClock())
            }
        }
    }

    // MARK: Summaries

    func summary(_ provider: Provider, account: Bool, range: TokenRange, metric: TokenMetric) -> TokenSummary {
        summaries[SummaryKey(provider: provider, account: account, range: range, metric: metric)] ?? TokenSummary()
    }

    /// Sums the usage log again off the main actor. Changes arriving during a pass are coalesced into one more pass,
    /// and every finished pass is shown first, so the charts keep up even while new lines keep coming.
    private func aggregate() {
        guard active, let log else { return }
        aggregationGeneration += 1
        guard !aggregating else { return }
        aggregating = true
        let life = lifecycle, priority = workPriority
        aggregationTask = Task(priority: priority) { [weak self] in
            while let self, !Task.isCancelled, self.active, life == self.lifecycle {
                let generation = self.aggregationGeneration
                let activity = self.activity, now = self.clock()
                let result = try? await Self.summarize(log: log, activity: activity, now: now)
                guard self.active, life == self.lifecycle, !Task.isCancelled else { return }
                if let result {
                    self.mixFromLogs = result.mixFromLogs
                    self.summarizedBuckets = self.bucketStarts(now)
                    self.summaries = result.summaries
                    if !self.loaded { self.loaded = true }
                }
                if generation == self.aggregationGeneration {
                    self.aggregating = false
                    self.needsAggregate = false
                    break
                }
            }
        }
    }

    @concurrent
    private static func summarize(log: any UsageLogDatabase, activity: AccountActivity?, now: Date) async throws
        -> (summaries: [SummaryKey: TokenSummary], mixFromLogs: Bool) {
        let records = try await log.records(from: now.addingTimeInterval(-usageHorizon), to: .distantFuture, provider: nil)
            .compactMap(TokenRecord.init)
        try Task.checkCancellation()
        return summarize(records, activity: activity, now: now, calendar: .current)
    }

    /// Every chart's summary: each provider, range and metric, and for OpenAI the account's days too.
    nonisolated static func summarize(_ records: [TokenRecord], activity: AccountActivity?, now: Date, calendar: Calendar)
        -> (summaries: [SummaryKey: TokenSummary], mixFromLogs: Bool) {
        let local = TokenMix(records.filter { $0.provider == .openai })
        let estimated = activity.map { estimatedRecords($0, mix: local ?? .codex) } ?? []
        let account = reconciledOpenAIRecords(local: records, account: estimated, asOf: activity?.asOf)
        var summaries: [SummaryKey: TokenSummary] = [:]
        for provider in Provider.allCases {
            for useAccount in [false, true] where !useAccount || provider == .openai {
                // OpenAI's account is charted by the week and the month only.
                for range in TokenRange.allCases where !useAccount || range != .day {
                    if Task.isCancelled { return (summaries, local != nil) }
                    let batch = summarizeMetrics(useAccount ? account : records, provider: provider, range: range,
                                                 now: now, calendar: useAccount ? usageUTCCalendar : calendar)
                    for (metric, summary) in batch {
                        summaries[SummaryKey(provider: provider, account: useAccount, range: range, metric: metric)] = summary
                    }
                }
            }
        }
        return (summaries, local != nil)
    }

    /// Where the newest hour and day of the charts begin, by this Mac's calendar and by the account's UTC days.
    /// Unchanged records need new summaries only once one of them has moved on.
    private func bucketStarts(_ now: Date) -> [Date?] {
        [Calendar.current.dateInterval(of: .hour, for: now), Calendar.current.dateInterval(of: .day, for: now),
         usageUTCCalendar.dateInterval(of: .day, for: now)].map { $0?.start }
    }

    /// Waits for the scan and summing under way. Tests.
    func settle() async {
        for _ in 0..<50 {
            await scanTask?.value
            await aggregationTask?.value
            if !scanning, !aggregating { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
