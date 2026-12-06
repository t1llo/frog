public import Foundation
import FrogCore
import GRDB

/// Brings the old app's data into the database once, on the first launch of the new one.
///
/// What the old app kept, and where:
///
/// - **Clipboard history**: nowhere. `ClipboardHistoryStore` (native/FrogApp/Platform/ClipboardHistory.swift) held
///   copies in memory only and lost them on quit, so there is no file to read. What can be carried over is what a
///   running old app hands out through its `clipboard.list` action: `frog run clipboard.list --limit 1000 --json`
///   prints a JSON array of `{"id", "copied" (ISO 8601), "text", "formatted"}`, newest first, the format
///   `importClipboardExport(from:into:)` reads. Formatting was not exported, so entries come in as plain text.
/// - **Run history**: `history.json` in `~/Library/Application Support/Frog`, a JSON array of `HistoryEntry`
///   (native/FrogCore/Models.swift) written by a default `JSONEncoder`, so dates are seconds since 2001.
///   `importRunHistory(from:)` reads it.
///
/// Each import runs once: it is noted in `importLog` and skipped afterwards. The old files are only read, never
/// changed, so the old app keeps working beside the new one.
public struct LegacyImporter: Sendable {
    public static let clipboardImportName = "legacy.clipboard"
    public static let runHistoryImportName = "legacy.history"
    /// The old run history file's name in its support folder.
    public static let runHistoryFileName = "history.json"
    /// The largest file read; the old app capped its history file at 64 MB.
    public static let maximumFileBytes = 64 * 1024 * 1024

    public let database: FrogDatabase

    public init(database: FrogDatabase) { self.database = database }

    public enum ImportError: Error, Equatable {
        case unreadable(String)
    }

    /// Whether the import named `name` has run.
    public func hasImported(_ name: String) async throws -> Bool {
        try await database.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM importLog WHERE name = ?)", arguments: [name]) ?? false
        }
    }

    // MARK: Clipboard

    /// Imports a clipboard export of the old app once. Every item goes through `ClipboardStore.record`, so secrets
    /// are left out, repeats are merged and retention applies; oldest first, so the newest ends on top.
    /// Returns how many entries were added or merged, or nil when this import ran before. A missing file counts
    /// as an empty export.
    @concurrent
    @discardableResult
    public func importClipboardExport(from file: URL, into store: ClipboardStore) async throws -> Int? {
        guard try await !hasImported(Self.clipboardImportName) else { return nil }
        var recorded = 0
        if let data = try Self.read(file) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .custom { decoder in
                let text = try decoder.singleValueContainer().decode(String.self)
                if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
                if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an ISO 8601 date: \(text)"))
            }
            let items: [LegacyClipboardItem]
            do { items = try decoder.decode([LegacyClipboardItem].self, from: data) }
            catch { throw ImportError.unreadable("The clipboard export could not be read: \(error.localizedDescription)") }
            for item in items.sorted(by: { $0.copied < $1.copied }) {
                let result = try await store.record(ClipboardItem(kind: .text, text: item.text, date: item.copied))
                if result.id != nil { recorded += 1 }
            }
        }
        try await noteImport(Self.clipboardImportName, count: recorded)
        return recorded
    }

    struct LegacyClipboardItem: Decodable {
        var id: String?
        var copied: Date
        var text: String
        var formatted: Bool?
    }

    // MARK: Run history

    /// Imports the old app's `history.json` from `directory` (its support folder, `AppDirectories.support` by
    /// default) once. Returns how many runs were added, or nil when this import ran before. A missing file
    /// counts as an empty history.
    @concurrent
    @discardableResult
    public func importRunHistory(from directory: URL? = nil) async throws -> Int? {
        guard try await !hasImported(Self.runHistoryImportName) else { return nil }
        let file = (directory ?? AppDirectories.support).appendingPathComponent(Self.runHistoryFileName)
        var records: [RunRecord] = []
        if let data = try Self.read(file) {
            guard let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                throw ImportError.unreadable("The old history file is not a list of entries.")
            }
            records = entries.compactMap(Self.runRecord)
        }
        let inserted = try await RunHistoryStore(database: database).insertNew(records)
        try await noteImport(Self.runHistoryImportName, count: inserted)
        return inserted
    }

    /// One old `HistoryEntry`; nil when it lacks what every entry had.
    static func runRecord(_ entry: [String: Any]) -> RunRecord? {
        guard let idText = entry["id"] as? String, let id = UUID(uuidString: idText),
              let timestamp = (entry["timestamp"] as? NSNumber)?.doubleValue else { return nil }
        var details: Data?
        if let answer = entry["answer"], JSONSerialization.isValidJSONObject(["answer": answer]) {
            details = try? JSONSerialization.data(withJSONObject: ["answer": answer], options: [.sortedKeys])
        }
        return RunRecord(
            id: id, date: Date(timeIntervalSinceReferenceDate: timestamp),
            category: entry["category"] as? String,
            action: entry["ruleName"] as? String ?? "",
            input: entry["originalText"] as? String ?? "",
            output: entry["processedText"] as? String ?? "",
            provider: entry["providerName"] as? String ?? "",
            model: entry["model"] as? String ?? "",
            targetLanguage: entry["targetLanguage"] as? String ?? "",
            interruption: entry["interruption"] as? String,
            transcriptState: entry["transcriptState"] as? String,
            details: details)
    }

    // MARK: Helpers

    private func noteImport(_ name: String, count: Int) async throws {
        try await database.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO importLog (name, importedAt, itemCount) VALUES (?, ?, ?)",
                           arguments: [name, Date().timeIntervalSince1970, count])
        }
    }

    /// The file's bytes; nil when there is no file.
    private static func read(_ file: URL) throws -> Data? {
        let values: URLResourceValues
        do { values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        catch { if !FileManager.default.fileExists(atPath: file.path) { return nil }; throw error }
        guard values.isRegularFile == true, (values.fileSize ?? 0) <= maximumFileBytes else {
            throw ImportError.unreadable("\(file.lastPathComponent) is not a file Frog can import.")
        }
        return try Data(contentsOf: file)
    }
}
