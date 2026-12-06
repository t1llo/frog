import GRDB

extension FrogDatabase {
    /// Every schema change, in order. A shipped migration is never edited: a change adds a new one.
    ///
    /// Dates are stored as seconds since 1970 (REAL), which sort and compare as numbers.
    static let migrator: DatabaseMigrator = {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1: clipboard, usage, run history") { db in
            // Clipboard history. One row per distinct copy, lightweight enough to list without its payloads.
            try db.execute(sql: """
                CREATE TABLE clipboardEntry (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    kind TEXT NOT NULL,
                    text TEXT NOT NULL DEFAULT '',
                    preview TEXT NOT NULL DEFAULT '',
                    formats TEXT NOT NULL DEFAULT '',
                    contentHash BLOB NOT NULL UNIQUE,
                    sourceBundleID TEXT,
                    sourceName TEXT,
                    firstCopiedAt REAL NOT NULL,
                    copiedAt REAL NOT NULL,
                    copyCount INTEGER NOT NULL DEFAULT 1,
                    pinned INTEGER NOT NULL DEFAULT 0,
                    byteSize INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX clipboardEntry_copiedAt ON clipboardEntry(copiedAt DESC, id DESC);
                CREATE INDEX clipboardEntry_pinned ON clipboardEntry(pinned, copiedAt DESC, id DESC, byteSize);

                CREATE TABLE clipboardPayload (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    entryID INTEGER NOT NULL REFERENCES clipboardEntry(id) ON DELETE CASCADE,
                    type TEXT NOT NULL,
                    byteCount INTEGER NOT NULL,
                    data BLOB,
                    fileName TEXT,
                    UNIQUE (entryID, type)
                );
                CREATE INDEX clipboardPayload_fileName ON clipboardPayload(fileName) WHERE fileName IS NOT NULL;
                """)

            // Full-text search over the text and the app it came from. External content (no second copy of the
            // text), kept in sync by triggers; unicode61 folds case and, with remove_diacritics 2, accents, so
            // "cafe" finds "Café". Prefix indexes make short prefix queries cheap.
            try db.create(virtualTable: "clipboardSearch", using: FTS5()) { t in
                t.synchronize(withTable: "clipboardEntry")
                t.tokenizer = .unicode61(diacritics: .remove)
                t.prefixes = [2, 3]
                t.column("text")
                t.column("sourceName")
            }

            // Token usage of language models, one row per model call.
            try db.execute(sql: """
                CREATE TABLE usageRecord (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    messageID TEXT UNIQUE,
                    date REAL NOT NULL,
                    provider TEXT NOT NULL,
                    source TEXT NOT NULL,
                    model TEXT NOT NULL,
                    inputTokens INTEGER NOT NULL DEFAULT 0,
                    outputTokens INTEGER NOT NULL DEFAULT 0,
                    cacheWriteTokens INTEGER NOT NULL DEFAULT 0,
                    cacheWrite1hTokens INTEGER NOT NULL DEFAULT 0,
                    cacheReadTokens INTEGER NOT NULL DEFAULT 0,
                    cost REAL
                );
                CREATE INDEX usageRecord_date ON usageRecord(date);

                CREATE TABLE runHistory (
                    id TEXT PRIMARY KEY NOT NULL,
                    date REAL NOT NULL,
                    category TEXT,
                    action TEXT NOT NULL,
                    input TEXT NOT NULL DEFAULT '',
                    output TEXT NOT NULL DEFAULT '',
                    provider TEXT NOT NULL DEFAULT '',
                    model TEXT NOT NULL DEFAULT '',
                    targetLanguage TEXT NOT NULL DEFAULT '',
                    interruption TEXT,
                    transcriptState TEXT,
                    details BLOB
                );
                CREATE INDEX runHistory_date ON runHistory(date DESC);

                CREATE TABLE importLog (
                    name TEXT PRIMARY KEY NOT NULL,
                    importedAt REAL NOT NULL,
                    itemCount INTEGER NOT NULL
                );
                """)
        }

        return migrator
    }()
}
