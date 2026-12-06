// Token counts from OpenCode, which keeps every session in one SQLite database (~/.local/share/opencode/opencode.db,
// WAL mode). Each assistant message row carries the provider, model and token counts of one model call. OpenCode
// logs the ChatGPT subscription login as provider "openai" with cost 0, so the API cost is recomputed from list prices.
import Foundation
import SQLite3

actor OpenCodeReader {
    struct Stamp: Codable, Equatable, Sendable {
        let inode: UInt64
        let size: UInt64
        let modified: Date
        let created: Date
    }

    struct State: Codable, Equatable, Sendable {
        /// The database and its -wal file as last read in full, by database path.
        var stamps: [String: [Stamp?]] = [:]
    }

    private var progress: SavedProgress<State>
    private let sink: any UsageRecordSink
    private let root: URL
    private let clock: @Sendable () -> Date
    private(set) var revision = 0
    /// Databases that could not be read on the last pass.
    private var unreadable: Set<String> = []

    init(root: URL, sink: any UsageRecordSink, persistence: any ScanStatePersistence, clock: @escaping @Sendable () -> Date = { UsageClock.now }) {
        self.root = root
        self.sink = sink
        self.clock = clock
        progress = SavedProgress(name: "opencode", persistence: persistence, empty: State())
    }

    var hasProgress: Bool { !progress.committed.stamps.isEmpty }

    func reset() { progress.reset(to: State()) }

    /// Release builds write opencode.db, dev builds opencode-<channel>.db.
    private var databases: [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasPrefix("opencode") && $0.hasSuffix(".db") }.sorted().map { root.appendingPathComponent($0) }
    }

    static let warning = "OpenCode database could not be refreshed. Counters already read are kept until the next successful read."

    /// Rereads changed databases in full: mutable replies, reverts and fork copies make a plain row cursor unreliable.
    /// Unchanged database and WAL pairs are not opened at all.
    @discardableResult
    func scan() async -> (records: [String: TokenRecord], found: Bool, warning: String?) {
        let dbs = databases
        let since = Int64(((clock().timeIntervalSince1970 - usageHorizon) * 1000).rounded(.down))
        // Forking a session copies its messages under new ids with identical contents, so they are told apart by
        // their contents rather than their ids.
        var records: [String: TokenRecord] = [:]
        progress.working.stamps = progress.working.stamps.filter { path, _ in dbs.contains { $0.path == path } }
        unreadable = unreadable.filter { path in dbs.contains { $0.path == path } }
        for url in dbs {
            let before = Self.stamps(url)
            if let previous = progress.working.stamps[url.path], previous == before, before.first.flatMap({ $0 }) != nil { continue }
            switch Self.query(url, since: since) {
            case .rows(let rows):
                for row in rows { records[row.key] = row.record }
                unreadable.remove(url.path)
                // A concurrent writer must trigger another read rather than blessing a half-written state.
                if before == Self.stamps(url) { progress.working.stamps[url.path] = before }
            case .noUsageTables:
                unreadable.remove(url.path)
                if before == Self.stamps(url) { progress.working.stamps[url.path] = before }
            case .cancelled:
                progress.rollback()
                return ([:], !dbs.isEmpty, nil)
            case .failed:
                unreadable.insert(url.path)
            }
        }
        do {
            if !records.isEmpty {
                try await sink.insert(records.map { $0.value.logged(key: "opencode:" + $0.key) })
                revision += 1
            }
            progress.commit()
        } catch {
            progress.rollback()
            return ([:], !dbs.isEmpty, Self.warning)
        }
        return (records, !dbs.isEmpty, unreadable.isEmpty ? nil : Self.warning)
    }

    static func stamps(_ url: URL) -> [Stamp?] {
        [url.path, url.path + "-wal"].map { path in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
                  let size = (attributes[.size] as? NSNumber)?.uint64Value,
                  let modified = attributes[.modificationDate] as? Date,
                  let created = attributes[.creationDate] as? Date else { return nil }
            return Stamp(inode: inode, size: size, modified: modified, created: created)
        }
    }

    /// What one connection made of a database.
    enum Outcome {
        case rows([(key: String, record: TokenRecord)])
        /// The schema was read and holds neither usage table.
        case noUsageTables
        /// The SQLite result code of the call that failed.
        case failed(Int32)
        case cancelled
    }

    /// SQLite URI for opening a quiescent database with `immutable=1`, performing zero writes, checkpoints,
    /// or `-wal`/`-shm` creation.
    static func immutableURI(_ url: URL) -> String {
        URL(fileURLWithPath: url.path).absoluteString + "?immutable=1"
    }

    /// Opened strictly read-only, never mutating OpenCode's database. When `-wal` (or rollback `-journal`) exists,
    /// SQLite reads live WAL contents with `SQLITE_OPEN_READONLY`; when no WAL/journal exists (such as after
    /// OpenCode quits cleanly), `immutable=1` reads the database without creating `-wal`/`-shm` or changing mtime.
    static func query(_ url: URL, since: Int64) -> Outcome {
        let hasActiveJournal = FileManager.default.fileExists(atPath: url.path + "-wal")
            || FileManager.default.fileExists(atPath: url.path + "-journal")
        if hasActiveJournal {
            return query(target: url.path, since: since, flags: SQLITE_OPEN_READONLY)
        }
        return query(target: immutableURI(url), since: since, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI)
    }

    private static func query(target: String, since: Int64, flags: Int32) -> Outcome {
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(target, &db, flags, nil)
        guard opened == SQLITE_OK else { sqlite3_close(db); return .failed(opened) }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)
        // V2 uses session_message and model.{providerID,id}; migrated databases can retain V1 message rows too.
        // Only counters are read, never message contents.
        var schema: OpaquePointer?
        let preparedSchema = sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('message','session_message')", -1, &schema, nil)
        guard preparedSchema == SQLITE_OK else { sqlite3_finalize(schema); return .failed(preparedSchema) }
        var tables = Set<String>()
        var listed = sqlite3_step(schema)
        while listed == SQLITE_ROW {
            if let name = sqlite3_column_text(schema, 0) { tables.insert(String(cString: name)) }
            listed = sqlite3_step(schema)
        }
        sqlite3_finalize(schema)
        guard listed == SQLITE_DONE else { return .failed(listed) }
        guard !tables.isEmpty else { return .noUsageTables }
        let sql: String = ["message", "session_message"].filter { tables.contains($0) }.map { (table: String) -> String in
            let modern = table == "session_message"
            let provider = modern ? "$.model.providerID" : "$.providerID"
            let model = modern ? "$.model.id" : "$.modelID"
            let assistant = modern ? "type = 'assistant'" : "json_extract(data,'$.role') = 'assistant'"
            return """
            SELECT json_extract(data,'\(provider)'), json_extract(data,'\(model)'),
                   coalesce(json_extract(data,'$.time.created'), time_created), json_extract(data,'$.time.completed'),
                   json_extract(data,'$.tokens.input'), json_extract(data,'$.tokens.output'),
                   json_extract(data,'$.tokens.reasoning'), json_extract(data,'$.tokens.cache.read'),
                   json_extract(data,'$.tokens.cache.write')
            FROM \(table)
            WHERE time_created >= ?1
              AND CASE WHEN json_valid(data) THEN \(assistant) AND json_extract(data,'$.time.completed') IS NOT NULL ELSE 0 END
            """
        }.joined(separator: " UNION ALL ")
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK else { sqlite3_finalize(statement); return .failed(prepared) }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, since)
        var rows: [(String, TokenRecord)] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            if Task.isCancelled { return .cancelled }
            defer { result = sqlite3_step(statement) }
            let text = { (i: Int32) in sqlite3_column_text(statement, i).map { String(cString: $0) } ?? "" }
            let int = { (i: Int32) in max(0, Int(sqlite3_column_int64(statement, i))) }
            let providerID = text(0)
            let provider: Provider
            switch providerID {
            case "openai", "azure": provider = .openai
            case "anthropic": provider = .claude
            default: continue  // Copilot, OpenRouter, Zen and others bill differently
            }
            let completed = text(3)
            guard !completed.isEmpty else { continue }  // still streaming; wait for completion to avoid transient keys
            let model = normalize(text(1))
            let input = int(4), output = int(5) + int(6), read = int(7), write = int(8)
            guard input + output + read + write > 0 else { continue }  // not yet answered
            let date = Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 2)) / 1000)
            // OpenCode's input excludes both cache reads and writes, like Anthropic's. Its output excludes reasoning,
            // which bills as output, so the two are added together.
            let cost = provider == .openai
                ? openAICost(model: model, input: input, output: output, cacheWrite: write, cacheRead: read)
                : apiCost(model: model, input: input, output: output, cacheWrite5m: write, cacheWrite1h: 0, cacheRead: read, fast: false)
            let key = [providerID, model, text(2), completed].joined(separator: "|")
            rows.append((key, TokenRecord(date: date, model: model, provider: provider, source: .opencode,
                                          input: input, output: output, cacheWrite: write, cacheRead: read, cost: cost)))
        }
        return result == SQLITE_DONE ? .rows(rows) : .failed(result)
    }

    /// "openai/gpt-5.2-medium" -> "gpt-5.2". Some auth plugins put the reasoning effort in the id.
    static func normalize(_ id: String) -> String {
        var model = id.split(separator: "/").last.map(String.init) ?? id
        for effort in ["-minimal", "-low", "-medium", "-high", "-xhigh"] where model.hasSuffix(effort) {
            model.removeLast(effort.count)
        }
        return model
    }
}
