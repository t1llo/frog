import FrogCore

/// Opens the database once, on first use and off the main actor, and hands out its stores. Registered in the
/// composition root, so the database costs nothing at launch and every feature shares one connection pool.
public actor StorageProvider {
    private let open: @Sendable () async throws -> FrogDatabase
    private var opening: Task<FrogDatabase, any Error>?
    private var clipboardStore: ClipboardStore?
    private var usageStore: UsageLogStore?
    private var runHistoryStore: RunHistoryStore?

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

    public func clipboard() async throws -> ClipboardStore {
        if let clipboardStore { return clipboardStore }
        let store = ClipboardStore(database: try await database())
        if let existing = clipboardStore { return existing }
        clipboardStore = store
        return store
    }

    public func usage() async throws -> UsageLogStore {
        if let usageStore { return usageStore }
        let store = UsageLogStore(database: try await database())
        if let existing = usageStore { return existing }
        usageStore = store
        return store
    }

    public func runHistory() async throws -> RunHistoryStore {
        if let runHistoryStore { return runHistoryStore }
        let store = RunHistoryStore(database: try await database())
        if let existing = runHistoryStore { return existing }
        runHistoryStore = store
        return store
    }
}
