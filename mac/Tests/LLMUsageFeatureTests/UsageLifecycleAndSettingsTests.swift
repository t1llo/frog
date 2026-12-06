import Foundation
import FrogCore
import FrogStorage
import SQLite3
import Testing
@testable import LLMUsageFeature

@Suite struct UsageLifecycleAndSettingsTests {
    // MARK: - Lenient settings & local state decoding

    @Test func settingsDecodeLenientlyFromEmptyPartialAndCorruptJSON() throws {
        // Empty JSON -> defaults
        let empty = try JSONDecoder().decode(LLMUsageSettings.self, from: Data("{}".utf8))
        #expect(empty == LLMUsageSettings())

        // Wrong types & unknown enum strings fall back per field while valid fields survive.
        let garbled = """
        {
          "provider": "OpenAI",
          "range": "24h",
          "metric": 12345,
          "loginSource": "UnknownTool",
          "claudeAccounts": "not-a-bool",
          "claudeAccountsView": "combined",
          "claudeAccountsMenuBar": "month",
          "menuBarItem": false,
          "menuBarStyle": "segments",
          "menuBarPalette": "neon"
        }
        """
        let decoded = try JSONDecoder().decode(LLMUsageSettings.self, from: Data(garbled.utf8))
        #expect(decoded.provider == "OpenAI")
        #expect(decoded.range == "7d", "OpenAI coerces 24h to 7d")
        #expect(decoded.metric == "API cost")
        #expect(decoded.loginSource == "Automatic")
        #expect(!decoded.claudeAccounts)
        #expect(decoded.claudeAccountsView == "combined")
        #expect(decoded.claudeAccountsMenuBar == "session")
        #expect(!decoded.menuBarItem)
        #expect(decoded.menuBarStyle == "segments")
        #expect(decoded.menuBarPalette == "clean", "Unknown palette falls back to clean")

        // Round trip of valid custom values
        var custom = LLMUsageSettings()
        custom.provider = "Claude"
        custom.range = "30d"
        custom.metric = "Output"
        custom.menuBarStyle = "columns"
        custom.menuBarPalette = "spectrum"
        let roundTripped = try JSONDecoder().decode(LLMUsageSettings.self, from: JSONEncoder().encode(custom))
        #expect(roundTripped == custom)
    }

