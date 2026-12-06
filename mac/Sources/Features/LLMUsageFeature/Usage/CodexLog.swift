// Token counts and rate limits from Codex CLI's session logs ($CODEX_HOME/sessions/**/rollout-*.jsonl, ~/.codex by
// default). Every line is {"timestamp", "type", "payload"}. The lines that matter:
//   session_meta           once per file, carries the thread id
//   turn_context           once per user turn, carries the model
//   token_usage_record     one per API response (Codex 0.153 and later)
//   event_msg/token_count  running totals plus the latest rate-limit snapshot
import Foundation

actor CodexScanner {
    /// OpenAI convention: `input` includes cached and cache-write tokens, `output` includes reasoning (`reasoning`
    /// is the part of it spent thinking).
    struct Tokens: Codable, Equatable, Sendable {
        var input = 0, cached = 0, cacheWrite = 0, output = 0, reasoning = 0, total = 0
        init() {}
        init(_ d: [String: Any]?) {
            input = Self.count(d?["input_tokens"])
            cached = min(input, Self.count(d?["cached_input_tokens"]))
            cacheWrite = min(input - cached, Self.count(d?["cache_write_input_tokens"]))
            output = Self.count(d?["output_tokens"])
            reasoning = Self.count(d?["reasoning_output_tokens"])
            total = Self.count(d?["total_tokens"])
        }
        private static func count(_ value: Any?) -> Int {
            guard let number = usageNumber(value), number >= 0,
                  let count = Int(exactly: number), count <= Int.max / 8 else { return 0 }
            return count
        }
        static func + (a: Tokens, b: Tokens) -> Tokens {
            var r = Tokens()
            r.input = a.input + b.input; r.cached = a.cached + b.cached; r.cacheWrite = a.cacheWrite + b.cacheWrite
            r.output = a.output + b.output; r.reasoning = a.reasoning + b.reasoning; r.total = a.total + b.total
            return r
        }
    }

    /// Normalized token counts emitted via a `token_count` fallback record in a previous scan pass, used to prevent
    /// double-counting if `token_usage_record` lines appear on a subsequent pass.
    struct FallbackCounts: Codable, Equatable, Sendable {
        let input: Int
        let output: Int
        let cacheWrite: Int
        let cacheRead: Int
    }

    /// Per-file parse state, kept between passes and launches because files are read incrementally.
    struct FileState: Codable, Equatable, Sendable {
        var offset: UInt64 = 0
        var thread: String?
        /// An explicit custom or local provider is not OpenAI account usage. Older logs omit it.
        var modelProvider: String?
        var isOpenAI: Bool { modelProvider == nil || modelProvider == "openai" }
        /// Set for forked threads; lines before it were copied from the parent.
        var forkedAt: Date?
        var model: String?
        var turnModels: [String: String] = [:]
        /// Last token_count total, to tell a new response from a repeated or rewritten total.
        var prevTotal = Tokens()
        /// Once a file has per-response records, its token_count lines are only used for limits.
        var sawRecord = false
        /// Fallback token_count records already committed in prior passes before any `token_usage_record` arrived.
        /// Optional so state saved by earlier versions still loads.
        var emittedFallbacks: [FallbackCounts]?
        /// `token_usage_record` keys suppressed because an earlier pass already emitted their fallback `token_count`.
        /// Optional so state saved by earlier versions still loads.
        var suppressedKeys: [String]?
    }

    /// The newest rate-limit snapshot of one limit id, as Codex logged it.
    struct Snapshot: Codable, Equatable, Sendable {
        let date: Date
        let json: Data
    }

    struct State: Codable, Equatable, Sendable {
        var files: [String: FileState] = [:]
        var limits: [String: Snapshot] = [:]
        var credits: CodexCredits?
    }

    private var progress: SavedProgress<State>
    private let sink: any UsageRecordSink
    private let root: URL
    private let clock: @Sendable () -> Date
    /// Merges repeated keys field by field; forks copy lines into the child's file.
    private var recent: [String: TokenRecord] = [:]
    private(set) var revision = 0

    init(root: URL, sink: any UsageRecordSink, persistence: any ScanStatePersistence, clock: @escaping @Sendable () -> Date = { UsageClock.now }) {
        self.root = root
        self.sink = sink
        self.clock = clock
        progress = SavedProgress(name: "codex", persistence: persistence, empty: State())
    }

    var hasProgress: Bool { !progress.committed.files.isEmpty }

    func reset() {
        progress.reset(to: State())
        recent = [:]
    }

    /// The records found this pass by key, the latest limits snapshot, and whether Codex has any logs at all.
    @discardableResult
    func scan() async -> (records: [String: TokenRecord], limits: CodexLimits?, found: Bool) {
        let now = clock()
        let cutoff = now.addingTimeInterval(-usageHorizon)
        var found = false
        var listed: [String: FileState] = [:]
        var records: [String: TokenRecord] = [:]
        for folder in ["sessions", "archived_sessions"] {
            // Compressed (.jsonl.zst) logs are skipped: Codex only compresses logs untouched for a week, and only with
            // an experimental feature turned on.
            guard let listing = listLogs(in: root.appendingPathComponent(folder), since: cutoff) else { continue }
            if listing.any { found = true }
            for file in listing.files {
                if Task.isCancelled { progress.rollback(); return ([:], nil, false) }
                let url = file.url, size = file.size
                var state = progress.working.files[url.path] ?? FileState()
                if size < state.offset { state = FileState() }  // rewritten
                if size > state.offset {
                    var fileRecords: [String: TokenRecord] = [:]
                    state.offset += read(url, path: url.path, cutoff: cutoff, state: &state, into: &fileRecords)
                    records.merge(fileRecords) { _, new in new }
                }
                listed[url.path] = state
            }
        }
        if Task.isCancelled { progress.rollback(); return ([:], nil, false) }
        progress.working.files = listed
        do {
            if !records.isEmpty {
                try await sink.insert(records.map { $0.value.logged(key: "codex:" + $0.key) })
                revision += 1
            }
            progress.commit()
        } catch {
            progress.rollback()
            return ([:], limits(), found)
        }
        let forget = now.addingTimeInterval(-ClaudeCodeScanner.mergeWindow)
        recent = recent.filter { $0.value.date >= forget }
        return (records, limits(), found)
    }

    /// The newest snapshot of the main plan, with any model's own limits after it.
    private func limits() -> CodexLimits? {
        let state = progress.committed
        let json = { (snapshot: Snapshot) in (try? JSONSerialization.jsonObject(with: snapshot.json)) as? [String: Any] }
        let main = state.limits["codex"].flatMap { snapshot in json(snapshot).flatMap { parseCodexLogLimits($0, asOf: snapshot.date, lastCredits: state.credits) } }
        var usage = main?.usage ?? Usage()
        for id in state.limits.keys.sorted() where id != "codex" {
            guard let snapshot = state.limits[id], let object = json(snapshot) else { continue }
            let name = object["limit_name"] as? String ?? id.replacingOccurrences(of: "_", with: " ")
            usage.limits += codexWindows(object, prefix: "codex_\(id)", label: name, logged: true, now: snapshot.date)
        }
        // Dated by the main plan's snapshot, which the menu bar shows and a live reading replaces. Another limit id
        // logged later says nothing about how old the main windows are.
        let asOf = state.limits["codex"]?.date ?? state.credits?.asOf ?? state.limits.values.map(\.date).max() ?? .distantPast
        let combined = CodexLimits(asOf: asOf, usage: usage, plan: main?.plan, live: false, credits: state.credits)
        return combined.hasData ? combined : nil
    }

    private static let needles = ["\"token_usage_record\"", "\"token_count\"", "\"turn_context\"", "\"session_meta\""].map { Data($0.utf8) }

    private static let maxTrackedFallbacks = 64

    private func read(_ url: URL, path: String, cutoff: Date, state: inout FileState, into records: inout [String: TokenRecord]) -> UInt64 {
        var running: [(key: String, counts: FallbackCounts)] = []
        let consumed = usageLines(in: url, from: state.offset) { line in
            // Skip prompts and tool output before JSON parsing, without assuming JSON key order.
            if Self.needles.contains(where: { line.range(of: $0) != nil }) {
                add(line, path: path, cutoff: cutoff, &state, &records, running: &running)
            }
        }
        if !running.isEmpty {
            var fallbacks = state.emittedFallbacks ?? []
            fallbacks.append(contentsOf: running.map(\.counts))
            if fallbacks.count > Self.maxTrackedFallbacks {
                fallbacks.removeFirst(fallbacks.count - Self.maxTrackedFallbacks)
            }
            state.emittedFallbacks = fallbacks
        }
        return consumed
    }

    private func add(_ line: Data, path: String, cutoff: Date, _ st: inout FileState, _ records: inout [String: TokenRecord],
                     running: inout [(key: String, counts: FallbackCounts)]) {
        guard let d = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = d["type"] as? String, let p = d["payload"] as? [String: Any],
              let ts = d["timestamp"] as? String, let date = isoDate(ts) else { return }
        switch type {
        case "session_meta":
            guard st.thread == nil else { return }
            st.thread = p["id"] as? String
            st.modelProvider = p["model_provider"] as? String
            if p["forked_from_id"] != nil { st.forkedAt = date }
        case "turn_context":
            if let provider = p["model_provider"] as? String { st.modelProvider = provider }
            guard let model = p["model"] as? String else { return }
            st.model = model
            if let turn = p["turn_id"] as? String { st.turnModels[turn] = model }
        case "token_usage_record":
            // A fork's copy of its parent's records belongs to the parent thread. Current logs use session_id;
            // earlier logs use thread_id, and some omit both.
            guard st.isOpenAI, let usage = p["usage"] as? [String: Any], date >= st.forkedAt ?? .distantPast else { return }
            let owners = [p["thread_id"] as? String, p["session_id"] as? String].compactMap { $0 }.filter { !$0.isEmpty }
            guard Set(owners).count <= 1, st.thread == nil || owners.allSatisfy({ $0 == st.thread }) else { return }
            if st.thread == nil { st.thread = owners.first }
            if !st.sawRecord {
                // New-format records supersede every running-total fallback from this file.
                for entry in running { records.removeValue(forKey: entry.key); recent.removeValue(forKey: entry.key) }
                running = []
                st.sawRecord = true
            }
            let model = (p["turn_id"] as? String).flatMap { st.turnModels[$0] } ?? st.model
            let id = (p["response_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let key = id.map { "r|\($0)" } ?? "s|\(st.thread ?? path)|\(ts)|\(model ?? "unknown")"
            if st.suppressedKeys?.contains(key) == true { return }
            let tokens = Tokens(usage)
            let counts = Self.fallbackCounts(tokens)
            if var fallbacks = st.emittedFallbacks, let match = fallbacks.firstIndex(of: counts) {
                // Already emitted via a `token_count` fallback on an earlier incremental pass: avoid double-counting.
                fallbacks.remove(at: match)
                st.emittedFallbacks = fallbacks.isEmpty ? nil : fallbacks
                var suppressed = st.suppressedKeys ?? []
                suppressed.append(key)
                if suppressed.count > Self.maxTrackedFallbacks {
                    suppressed.removeFirst(suppressed.count - Self.maxTrackedFallbacks)
                }
                st.suppressedKeys = suppressed
                return
            }
            put(key, date: date, cutoff: cutoff, model: model, tokens, into: &records)
        case "event_msg" where p["type"] as? String == "token_count":
            guard st.isOpenAI else { return }
            if let limits = p["rate_limits"] as? [String: Any] {
                let rawID = (limits["limit_id"] as? String ?? "").lowercased()
                let id = rawID.isEmpty ? "codex" : rawID
                if date >= (progress.working.limits[id]?.date ?? .distantPast),
                   let data = try? JSONSerialization.data(withJSONObject: limits) {
                    progress.working.limits[id] = Snapshot(date: date, json: data)
                }
                // Only the main plan's bucket owns the account credit balance.
                if id == "codex", date >= (progress.working.credits?.asOf ?? .distantPast),
                   let credits = parseCodexCredits(limits["credits"], asOf: date, live: false) {
                    progress.working.credits = credits
                }
            }
            guard let info = p["info"] as? [String: Any] else { return }
            let total = Tokens(info["total_token_usage"] as? [String: Any])
            let last = Tokens(info["last_token_usage"] as? [String: Any])
            defer { st.prevTotal = total }
            // Older logs only have running totals. Count `last` when it is exactly what moved the total; that skips
            // limit-only repeats, post-compaction estimates and resets.
            guard !st.sawRecord, total == st.prevTotal + last, last.total > 0,
                  date >= st.forkedAt ?? .distantPast, date >= cutoff else { return }
            let key = "t|\(st.thread ?? path)|\(ts)|\(total.total)|\(last.total)"
            running.append((key: key, counts: Self.fallbackCounts(last)))
            put(key, date: date, cutoff: cutoff, model: st.model, last, into: &records)
        default:
            return
        }
    }

    private static func fallbackCounts(_ u: Tokens) -> FallbackCounts {
        let input = u.input - u.cached - u.cacheWrite
        let output = u.reasoning > 0 && u.total == u.input + u.output + u.reasoning ? u.output + u.reasoning : u.output
        return FallbackCounts(input: input, output: output, cacheWrite: u.cacheWrite, cacheRead: u.cached)
    }

    private func put(_ key: String, date: Date, cutoff: Date, model: String?, _ u: Tokens, into records: inout [String: TokenRecord]) {
        guard date >= cutoff else { return }
        let previous = recent[key]
        let model = model ?? previous?.model ?? "unknown"
        let input = max(previous?.input ?? 0, u.input - u.cached - u.cacheWrite)
        // Reasoning bills as output at every effort. Codex copies the API's output_tokens, which already includes it;
        // only when the total says it was left out is it added back.
        let reportedOutput = u.reasoning > 0 && u.total == u.input + u.output + u.reasoning ? u.output + u.reasoning : u.output
        let output = max(previous?.output ?? 0, reportedOutput)
        let cacheWrite = max(previous?.cacheWrite ?? 0, u.cacheWrite)
        let cached = max(previous?.cacheRead ?? 0, u.cached)
        let record = TokenRecord(date: min(previous?.date ?? date, date), model: model, provider: .openai, source: .codex,
                                 input: input, output: output, cacheWrite: cacheWrite, cacheRead: cached,
                                 cost: openAICost(model: model, input: input, output: output, cacheWrite: cacheWrite, cacheRead: cached))
        recent[key] = record
        records[key] = record
    }
}
