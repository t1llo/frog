import FrogCore

/// Opens the database once, on first use and off the main actor, and hands out its stores. Registered in the
/// composition root, so the database costs nothing at launch and every feature shares one connection pool.
public actor StorageProvider {
    private let open: @Sendable () async throws -> FrogDatabase
    private var opening: Task<FrogDatabase, any Error>?

    public init(open: @escaping @Sendable () async throws -> FrogDatabase = { try await FrogDatabase.open() }) {
        self.open = open
    }

    /// For tests: everything in memory.
    public static func inMemory() -> StorageProvider {
        StorageProvider { try FrogDatabase.inMemory() }
    }

    public func database() async throws -> FrogDatabase {
        if let opening { return try await opening.value }
        let task = Task { try await open() }
        opening = task
        do {
            return try await task.value
        } catch {
            opening = nil
            Log(category: "storage").error("Database did not open: \(error)")
            throw error
        }
    }

    public func clipboard() async throws -> ClipboardStore { ClipboardStore(database: try await database()) }
    public func usage() async throws -> UsageLogStore { UsageLogStore(database: try await database()) }
    public func runHistory() async throws -> RunHistoryStore { RunHistoryStore(database: try await database()) }
}