    @Test func localStateDecodesLenientlyKeepingGoodEntriesWhenOneIsCorrupt() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var goodPolling = ClaudePollingState()
        goodPolling.succeeded(Usage(limits: [Limit(id: "five_hour", label: "Session", pct: 45, resetsAt: now.addingTimeInterval(3600), window: 18000)]), at: now)
        let goodPollingJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(goodPolling)) as? [String: Any])
        let raw: [String: Any] = [
            "polling": ["good": goodPollingJSON, "bad": "corrupt-string"],
            "accountLabels": ["/a": ["label": "Work", "included": false], "/bad": 99],
            "extraFolders": ["/tmp/custom"],
            "accountsNoticeDismissed": true,
            "claudeFolder": "/tmp/claude",
        ]
        let data = try JSONSerialization.data(withJSONObject: raw)
        let decoded = try JSONDecoder().decode(UsageLocalState.self, from: data)
        #expect(decoded.polling.keys.sorted() == ["good"])
        #expect(decoded.polling["good"]?.usage?.limits.first?.pct == 45)
        #expect(decoded.accountLabels.keys.sorted() == ["/a"])
        #expect(decoded.accountLabels["/a"]?.label == "Work")
        #expect(decoded.accountLabels["/a"]?.included == false)
        #expect(decoded.extraFolders == ["/tmp/custom"])
        #expect(decoded.accountsNoticeDismissed)
        #expect(decoded.claudeFolder == "/tmp/claude")
    }

    // MARK: - ClaudeStore lifecycle, desktop reading & login renewal

    @MainActor @Test func claudeStoreNeverReadsAuthWhenStoppedAndRejectsLateReplyAfterStop() async throws {
        let reads = TestCounter()
        let gate = ReplyGate()
        let local = UsageLocalStore(persistence: UsageLocalMemory())
        let io = ClaudeStoreIO(
            readAuth: { _, _ in
                reads.increment()
                return ClaudeAuth(token: "fixture-tok", source: .claudeCode, identity: "claudeCode|dir|acct|org-1",
                                  label: "Fixture", hasAccountMetadata: true, plan: "Pro", organization: "org-1")
            },
            fetchLimits: { _ in await gate.wait() },
            readDesktop: { _ in nil },
            renewLogin: { _, _ in .unavailable },
            currentDate: { Date(timeIntervalSince1970: 1_800_000_000) }
        )
        let store = ClaudeStore(loginSource: .automatic, directory: FileManager.default.temporaryDirectory, local: local, io: io)
        store.tick()
        try await Task.sleep(for: .milliseconds(20))
        #expect(reads.count == 0, "Stopped store must not read auth on tick")

        store.start()
        await gate.waitUntilStarted()
        #expect(reads.count == 1)
        #expect(store.inFlight)
        store.stop()
        #expect(!store.inFlight)
        await gate.release()
        try await Task.sleep(for: .milliseconds(20))
        #expect(store.usage == nil, "Late reply after stop must be rejected")
        #expect(!store.inFlight)
    }

    @MainActor @Test func claudeStoreAutomaticPrefersNewerDesktopReadingAndBorrowsSameOrgRenewals() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var state = ClaudePollingState()
        state.selectIdentity(ClaudeAuth(token: "tok", source: .claudeCode, identity: "claudeCode|dir|acct|org-a", label: "Fixture", hasAccountMetadata: true))
        state.succeeded(Usage(limits: [
            Limit(id: "five_hour", label: "Session", pct: 20, resetsAt: now.addingTimeInterval(3 * 3600), window: 5 * 3600),
            Limit(id: "seven_day", label: "Week", pct: 25, resetsAt: now.addingTimeInterval(4 * 86_400), window: 7 * 86_400),
        ]), at: now.addingTimeInterval(-1200))
        var saved = UsageLocalState()
        saved.polling[ClaudePollingState.defaultsKey] = state
        let local = UsageLocalStore(persistence: UsageLocalMemory(), state: saved)
        let desktop = ClaudeDesktopReading(observedAt: now.addingTimeInterval(-120), organization: "org-a", limits: [
            Limit(id: "five_hour", label: "Session", pct: 55, resetsAt: nil, window: 5 * 3600),
            Limit(id: "seven_day", label: "Week", pct: 30, resetsAt: nil, window: 7 * 86_400),
        ], plan: "Max")
        let io = ClaudeStoreIO(readAuth: { _, _ in nil }, fetchLimits: { _ in throw FetchError.noToken },
                               readDesktop: { _ in desktop }, renewLogin: { _, _ in .unavailable }, currentDate: { now })
        let store = ClaudeStore(loginSource: .automatic, directory: FileManager.default.temporaryDirectory, local: local, io: io)
        store.start()
        defer { store.stop() }
        await waitUntil { !store.inFlight && store.desktop != nil }
        let shown = try #require(store.reading(now: now))
        #expect(shown.source == .desktop)
        #expect(shown.usage.limits.map(\.pct) == [55, 30])
        #expect(shown.usage.limits.map(\.resetsAt) == [now.addingTimeInterval(3 * 3600), now.addingTimeInterval(4 * 86_400)])
        #expect(store.plan == "Max")
        #expect(store.warning == nil)
    }

    @MainActor @Test func claudeStoreRenewsLapsedLoginAndBeginSignInRespectsUsableLogin() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let renewals = TestCounter()
        let requests = TestCounter()
        let loggedIn = LockedFlag(false)
        let limits = Usage(limits: [Limit(id: "five_hour", label: "Session", pct: 12, resetsAt: clock.now.addingTimeInterval(3600), window: 18000)])
        let io = ClaudeStoreIO(
            readAuth: { _, _ in
                loggedIn.value ? ClaudeAuth(token: "renewed", source: .claudeCode, identity: "claudeCode|dir|acct|org", label: "Fixture", hasAccountMetadata: true) : nil
            },
            fetchLimits: { _ in requests.increment(); return limits },
            readDesktop: { _ in nil },
            renewLogin: { _, _ in renewals.increment(); loggedIn.value = true; return .renewed },
            currentDate: { clock.now }
        )
        let store = ClaudeStore(loginSource: .automatic, directory: FileManager.default.temporaryDirectory,
                                local: UsageLocalStore(persistence: UsageLocalMemory()), io: io)
        store.start()
        defer { store.stop() }
        await waitUntil { !store.inFlight && store.usage != nil }
        #expect(renewals.count == 1)
        #expect(requests.count == 1)
        #expect(store.displayUsage(now: clock.now)?.limits.first?.pct == 12)
        #expect(!store.needsClaudeCodeLogin)

        // Calling beginSignIn when login is already usable returns false (no Terminal needed) without extra renewal.
        let stillNeedsSignIn = await store.beginSignIn()
        #expect(!stillNeedsSignIn)
        #expect(renewals.count == 1)
    }

    // MARK: - Feature start / stop / start with StorageProvider.inMemory()

    @MainActor @Test func featureStartStopStartScansAllLogsIntoGRDBAndCleansUpCompletely() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()

        // 1. Claude Code fixture log
        let claudeDir = root.appendingPathComponent("claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try jsonLine([
            "type": "assistant", "timestamp": iso(now.addingTimeInterval(-60)),
            "message": ["id": "c-1", "model": "claude-sonnet-4-6", "usage": ["input_tokens": 1000, "output_tokens": 200, "cache_read_input_tokens": 5000]],
        ]).write(to: claudeDir.appendingPathComponent("session.jsonl"))

        // 2. Codex fixture log
        let codexDir = root.appendingPathComponent("codex/sessions")
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        var codexLog = try jsonLine(["timestamp": iso(now.addingTimeInterval(-60)), "type": "session_meta", "payload": ["id": "t-1", "model_provider": "openai"]])
        codexLog += try jsonLine(["timestamp": iso(now.addingTimeInterval(-60)), "type": "turn_context", "payload": ["model": "gpt-5.1"]])
        codexLog += try jsonLine(["timestamp": iso(now.addingTimeInterval(-60)), "type": "token_usage_record",
                                  "payload": ["session_id": "t-1", "response_id": "r-1", "usage": ["input_tokens": 500, "cached_input_tokens": 400, "output_tokens": 50]]])
        try codexLog.write(to: codexDir.appendingPathComponent("rollout.jsonl"))

        // 3. OpenCode fixture DB
        let openCodeDir = root.appendingPathComponent("opencode")
        try FileManager.default.createDirectory(at: openCodeDir, withIntermediateDirectories: true)
        var db: OpaquePointer?
        #expect(sqlite3_open(openCodeDir.appendingPathComponent("opencode.db").path, &db) == SQLITE_OK)
        let ms = Int64(now.addingTimeInterval(-60).timeIntervalSince1970 * 1000)
        #expect(sqlite3_exec(db, "CREATE TABLE message (time_created INTEGER, data TEXT);", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, "INSERT INTO message VALUES (\(ms), '{\"role\":\"assistant\",\"providerID\":\"openai\",\"modelID\":\"gpt-5.1\",\"time\":{\"completed\":\(ms + 1)},\"tokens\":{\"input\":30,\"output\":10}}');", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        // 4. Pi fixture log
        let piDir = root.appendingPathComponent("pi")
        try FileManager.default.createDirectory(at: piDir, withIntermediateDirectories: true)
        try jsonLine([
            "type": "message", "timestamp": iso(now.addingTimeInterval(-60)),
            "message": ["role": "assistant", "provider": "anthropic", "model": "claude-sonnet-4-6", "timestamp": ms,
                        "usage": ["input": 70, "output": 30]],
        ]).write(to: piDir.appendingPathComponent("pi.jsonl"))

        // Fake ChatGPT live HTTP
        let http = FakeUsageHTTP { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/usage") {
                let body: [String: Any] = [
                    "plan_type": "plus",
                    "rate_limit": ["primary_window": ["used_percent": 33, "limit_window_seconds": 18000, "reset_after_seconds": 3600]],
                    "credits": ["has_credits": true, "unlimited": false, "balance": "15"],
                ]
                return (try JSONSerialization.data(withJSONObject: body), 200, [:])
            }
            if path.contains("plan_limit_history") {
                return (try JSONSerialization.data(withJSONObject: ["periods": []]), 200, [:])
            }
            return (Data("{}".utf8), 200, [:])
        }
        let codexLive = CodexLiveIO(readAuth: { CodexAuth(token: "test-tok", account: "acct-1") }, http: http)

        let storage = StorageProvider.inMemory()
        let (context, actions, _) = makeTestContext(storage: storage)
        let localMemory = UsageLocalMemory()
        let feature = LLMUsageFeature(
            context: context,
            environment: { provider in
                LLMUsageEnvironment.fixture(root, log: { try await provider.usage() }, codexLive: codexLive, claudeIO: .inert)
            },
            local: localMemory,
            menuBarItem: false
        )

        // Start #1
        await feature.start()
        await feature.waitUntilReady()
        #expect(actions.actions.map(\.id).contains(LLMUsageFeature.refreshAction))
        #expect(actions.actions.map(\.id).contains(LLMUsageFeature.menuBarAction))
        let model = try #require(feature.model)
        #expect(!model.active, "Nothing polls while neither menu bar item nor surface is shown")

        // Opening the page activates collection and scans all four log sources into GRDB.
        model.setPresented(true, for: .page)
        #expect(model.active)
        await model.tokens.settle()
        await waitUntil { model.tokens.liveLimits != nil && model.loaded }

        let claudeChart = model.chart(provider: "Claude", range: "7d", metric: "Input")
        #expect(claudeChart.totals.first { $0.name == "Input" }?.value == 1070, "Claude Code 1000 + Pi 70")
        #expect(claudeChart.sources.map(\.name).sorted() == ["Claude Code", "Pi"])

        let openAIChart = model.chart(provider: "OpenAI", range: "7d", metric: "Input")
        #expect(openAIChart.totals.first { $0.name == "Input" }?.value == 130, "Codex uncached 100 + OpenCode 30")
        #expect(openAIChart.sources.map(\.name).sorted() == ["Codex", "OpenCode"])
        #expect(model.planName(provider: "OpenAI") == "Plus")
        #expect(model.credits(provider: "OpenAI") == "Additional usage: 15 credits")

        // Verify records actually landed in GRDB UsageLogStore.
        let stored = try await storage.usage().records(from: now.addingTimeInterval(-3600), to: .distantFuture, provider: nil)
        #expect(stored.count == 4)

        // Stop #1: everything stops and actions & model are released.
        await feature.stop()
        #expect(feature.model == nil)
        #expect(!model.active)
        #expect(!model.claude.active)
        #expect(actions.actions.isEmpty)

        // Start #2: clean restart re-registers actions, re-attaches model, and reads existing DB records.
        await feature.start()
        await feature.waitUntilReady()
        #expect(actions.actions.count == 2)
        let restarted = try #require(feature.model)
        restarted.setPresented(true, for: .popup)
        await restarted.tokens.settle()
        #expect(restarted.loaded)
        #expect(restarted.chart(provider: "Claude", range: "7d", metric: "Input").totals.first { $0.name == "Input" }?.value == 1070)

        // Menu bar action toggles setting cleanly.
        let beforeMenu = feature.settings.value.menuBarItem
        try await actions.run(LLMUsageFeature.menuBarAction, ActionInput(source: .test))
        #expect(feature.settings.value.menuBarItem == !beforeMenu)

        // Refresh action triggers refresh cleanly.
        try await actions.run(LLMUsageFeature.refreshAction, ActionInput(source: .test))

        // Stop #2 leaves nothing running.
        await feature.stop()
        #expect(feature.model == nil)
        #expect(!restarted.active)
        #expect(actions.actions.isEmpty)
    }

    @MainActor @Test func tokenModelRecoversFromStorageErrorAndHandlesClockRollover() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))

        // Failing storage surfaces storageError cleanly without crashing.
        let failing = TokenModel(openLog: { throw CocoaError(.fileReadCorruptFile) }, folders: .fixture(root),
                                 claudeDirectory: root.appendingPathComponent("claude"), scanPersistence: ScanStateMemory(),
                                 live: nil, clock: { clock.now })
        failing.setShown(true)
        failing.start()
        await failing.settle()
        #expect(failing.storageError == "The usage log could not be opened.")
        failing.stop()

        // Working storage with clock rollover re-aggregates buckets when the day changes.
        let storage = StorageProvider.inMemory()
        let claudeDir = root.appendingPathComponent("claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try jsonLine([
            "type": "assistant", "timestamp": iso(clock.now.addingTimeInterval(-60)),
            "message": ["id": "rollover-1", "model": "claude-sonnet-4-6", "usage": ["input_tokens": 50]],
        ]).write(to: claudeDir.appendingPathComponent("session.jsonl"))

        let model = TokenModel(openLog: { try await storage.usage() }, folders: .fixture(root),
                               claudeDirectory: claudeDir, scanPersistence: ScanStateMemory(), live: nil, clock: { clock.now })
        model.setShown(true)
        model.start()
        defer { model.stop() }
        await model.settle()
        #expect(model.loaded)
        let firstEnd = model.summary(.claude, account: false, range: .week, metric: .input).buckets.last?.start

        // Advance clock by 2 days and force refresh; bucket ends move forward even with no new log lines.
        clock.advance(2 * 86_400)
        model.refresh(forceLocal: true)
        await model.settle()
        let laterEnd = model.summary(.claude, account: false, range: .week, metric: .input).buckets.last?.start
        #expect(laterEnd != firstEnd)
    }

    @MainActor @Test func stopFollowedByConcurrentStartDoesNotWipeNewModel() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let saveGate = SaveGate()
        let persistence = GatedLocalPersistence(gate: saveGate)
        let (context, _, _) = makeTestContext(storage: .inMemory())
        let feature = LLMUsageFeature(
            context: context,
            environment: { provider in
                LLMUsageEnvironment.fixture(root, log: { try await provider.usage() }, codexLive: nil, claudeIO: .inert)
            },
            local: persistence,
            menuBarItem: false
        )

        await feature.start()
        await feature.waitUntilReady()
        let firstModel = try #require(feature.model)
        // Mark local state dirty so stop()'s flush() suspends inside save().
        firstModel.local.update { $0.accountsNoticeDismissed = true }

        let stopTask = Task { await feature.stop() }
        await saveGate.waitUntilSaving()

        // Concurrent start() while stop() is still flushing the old local store.
        await feature.start()
        await feature.waitUntilReady()
        let secondModel = try #require(feature.model)
        #expect(secondModel !== firstModel)

        await saveGate.release()
        await stopTask.value
        #expect(feature.model === secondModel, "Resuming stop() must not wipe out the newly started model")
        await feature.stop()
    }

    @MainActor @Test func windowVisibilityDoesNotLeakTrueAfterDeallocButDeliversFalse() async throws {
        var events: [Bool] = []
        do {
            var view: UsageWindowVisibility.VisibilityView? = UsageWindowVisibility.VisibilityView { events.append($0) }
            view?.deliver(true)
            view = nil
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(events.isEmpty, "A view deallocated before its queued true callback must not leak true")

        var events2: [Bool] = []
        var view2: UsageWindowVisibility.VisibilityView? = UsageWindowVisibility.VisibilityView { events2.append($0) }
        view2?.deliver(true)
        try await Task.sleep(for: .milliseconds(30))
        #expect(events2 == [true])
        view2?.deliver(false)
        view2 = nil
        try await Task.sleep(for: .milliseconds(30))
        #expect(events2 == [true, false], "A queued false callback still delivers after dealloc")
    }

    @MainActor @Test func tokenModelBacksOffFailingChatGPTHistoryEndpoints() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let scheduleClock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let usageCalls = TestCounter()
        let historyCalls = TestCounter()
        let activityCalls = TestCounter()
        let http = FakeUsageHTTP { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/usage") {
                usageCalls.increment()
                let body: [String: Any] = [
                    "plan_type": "plus",
                    "rate_limit": ["primary_window": ["used_percent": 20, "limit_window_seconds": 18000, "reset_after_seconds": 3600]],
                ]
                return (try JSONSerialization.data(withJSONObject: body), 200, [:])
            }
            if path.contains("plan_limit_history") {
                historyCalls.increment()
                return (Data("{}".utf8), 429, ["Retry-After": "900"])
            }
            activityCalls.increment()
            return (Data("{}".utf8), 503, [:])
        }
        let codexLive = CodexLiveIO(readAuth: { CodexAuth(token: "tok", account: "acct") }, http: http)
        let storage = StorageProvider.inMemory()
        let model = TokenModel(openLog: { try await storage.usage() }, folders: .fixture(root),
                               claudeDirectory: root.appendingPathComponent("claude"), scanPersistence: ScanStateMemory(),
                               live: codexLive, scheduleClock: { scheduleClock.now })
        model.start()
        defer { model.stop() }
        await model.liveTask?.value
        #expect(usageCalls.count == 1)
        #expect(historyCalls.count == 1)
        #expect(activityCalls.count == 1)

        // Advance 2 minutes: /usage runs again, but failing history/activity respect Retry-After (900s).
        scheduleClock.advance(120)
        model.refresh()
        await model.liveTask?.value
        #expect(usageCalls.count == 2)
        #expect(historyCalls.count == 1, "Failing history endpoint must not be hammered every 2 minutes")
        #expect(activityCalls.count == 1, "Failing activity endpoint must not be hammered every 2 minutes")

        // Advance past 900s Retry-After: history/activity are tried again.
        scheduleClock.advance(800)
        model.refresh()
        await model.liveTask?.value
        #expect(usageCalls.count == 3)
        #expect(historyCalls.count == 2)
        #expect(activityCalls.count == 2)
    }

    @MainActor @Test func claudeCodeEmptyRecordSliceDoesNotAbortOlderFileScan() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let claudeDir = root.appendingPathComponent("claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        // Newest file has only user lines (0 usage records); older file has an assistant usage record.
        let newest = claudeDir.appendingPathComponent("newest-empty.jsonl")
        try jsonLine(["type": "user", "timestamp": iso(now.addingTimeInterval(-30)), "content": "hello"]).write(to: newest)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-30)], ofItemAtPath: newest.path)

        let older = claudeDir.appendingPathComponent("older-usage.jsonl")
        try jsonLine([
            "type": "assistant", "timestamp": iso(now.addingTimeInterval(-3600)),
            "message": ["id": "older-1", "model": "claude-sonnet-4-6", "usage": ["input_tokens": 420, "output_tokens": 80]],
        ]).write(to: older)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-3600)], ofItemAtPath: older.path)

        // First verify ClaudeCodeScanner explicitly distinguishes normal incomplete slice (failed == false) from sink error (failed == true).
        let failingSink = UsageRecordCollector()
        let scanner = ClaudeCodeScanner(sink: failingSink, persistence: ScanStateMemory())
        let emptySlice = await scanner.scan(roots: [claudeDir], until: .distantPast)
        #expect(!emptySlice.complete)
        #expect(emptySlice.records.isEmpty)
        #expect(!emptySlice.failed, "An empty-record slice that hit deadline did not fail")
        await failingSink.setFailing(true)
        let failedSlice = await scanner.scan(roots: [claudeDir], until: .distantPast)
        #expect(failedSlice.failed, "A sink write failure must set failed == true")

        // Now verify TokenModel with scanSlice == 0 continues past the 0-record slice and aggregates the older file.
        let storage = StorageProvider.inMemory()
        let model = TokenModel(openLog: { try await storage.usage() }, folders: .fixture(root),
                               claudeDirectory: claudeDir, scanPersistence: ScanStateMemory(), live: nil, scanSlice: 0)
        model.setShown(true)
        model.start()
        defer { model.stop() }
        await model.settle()
        #expect(!model.readingOlder)
        #expect(model.loaded)
        #expect(model.summary(.claude, account: false, range: .week, metric: .input).totals[.input] == 420)
    }
}

