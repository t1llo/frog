import Foundation
import Testing
@testable import FrogStorage

/// Fixtures in the old app's formats, written to a temporary folder; the real user's files are never read.
struct LegacyImporterTests {
    /// What `frog run clipboard.list --json` printed in the old app: newest first, ISO 8601 dates.
    static let clipboardExport = """
        [
          {
            "copied" : "2026-10-02T09:15:00Z",
            "formatted" : true,
            "id" : "9b2f4c1e-0d7a-4a8e-9a43-1f8e2f5d6c01",
            "text" : "Newest copy, with Ümlauts"
          },
          {
            "copied" : "2026-10-02T09:10:00Z",
            "formatted" : false,
            "id" : "9b2f4c1e-0d7a-4a8e-9a43-1f8e2f5d6c02",
            "text" : "sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789"
          },
          {
            "copied" : "2026-10-02T09:05:00.250Z",
            "formatted" : false,
            "id" : "9b2f4c1e-0d7a-4a8e-9a43-1f8e2f5d6c03",
            "text" : "Repeated text"
          },
          {
            "copied" : "2026-10-01T18:00:00Z",
            "formatted" : false,
            "id" : "9b2f4c1e-0d7a-4a8e-9a43-1f8e2f5d6c04",
            "text" : "Repeated text"
          }
        ]
        """

    /// The old `history.json`: `HistoryEntry` from a default `JSONEncoder`, dates as seconds since 2001.
    static let historyFile = """
        [{"id":"6F1C2B9A-1111-4E0B-9C9F-0A1B2C3D4E01","timestamp":812345678.5,"originalText":"teh cat","processedText":"the cat",\
        "ruleName":"Fix grammar","providerName":"Apple","model":"system","targetLanguage":"","category":"text"},
        {"id":"6F1C2B9A-1111-4E0B-9C9F-0A1B2C3D4E02","timestamp":812345600,"originalText":"What is WAL?","processedText":"A journal mode.",\
        "ruleName":"Explain","providerName":"Anthropic","model":"claude","targetLanguage":"de","category":"text","interruption":"escape",\
        "answer":{"context":"SQLite docs","application":"Safari","followUps":[{"question":"Why?","answer":"Speed."}]}},
        {"id":"6F1C2B9A-1111-4E0B-9C9F-0A1B2C3D4E03","timestamp":812345500,"originalText":"","processedText":"hello",\
        "ruleName":"Dictation","providerName":"Local","model":"parakeet","targetLanguage":"","category":"audio","transcriptState":"partial"},
        {"timestamp":812345400,"originalText":"no id, skipped"}]
        """

    @Test func importsTheClipboardExportOnce() async throws {
        let folder = try TemporaryDirectory()
        let file = folder.url.appendingPathComponent("clipboard.json")
        try Data(Self.clipboardExport.utf8).write(to: file)
        let database = try FrogDatabase.inMemory()
        let store = ClipboardStore(database: database, retention: ClipboardRetention(maxCount: 100, maxAge: nil))
        let importer = LegacyImporter(database: database)

        #expect(try await importer.importClipboardExport(from: file, into: store) == 3)
        let rows = try await store.latest()
        #expect(rows.map(\.preview) == ["Newest copy, with Ümlauts", "Repeated text"], "the secret is left out, repeats merge")
        #expect(rows[0].copiedAt == ISO8601DateFormatter().date(from: "2026-10-02T09:15:00Z"))
        #expect(rows[1].copyCount == 2)
        #expect(rows[1].firstCopiedAt == ISO8601DateFormatter().date(from: "2026-10-01T18:00:00Z"))
        #expect(rows[1].copiedAt.timeIntervalSince1970 == ISO8601DateFormatter().date(from: "2026-10-02T09:05:00Z")!.timeIntervalSince1970 + 0.25)
        #expect(try await store.search("umlaut").count == 1)

        #expect(try await importer.importClipboardExport(from: file, into: store) == nil)
        #expect(try await store.count() == 2)
        #expect(try await importer.hasImported(LegacyImporter.clipboardImportName))
    }

    @Test func aMissingClipboardExportIsAnEmptyImport() async throws {
        let folder = try TemporaryDirectory()
        let database = try FrogDatabase.inMemory()
        let importer = LegacyImporter(database: database)
        let result = try await importer.importClipboardExport(from: folder.url.appendingPathComponent("none.json"),
                                                              into: ClipboardStore(database: database))
        #expect(result == 0)
        #expect(try await importer.hasImported(LegacyImporter.clipboardImportName))
    }

    @Test func anUnreadableExportThrowsAndCanBeRetried() async throws {
        let folder = try TemporaryDirectory()
        let file = folder.url.appendingPathComponent("clipboard.json")
        try Data("{not json".utf8).write(to: file)
        let database = try FrogDatabase.inMemory()
        let importer = LegacyImporter(database: database)
        await #expect(throws: LegacyImporter.ImportError.self) {
            try await importer.importClipboardExport(from: file, into: ClipboardStore(database: database))
        }
        #expect(try await !importer.hasImported(LegacyImporter.clipboardImportName))
    }

    @Test func importsTheRunHistoryOnce() async throws {
        let folder = try TemporaryDirectory()
        try Data(Self.historyFile.utf8).write(to: folder.url.appendingPathComponent(LegacyImporter.runHistoryFileName))
        let database = try FrogDatabase.inMemory()
        let importer = LegacyImporter(database: database)

        #expect(try await importer.importRunHistory(from: folder.url) == 3)
        let store = RunHistoryStore(database: database)
        let runs = try await store.latest()
        #expect(runs.map(\.action) == ["Fix grammar", "Explain", "Dictation"])
        #expect(runs[0].date == Date(timeIntervalSinceReferenceDate: 812_345_678.5))
        #expect(runs[0].input == "teh cat" && runs[0].output == "the cat" && runs[0].provider == "Apple")
        #expect(runs[1].interruption == "escape" && runs[1].targetLanguage == "de")
        let details = try #require(runs[1].details)
        let answer = try #require((try JSONSerialization.jsonObject(with: details) as? [String: Any])?["answer"] as? [String: Any])
        #expect(answer["application"] as? String == "Safari")
        #expect(runs[2].category == "audio" && runs[2].transcriptState == "partial")

        #expect(try await importer.importRunHistory(from: folder.url) == nil)
        #expect(try await store.count() == 3)
    }

    @Test func noOldHistoryIsAnEmptyImport() async throws {
        let folder = try TemporaryDirectory()
        let database = try FrogDatabase.inMemory()
        #expect(try await LegacyImporter(database: database).importRunHistory(from: folder.url) == 0)
    }
}
