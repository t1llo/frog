public import Foundation
import FrogCore
import GRDB

/// Frog's one database: a single SQLite file in Application Support, opened as a GRDB `DatabasePool` in WAL mode
/// so that reads never wait for a write and a write never waits for reads.
///
/// Opening runs off the main actor, and every store built on it exposes only `async` reads and writes, so the
/// main thread never touches SQLite. Large clipboard payloads (images) live as files in `blobDirectory`, next to
/// the database, and are named in it (see `ClipboardStore`).
public final class FrogDatabase: Sendable {
    /// The database file's name inside the support directory.
    public static let fileName = "Frog.sqlite"
    /// The folder next to the database that holds clipboard payloads too large to keep inside it.
    public static let blobFolderName = "ClipboardData"

    /// Where the database lives; nil for an in-memory database.
    public let url: URL?
    /// Where large payloads are written; nil keeps every payload inside the database (in-memory databases).
    public let blobDirectory: URL?

    let writer: any DatabaseWriter
    var reader: any DatabaseReader { writer }

    init(writer: any DatabaseWriter, url: URL?, blobDirectory: URL?) {
        self.writer = writer
        self.url = url
        self.blobDirectory = blobDirectory
    }

    private static let log = Log(category: "storage")

    /// Opens (creating and migrating when needed) the database in `directory`, `AppDirectories.support` by
    /// default. Runs on the concurrent executor, never on the caller's actor.
    ///
    /// A file that is not a database, or a corrupt one, is moved aside as `Frog.sqlite.corrupt-<time>` and a new
    /// one is started: clipboard history and logs are worth less than an app that launches.
    @concurrent
    public static func open(directory: URL? = nil) async throws -> FrogDatabase {
        try openSynchronously(directory: directory ?? AppDirectories.support)
    }

    static func openSynchronously(directory: URL) throws -> FrogDatabase {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let url = directory.appendingPathComponent(fileName)
        let blobs = directory.appendingPathComponent(blobFolderName, isDirectory: true)
        try fileManager.createDirectory(at: blobs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blobs.path)

        let pool: DatabasePool
        do {
            pool = try makePool(at: url)
        } catch let error as DatabaseError where error.resultCode == .SQLITE_NOTADB || error.resultCode == .SQLITE_CORRUPT {
            log.error("The database could not be opened (\(error.resultCode)); moving it aside and starting a new one.")
            let stamp = Int(Date().timeIntervalSince1970)
            let unique = UUID().uuidString.prefix(8).lowercased()
            for suffix in ["", "-wal", "-shm"] {
                let file = URL(fileURLWithPath: url.path + suffix)
                guard fileManager.fileExists(atPath: file.path) else { continue }
                if suffix.isEmpty {
                    try fileManager.moveItem(at: file, to: URL(fileURLWithPath: url.path + ".corrupt-\(stamp)-\(unique)"))
                } else {
                    try? fileManager.removeItem(at: file)
                }
            }
            pool = try makePool(at: url)
        }
        let database = FrogDatabase(writer: pool, url: url, blobDirectory: blobs)
        try database.removeOrphanedBlobs()
        return database
    }

    /// A private database in memory, for tests and previews. Payloads all stay inside it.
    public static func inMemory() throws -> FrogDatabase {
        let queue = try DatabaseQueue(configuration: configuration())
        try migrator.migrate(queue)
        return FrogDatabase(writer: queue, url: nil, blobDirectory: nil)
    }

    private static func makePool(at url: URL) throws -> DatabasePool {
        let pool = try DatabasePool(path: url.path, configuration: configuration())
        try migrator.migrate(pool)
        return pool
    }

    static func configuration() -> Configuration {
        var configuration = Configuration()
        configuration.label = "Frog"
        // A second writer (another Frog instance, a test) waits a moment instead of failing at once.
        configuration.busyMode = .timeout(5)
        configuration.maximumReaderCount = 4
        configuration.prepareDatabase { db in
            // WAL with synchronous=NORMAL is durable across app crashes and only loses the last commits on power
            // loss, which is the right trade for a clipboard history. Temp b-trees stay in memory, and the WAL
            // file is truncated back to 4 MB after a checkpoint instead of growing for ever.
            try db.execute(sql: """
                PRAGMA synchronous = NORMAL;
                PRAGMA temp_store = MEMORY;
                PRAGMA journal_size_limit = 4194304;
                """)
        }
        return configuration
    }

    // MARK: Access for the stores

    func read<T: Sendable>(_ value: @escaping @Sendable (Database) throws -> T) async throws -> T {
        try await reader.read(value)
    }

    func write<T: Sendable>(_ updates: @escaping @Sendable (Database) throws -> T) async throws -> T {
        try await writer.write(updates)
    }

    /// The names of the migrations applied, oldest first.
    public func appliedMigrations() async throws -> [String] {
        try await read { db in try Self.migrator.appliedMigrations(db) }
    }

    /// Reclaims the space of deleted rows and rebuilds the full-text index. Slow; for a maintenance moment such
    /// as after clearing the history.
    public func compact() async throws {
        try await writer.vacuum()
    }

    // MARK: Payload files

    /// Deletes payload files that no row names, left behind by a crash between writing a file and committing its
    /// row, or between deleting a row and its file.
    func removeOrphanedBlobs() throws {
        guard let blobDirectory else { return }
        let names = try FileManager.default.contentsOfDirectory(atPath: blobDirectory.path)
        guard !names.isEmpty else { return }
        let referenced = try reader.read { db in
            Set(try String.fetchAll(db, sql: "SELECT fileName FROM clipboardPayload WHERE fileName IS NOT NULL"))
        }
        for name in names where !referenced.contains(name) {
            try? FileManager.default.removeItem(at: blobDirectory.appendingPathComponent(name))
        }
    }
}
