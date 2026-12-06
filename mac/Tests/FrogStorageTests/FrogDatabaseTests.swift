import Foundation
import GRDB
import Testing
@testable import FrogStorage

struct FrogDatabaseTests {
    @Test func inMemoryDatabaseIsMigrated() async throws {
        let database = try FrogDatabase.inMemory()
        #expect(try await database.appliedMigrations() == ["v1: clipboard, usage, run history"])
        #expect(database.url == nil)
        #expect(database.blobDirectory == nil)
        let tables = try await database.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type IN ('table') ORDER BY name")
        }
        for table in ["clipboardEntry", "clipboardPayload", "clipboardSearch", "usageRecord", "runHistory", "importLog"] {
            #expect(tables.contains(table), "missing \(table)")
        }
    }

    @Test func everyMigrationIsRegisteredAndCompleted() async throws {
        let database = try FrogDatabase.inMemory()
        let completed = try await database.read { db in try FrogDatabase.migrator.hasCompletedMigrations(db) }
        #expect(completed)
    }

    @Test func fileDatabaseUsesWALAndSanePragmas() async throws {
        let folder = try TemporaryDirectory()
        let database = try await FrogDatabase.open(directory: folder.url)
        #expect(database.url?.lastPathComponent == FrogDatabase.fileName)
        #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent(FrogDatabase.fileName).path))
        #expect(database.blobDirectory?.lastPathComponent == FrogDatabase.blobFolderName)
        let pragmas = try await database.write { db in
            (try String.fetchOne(db, sql: "PRAGMA journal_mode"),
             try Int.fetchOne(db, sql: "PRAGMA synchronous"),
             try Int.fetchOne(db, sql: "PRAGMA foreign_keys"),
             try Int.fetchOne(db, sql: "PRAGMA journal_size_limit"))
        }
        #expect(pragmas.0 == "wal")
        #expect(pragmas.1 == 1) // NORMAL
        #expect(pragmas.2 == 1)
        #expect(pragmas.3 == 4_194_304)
    }

    @Test func reopeningKeepsDataAndDoesNotMigrateAgain() async throws {
        let folder = try TemporaryDirectory()
        do {
            let database = try await FrogDatabase.open(directory: folder.url)
            _ = try await ClipboardStore(database: database).record(text("kept across launches"))
        }
        let reopened = try await FrogDatabase.open(directory: folder.url)
        #expect(try await reopened.appliedMigrations().count == 1)
        #expect(try await ClipboardStore(database: reopened).latest().map(\.preview) == ["kept across launches"])
    }

    @Test func aFileThatIsNotADatabaseIsMovedAside() async throws {
        let folder = try TemporaryDirectory()
        let file = folder.url.appendingPathComponent(FrogDatabase.fileName)
        try Data(repeating: 0x42, count: 8_192).write(to: file)
        let database = try await FrogDatabase.open(directory: folder.url)
        #expect(try await database.appliedMigrations().count == 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
        #expect(names.contains { $0.hasPrefix(FrogDatabase.fileName + ".corrupt-") })
    }

    @Test func orphanedPayloadFilesAreRemovedOnOpen() async throws {
        let folder = try TemporaryDirectory()
        do { _ = try await FrogDatabase.open(directory: folder.url) }
        let orphan = folder.url.appendingPathComponent(FrogDatabase.blobFolderName).appendingPathComponent("left-behind")
        try Data([1, 2, 3]).write(to: orphan)
        _ = try await FrogDatabase.open(directory: folder.url)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
    }

    @Test func enforcesOwnerOnlyPermissionsOnExistingSupportDirectory() async throws {
        let folder = try TemporaryDirectory()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.url.path)
        _ = try await FrogDatabase.open(directory: folder.url)
        let attrs = try FileManager.default.attributesOfItem(atPath: folder.url.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    }

    @Test func consecutiveCorruptOpensProduceUniqueBackups() async throws {
        let folder = try TemporaryDirectory()
        let file = folder.url.appendingPathComponent(FrogDatabase.fileName)
        try Data(repeating: 0x42, count: 8_192).write(to: file)
        _ = try await FrogDatabase.open(directory: folder.url)
        try Data(repeating: 0x43, count: 8_192).write(to: file)
        _ = try await FrogDatabase.open(directory: folder.url)
        let backups = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
            .filter { $0.hasPrefix(FrogDatabase.fileName + ".corrupt-") }
        #expect(backups.count == 2)
    }

    @Test func storageProviderMemoizesStoreInstances() async throws {
        let provider = StorageProvider.inMemory()
        async let c1 = provider.clipboard()
        async let c2 = provider.clipboard()
        let (clip1, clip2) = try await (c1, c2)
        #expect(clip1 === clip2)

        let u1 = try await provider.usage()
        let u2 = try await provider.usage()
        #expect(u1 === u2)

        let r1 = try await provider.runHistory()
        let r2 = try await provider.runHistory()
        #expect(r1 === r2)
    }
}
