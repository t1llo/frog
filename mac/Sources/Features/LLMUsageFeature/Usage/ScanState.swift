// Where each log reader remembers how far it read, so a scan after a relaunch reads only what is new.
import Foundation
import FrogCore
import FrogStorage

/// How long records are kept and logs are read back: a little over the longest chart range.
let usageHorizon: TimeInterval = 31 * 86_400

/// Saves one reader's progress. The app keeps a file per reader in Frog's support folder; tests keep it in memory.
protocol ScanStatePersistence: Sendable {
    func load(_ name: String) -> Data?
    func save(_ name: String, _ data: Data)
    func remove(_ name: String)
}

struct ScanStateFolder: ScanStatePersistence {
    let folder: URL
    static func standard() -> ScanStateFolder { ScanStateFolder(folder: AppDirectories.support.appendingPathComponent("llm-usage-scan", isDirectory: true)) }

    func load(_ name: String) -> Data? { try? Data(contentsOf: folder.appendingPathComponent(name + ".json")) }
    func save(_ name: String, _ data: Data) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(name + ".json"), options: .atomic)
        } catch {
            Log(category: "llm-usage").error("Scan progress not saved: \(error)")
        }
    }
    func remove(_ name: String) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name + ".json")) }
}

final class ScanStateMemory: ScanStatePersistence, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    init() {}
    func load(_ name: String) -> Data? { lock.withLock { files[name] } }
    func save(_ name: String, _ data: Data) { lock.withLock { files[name] = data } }
    func remove(_ name: String) { _ = lock.withLock { files.removeValue(forKey: name) } }
}

/// A reader's progress: read from its file when the reader is made, saved only once what it read is in the
/// database, so a failed write reads the same lines again instead of losing them.
struct SavedProgress<State: Codable & Sendable & Equatable>: Sendable {
    let name: String
    let persistence: any ScanStatePersistence
    private(set) var committed: State
    var working: State

    init(name: String, persistence: any ScanStatePersistence, empty: State) {
        self.name = name
        self.persistence = persistence
        let loaded = persistence.load(name).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? empty
        committed = loaded
        working = loaded
    }

    mutating func commit() {
        guard working != committed else { return }
        committed = working
        if let data = try? JSONEncoder().encode(working) { persistence.save(name, data) }
    }

    mutating func rollback() { working = committed }

    mutating func reset(to empty: State) {
        committed = empty
        working = empty
        persistence.remove(name)
    }
}

extension TokenRecord {
    /// The record as the usage log keeps it, under the key that names its model call.
    func logged(key: String) -> UsageRecord {
        UsageRecord(messageID: key, date: date, provider: provider.rawValue, source: source.rawValue, model: model,
                    inputTokens: input, outputTokens: output, cacheWriteTokens: cacheWrite, cacheWrite1hTokens: cacheWrite1h,
                    cacheReadTokens: cacheRead, cost: cost)
    }

    /// A logged record, or nil for a provider or source this version does not know.
    init?(_ record: UsageRecord) {
        guard let provider = Provider(rawValue: record.provider), let source = Source(rawValue: record.source) else { return nil }
        self.init(date: record.date, model: record.model, provider: provider, source: source, input: max(0, record.inputTokens),
                  output: max(0, record.outputTokens), cacheWrite: max(0, record.cacheWriteTokens), cacheRead: max(0, record.cacheReadTokens),
                  cost: record.cost, cacheWrite1h: max(0, record.cacheWrite1hTokens))
    }
}

/// Where the scanned records go: the usage log in the app, an array in tests that only parse.
protocol UsageRecordSink: Sendable {
    func insert(_ records: [UsageRecord]) async throws
}

extension UsageLogStore: UsageRecordSink {}

/// Collects records in memory. Tests.
actor UsageRecordCollector: UsageRecordSink {
    private(set) var records: [String: UsageRecord] = [:]
    var failing = false
    init() {}
    func setFailing(_ on: Bool) { failing = on }
    func insert(_ records: [UsageRecord]) async throws {
        if failing { throw CocoaError(.fileWriteUnknown) }
        // The usage log's rule: a repeated key keeps the record with the most output.
        for record in records {
            guard let key = record.messageID else { continue }
            if let old = self.records[key], old.outputTokens > record.outputTokens { continue }
            self.records[key] = record
        }
    }
}

/// A log file and what its attributes said when listed.
struct ListedLog: Sendable {
    let url: URL
    let modified: Date
    let size: UInt64
}

/// The `.jsonl` files under `root` written since `cutoff`, and whether there is any log file there at all. Nil when
/// the folder cannot be listed. Stops early, returning what it has, when the task is cancelled.
func listLogs(in root: URL, since cutoff: Date) -> (files: [ListedLog], any: Bool)? {
    let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
    guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return nil }
    var files: [ListedLog] = []
    var any = false
    while let url = enumerator.nextObject() as? URL {
        if Task.isCancelled { break }
        guard url.pathExtension == "jsonl" else { continue }
        any = true
        guard let values = try? url.resourceValues(forKeys: Set(keys)),
              let modified = values.contentModificationDate, modified >= cutoff,
              let size = values.fileSize.map(UInt64.init) else { continue }
        files.append(ListedLog(url: url, modified: modified, size: size))
    }
    return (files, any)
}
