public import Foundation
import CryptoKit
import FrogCore
import GRDB
import Synchronization

/// Clipboard history on disk: record copies, list the latest, search them, pin, delete, and watch for changes.
///
/// **Rows and payloads.** `clipboardEntry` holds what a list shows (kind, one-line preview, source, dates, pin,
/// size) plus the full plain text, which the search index reads. RTF, HTML, images and thumbnails are
/// `clipboardPayload` rows that a list never loads. A payload up to `ClipboardLimits.inlinePayloadBytes` (128 KB)
/// is a blob in the database; a larger one (screenshots, photos) is a file in `FrogDatabase.blobDirectory`,
/// named by a UUID and referenced by its row. Small blobs are faster inside SQLite and large ones faster as files,
/// and keeping images out of the database keeps it, its WAL and its backups small. Nothing above
/// `ClipboardLimits.maxPayloadBytes` (32 MB) is kept at all.
///
/// **Sameness.** Copying the same thing again moves its entry to the top instead of adding another. The same
/// thing is the same kind with the same text, or for an image the same image bytes; formatting does not count,
/// so the same sentence copied from Safari and from Notes is one entry with the latest copy's formatting.
///
/// **Secrets.** A copy marked concealed, transient or generated (`ClipboardSecrecy`) or whose text looks like a
/// password, key or token (`ClipboardSecret`) is rejected here, whatever the caller checked before.
///
/// Every method is `async` and runs off the caller's actor.
public final class ClipboardStore: Sendable {
    /// The most characters of a row's preview.
    public static let previewLength = 160

    public let database: FrogDatabase
    public let limits: ClipboardLimits
    private let retentionState: Mutex<ClipboardRetention>
    private let now: @Sendable () -> Date

    /// The limits applied after every recorded copy, and by `applyRetention()`.
    public var retention: ClipboardRetention {
        get { retentionState.withLock { $0 } }
        set { retentionState.withLock { $0 = newValue } }
    }

    public init(database: FrogDatabase, retention: ClipboardRetention = .default, limits: ClipboardLimits = .default,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database
        self.limits = limits
        self.retentionState = Mutex(retention)
        self.now = now
    }

    private static let log = Log(category: "clipboard.storage")

    // MARK: Recording

