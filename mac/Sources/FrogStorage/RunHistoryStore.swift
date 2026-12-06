public import Foundation
import GRDB

/// One run of a text action, dictation or answer: what went in, what came out, and with which model.
public struct RunRecord: Sendable, Hashable, Identifiable {
    public var id: UUID
    public var date: Date
    /// The kind of run, such as `text` or `audio`.
    public var category: String?
    /// The rule or action that ran, such as `Fix grammar`.
    public var action: String
    public var input: String
    public var output: String
    public var provider: String
    public var model: String
    public var targetLanguage: String
    /// Why it stopped early, such as `escape` or `cancelled`.
    public var interruption: String?
    /// For dictation: `partial`, `complete` or `failed`.
    public var transcriptState: String?
    /// Anything else the feature keeps, as JSON (an answer's follow-ups, its context).
    public var details: Data?

    public init(id: UUID = UUID(), date: Date = Date(), category: String? = nil, action: String, input: String,
                output: String, provider: String = "", model: String = "", targetLanguage: String = "",
                interruption: String? = nil, transcriptState: String? = nil, details: Data? = nil) {
        self.id = id
        self.date = date
        self.category = category
        self.action = action
        self.input = input
        self.output = output
        self.provider = provider
        self.model = model
        self.targetLanguage = targetLanguage
        self.interruption = interruption
        self.transcriptState = transcriptState
        self.details = details
    }
}

/// Run history: save, list, delete. Search and retention policy belong to the feature that shows it.
public final class RunHistoryStore: Sendable {
    public let database: FrogDatabase

    public init(database: FrogDatabase) { self.database = database }

    /// Inserts a run, or replaces the one with its ID (a late transcript, a new follow-up).
    @concurrent
    public func save(_ record: RunRecord) async throws {
        try await database.write { db in try Self.save(record, in: db, replacing: true) }
    }

    /// Inserts runs whose IDs are not saved yet; returns how many were new.
    @concurrent
    @discardableResult
    public func insertNew(_ records: [RunRecord]) async throws -> Int {
        try await database.write { db in
            var inserted = 0
            for record in records {
                try Self.save(record, in: db, replacing: false)
                inserted += db.changesCount
            }
            return inserted
        }
    }

    private static func save(_ record: RunRecord, in db: Database, replacing: Bool) throws {
        try db.execute(sql: """
            INSERT OR \(replacing ? "REPLACE" : "IGNORE") INTO runHistory
                (id, date, category, action, input, output, provider, model, targetLanguage, interruption,
                 transcriptState, details)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                record.id.uuidString.lowercased(), record.date.timeIntervalSince1970, record.category, record.action,
                record.input, record.output, record.provider, record.model, record.targetLanguage,
                record.interruption, record.transcriptState, record.details,
            ])
    }

    /// The newest runs, newest first.
    @concurrent
    public func latest(limit: Int = 100) async throws -> [RunRecord] {
        try await database.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM runHistory ORDER BY date DESC, rowid DESC LIMIT ?", arguments: [limit])
                .map(Self.decode)
        }
    }

    /// The newest runs in `category`, newest first.
    @concurrent
    public func latest(category: String, limit: Int = 100) async throws -> [RunRecord] {
        try await database.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM runHistory WHERE category = ? ORDER BY date DESC, rowid DESC LIMIT ?",
                             arguments: [category, limit])
                .map(Self.decode)
        }
    }

    @concurrent
    public func record(id: UUID) async throws -> RunRecord? {
        try await database.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM runHistory WHERE id = ?", arguments: [id.uuidString.lowercased()])
                .map(Self.decode)
        }
    }

    @concurrent
    public func count() async throws -> Int {
        try await database.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM runHistory") ?? 0 }
    }

    @concurrent
    public func delete(id: UUID) async throws {
        try await database.write { db in
            try db.execute(sql: "DELETE FROM runHistory WHERE id = ?", arguments: [id.uuidString.lowercased()])
        }
    }

    @concurrent
    public func clear() async throws {
        try await database.write { db in try db.execute(sql: "DELETE FROM runHistory") }
    }

    /// Deletes every run in `category`.
    @concurrent
    public func clear(category: String) async throws {
        try await database.write { db in
            try db.execute(sql: "DELETE FROM runHistory WHERE category = ?", arguments: [category])
        }
    }

    /// Keeps the newest `maxCount` runs, and only those since `date` when given; returns how many went.
    @concurrent
    @discardableResult
    public func prune(keeping maxCount: Int, since date: Date? = nil) async throws -> Int {
        try await database.write { db in
            var removed = 0
            if let date {
                try db.execute(sql: "DELETE FROM runHistory WHERE date < ?", arguments: [date.timeIntervalSince1970])
                removed += db.changesCount
            }
            try db.execute(sql: """
                DELETE FROM runHistory WHERE rowid IN (
                    SELECT rowid FROM runHistory ORDER BY date DESC, rowid DESC LIMIT -1 OFFSET ?)
                """, arguments: [max(0, maxCount)])
            return removed + db.changesCount
        }
    }

    private static func decode(_ row: Row) -> RunRecord {
        RunRecord(id: UUID(uuidString: row["id"]) ?? UUID(), date: Date(timeIntervalSince1970: row["date"]),
                  category: row["category"], action: row["action"], input: row["input"], output: row["output"],
                  provider: row["provider"], model: row["model"], targetLanguage: row["targetLanguage"],
                  interruption: row["interruption"], transcriptState: row["transcriptState"], details: row["details"])
    }
}
