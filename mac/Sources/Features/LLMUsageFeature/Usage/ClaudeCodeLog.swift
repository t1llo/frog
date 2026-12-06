// Token counts from Claude Code's transcripts (~/.claude/projects/**/*.jsonl). The usage endpoints only report
// percentages, but every model call in those logs carries the API's token counts, so summing them gives the tokens
// of this Mac.
import Foundation

/// Reads transcripts incrementally: files are append-only, so each pass only parses the bytes added since the last
/// one, and the place it stopped in each file is saved, also across launches.
actor ClaudeCodeScanner {
    struct State: Codable, Equatable, Sendable {
        /// Bytes read, by path.
        var offsets: [String: UInt64] = [:]
        /// The folders read last; a folder no longer read starts the reading over.
        var roots: [String] = []
    }

    private var progress: SavedProgress<State>
    private let sink: any UsageRecordSink
    private let clock: @Sendable () -> Date
    /// Keyed by API message id. One response is written as several lines (one per content block, the output count
    /// growing as it streams), and resumed sessions copy earlier lines into a new file, so the same key shows up many
    /// times. The recent ones are kept here to merge them field by field; the usage log keeps the one with most output.
    private var recent: [String: TokenRecord] = [:]
    private var fastResponses: Set<String> = []
    /// Counts every pass that wrote records, so a caller can tell a pass that brought nothing new.
    private(set) var revision = 0
    /// How long merged records stay in memory.
    static let mergeWindow: TimeInterval = 86_400

    init(sink: any UsageRecordSink, persistence: any ScanStatePersistence, clock: @escaping @Sendable () -> Date = { UsageClock.now }) {
        self.sink = sink
        self.clock = clock
        progress = SavedProgress(name: "claude-code", persistence: persistence, empty: State())
    }

    var hasProgress: Bool { !progress.committed.offsets.isEmpty }

    func reset() {
        progress.reset(to: State())
        recent = [:]
        fastResponses = []
    }

    /// Reads the files with new lines, the most recently written first, and stops at `deadline` once at least one
    /// file is read. A month of busy logs is gigabytes, while today's calls are in the few files written last.
    /// Returns the records it found, by key, whether every file is read, and whether writing to the sink failed.
    @discardableResult
    func scan(roots: [URL], until deadline: Date? = nil) async -> (records: [String: TokenRecord], complete: Bool, failed: Bool) {
        let paths = roots.map(\.standardizedFileURL.path)
        if paths != progress.working.roots {
            // Records do not say which folder they came from; an added folder only adds its own files.
            if !Set(progress.working.roots).isSubset(of: Set(paths)) { progress.working.offsets = [:] }
            progress.working.roots = paths
        }
        let now = clock()
        let cutoff = now.addingTimeInterval(-usageHorizon)
        var pending: [ListedLog] = []
        var listed: [String: UInt64] = [:]
        for root in roots {
            for file in listLogs(in: root, since: cutoff)?.files ?? [] {
                let offset = progress.working.offsets[file.url.path] ?? 0
                listed[file.url.path] = offset
                if file.size != offset { pending.append(file) }
            }
        }
        if Task.isCancelled { progress.rollback(); return ([:], false, false) }
        // Files gone, or older than the horizon, are forgotten; read again from the start should they change.
        progress.working.offsets = listed
        pending.sort { $0.modified > $1.modified }
        var complete = true
        var found: [String: TokenRecord] = [:]
        for (index, file) in pending.enumerated() {
            if Task.isCancelled { progress.rollback(); return ([:], false, false) }
            var start = progress.working.offsets[file.url.path] ?? 0
            if file.size < start { start = 0 }  // rewritten or truncated
            let read = usageLines(in: file.url, from: start) { line in
                // Most lines are user turns and tool results; skip them before paying for JSON.
                if line.range(of: Self.needle) != nil, let (key, record) = add(line, cutoff: cutoff) { found[key] = record }
            }
            progress.working.offsets[file.url.path] = start + read
            if let deadline, index < pending.count - 1, Date() >= deadline { complete = false; break }
        }
        if Task.isCancelled { progress.rollback(); return ([:], false, false) }
        do {
            if !found.isEmpty {
                try await sink.insert(found.map { $0.value.logged(key: "claude:" + $0.key) })
                revision += 1
            }
            progress.commit()
        } catch {
            progress.rollback()
            return ([:], false, true)
        }
        let forget = now.addingTimeInterval(-Self.mergeWindow)
        recent = recent.filter { $0.value.date >= forget }
        fastResponses.formIntersection(recent.keys)
        return (found, complete, false)
    }

    private static let needle = Data("\"usage\"".utf8)

    /// One assistant line as a record, merged with the lines of the same response read before.
    private func add(_ line: Data, cutoff: Date) -> (String, TokenRecord)? {
        guard let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              entry["type"] as? String == "assistant",
              let message = entry["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let date = isoDate(entry["timestamp"]), date >= cutoff,
              let model = message["model"] as? String, model != "<synthetic>", !model.isEmpty
        else { return nil }
        // Content blocks have different transcript UUIDs, even when requestId is absent. The API message id
        // identifies the response across blocks and resumed copies.
        guard let key = message["id"] as? String ?? entry["requestId"] as? String ?? entry["uuid"] as? String,
              !key.isEmpty else { return nil }
        func count(_ value: Any?) -> Int {
            guard let number = usageNumber(value), number.isFinite, number >= 0, number < Double(Int.max / 8) else { return 0 }
            return Int(number)
        }
        let old = recent[key]
        let input = max(old?.input ?? 0, count(usage["input_tokens"]))
        let output = max(old?.output ?? 0, count(usage["output_tokens"]))
        let cacheWrite = max(old?.cacheWrite ?? 0, count(usage["cache_creation_input_tokens"]))
        let cacheRead = max(old?.cacheRead ?? 0, count(usage["cache_read_input_tokens"]))
        // The TTL split matters for cost (1-hour writes cost more); without it, assume 5-minute.
        let write1h = min(cacheWrite, max(old?.cacheWrite1h ?? 0, count((usage["cache_creation"] as? [String: Any])?["ephemeral_1h_input_tokens"])))
        if usage["speed"] as? String == "fast" { fastResponses.insert(key) }
        let cost = apiCost(model: model, input: input, output: output, cacheWrite5m: cacheWrite - write1h,
                           cacheWrite1h: write1h, cacheRead: cacheRead, fast: fastResponses.contains(key))
        let record = TokenRecord(date: min(old?.date ?? date, date), model: model, provider: .claude, source: .claudeCode,
                                 input: input, output: output, cacheWrite: cacheWrite, cacheRead: cacheRead, cost: cost,
                                 cacheWrite1h: write1h)
        recent[key] = record
        return (key, record)
    }
}
