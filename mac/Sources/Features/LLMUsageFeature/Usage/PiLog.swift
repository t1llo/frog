// Token counts from Pi's session files (~/.pi/agent/sessions/**/*.jsonl).
import Foundation
import CryptoKit

/// Pi session trees can branch, fork into copied files, or be rewritten. A file that changed is read again whole,
/// and identical assistant messages across forks count once; every real call counts, including branches no longer
/// on the active path. Compaction's tokensBefore never counts.
actor PiScanner {
    struct FileMark: Codable, Equatable, Sendable {
        let modified: Date
        let size: Int
    }

    struct State: Codable, Equatable, Sendable {
        var files: [String: FileMark] = [:]
    }

    private var progress: SavedProgress<State>
    private let sink: any UsageRecordSink
    private let root: URL
    private let clock: @Sendable () -> Date
    private(set) var revision = 0

    init(root: URL, sink: any UsageRecordSink, persistence: any ScanStatePersistence, clock: @escaping @Sendable () -> Date = { UsageClock.now }) {
        self.root = root
        self.sink = sink
        self.clock = clock
        progress = SavedProgress(name: "pi", persistence: persistence, empty: State())
    }

    var hasProgress: Bool { !progress.committed.files.isEmpty }

    func reset() { progress.reset(to: State()) }

    /// The calls of the files that changed since the last pass, by key.
    @discardableResult
    func scan() async -> [String: TokenRecord] {
        let now = clock()
        let cutoff = now.addingTimeInterval(-usageHorizon)
        guard let listing = listLogs(in: root, since: cutoff) else {
            progress.working.files = [:]
            progress.commit()
            return [:]
        }
        var records: [String: TokenRecord] = [:]
        var listed: [String: FileMark] = [:]
        for file in listing.files {
            if Task.isCancelled { progress.rollback(); return [:] }
            let url = file.url
            let mark = FileMark(modified: file.modified, size: Int(file.size))
            if progress.working.files[url.path] == mark { listed[url.path] = mark; continue }
            guard let data = try? Data(contentsOf: url) else { continue }
            guard let parsed = Self.parse(data, now: now, cutoff: cutoff) else { progress.rollback(); return [:] }
            records.merge(parsed) { _, new in new }
            listed[url.path] = mark
        }
        progress.working.files = listed
        do {
            if !records.isEmpty {
                try await sink.insert(records.map { $0.value.logged(key: "pi:" + $0.key) })
                revision += 1
            }
            progress.commit()
        } catch {
            progress.rollback()
            return [:]
        }
        return records
    }

    private static let needle = Data("\"usage\"".utf8)

    /// The finished assistant calls of one session file, by key; nil when cancelled.
    static func parse(_ data: Data, now: Date, cutoff: Date) -> [String: TokenRecord]? {
        var parsed: [String: TokenRecord] = [:]
        let end = data.lastIndex(of: 0x0A) ?? data.startIndex
        // An incomplete final line is ignored, even if it happens to be parseable JSON.
        for line in data[..<end].split(separator: 0x0A) {
            if Task.isCancelled { return nil }
            // Most lines are user turns and tool results; skip them before paying for JSON.
            guard line.range(of: needle) != nil,
                  let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  entry["type"] as? String == "message",
                  let message = entry["message"] as? [String: Any], message["role"] as? String == "assistant",
                  let usage = message["usage"] as? [String: Any],
                  let model = message["model"] as? String,
                  let providerID = message["provider"] as? String else { continue }
            let provider: Provider
            switch providerID {
            case "anthropic": provider = .claude
            case "openai", "openai-codex": provider = .openai
            default: continue // Bedrock, proxies and unrelated providers are not subscription accounts.
            }
            let stamp = usageNumber(message["timestamp"]).flatMap { $0.isFinite ? $0 : nil }
            guard let date = stamp.map({ Date(timeIntervalSince1970: $0 / 1000) }) ?? isoDate(entry["timestamp"]),
                  date >= cutoff, date <= now else { continue }
            func count(_ key: String) -> Int {
                guard let n = usageNumber(usage[key]), n.isFinite, n >= 0, n < Double(Int.max / 8) else { return 0 }
                return Int(n)
            }
            // Pi normalizes input to uncached tokens, and output already includes reasoning.
            let input = count("input"), output = count("output")
            let write = count("cacheWrite"), read = count("cacheRead"), hour = min(write, count("cacheWrite1h"))
            guard input > 0 || output > 0 || write > 0 || read > 0 else { continue }
            // A fork copies a call with its time and counts, so those name it. Only a message that carries no time
            // of its own is still told apart by its whole contents.
            let key: String
            if let stamp {
                key = [providerID, model, "\(stamp)", "\(input)", "\(output)", "\(write)", "\(read)", "\(hour)"].joined(separator: "|")
            } else {
                guard let fingerprint = try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys]) else { continue }
                key = SHA256.hash(data: fingerprint).map { String(format: "%02x", $0) }.joined()
            }
            let cost = provider == .openai
                ? openAICost(model: model, input: input, output: output, cacheWrite: write, cacheRead: read)
                : apiCost(model: model, input: input, output: output, cacheWrite5m: write - hour, cacheWrite1h: hour, cacheRead: read, fast: false)
            parsed[key] = TokenRecord(date: date, model: model, provider: provider, source: .pi, input: input, output: output,
                                      cacheWrite: write, cacheRead: read, cost: cost, cacheWrite1h: hour)
        }
        return parsed
    }
}
