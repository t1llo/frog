import Foundation
import SQLite3
import Testing
@testable import LLMUsageFeature

@Suite struct UsageParsingTests {
    @Test func claudeStreamingDeduplicationAndPartialLineAcrossScans() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(), file = root.appendingPathComponent("fixture.jsonl")
        func line(_ id: String, _ output: Int) throws -> Data {
            try jsonLine(["type": "assistant", "timestamp": iso(now),
                          "message": ["id": id, "model": "claude-sonnet-4-6", "usage": ["input_tokens": 3, "output_tokens": output, "cache_read_input_tokens": 100]]])
        }
        let tail = try line("second", 5)
        try (line("first", 10) + line("first", 20) + tail.dropLast()).write(to: file)
        let sink = UsageRecordCollector()
        let scanner = ClaudeCodeScanner(sink: sink, persistence: ScanStateMemory())
        let first = await scanner.scan(roots: [root])
        #expect(first.records.count == 1)
        #expect(first.records["first"]?.output == 20)
        try append(Data([10]), to: file)
        let complete = await scanner.scan(roots: [root])
        #expect(complete.records.keys.sorted() == ["second"], "Only the line finished since the last pass is read")
        let repeated = await scanner.scan(roots: [root])
        #expect(repeated.records.isEmpty)
        let all = await sink.tokenRecords
        #expect(all.keys.sorted() == ["claude:first", "claude:second"])
        let summary = summarizeMetrics(Array(all.values), provider: .claude, range: .week, now: now.addingTimeInterval(1))[.input] ?? TokenSummary()
        #expect(summary.totalTokens == 231)
        #expect(summary.buckets.reduce(0) { $0 + $1.value } == 6)
    }

    /// A month of logs takes minutes to read after a launch; the newest file comes first and each slice is handed
    /// back, so today's calls show before the older ones are read.
    @Test func scanReadsTheNewestTranscriptFirstAndStopsAtTheDeadline() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        for (name, age) in [("old", 5 * 86_400.0), ("new", 60.0)] {
            let file = root.appendingPathComponent("\(name).jsonl")
            try jsonLine(["type": "assistant", "timestamp": iso(now.addingTimeInterval(-age)),
                          "message": ["id": name, "model": "claude-opus-5-5", "usage": ["input_tokens": 1_000, "output_tokens": 100]]]).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: file.path)
        }
        let sink = UsageRecordCollector()
        let scanner = ClaudeCodeScanner(sink: sink, persistence: ScanStateMemory())
        let first = await scanner.scan(roots: [root], until: .distantPast)
        #expect(!first.complete)
        #expect(first.records.values.map(\.model) == ["claude-opus-5-5"])
        let record = try #require(first.records["new"], "The newest file is read first")
        #expect(record.input == 1_000)
        #expect(abs((record.cost ?? 0) - 0.006) < 1e-9, "1,000 input at $4 and 100 output at $20 per million")
        let firstRevision = await scanner.revision
        let rest = await scanner.scan(roots: [root], until: .distantPast)
        #expect(rest.complete)
        #expect(rest.records.keys.sorted() == ["old"])
        #expect(await sink.records.count == 2)
        #expect(await scanner.revision > firstRevision)
    }

    @Test func logLinesCrossingAReadBoundaryAreNeitherLostNorSplitNorReadTwice() throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("lines.jsonl")
        let lines = ["first", "", "a line that is longer than every small read below", "x", "", "{\"k\":1}"]
        let written = lines.joined(separator: "\n") + "\n", unfinished = "still being wri"
        // Every byte, the byte before a newline, the newline itself and the byte after it end a read.
        for chunk in [1, 2, 3, 5, 6, 7, 16, 64, 1 << 20] {
            try Data((written + unfinished).utf8).write(to: file)
            var seen: [String] = []
            let consumed = usageLines(in: file, from: 0, chunk: chunk) { seen.append(String(decoding: $0, as: UTF8.self)) }
            #expect(seen == lines, "reads of \(chunk)")
            #expect(consumed == UInt64(written.utf8.count), "The unfinished last line waits for the next pass")
            try append(Data("tten\nlast\n".utf8), to: file)
            seen = []
            let rest = usageLines(in: file, from: consumed, chunk: chunk) { seen.append(String(decoding: $0, as: UTF8.self)) }
            #expect(seen == ["still being written", "last"], "reads of \(chunk)")
            #expect(consumed + rest == UInt64((written + unfinished).utf8.count + 10))
            var extra = 0
            #expect(usageLines(in: file, from: consumed + rest, chunk: chunk) { _ in extra += 1 } == 0)
            #expect(extra == 0, "Nothing is left")
        }
        var none = 0
        #expect(usageLines(in: root.appendingPathComponent("missing.jsonl"), from: 0) { _ in none += 1 } == 0)
        #expect(none == 0)
    }

    @Test func transcriptLargerThanOneReadCountsEveryResponseOnce() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let time = iso(Date()), responses = 1200
        var data = Data()
        for index in 0..<responses {
            // Tool output between two replies, of a length that moves the line ends around.
            data += try jsonLine(["type": "user", "timestamp": time, "content": String(repeating: "o", count: 900 + index % 257)])
            data += try jsonLine(["type": "assistant", "timestamp": time,
                                  "message": ["id": "reply-\(index)", "model": "claude-sonnet-4-6", "usage": ["input_tokens": 1, "output_tokens": index]]])
        }
        #expect(data.count > 1 << 20, "The fixture has to span more than one read")
        let partial = try jsonLine(["type": "assistant", "timestamp": time,
                                    "message": ["id": "unfinished", "model": "claude-sonnet-4-6", "usage": ["input_tokens": 1, "output_tokens": 7]]])
        try (data + partial.dropLast()).write(to: root.appendingPathComponent("large.jsonl"))
        let sink = UsageRecordCollector()
        let scanner = ClaudeCodeScanner(sink: sink, persistence: ScanStateMemory())
        let first = await scanner.scan(roots: [root])
        let repeated = await scanner.scan(roots: [root])
        #expect(first.records.count == responses)
        #expect(first.records.values.reduce(0) { $0 + $1.output } == responses * (responses - 1) / 2)
        #expect(repeated.records.isEmpty)
        #expect(await sink.records.count == responses)
    }

    @Test func malformedClaudeLinesAreSkippedWithoutLosingTheValidOnes() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        var data = Data("{\"type\":\"assistant\",\"usage\" broken\n".utf8)
        data += Data("not json at all but mentions \"usage\"\n".utf8)
        data += try jsonLine(["type": "assistant", "timestamp": "yesterday-ish", "message": ["id": "bad-date", "model": "claude-sonnet-4-6", "usage": ["output_tokens": 1]]])
        data += try jsonLine(["type": "assistant", "timestamp": iso(now), "message": ["id": "synthetic", "model": "<synthetic>", "usage": ["output_tokens": 1]]])
        data += try jsonLine(["type": "assistant", "timestamp": iso(now), "message": ["id": "no-model", "usage": ["output_tokens": 1]]])
        data += try jsonLine(["type": "assistant", "timestamp": iso(now), "message": ["model": "claude-sonnet-4-6", "usage": ["output_tokens": 1]]])
        data += try jsonLine(["type": "assistant", "timestamp": iso(now.addingTimeInterval(-40 * 86_400)),
                              "message": ["id": "too-old", "model": "claude-sonnet-4-6", "usage": ["output_tokens": 1]]])
        data += try jsonLine(["type": "assistant", "timestamp": iso(now),
                              "message": ["id": "odd-counts", "model": "claude-sonnet-4-6",
                                          "usage": ["input_tokens": -5, "output_tokens": true, "cache_read_input_tokens": "12", "cache_creation_input_tokens": 1e300]]])
        data += try jsonLine(["type": "assistant", "timestamp": iso(now),
                              "message": ["id": "good", "model": "claude-sonnet-4-6",
                                          "usage": ["input_tokens": 10, "output_tokens": 20, "cache_creation_input_tokens": 30,
                                                    "cache_creation": ["ephemeral_1h_input_tokens": 50]]]])
        try data.write(to: root.appendingPathComponent("mixed.jsonl"))
        let scan = await ClaudeCodeScanner(sink: UsageRecordCollector(), persistence: ScanStateMemory()).scan(roots: [root])
        #expect(scan.records.keys.sorted() == ["good", "odd-counts"])
        let odd = try #require(scan.records["odd-counts"])
        #expect(odd.input == 0 && odd.output == 0 && odd.cacheRead == 0 && odd.cacheWrite == 0, "Counts that are not counts read as none")
        let good = try #require(scan.records["good"])
        #expect(good.cacheWrite == 30 && good.cacheWrite1h == 30, "The one-hour part never exceeds the writes")
    }

    @Test func codexResponseRecordsSupersedeRunningTotals() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func line(_ type: String, _ payload: [String: Any]) throws -> Data {
            try jsonLine(["timestamp": iso(Date()), "type": type, "payload": payload])
        }
        let counts = ["input_tokens": 100, "cached_input_tokens": 80, "output_tokens": 10, "reasoning_output_tokens": 6, "total_tokens": 110]
        var data = try line("session_meta", ["id": "fixture-thread"])
        data += try line("turn_context", ["model": "gpt-5.1"])
        data += try line("event_msg", ["type": "token_count", "info": ["last_token_usage": counts, "total_token_usage": counts]])
        data += try line("token_usage_record", ["thread_id": "fixture-thread", "response_id": "response", "usage": counts])
        try data.write(to: folder.appendingPathComponent("rollout.jsonl"))
        let scan = await CodexScanner(root: root, sink: UsageRecordCollector(), persistence: ScanStateMemory()).scan()
        #expect(scan.records.count == 1)
        let record = try #require(scan.records.values.first)
        #expect(record.input == 20 && record.cacheRead == 80 && record.output == 10)
    }

    @Test func openCodeRereadsMutableRowsAndDeduplicatesCopies() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var db: OpaquePointer?
        #expect(sqlite3_open(root.appendingPathComponent("opencode-fixture.db").path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        #expect(sqlite3_exec(db, "CREATE TABLE message (time_created INTEGER, data TEXT);", nil, nil, nil) == SQLITE_OK)
        let time = Int64(Date().timeIntervalSince1970 * 1000)
        let json = try JSONSerialization.data(withJSONObject: ["role": "assistant", "providerID": "openai", "modelID": "gpt-5.1",
                                                               "time": ["created": time, "completed": time + 1],
                                                               "tokens": ["input": 3, "output": 10, "reasoning": 5, "cache": ["read": 100, "write": 20]]])
        let sql = "INSERT INTO message VALUES (\(time), '\(String(decoding: json, as: UTF8.self))');"
        for _ in 0..<2 { #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK) }
        let reader = OpenCodeReader(root: root, sink: UsageRecordCollector(), persistence: ScanStateMemory())
        let first = await reader.scan()
        #expect(first.records.count == 1)
        #expect(first.records.values.first?.output == 15)
        #expect(first.found)
        let unchanged = await reader.scan()
        #expect(unchanged.records.isEmpty, "An unchanged database is not opened again")
        #expect(sqlite3_exec(db, "DELETE FROM message;", nil, nil, nil) == SQLITE_OK)
        let empty = await reader.scan()
        #expect(empty.records.isEmpty)
        #expect(empty.warning == nil)
    }

    @Test func modernCodexSessionIDsStreamingCopiesAndProviderScope() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let time = iso(Date())
        func line(_ type: String, _ payload: [String: Any]) throws -> Data {
            try jsonLine(["timestamp": time, "type": type, "payload": payload])
        }
        func response(_ output: Int, session: String? = "session-fixture", id: String? = "reply-fixture") throws -> Data {
            var payload: [String: Any] = ["usage": ["input_tokens": 100, "cached_input_tokens": 70,
                                                    "cache_write_input_tokens": 10, "output_tokens": output, "reasoning_output_tokens": 3]]
            if let session { payload["session_id"] = session }
            if let id { payload["response_id"] = id }
            return try line("token_usage_record", payload)
        }
        var data = try line("session_meta", ["id": "session-fixture", "model_provider": "openai"])
        data += try line("turn_context", ["model": "gpt-5.1"])
        data += try response(12)
        data += try response(4)  // A resumed copy must not lower the response's counters.
        data += try response(6, session: nil, id: "without-session")
        data += try response(7, id: nil)  // Observed format permits a missing response ID.
        data += try response(90, session: "other-session", id: "copied-parent")
        try data.write(to: folder.appendingPathComponent("modern.jsonl"))
        var local = try line("session_meta", ["id": "local-fixture", "model_provider": "ollama"])
        local += try line("turn_context", ["model": "gpt-5.1"])
        local += try line("token_usage_record", ["thread_id": "local-fixture", "response_id": "not-openai",
                                                 "usage": ["input_tokens": 900, "output_tokens": 900]])
        try local.write(to: folder.appendingPathComponent("local.jsonl"))
        let sink = UsageRecordCollector()
        let scanner = CodexScanner(root: root, sink: sink, persistence: ScanStateMemory())
        let first = await scanner.scan()
        let repeated = await scanner.scan()
        let records = Array(first.records.values)
        #expect(records.count == 3)
        #expect(records.map(\.output).sorted() == [6, 7, 12])
        #expect(records.reduce(0) { $0 + $1.input } == 60)
        #expect(records.reduce(0) { $0 + $1.cacheRead } == 210)
        #expect(records.reduce(0) { $0 + $1.cacheWrite } == 30)
        #expect(repeated.records.isEmpty)
        #expect(await sink.tokenRecords.values.map(\.output).sorted() == [6, 7, 12])
    }

    @Test func openCodeMalformedRowsDoNotHideValidUsageAndMissingTimestampUsesColumn() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var db: OpaquePointer?
        #expect(sqlite3_open(root.appendingPathComponent("opencode.db").path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        #expect(sqlite3_exec(db, "CREATE TABLE message (time_created INTEGER, data TEXT);", nil, nil, nil) == SQLITE_OK)
        let time = Int64(Date().timeIntervalSince1970 * 1000)
        #expect(sqlite3_exec(db, "INSERT INTO message VALUES (\(time), '{incomplete');", nil, nil, nil) == SQLITE_OK)
        let json = try JSONSerialization.data(withJSONObject: ["role": "assistant", "providerID": "anthropic",
                                                               "modelID": "claude-sonnet-4-6", "time": ["completed": time + 1],
                                                               "tokens": ["input": 5, "output": 10, "reasoning": 2,
                                                                          "cache": ["read": 30, "write": 4]]])
        let sql = "INSERT INTO message VALUES (\(time), '\(String(decoding: json, as: UTF8.self))');"
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        let scan = await OpenCodeReader(root: root, sink: UsageRecordCollector(), persistence: ScanStateMemory()).scan()
        #expect(scan.records.count == 1)
        let record = try #require(scan.records.values.first)
        #expect(record.source == .opencode)
        #expect(record.provider == .claude)
        #expect(record.output == 12)
        #expect(abs(record.date.timeIntervalSince1970 - Double(time) / 1000) < 0.001)
    }

    @Test func openCodeModelNamesLoseProviderAndEffort() {
        #expect(OpenCodeReader.normalize("openai/gpt-5.2-medium") == "gpt-5.2")
        #expect(OpenCodeReader.normalize("claude-sonnet-4-6") == "claude-sonnet-4-6")
        #expect(OpenCodeReader.normalize("a/b/gpt-5-xhigh") == "gpt-5")
    }

    @Test func expiredCodexWindowIsUnknownInsteadOfAnInventedZero() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let limits = CodexLimits(asOf: now.addingTimeInterval(-600), usage: Usage(limits: [
            Limit(id: "session", label: "Session", pct: 83, resetsAt: now.addingTimeInterval(-1), window: 18000),
            Limit(id: "week", label: "Week", pct: 54, resetsAt: now.addingTimeInterval(3600), window: 604800),
        ]), plan: "plus", live: false, credits: nil)
        #expect(limits.current(now: now).limits.map(\.id) == ["week"])
        #expect(limits.current(now: now.addingTimeInterval(3600)).limits.isEmpty)
    }

    @Test func loggedCodexLimitsAreAsOldAsTheirMainPlanSnapshot() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let main = now.addingTimeInterval(-3600), model = now.addingTimeInterval(-300)
        func snapshot(at date: Date, _ limits: [String: Any]) throws -> Data {
            try jsonLine(["timestamp": iso(date), "type": "event_msg", "payload": ["type": "token_count", "rate_limits": limits]])
        }
        let window: [String: Any] = ["used_percent": 40, "window_minutes": 300, "resets_at": now.addingTimeInterval(3600).timeIntervalSince1970]
        var data = try snapshot(at: main, ["primary": window, "plan_type": "plus"])
        // A model with its own allowance logs its own limit id, later than the main plan's.
        data += try snapshot(at: model, ["limit_id": "codex_fixture_model", "limit_name": "Fixture model", "primary": window])
        try data.write(to: folder.appendingPathComponent("rollout.jsonl"))
        let scanned = await CodexScanner(root: root, sink: UsageRecordCollector(), persistence: ScanStateMemory()).scan()
        let limits = try #require(scanned.limits)
        #expect(limits.usage.limits.count == 2)
        #expect(limits.asOf == main, "A newer live reading of the main plan must not lose to an older logged one")

        let other = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: other) }
        try FileManager.default.createDirectory(at: other.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        try snapshot(at: model, ["limit_id": "codex_fixture_model", "primary": window]).write(to: other.appendingPathComponent("sessions/rollout.jsonl"))
        let alone = await CodexScanner(root: other, sink: UsageRecordCollector(), persistence: ScanStateMemory()).scan()
        #expect(alone.limits?.asOf == model, "Without a main plan snapshot the newest one dates the set")
    }

    @Test func codexLimitSnapshotsSurviveARestartWithoutRereadingTheLog() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let window: [String: Any] = ["used_percent": 40, "window_minutes": 300, "resets_at": now.addingTimeInterval(3600).timeIntervalSince1970]
        try jsonLine(["timestamp": iso(now), "type": "event_msg", "payload": ["type": "token_count", "rate_limits": ["primary": window]]])
            .write(to: folder.appendingPathComponent("rollout.jsonl"))
        let persistence = ScanStateMemory()
        _ = await CodexScanner(root: root, sink: UsageRecordCollector(), persistence: persistence).scan()
        let again = await CodexScanner(root: root, sink: UsageRecordCollector(), persistence: persistence).scan()
        #expect(again.records.isEmpty)
        #expect(again.limits?.usage.limits.first?.pct == 40)
    }

    @Test func codexCacheBoundsAndLegacyTotalsAreScopedToSession() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let time = iso(Date())
        func line(_ type: String, _ payload: [String: Any]) throws -> Data {
            try jsonLine(["timestamp": time, "type": type, "payload": payload])
        }
        let counts = ["input_tokens": 100, "cached_input_tokens": 80, "output_tokens": 10, "total_tokens": 110]
        for id in ["first", "second"] {
            var data = try line("session_meta", ["id": id])
            data += try line("turn_context", ["model": "gpt-5.1"])
            data += try line("event_msg", ["type": "token_count", "info": ["total_token_usage": counts, "last_token_usage": counts]])
            try data.write(to: folder.appendingPathComponent("\(id).jsonl"))
        }
        let scanner = CodexScanner(root: root, sink: UsageRecordCollector(), persistence: ScanStateMemory())
        let legacy = await scanner.scan()
        #expect(legacy.records.count == 2, "Independent sessions can report identical totals at the same time")
        var bounded = try line("session_meta", ["id": "bounded"])
        bounded += try line("token_usage_record", ["session_id": "bounded", "response_id": "bounded-reply",
                                                   "usage": ["input_tokens": 10, "cached_input_tokens": 99, "cache_write_input_tokens": 90,
                                                             "output_tokens": true, "reasoning_output_tokens": -4]])
        try bounded.write(to: folder.appendingPathComponent("bounded.jsonl"))
        let next = await scanner.scan()
        let record = try #require(next.records.values.first { $0.model == "unknown" })
        #expect(record.input == 0 && record.cacheRead == 10)
        #expect(record.cacheWrite == 0 && record.output == 0)
    }

    @Test func sourceTotalsKeepOpenCodeInsideProviderAndAccountDaysReplaceSources() throws {
        let now = try #require(isoDate("2026-10-10T12:00:00Z")), yesterday = now.addingTimeInterval(-86400)
        func record(_ date: Date, _ provider: Provider, _ source: Source, _ count: Int) -> TokenRecord {
            TokenRecord(date: date, model: "fixture-model", provider: provider, source: source, input: count, output: 0, cacheWrite: 0, cacheRead: 0, cost: nil)
        }
        let local = [record(yesterday, .openai, .codex, 10), record(yesterday, .openai, .opencode, 20),
                     record(now, .openai, .opencode, 5), record(now, .claude, .opencode, 99)]
        let measured = summarizeMetrics(local, provider: .openai, range: .week, now: now)[.input] ?? TokenSummary()
        #expect(measured.bySource.map(\.name) == ["OpenCode", "Codex"])
        #expect(measured.bySource.map(\.value) == [25, 10])
        let reconciled = reconciledOpenAIRecords(local: local, account: [record(yesterday, .openai, .chatgpt, 40)])
        let account = summarizeMetrics(reconciled, provider: .openai, range: .week, now: now, calendar: usageUTCCalendar)[.input] ?? TokenSummary()
        #expect(account.bySource.map(\.name) == ["ChatGPT account", "OpenCode"])
        #expect(account.bySource.map(\.value) == [40, 5])
        #expect(account.bySource.reduce(0) { $0 + $1.value } == account.totals[.input])
        #expect(Provider(rawValue: "OpenCode") == nil)
    }

    @Test func accountReportsReplaceWholeUTCDaysWhileRecentLocalUsageRemains() throws {
        let first = try #require(isoDate("2026-10-01T12:00:00Z")), next = first.addingTimeInterval(86400)
        func record(_ date: Date, _ source: Source, _ input: Int) -> TokenRecord {
            TokenRecord(date: date, model: "gpt-5.1", provider: .openai, source: source, input: input, output: 0, cacheWrite: 0, cacheRead: 0, cost: 0)
        }
        let result = reconciledOpenAIRecords(local: [record(first, .codex, 10), record(first, .opencode, 20), record(next, .codex, 5)],
                                             account: [record(first, .chatgpt, 40)])
        #expect(result.map(\.input).sorted() == [5, 40])
    }

    @Test func anEmptyAccountDayAfterTheReportsOwnDateIsNotYetReported() throws {
        let activity = try #require(parseAccountActivity(["stats": ["lifetime_tokens": 40.0, "daily_usage_buckets": [
            ["start_date": "2026-09-30", "tokens": 40], ["start_date": "2026-10-01", "tokens": 0],
            ["start_date": "2026-10-02", "tokens": 0]]], "metadata": ["stats_as_of": "2026-10-01"]], breakdown: nil))
        func local(_ time: String, _ input: Int) -> TokenRecord {
            TokenRecord(date: isoDate(time) ?? .distantPast, model: "gpt-5.1", provider: .openai, source: .codex, input: input, output: 0, cacheWrite: 0, cacheRead: 0, cost: 0)
        }
        let result = reconciledOpenAIRecords(local: [local("2026-09-30T12:00:00Z", 10), local("2026-10-01T12:00:00Z", 20), local("2026-10-02T12:00:00Z", 5)],
                                             account: estimatedRecords(activity, mix: .codex), asOf: activity.asOf)
        #expect(result.filter { $0.source == .codex }.map(\.input) == [5],
                "A zero up to the report's date is reported; one after it has not been aggregated yet")
    }

    @Test func piScannerDeduplicatesForksFiltersProvidersAndSkipsIncompleteTail() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let stampMs = Int64((now.timeIntervalSince1970 - 120) * 1000)
        func piMessage(provider: String, model: String, input: Int, output: Int, read: Int = 0, write: Int = 0, write1h: Int = 0, ts: Int64? = nil) throws -> Data {
            var usage: [String: Any] = ["input": input, "output": output, "cacheRead": read, "cacheWrite": write, "cacheWrite1h": write1h]
            if write1h == 0 { usage.removeValue(forKey: "cacheWrite1h") }
            var msg: [String: Any] = ["role": "assistant", "provider": provider, "model": model, "usage": usage]
            if let ts { msg["timestamp"] = ts }
            return try jsonLine(["type": "message", "timestamp": iso(now.addingTimeInterval(-120)), "message": msg])
        }
        let shared = try piMessage(provider: "anthropic", model: "claude-sonnet-4-6", input: 100, output: 20, read: 50, write: 10, write1h: 4, ts: stampMs)
        let codexLine = try piMessage(provider: "openai-codex", model: "gpt-5.1", input: 40, output: 10, ts: stampMs + 1000)
        let ignoredBedrock = try piMessage(provider: "bedrock", model: "claude-sonnet-4-6", input: 999, output: 999, ts: stampMs + 2000)
        let compaction = try jsonLine(["type": "compaction", "tokensBefore": 50000, "timestamp": iso(now)])
        let noStamp = try piMessage(provider: "openai", model: "gpt-5.2", input: 5, output: 2, ts: nil)
        let incomplete = try piMessage(provider: "anthropic", model: "claude-sonnet-4-6", input: 77, output: 77, ts: stampMs + 5000).dropLast()

        try (shared + codexLine + ignoredBedrock + compaction + noStamp + incomplete).write(to: root.appendingPathComponent("session-1.jsonl"))
        // Forked copy with the same shared message must count once.
        try (shared + noStamp).write(to: root.appendingPathComponent("session-2-fork.jsonl"))

        let sink = UsageRecordCollector()
        let scanner = PiScanner(root: root, sink: sink, persistence: ScanStateMemory())
        let first = await scanner.scan()
        #expect(first.count == 3)
        let all = Array(await sink.tokenRecords.values)
        #expect(all.filter { $0.provider == .claude }.map(\.input) == [100])
        #expect(all.filter { $0.provider == .claude }.map(\.cacheWrite1h) == [4])
        #expect(all.filter { $0.provider == .openai }.map(\.input).sorted() == [5, 40])
        #expect(all.allSatisfy { $0.source == .pi })
        let repeated = await scanner.scan()
        #expect(repeated.isEmpty, "Unchanged Pi files are not parsed again")
    }

    @Test func openCodeV2SessionMessageWALUpdatesAndReadOnlyFallback() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("opencode.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        func sql(_ statement: String) { #expect(sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK) }
        sql("PRAGMA journal_mode=WAL;")
        sql("CREATE TABLE message (time_created INTEGER, data TEXT);")
        sql("CREATE TABLE session_message (id TEXT, type TEXT, time_created INTEGER, data TEXT);")
        let time = Int64(Date().timeIntervalSince1970 * 1000)
        sql("INSERT INTO message VALUES (\(time - 1000), '{\"role\":\"assistant\",\"providerID\":\"openai\",\"modelID\":\"gpt-5.1\",\"time\":{\"completed\":\(time - 999)},\"tokens\":{\"input\":10}}');")
        let v2Data = "{\"model\":{\"providerID\":\"openai\",\"id\":\"gpt-5.1\"},\"time\":{\"created\":\(time),\"completed\":\(time+1)},\"tokens\":{\"input\":100,\"output\":20,\"reasoning\":30,\"cache\":{\"read\":40,\"write\":5}}}"
        sql("INSERT INTO session_message VALUES ('original', 'assistant', \(time), '\(v2Data)'), ('fork-copy', 'assistant', \(time), '\(v2Data)'), ('user', 'user', \(time), '\(v2Data)');")

        let sink = UsageRecordCollector()
        let reader = OpenCodeReader(root: root, sink: sink, persistence: ScanStateMemory())
        let first = await reader.scan()
        #expect(first.warning == nil)
        #expect(first.records.count == 2)
        #expect(first.records.values.reduce(0) { $0 + $1.input } == 110)
        #expect(first.records.values.reduce(0) { $0 + $1.output } == 50, "Reasoning bills as output")

        sql("UPDATE session_message SET data=json_set(data,'$.tokens.input',120) WHERE id IN ('original','fork-copy');")
        let updated = await reader.scan()
        #expect(updated.records.values.reduce(0) { $0 + $1.input } == 130)
        #expect(await sink.records.count == 2, "Updating a completed message overwrites in place instead of double-counting")

        // Closing and removing WAL/SHM simulates OpenCode quitting cleanly.
        sqlite3_close(db); db = nil
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        let stampsBefore = OpenCodeReader.stamps(url)
        let quitReader = OpenCodeReader(root: root, sink: UsageRecordCollector(), persistence: ScanStateMemory())
        let afterQuit = await quitReader.scan()
        #expect(afterQuit.warning == nil)
        #expect(afterQuit.records.values.reduce(0) { $0 + $1.input } == 130)
        #expect(!FileManager.default.fileExists(atPath: url.path + "-wal"), "Immutable read must not recreate -wal")
        #expect(!FileManager.default.fileExists(atPath: url.path + "-shm"), "Immutable read must not recreate -shm")
        #expect(OpenCodeReader.stamps(url) == stampsBefore, "Immutable read must not mutate the database file")
        let cachedAfterQuit = await quitReader.scan()
        #expect(cachedAfterQuit.records.isEmpty, "Unchanged stamps allow stamp caching after OpenCode quits")
    }

    @Test func openCodeSkipsInProgressMessagesAndNeverDoubleCountsOnCompletion() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("opencode.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func sql(_ statement: String) { #expect(sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK) }
        sql("PRAGMA journal_mode=WAL;")
        sql("CREATE TABLE session_message (id TEXT, type TEXT, time_created INTEGER, data TEXT);")
        let time = Int64(Date().timeIntervalSince1970 * 1000)

        // Pass 1: streaming assistant message with partial tokens and no time.completed yet.
        let streaming = "{\"model\":{\"providerID\":\"openai\",\"id\":\"gpt-5.1\"},\"time\":{\"created\":\(time)},\"tokens\":{\"input\":100,\"output\":12,\"reasoning\":0,\"cache\":{\"read\":0,\"write\":0}}}"
        sql("INSERT INTO session_message VALUES ('m1', 'assistant', \(time), '\(streaming)');")

        let sink = UsageRecordCollector()
        let reader = OpenCodeReader(root: root, sink: sink, persistence: ScanStateMemory())
        let pass1 = await reader.scan()
        #expect(pass1.records.isEmpty, "In-progress message without time.completed must not be ingested")
        #expect(await sink.records.isEmpty)

        // Pass 2: message finishes with time.completed and final tokens.
        let completed = "{\"model\":{\"providerID\":\"openai\",\"id\":\"gpt-5.1\"},\"time\":{\"created\":\(time),\"completed\":\(time + 500)},\"tokens\":{\"input\":100,\"output\":80,\"reasoning\":20,\"cache\":{\"read\":40,\"write\":5}}}"
        sql("UPDATE session_message SET data = '\(completed)' WHERE id = 'm1';")
        let pass2 = await reader.scan()
        #expect(pass2.records.count == 1)
        let stored = Array(await sink.tokenRecords.values)
        #expect(stored.count == 1)
        #expect(stored.first?.input == 100)
        #expect(stored.first?.output == 100)
    }

    @Test func codexMultiPassFallbackToResponseRecordNeverDoubleCounts() async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("rollout.jsonl")
        let now = Date()
        func line(_ offset: TimeInterval, _ type: String, _ payload: [String: Any]) throws -> Data {
            try jsonLine(["timestamp": iso(now.addingTimeInterval(offset)), "type": type, "payload": payload])
        }
        let turn1 = ["input_tokens": 100, "cached_input_tokens": 80, "output_tokens": 10, "reasoning_output_tokens": 6, "total_tokens": 110]
        let turn2 = ["input_tokens": 200, "cached_input_tokens": 150, "output_tokens": 30, "reasoning_output_tokens": 5, "total_tokens": 230]
        let totalAfterTurn2 = ["input_tokens": 300, "cached_input_tokens": 230, "output_tokens": 40, "reasoning_output_tokens": 11, "total_tokens": 340]

        // Pass 1: session_meta, turn_context, and event_msg/token_count arrive before token_usage_record.
        var pass1Data = try line(-20, "session_meta", ["id": "thread-mp", "model_provider": "openai"])
        pass1Data += try line(-19, "turn_context", ["model": "gpt-5.1"])
        pass1Data += try line(-18, "event_msg", ["type": "token_count", "info": ["last_token_usage": turn1, "total_token_usage": turn1]])
        try pass1Data.write(to: file)

        let sink = UsageRecordCollector()
        let persistence = ScanStateMemory()
        let scanner = CodexScanner(root: root, sink: sink, persistence: persistence)
        let pass1 = await scanner.scan()
        #expect(pass1.records.count == 1)

        // Pass 2: token_usage_record for turn 1 arrives alongside turn 2's token_count and token_usage_record.
        var pass2Data = try line(-17, "token_usage_record", ["session_id": "thread-mp", "response_id": "resp-1", "usage": turn1])
        pass2Data += try line(-10, "event_msg", ["type": "token_count", "info": ["last_token_usage": turn2, "total_token_usage": totalAfterTurn2]])
        pass2Data += try line(-9, "token_usage_record", ["session_id": "thread-mp", "response_id": "resp-2", "usage": turn2])
        try append(pass2Data, to: file)

        // Recreate scanner from persisted state to also verify FileState persistence across launches.
        let scanner2 = CodexScanner(root: root, sink: sink, persistence: persistence)
        let pass2 = await scanner2.scan()
        #expect(pass2.records.count == 1, "Turn 1 token_usage_record must be suppressed; only turn 2 is newly emitted")

        // Pass 3: a resumed/duplicate copy of resp-1 arrives later and must stay suppressed.
        try append(try line(-5, "token_usage_record", ["session_id": "thread-mp", "response_id": "resp-1", "usage": turn1]), to: file)
        let pass3 = await scanner2.scan()
        #expect(pass3.records.isEmpty)

        let all = Array(await sink.tokenRecords.values)
        #expect(all.count == 2)
        #expect(all.reduce(0) { $0 + $1.input } == 70, "20 (turn 1) + 50 (turn 2)")
        #expect(all.reduce(0) { $0 + $1.cacheRead } == 230, "80 (turn 1) + 150 (turn 2)")
        #expect(all.reduce(0) { $0 + $1.output } == 40, "10 (turn 1) + 30 (turn 2)")
    }

    @Test func pricingTablesHandleDateSuffixesFastModeCacheWriteTTLsAndUnknownModels() throws {
        // claude-sonnet-4-6: $3 input, $15 output, $0.30 cache read; 5m write 1.25x ($3.75), 1h write 2x ($6)
        let sonnet = try #require(apiCost(model: "claude-sonnet-4-6-20260925", input: 1_000_000, output: 1_000_000,
                                          cacheWrite5m: 1_000_000, cacheWrite1h: 1_000_000, cacheRead: 1_000_000, fast: false))
        #expect(abs(sonnet - (3 + 15 + 3.75 + 6 + 0.30)) < 1e-9)
        let fastOpus = try #require(apiCost(model: "claude-opus-4-6", input: 1_000_000, output: 0,
                                            cacheWrite5m: 0, cacheWrite1h: 0, cacheRead: 0, fast: true))
        #expect(abs(fastOpus - 10.0) < 1e-9)
        #expect(apiCost(model: "claude-unknown-9", input: 100, output: 100, cacheWrite5m: 0, cacheWrite1h: 0, cacheRead: 0, fast: false) == nil)

        // gpt-6-sol has explicit cacheWrite price ($2.5); gpt-5.1 falls back to input price ($1.25)
        let sol = try #require(openAICost(model: "gpt-6-sol", input: 1_000_000, output: 1_000_000, cacheWrite: 1_000_000, cacheRead: 1_000_000))
        #expect(abs(sol - (2 + 10 + 2.5 + 0.2)) < 1e-9)
        let gpt51 = try #require(openAICost(model: "gpt-5.1", input: 1_000_000, output: 0, cacheWrite: 1_000_000, cacheRead: 1_000_000))
        #expect(abs(gpt51 - (1.25 + 1.25 + 0.125)) < 1e-9)
        #expect(openAICost(model: "gpt-future-99", input: 10, output: 10, cacheWrite: 0, cacheRead: 0) == nil)
    }

    @Test func formattingModelNamesCompactValuesAndUsageClock() throws {
        #expect(modelName("claude-opus-5-5") == "Opus 5.5")
        #expect(modelName("claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(modelName("gpt-6-sol") == "GPT-6 Sol")
        #expect(modelName("gpt-5.3-codex") == "GPT-5.3 Codex")
        #expect(compact(950) == "950")
        #expect(compact(12_340) == "12.3K")
        #expect(compact(150_000) == "150K")
        #expect(compact(4_560_000) == "4.56M")
        #expect(compact(1_200_000_000) == "1.2B")
        #expect(compact(.nan) == "0")
        #expect(TokenMetric.cost.format(12.345) == "$12.35")
        #expect(TokenMetric.cost.format(1234.6) == "$1,235")
        #expect(UsageClock.parse("1800000000") == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(UsageClock.parse("2026-11-07T13:40") != nil)
        #expect(UsageClock.parse("not a date") == nil)
    }

    @Test func claudeUsageParsingAndEndpointDecoding() throws {
        let json: [String: Any] = [
            "five_hour": ["utilization": 25.5, "resets_at": "2026-11-07T18:00:00Z"],
            "seven_day": ["utilization": 60, "resets_at": "2026-11-12T00:00:00Z"],
            "seven_day_haiku": ["utilization": 5, "resets_at": "2026-11-12T00:00:00Z"],
            "extra_usage": ["is_enabled": true, "used_credits": 1234.0, "monthly_limit": 5000.0, "currency": "usd"],
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        let usage = try ClaudeUsageEndpoint.decode(data, status: 200, retryAfter: nil)
        #expect(usage.limits.map(\.id) == ["five_hour", "seven_day", "seven_day_haiku"])
        #expect(usage.limits[2].label == "Week · Haiku")
        #expect(usage.credits == Credits(usedCents: 1234, limitCents: 5000, currency: "USD"))

        do {
            _ = try ClaudeUsageEndpoint.decode(Data(#"{"error":{"message":"slow down"}}"#.utf8), status: 429, retryAfter: "180")
            Issue.record("Expected HTTP 429 error")
        } catch let error as FetchError {
            #expect(error == .http(429, retryAfter: 180, message: "slow down"))
            #expect(error.isTransient)
        }
        #expect(throws: FetchError.badJSON) {
            try ClaudeUsageEndpoint.decode(Data("{}".utf8), status: 200, retryAfter: nil)
        }
    }

    @MainActor @Test func codexLiveParsingPlanHistoryCreditsAndJWTExpiry() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let payload: [String: Any] = [
            "plan_type": "promax",
            "rate_limit": [
                "primary_window": ["used_percent": 22, "limit_window_seconds": 18000, "reset_at": now.addingTimeInterval(3600).timeIntervalSince1970],
                "secondary_window": ["used_percent": 44, "limit_window_seconds": 604800, "reset_after_seconds": 86400],
            ],
            "additional_rate_limits": [
                ["limit_name": "Spark", "metered_feature": "spark", "rate_limit": [
                    "primary_window": ["used_percent": 10, "limit_window_seconds": 18000, "reset_after_seconds": 1800],
                ]],
            ],
            "credits": ["has_credits": true, "unlimited": false, "balance": "42.5"],
        ]
        let parsed = parseCodexUsage(payload, now: now)
        #expect(parsed.live)
        #expect(parsed.plan == "promax")
        #expect(parsed.usage.limits.map(\.label) == ["Session", "Week", "Spark · Session"])
        #expect(parsed.credits?.displayBalance == "42.5")
        #expect(LLMUsageModel.chatGPTPlanName("promax") == "Pro Max")
        #expect(LLMUsageModel.chatGPTPlanName("enterprise_seat") == "Enterprise")

        let history = parsePlanHistory(["data_as_of": "2026-10-08T00:00:00Z", "periods": [[
            "id": "p1", "starts_at": "2026-10-01T00:00:00Z", "ends_at": "2026-10-08T00:00:00Z",
            "used_basis_points": 2345.0,
            "breakdowns": [["dimension": "model", "rows": [["key": "gpt-5.3-codex", "basis_points": 2345.0]]]],
        ]]])
        #expect(history.periods.count == 1)
        #expect(abs(history.periods[0].used - 23.45) < 1e-6)
        #expect(history.periods[0].byModel.first?.name == "GPT-5.3 Codex")

        let claims = try JSONSerialization.data(withJSONObject: ["exp": 1_900_000_000.0])
        let b64 = claims.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        #expect(jwtExpiry("hdr.\(b64).sig") == Date(timeIntervalSince1970: 1_900_000_000))
        #expect(jwtExpiry("not-a-jwt") == nil)
    }

    @Test func claudeActivityStatsCacheParsing() throws {
        let activity = try #require(parseClaudeActivity([
            "modelUsage": ["claude-sonnet-4-6": ["inputTokens": 20, "outputTokens": 30, "cacheReadInputTokens": 40, "cacheCreationInputTokens": 10]],
            "totalSessions": 7,
            "lastComputedDate": "2026-10-09",
            "dailyActivity": [["date": "2026-10-09", "messageCount": 3], ["date": "2026-10-08", "messageCount": 0, "sessionCount": 0]],
        ], profile: ".claude"))
        #expect(activity.totalTokens == 100)
        #expect(activity.cacheRead == 40)
        #expect(activity.sessions == 7)
        #expect(activity.activeDays == 1)
        #expect(activity.lastActive == "2026-10-09")
        let lifetime = UsageLifetime(activity)
        #expect(lifetime.statistics.first { $0.name == "Total tokens" }?.value == "100")
        #expect(parseClaudeActivity(["modelUsage": [:]], profile: ".claude") == nil)
    }
}
