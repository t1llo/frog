public import Foundation
import GRDB

/// One language model call's token counts, as a coding tool's log or Frog's own provider client reported them.
public struct UsageRecord: Sendable, Hashable, Codable {
    /// The API's message ID when known. One call can be logged several times (streamed in parts, a resumed
    /// session copying earlier lines); with an ID, only the record with the most output is kept.
    public var messageID: String?
    public var date: Date
    /// Who serves the model, such as `Claude` or `OpenAI`.
    public var provider: String
    /// What made the call, such as `Claude Code`, `Codex` or `Frog`.
    public var source: String
    public var model: String
    /// Uncached input. Cache writes and reads are counted separately.
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheWriteTokens: Int
    /// The part of `cacheWriteTokens` written for an hour, priced differently.
    public var cacheWrite1hTokens: Int
    public var cacheReadTokens: Int
    /// API list-price equivalent in USD; nil when the model's price is unknown.
    public var cost: Double?

    public init(messageID: String? = nil, date: Date, provider: String, source: String, model: String,
                inputTokens: Int = 0, outputTokens: Int = 0, cacheWriteTokens: Int = 0, cacheWrite1hTokens: Int = 0,
                cacheReadTokens: Int = 0, cost: Double? = nil) {
        self.messageID = messageID
        self.date = date
        self.provider = provider
        self.source = source
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.cacheWrite1hTokens = cacheWrite1hTokens
        self.cacheReadTokens = cacheReadTokens
        self.cost = cost
    }
}

/// The token usage log: insert and query. Aggregation and charts belong to the LLM usage feature.
public final class UsageLogStore: Sendable {
    public let database: FrogDatabase

    public init(database: FrogDatabase) { self.database = database }

    /// Inserts records in one transaction. A record whose `messageID` is already logged replaces it when it has at
    /// least as much output (a later, more complete line of the same streamed call), and is dropped otherwise.
    @concurrent
    public func insert(_ records: [UsageRecord]) async throws {
        guard !records.isEmpty else { return }
        try await database.write { db in
            let statement = try db.makeStatement(sql: """
                INSERT INTO usageRecord (messageID, date, provider, source, model, inputTokens, outputTokens,
                                         cacheWriteTokens, cacheWrite1hTokens, cacheReadTokens, cost)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(messageID) DO UPDATE SET
                    date = excluded.date, provider = excluded.provider, source = excluded.source, model = excluded.model,
                    inputTokens = excluded.inputTokens, outputTokens = excluded.outputTokens,
                    cacheWriteTokens = excluded.cacheWriteTokens, cacheWrite1hTokens = excluded.cacheWrite1hTokens,
                    cacheReadTokens = excluded.cacheReadTokens, cost = excluded.cost
                WHERE excluded.outputTokens >= usageRecord.outputTokens
                """)
            for record in records {
                try statement.execute(arguments: [
                    record.messageID, record.date.timeIntervalSince1970, record.provider, record.source, record.model,
                    record.inputTokens, record.outputTokens, record.cacheWriteTokens, record.cacheWrite1hTokens,
                    record.cacheReadTokens, record.cost,
                ])
            }
        }
    }

    /// Records from `start` (inclusive) to `end` (exclusive), oldest first, optionally of one provider.
    @concurrent
    public func records(from start: Date, to end: Date = .distantFuture, provider: String? = nil) async throws -> [UsageRecord] {
        try await database.read { db in
            var sql = "SELECT * FROM usageRecord WHERE date >= ? AND date < ?"
            var arguments: StatementArguments = [start.timeIntervalSince1970, end.timeIntervalSince1970]
            if let provider { sql += " AND provider = ?"; arguments += [provider] }
            sql += " ORDER BY date, id"
            return try Row.fetchAll(db, sql: sql, arguments: arguments).map { row in
                UsageRecord(messageID: row["messageID"], date: Date(timeIntervalSince1970: row["date"]),
                            provider: row["provider"], source: row["source"], model: row["model"],
                            inputTokens: row["inputTokens"], outputTokens: row["outputTokens"],
                            cacheWriteTokens: row["cacheWriteTokens"], cacheWrite1hTokens: row["cacheWrite1hTokens"],
                            cacheReadTokens: row["cacheReadTokens"], cost: row["cost"])
            }
        }
    }

    /// Deletes records older than `date`; returns how many went.
    @concurrent
    @discardableResult
    public func deleteRecords(before date: Date) async throws -> Int {
        try await database.write { db in
            try db.execute(sql: "DELETE FROM usageRecord WHERE date < ?", arguments: [date.timeIntervalSince1970])
            return db.changesCount
        }
    }
}