    /// Records a copy: a new entry, the existing one moved to the top, or a rejection. Applies the retention
    /// limits afterwards.
    @concurrent
    public func record(_ item: ClipboardItem) async throws -> ClipboardRecordResult {
        let prepared: Prepared
        switch prepare(item) {
        case .success(let value): prepared = value
        case .failure(let rejection): return .rejected(rejection.reason)
        }

        // Large payloads go to files first; the rows that name them commit after. A crash in between leaves an
        // unnamed file that the next launch removes.
        var written: [URL] = []
        var payloads: [StoredPayload] = []
        do {
            for payload in prepared.payloads {
                if let directory = database.blobDirectory, payload.data.count > limits.inlinePayloadBytes {
                    let name = UUID().uuidString.lowercased()
                    let url = directory.appendingPathComponent(name)
                    try payload.data.write(to: url, options: [.atomic])
                    written.append(url)
                    payloads.append(StoredPayload(type: payload.type, byteCount: payload.data.count, data: nil, fileName: name))
                } else {
                    payloads.append(StoredPayload(type: payload.type, byteCount: payload.data.count, data: payload.data, fileName: nil))
                }
            }
            let retention = self.retention, now = self.now(), stored = payloads
            let (result, obsolete) = try await database.write { db in
                let upserted = try Self.upsert(prepared, payloads: stored, in: db)
                let pruned = try Self.applyRetention(retention, now: now, in: db)
                let finalResult: ClipboardRecordResult
                if let entryID = upserted.result.id, pruned.deletedIDs.contains(entryID) {
                    finalResult = .rejected(.expired)
                } else {
                    finalResult = upserted.result
                }
                return (finalResult, upserted.obsoleteFiles + pruned.files)
            }
            removeFiles(obsolete)
            return result
        } catch {
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    struct Prepared: Sendable {
        var kind: ClipboardKind
        var text: String
        var preview: String
        var formats: String
        var hash: Data
        var byteSize: Int
        var source: ClipboardSource?
        var date: Date
        var payloads: [ClipboardPayload]
    }

    struct Rejection: Error { var reason: ClipboardRejection }

    struct StoredPayload: Sendable {
        var type: String
        var byteCount: Int
        var data: Data?
        var fileName: String?
    }

    static let imageTypes: Set<String> = [
        ClipboardPayload.png, ClipboardPayload.tiff, ClipboardPayload.jpeg,
        "public.heic", "com.compuserve.gif", "public.image", "com.adobe.pdf",
    ]

    /// Checks a copy and works out everything about it that needs no database.
    func prepare(_ item: ClipboardItem) -> Result<Prepared, Rejection> {
        if ClipboardSecrecy.isMarkedSecret(item.pasteboardTypes) { return .failure(Rejection(reason: .markedSecret)) }
        let text = item.text
        if text.utf8.count > limits.maxTextBytes { return .failure(Rejection(reason: .tooLarge)) }

        var seen = Set<String>()
        let offered = item.payloads.filter { seen.insert($0.type).inserted && !$0.data.isEmpty }
        let payloads = offered.filter { $0.data.count <= limits.maxPayloadBytes }
        let images = payloads.filter { Self.imageTypes.contains($0.type) }.sorted { $0.type < $1.type }

        switch item.kind {
        case .text, .link, .files:
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .failure(Rejection(reason: .empty)) }
        case .image:
            if images.isEmpty {
                let offeredImage = offered.contains { Self.imageTypes.contains($0.type) }
                return .failure(Rejection(reason: offeredImage ? .tooLarge : .empty))
            }
        }
        if item.kind == .text || item.kind == .link, let secret = ClipboardSecret.detect(text) {
            return .failure(Rejection(reason: .looksSecret(secret)))
        }

        var hasher = SHA256()
        hasher.update(data: Data(item.kind.rawValue.utf8))
        hasher.update(data: Data([0]))
        if item.kind == .image {
            for image in images {
                hasher.update(data: Data(image.type.utf8))
                hasher.update(data: Data([0]))
                hasher.update(data: Data(SHA256.hash(data: image.data)))
            }
        } else {
            hasher.update(data: Data(text.utf8))
        }

        let preview: String
        switch item.kind {
        case .files:
            preview = Self.preview(of: text.split(separator: "\n").map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
        default:
            preview = Self.preview(of: text)
        }
        return .success(Prepared(
            kind: item.kind, text: text, preview: preview,
            formats: payloads.map(\.type).joined(separator: "\n"),
            hash: Data(hasher.finalize()),
            byteSize: text.utf8.count + payloads.reduce(0) { $0 + $1.data.count },
            source: item.source, date: item.date, payloads: payloads))
    }

    /// One line of at most `previewLength` characters, with runs of white space and line breaks as one space.
    static func preview(of text: String) -> String {
        let trimmed = text.drop { $0.isWhitespace || $0.isNewline }
        var result = ""
        var space = false
        for character in trimmed.prefix(previewLength * 4) {
            if character.isWhitespace || character.isNewline {
                space = !result.isEmpty
                continue
            }
            if space {
                if result.count + 1 >= previewLength { break }
                result.append(" ")
                space = false
            }
            result.append(character)
            if result.count >= previewLength { break }
        }
        return result
    }

    private static func upsert(_ entry: Prepared, payloads: [StoredPayload], in db: Database) throws
        -> (result: ClipboardRecordResult, obsoleteFiles: [String]) {
        let date = entry.date.timeIntervalSince1970
        let result: ClipboardRecordResult
        var obsolete: [String] = []
        if let id = try Int64.fetchOne(db, sql: "SELECT id FROM clipboardEntry WHERE contentHash = ?", arguments: [entry.hash]) {
            obsolete = try String.fetchAll(db, sql: "SELECT fileName FROM clipboardPayload WHERE entryID = ? AND fileName IS NOT NULL",
                                           arguments: [id])
            try db.execute(sql: "DELETE FROM clipboardPayload WHERE entryID = ?", arguments: [id])
            // Every expression sees the row as it was, so the source and formats follow only a newer copy (an
            // import may bring older ones).
            try db.execute(sql: """
                UPDATE clipboardEntry SET
                    sourceBundleID = CASE WHEN :date >= copiedAt THEN :bundleID ELSE sourceBundleID END,
                    sourceName = CASE WHEN :date >= copiedAt THEN :name ELSE sourceName END,
                    formats = :formats, byteSize = :byteSize, preview = :preview,
                    copiedAt = MAX(copiedAt, :date), firstCopiedAt = MIN(firstCopiedAt, :date),
                    copyCount = copyCount + 1
                WHERE id = :id
                """, arguments: ["date": date, "bundleID": entry.source?.bundleID, "name": entry.source?.name,
                                 "formats": entry.formats, "byteSize": entry.byteSize, "preview": entry.preview, "id": id])
            result = .moved(id: id)
        } else {
            try db.execute(sql: """
                INSERT INTO clipboardEntry (kind, text, preview, formats, contentHash, sourceBundleID, sourceName,
                                            firstCopiedAt, copiedAt, byteSize)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [entry.kind.rawValue, entry.text, entry.preview, entry.formats, entry.hash,
                                 entry.source?.bundleID, entry.source?.name, date, date, entry.byteSize])
            result = .inserted(id: db.lastInsertedRowID)
        }
        let entryID = result.id!
        for payload in payloads {
            try db.execute(sql: "INSERT INTO clipboardPayload (entryID, type, byteCount, data, fileName) VALUES (?, ?, ?, ?, ?)",
                           arguments: [entryID, payload.type, payload.byteCount, payload.data, payload.fileName])
        }
        return (result, obsolete)
    }

    // MARK: Retention

    /// Applies the retention limits now, as after a change of them in settings. Returns how many entries went.
    @concurrent
    @discardableResult
    public func applyRetention() async throws -> Int {
        let retention = self.retention, now = self.now()
        let (deletedIDs, files) = try await database.write { db in try Self.applyRetention(retention, now: now, in: db) }
        removeFiles(files)
        return deletedIDs.count
    }

    private static func applyRetention(_ retention: ClipboardRetention, now: Date, in db: Database) throws
        -> (deletedIDs: Set<Int64>, files: [String]) {
        var doomed = Set<Int64>()
        if let maxAge = retention.maxAge {
            doomed.formUnion(try Int64.fetchAll(db, sql: "SELECT id FROM clipboardEntry WHERE pinned = 0 AND copiedAt < ?",
                                                arguments: [now.timeIntervalSince1970 - maxAge]))
        }
        doomed.formUnion(try Int64.fetchAll(db, sql: """
            SELECT id FROM clipboardEntry WHERE pinned = 0 ORDER BY copiedAt DESC, id DESC LIMIT -1 OFFSET ?
            """, arguments: [retention.maxCount]))
        let total = try Int.fetchOne(db, sql: "SELECT TOTAL(byteSize) FROM clipboardEntry WHERE pinned = 0") ?? 0
        if total > retention.maxBytes {
            // The newest entry stays whatever its size.
            doomed.formUnion(try Int64.fetchAll(db, sql: """
                SELECT id FROM (
                    SELECT id, ROW_NUMBER() OVER w AS position, SUM(byteSize) OVER w AS running
                    FROM clipboardEntry WHERE pinned = 0
                    WINDOW w AS (ORDER BY copiedAt DESC, id DESC)
                ) WHERE position > 1 AND running > ?
                """, arguments: [retention.maxBytes]))
        }
        return (doomed, try delete(Array(doomed), in: db))
    }

    /// Deletes entries (their payloads and index rows go with them) and returns the payload files to remove once
    /// the transaction commits.
    private static func delete(_ ids: [Int64], in db: Database) throws -> [String] {
        var files: [String] = []
        for start in stride(from: 0, to: ids.count, by: 500) {
            // Integers only, so the list is safe to write into the statement.
            let list = ids[start..<min(start + 500, ids.count)].map(String.init).joined(separator: ",")
            files += try String.fetchAll(db, sql: "SELECT fileName FROM clipboardPayload WHERE fileName IS NOT NULL AND entryID IN (\(list))")
            try db.execute(sql: "DELETE FROM clipboardEntry WHERE id IN (\(list))")
        }
        return files
    }

    private func removeFiles(_ names: [String]) {
        guard let directory = database.blobDirectory else { return }
        for name in names {
            do { try FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
            catch { Self.log.error("Could not remove a clipboard payload file: \(error.localizedDescription)") }
        }
    }

    // MARK: Reading

    static let rowColumns = """
        e.id, e.kind, e.preview, e.formats, e.sourceBundleID, e.sourceName, e.firstCopiedAt, e.copiedAt, \
        e.copyCount, e.pinned, e.byteSize
        """

    static func decodeRow(_ row: Row) -> ClipboardRow {
        let bundleID: String? = row["sourceBundleID"], name: String? = row["sourceName"]
        let formats: String = row["formats"]
        return ClipboardRow(
            id: row["id"],
            kind: ClipboardKind(rawValue: row["kind"]) ?? .text,
            preview: row["preview"],
            formats: formats.isEmpty ? [] : formats.split(separator: "\n").map(String.init),
            source: bundleID == nil && name == nil ? nil : ClipboardSource(bundleID: bundleID, name: name),
            firstCopiedAt: Date(timeIntervalSince1970: row["firstCopiedAt"]),
            copiedAt: Date(timeIntervalSince1970: row["copiedAt"]),
            copyCount: row["copyCount"],
            pinned: row["pinned"],
            byteSize: row["byteSize"])
    }

    static func fetchLatest(_ db: Database, limit: Int, kind: ClipboardKind?, pinnedOnly: Bool) throws -> [ClipboardRow] {
        var conditions: [String] = []
        var arguments: StatementArguments = []
        if pinnedOnly { conditions.append("e.pinned = 1") }
        if let kind { conditions.append("e.kind = ?"); arguments += [kind.rawValue] }
        arguments += [limit]
        let filter = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        return try Row.fetchAll(db, sql: """
            SELECT \(rowColumns) FROM clipboardEntry e \(filter) ORDER BY e.copiedAt DESC, e.id DESC LIMIT ?
            """, arguments: arguments).map(decodeRow)
    }

    /// The newest entries, newest first.
    @concurrent
    public func latest(limit: Int = 100, kind: ClipboardKind? = nil, pinnedOnly: Bool = false) async throws -> [ClipboardRow] {
        try await database.read { db in try Self.fetchLatest(db, limit: limit, kind: kind, pinnedOnly: pinnedOnly) }
    }

    /// The entries that have every word of `query` as the start of a word in their text or source app, in any
    /// order, ignoring case and accents; newest first. An empty query lists the latest.
    @concurrent
    public func search(_ query: String, limit: Int = 100, kind: ClipboardKind? = nil) async throws -> [ClipboardRow] {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try await latest(limit: limit, kind: kind)
        }
        guard let pattern = Self.searchPattern(query) else { return [] }
        return try await database.read { db in
            var arguments: StatementArguments = [pattern]
            var kindFilter = ""
            if let kind { kindFilter = "AND e.kind = ?"; arguments += [kind.rawValue] }
            arguments += [limit]
            return try Row.fetchAll(db, sql: """
                SELECT \(Self.rowColumns) FROM clipboardSearch
                JOIN clipboardEntry e ON e.id = clipboardSearch.rowid
                WHERE clipboardSearch MATCH ? \(kindFilter)
                ORDER BY e.copiedAt DESC, e.id DESC LIMIT ?
                """, arguments: arguments).map(Self.decodeRow)
        }
    }

    /// An FTS5 query in which every word of `query` must start a word: `"caf"* "ber"*`. Words are what is left
    /// between anything that is neither a letter nor a digit, as the unicode61 tokenizer sees them; each is quoted
    /// so that FTS5 syntax typed by the person (`AND`, `-`, `:`) is just text. Nil when there is no word.
    static func searchPattern(_ query: String) -> String? {
        let words = query.split { !($0.isLetter || $0.isNumber) }
        guard !words.isEmpty else { return nil }
        return words.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }.joined(separator: " ")
    }

    /// The whole entry: its row, full text and which payloads it has.
    @concurrent
    public func entry(id: Int64) async throws -> ClipboardEntry? {
        try await database.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT \(Self.rowColumns), e.text FROM clipboardEntry e WHERE e.id = ?",
                                             arguments: [id]) else { return nil }
            let payloads = try Row.fetchAll(db, sql: """
                SELECT type, byteCount, fileName IS NOT NULL AS external FROM clipboardPayload WHERE entryID = ? ORDER BY id
                """, arguments: [id]).map { ClipboardEntry.Payload(type: $0["type"], byteCount: $0["byteCount"], isExternal: $0["external"]) }
            return ClipboardEntry(row: Self.decodeRow(row), text: row["text"], payloads: payloads)
        }
    }

    /// The bytes of one payload of an entry, from the database or its file; nil when it has none of that type or
    /// its file is gone.
    @concurrent
    public func payload(entryID: Int64, type: String) async throws -> Data? {
        let stored = try await database.read { db -> (data: Data?, fileName: String?)? in
            guard let row = try Row.fetchOne(db, sql: "SELECT data, fileName FROM clipboardPayload WHERE entryID = ? AND type = ?",
                                             arguments: [entryID, type]) else { return nil }
            return (row["data"], row["fileName"])
        }
        guard let stored else { return nil }
        if let data = stored.data { return data }
        guard let name = stored.fileName, let directory = database.blobDirectory else { return nil }
        return try? Data(contentsOf: directory.appendingPathComponent(name), options: [.mappedIfSafe])
    }

    /// How many entries there are.
    @concurrent
    public func count(pinnedOnly: Bool = false) async throws -> Int {
        try await database.read { db in
            try Int.fetchOne(db, sql: pinnedOnly ? "SELECT COUNT(*) FROM clipboardEntry WHERE pinned = 1"
                                                 : "SELECT COUNT(*) FROM clipboardEntry") ?? 0
        }
    }

    // MARK: Changing

    @concurrent
    public func setPinned(_ pinned: Bool, id: Int64) async throws {
        try await database.write { db in
            try db.execute(sql: "UPDATE clipboardEntry SET pinned = ? WHERE id = ?", arguments: [pinned, id])
        }
    }

    /// Moves an entry to the top, as when it is pasted from the history.
    @concurrent
    public func moveToTop(id: Int64, at date: Date? = nil) async throws {
        let date = (date ?? now()).timeIntervalSince1970
        try await database.write { db in
            try db.execute(sql: "UPDATE clipboardEntry SET copiedAt = MAX(copiedAt, ?) WHERE id = ?", arguments: [date, id])
        }
    }

    @concurrent
    public func delete(id: Int64) async throws {
        let files = try await database.write { db in try Self.delete([id], in: db) }
        removeFiles(files)
    }

    /// Deletes every entry, or every unpinned one.
    @concurrent
    public func clear(keepingPinned: Bool = true) async throws {
        let files = try await database.write { db in
            let ids = try Int64.fetchAll(db, sql: keepingPinned ? "SELECT id FROM clipboardEntry WHERE pinned = 0"
                                                                : "SELECT id FROM clipboardEntry")
            return try Self.delete(ids, in: db)
        }
        removeFiles(files)
    }

    // MARK: Watching

    /// The newest entries now and again after every change that alters them, for the UI. Values arrive off the
    /// main actor; stop by ending the iteration (the observation ends with the stream).
    public func latestUpdates(limit: Int = 100, kind: ClipboardKind? = nil, pinnedOnly: Bool = false)
        -> AsyncThrowingStream<[ClipboardRow], any Error> {
        let observation = ValueObservation
            .tracking { db in try Self.fetchLatest(db, limit: limit, kind: kind, pinnedOnly: pinnedOnly) }
            .removeDuplicates()
        let reader = database.reader
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let cancellable = observation.start(
                in: reader, scheduling: .task,
                onError: { continuation.finish(throwing: $0) },
                onChange: { continuation.yield($0) })
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }
}