private actor SaveGate {
    private var saving = false
    private var started: CheckedContinuation<Void, Never>?
    private var released = false
    private var waiting: CheckedContinuation<Void, Never>?

    func enterAndWait() async {
        saving = true; started?.resume(); started = nil
        if !released { await withCheckedContinuation { waiting = $0 } }
    }

    func waitUntilSaving() async {
        if !saving { await withCheckedContinuation { started = $0 } }
    }

    func release() {
        released = true; waiting?.resume(); waiting = nil
    }
}

private final class GatedLocalPersistence: UsageLocalPersistence, @unchecked Sendable {
    private let gate: SaveGate
    private let lock = NSLock()
    private var data: Data?
    init(gate: SaveGate) { self.gate = gate }
    func load() -> Data? { lock.withLock { data } }
    func save(_ data: Data) {
        lock.withLock { self.data = data }
        let semaphore = DispatchSemaphore(value: 0)
        let gate = self.gate
        Task {
            await gate.enterAndWait()
            semaphore.signal()
        }
        semaphore.wait()
    }
}

// MARK: - Test concurrency helpers

private actor ReplyGate {
    private var started = false
    private var start: CheckedContinuation<Void, Never>?
    private var reply: CheckedContinuation<Usage, Never>?

    func wait() async -> Usage {
        started = true; start?.resume(); start = nil
        return await withCheckedContinuation { reply = $0 }
    }

    func waitUntilStarted() async {
        if !started { await withCheckedContinuation { start = $0 } }
    }

    func release() {
        reply?.resume(returning: Usage(limits: [Limit(id: "five_hour", label: "Session", pct: 42, resetsAt: Date().addingTimeInterval(3600), window: 18000)]))
        reply = nil
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raw: Bool
    init(_ value: Bool) { raw = value }
    var value: Bool {
        get { lock.withLock { raw } }
        set { lock.withLock { raw = newValue } }
    }
}
