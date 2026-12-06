import Foundation
import GRDB
import Testing
@testable import FrogStorage

struct ClipboardStoreTests {
    let clock = TestClock()

    func store(retention: ClipboardRetention = ClipboardRetention(maxCount: 1_000, maxAge: nil),
               limits: ClipboardLimits = .default, database: FrogDatabase? = nil) throws -> ClipboardStore {
        let clock = self.clock
        return ClipboardStore(database: try database ?? FrogDatabase.inMemory(), retention: retention, limits: limits,
                              now: { clock.now })
    }

    /// Records `string` one second after the previous copy.
    @discardableResult
    func copy(_ string: String, into store: ClipboardStore, source: ClipboardSource? = nil) async throws -> ClipboardRecordResult {
        clock.advance(by: 1)
        return try await store.record(text(string, at: clock.now, source: source))
    }

    // MARK: Recording and listing

    @Test func latestListsNewestFirstWithoutText() async throws {
        let store = try store()
        try await copy("first", into: store)
        try await copy("second\n\n  line   two", into: store, source: ClipboardSource(bundleID: "com.apple.Notes", name: "Notes"))
        let rows = try await store.latest()
        #expect(rows.map(\.preview) == ["second line two", "first"])
        #expect(rows[0].source == ClipboardSource(bundleID: "com.apple.Notes", name: "Notes"))
        #expect(rows[1].source == nil)
        #expect(rows[0].kind == .text)
        #expect(rows[0].copyCount == 1)
        #expect(try await store.latest(limit: 1).count == 1)
    }

    @Test func previewIsOneShortLine() {
        let long = String(repeating: "word ", count: 200)
        let preview = ClipboardStore.preview(of: "\n\n" + long)
        #expect((ClipboardStore.previewLength - 1...ClipboardStore.previewLength).contains(preview.count))
        #expect(!preview.hasSuffix(" "))
        #expect(!preview.hasPrefix(" "))
        #expect(!preview.contains("\n"))
        // Leading whitespace longer than previewLength * 4 must not produce an empty preview.
        let padded = String(repeating: " ", count: ClipboardStore.previewLength * 5) + "visible text"
        #expect(ClipboardStore.preview(of: padded) == "visible text")
    }

    @Test func entryHasFullTextAndPayloadsInline() async throws {
        let store = try store()
        let html = Data("<b>bold</b>".utf8)
        let result = try await store.record(ClipboardItem(
            kind: .text, text: "bold", payloads: [ClipboardPayload(type: ClipboardPayload.html, data: html)], date: clock.now))
        let id = try #require(result.id)
        let entry = try #require(try await store.entry(id: id))
        #expect(entry.text == "bold")
        #expect(entry.row.isRichText)
        #expect(entry.payloads == [ClipboardEntry.Payload(type: ClipboardPayload.html, byteCount: html.count, isExternal: false)])
        #expect(try await store.payload(entryID: id, type: ClipboardPayload.html) == html)
        #expect(try await store.payload(entryID: id, type: ClipboardPayload.rtf) == nil)
        #expect(try await store.entry(id: 999) == nil)
    }

    @Test func filesAndImages() async throws {
        let store = try store()
        let files = try await store.record(.files([URL(fileURLWithPath: "/Users/me/Report.pdf"),
                                                   URL(fileURLWithPath: "/Users/me/Photo.jpg")], date: clock.now))
        let png = Data((0..<1_000).map { UInt8($0 % 251) })
        let image = try await store.record(ClipboardItem(kind: .image, text: "",
                                                         payloads: [ClipboardPayload(type: ClipboardPayload.png, data: png)],
                                                         date: clock.now.addingTimeInterval(1)))
        let rows = try await store.latest()
        #expect(rows.map(\.kind) == [.image, .files])
        #expect(rows[1].preview == "Report.pdf, Photo.jpg")
        #expect(rows[0].byteSize == png.count)
        #expect(try await store.latest(kind: .files).map(\.id) == [files.id!])
        #expect(try await store.search("report").map(\.id) == [files.id!])
        #expect(try await store.payload(entryID: image.id!, type: ClipboardPayload.png) == png)
    }

    // MARK: Sameness

    @Test func copyingTheSameTextAgainMovesItToTheTop() async throws {
        let store = try store()
        let first = try await copy("again", into: store, source: ClipboardSource(name: "Safari"))
        try await copy("other", into: store)
        let second = try await copy("again", into: store, source: ClipboardSource(name: "Notes"))
        #expect(first == .inserted(id: first.id!))
        #expect(second == .moved(id: first.id!))
        let rows = try await store.latest()
        #expect(rows.map(\.preview) == ["again", "other"])
        #expect(rows[0].copyCount == 2)
        #expect(rows[0].source?.name == "Notes")
        #expect(rows[0].firstCopiedAt < rows[0].copiedAt)
        #expect(try await store.count() == 2)
        // The search index follows the move: the new source is found, the old one not.
        #expect(try await store.search("notes").map(\.id) == [first.id!])
        #expect(try await store.search("safari").isEmpty)
    }

    @Test func sameTextWithOtherFormattingIsOneEntryWithTheNewestFormatting() async throws {
        let store = try store()
        let a = try await store.record(ClipboardItem(text: "Hello", payloads: [.init(type: ClipboardPayload.html, data: Data("<i>Hello</i>".utf8))], date: clock.now))
        let b = try await store.record(ClipboardItem(text: "Hello", payloads: [.init(type: ClipboardPayload.rtf, data: Data("{\\rtf1 Hello}".utf8))], date: clock.now.addingTimeInterval(1)))
        #expect(a.id == b.id)
        let entry = try #require(try await store.entry(id: a.id!))
        #expect(entry.payloads.map(\.type) == [ClipboardPayload.rtf])
        #expect(entry.row.formats == [ClipboardPayload.rtf])
    }

    @Test func sameTextAsAnotherKindIsAnotherEntry() async throws {
        let store = try store()
        _ = try await store.record(ClipboardItem(kind: .text, text: "https://example.com", date: clock.now))
        _ = try await store.record(ClipboardItem(kind: .link, text: "https://example.com", date: clock.now))
        #expect(try await store.count() == 2)
    }

    @Test func pinnedEntryStaysPinnedWhenCopiedAgain() async throws {
        let store = try store()
        let id = try await copy("pin me", into: store).id!
        try await store.setPinned(true, id: id)
        try await copy("pin me", into: store)
        #expect(try await store.latest(pinnedOnly: true).map(\.id) == [id])
    }

    @Test func moveToTop() async throws {
        let store = try store()
        let old = try await copy("old", into: store).id!
        try await copy("new", into: store)
        clock.advance(by: 1)
        try await store.moveToTop(id: old)
        #expect(try await store.latest().map(\.preview) == ["old", "new"])
    }

    // MARK: Secrets and limits

    @Test(arguments: Array(ClipboardSecrecy.markerTypes))
    func copiesMarkedSecretAreNeverStored(marker: String) async throws {
        let store = try store()
        let result = try await store.record(text("an ordinary sentence", types: ["public.utf8-plain-text", marker]))
        #expect(result == .rejected(.markedSecret))
        #expect(try await store.count() == 0)
    }

    @Test(arguments: [
        "sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789",
        "ghp_abcdefghijklmnopqrstuvwxyz0123456789AB",
        "Tr0ub4dor&3xK!",
        "OPENAI_API_KEY=sk-proj-1234567890abcdefghij",
        "postgres://admin:hunter22@db.example.com/app",
        "-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n-----END OPENSSH PRIVATE KEY-----",
    ])
    func textThatLooksSecretIsNeverStored(secret: String) async throws {
        let store = try store()
        let result = try await store.record(text(secret))
        guard case .rejected(.looksSecret) = result else {
            Issue.record("Stored a secret: \(result)")
            return
        }
        #expect(try await store.count() == 0)
        #expect(try await store.search(String(secret.prefix(6))).isEmpty)
    }

    @Test func ordinaryTextIsNotMistakenForASecret() async throws {
        let store = try store()
        for ordinary in ["Meeting at 10:30 in room 4", "https://github.com/groue/GRDB.swift", "ClipboardStoreTests",
                         "/Users/me/Documents/notes.txt", "9f86d081884c7d659a2feaa0c55ad015"] {
            #expect(try await store.record(text(ordinary)).id != nil, "\(ordinary)")
        }
    }

    @Test func emptyAndOversizedCopiesAreRejected() async throws {
        let store = try store(limits: ClipboardLimits(maxTextBytes: 100, maxPayloadBytes: 1_000))
        #expect(try await store.record(text("   \n\t ")) == .rejected(.empty))
        #expect(try await store.record(text(String(repeating: "a", count: 101))) == .rejected(.tooLarge))
        let bigImage = ClipboardPayload(type: ClipboardPayload.png, data: Data(count: 1_001))
        #expect(try await store.record(ClipboardItem(kind: .image, text: "", payloads: [bigImage])) == .rejected(.tooLarge))
        #expect(try await store.record(ClipboardItem(kind: .image, text: "")) == .rejected(.empty))
        // An oversized payload beside text is left out; the text is kept.
        let kept = try await store.record(ClipboardItem(text: "fits", payloads: [ClipboardPayload(type: ClipboardPayload.rtf, data: Data(count: 1_001))]))
        #expect(try await store.entry(id: kept.id!)?.payloads.isEmpty == true)
    }

    // MARK: Retention

    @Test func countLimitDropsTheOldestUnpinned() async throws {
        let store = try store(retention: ClipboardRetention(maxCount: 3, maxAge: nil))
        let pinned = try await copy("pinned", into: store).id!
        try await store.setPinned(true, id: pinned)
        for word in ["one", "two", "three", "four", "five"] { try await copy(word, into: store) }
        #expect(try await store.latest().map(\.preview) == ["five", "four", "three", "pinned"])
        // The dropped entries are gone from the search index too.
        #expect(try await store.search("one").isEmpty)
    }

    @Test func ageLimitDropsOldUnpinnedEntries() async throws {
        let store = try store(retention: ClipboardRetention(maxCount: 100, maxAge: 3_600))
        let pinned = try await copy("old pinned", into: store).id!
        try await store.setPinned(true, id: pinned)
        try await copy("old", into: store)
        clock.advance(by: 7_200)
        try await copy("fresh", into: store)
        #expect(try await store.latest().map(\.preview) == ["fresh", "old pinned"])

        // Recording an entry that is immediately pruned by maxAge returns .rejected(.expired).
        let expiredDate = clock.now.addingTimeInterval(-10_000)
        let result = try await store.record(text("already expired", at: expiredDate))
        #expect(result == .rejected(.expired))
        #expect(try await store.latest().map(\.preview) == ["fresh", "old pinned"])
    }

    @Test func byteLimitDropsTheOldestButNeverTheNewest() async throws {
        let store = try store(retention: ClipboardRetention(maxCount: 100, maxAge: nil, maxBytes: 25))
        try await copy(String(repeating: "a", count: 10), into: store)
        try await copy(String(repeating: "b", count: 10), into: store)
        try await copy(String(repeating: "c", count: 10), into: store)
        #expect(try await store.latest().map { $0.preview.first! } == ["c", "b"])
        try await copy(String(repeating: "d", count: 40), into: store)
        #expect(try await store.latest().map { $0.preview.first! } == ["d"])
    }

    @Test func changedRetentionAppliesWhenAsked() async throws {
        let store = try store()
        for index in 0..<10 { try await copy("item \(index)", into: store) }
        store.retention = ClipboardRetention(maxCount: 4, maxAge: nil)
        #expect(try await store.applyRetention() == 6)
        #expect(try await store.count() == 4)
    }

    @Test func deleteAndClear() async throws {
        let store = try store()
        let a = try await copy("alpha", into: store).id!
        let b = try await copy("beta", into: store).id!
        try await copy("gamma", into: store)
        try await store.setPinned(true, id: b)
        try await store.delete(id: a)
        #expect(try await store.search("alpha").isEmpty)
        try await store.clear()
        #expect(try await store.latest().map(\.id) == [b])
        try await store.clear(keepingPinned: false)
        #expect(try await store.count() == 0)
    }

    // MARK: Payload files

    @Test func largePayloadsLiveInFilesThatGoWithTheirEntry() async throws {
        let folder = try TemporaryDirectory()
        let database = try await FrogDatabase.open(directory: folder.url)
        let store = try store(retention: ClipboardRetention(maxCount: 1, maxAge: nil),
                              limits: ClipboardLimits(inlinePayloadBytes: 1_024), database: database)
        let big = Data((0..<10_000).map { UInt8($0 % 256) })
        let small = Data(repeating: 7, count: 100)
        let image = try await store.record(ClipboardItem(kind: .image, text: "",
                                                         payloads: [.init(type: ClipboardPayload.png, data: big),
                                                                    .init(type: ClipboardPayload.thumbnail, data: small)],
                                                         date: clock.now))
        let id = try #require(image.id)
        #expect(try folder.files(in: FrogDatabase.blobFolderName).count == 1)
        let entry = try #require(try await store.entry(id: id))
        #expect(entry.payloads.first { $0.type == ClipboardPayload.png }?.isExternal == true)
        #expect(entry.payloads.first { $0.type == ClipboardPayload.thumbnail }?.isExternal == false)
        #expect(entry.row.hasThumbnail)
        #expect(try await store.payload(entryID: id, type: ClipboardPayload.png) == big)
        #expect(try await store.payload(entryID: id, type: ClipboardPayload.thumbnail) == small)

        // Copied again: the payload is replaced, and the old file removed.
        clock.advance(by: 1)
        #expect(try await store.record(ClipboardItem(kind: .image, text: "", payloads: [.init(type: ClipboardPayload.png, data: big)],
                                                     date: clock.now)) == .moved(id: id))
        #expect(try folder.files(in: FrogDatabase.blobFolderName).count == 1)

        // Pushed out by retention: its file goes too.
        clock.advance(by: 1)
        _ = try await store.record(text("newer", at: clock.now))
        #expect(try await store.count() == 1)
        #expect(try folder.files(in: FrogDatabase.blobFolderName).isEmpty)
    }

    @Test func deletingRemovesThePayloadFile() async throws {
        let folder = try TemporaryDirectory()
        let store = try store(limits: ClipboardLimits(inlinePayloadBytes: 10),
                              database: try await FrogDatabase.open(directory: folder.url))
        let id = try await store.record(ClipboardItem(text: "rich", payloads: [.init(type: ClipboardPayload.rtf, data: Data(count: 100))])).id!
        #expect(try folder.files(in: FrogDatabase.blobFolderName).count == 1)
        try await store.delete(id: id)
        #expect(try folder.files(in: FrogDatabase.blobFolderName).isEmpty)
    }

    // MARK: Search

    @Test func searchMatchesWordPrefixesInAnyOrderIgnoringCase() async throws {
        let store = try store()
        let target = try await copy("The quick brown Fox jumps", into: store).id!
        try await copy("A lazy dog", into: store)
        #expect(try await store.search("qui").map(\.id) == [target])
        #expect(try await store.search("fox QUICK").map(\.id) == [target])
        #expect(try await store.search("f").map(\.id) == [target])
        #expect(try await store.search("fox dog").isEmpty)
        #expect(try await store.search("uick").isEmpty, "matches start words, not their middle")
    }

    @Test func searchIgnoresAccentsBothWays() async throws {
        let store = try store()
        let cafe = try await copy("Un café crème à Zürich", into: store).id!
        let plain = try await copy("resume of the naive approach", into: store).id!
        #expect(try await store.search("cafe creme").map(\.id) == [cafe])
        #expect(try await store.search("zuri").map(\.id) == [cafe])
        #expect(try await store.search("a").map(\.id).contains(cafe))
        #expect(try await store.search("résumé naïve").map(\.id) == [plain])
    }

    @Test func searchFindsTheSourceApp() async throws {
        let store = try store()
        let id = try await copy("something", into: store, source: ClipboardSource(bundleID: "com.tinyspeck.slackmacgap", name: "Slack")).id!
        #expect(try await store.search("sla").map(\.id) == [id])
    }

    @Test func searchTreatsQuerySyntaxAsText() async throws {
        let store = try store()
        let id = try await copy("C++ AND \"quoted\" (value) NOT-this col:umn", into: store).id!
        for query in ["\"quoted", "AND", "NOT", "c++", "col:umn", "(val", "* ^ -", "\"\"\"", "NEAR(a b)"] {
            _ = try await store.search(query) // never a syntax error
        }
        #expect(try await store.search("\"quoted").map(\.id) == [id])
        #expect(try await store.search("col:umn").map(\.id) == [id])
        #expect(try await store.search("NOT-this").map(\.id) == [id])
    }

    @Test func emptyQueryListsTheLatestAndPunctuationOnlyReturnsEmpty() async throws {
        let store = try store()
        try await copy("one", into: store)
        try await copy("two", into: store)
        #expect(try await store.search("  ").map(\.preview) == ["two", "one"])
        #expect(try await store.search("!?").isEmpty)
    }

    @Test func searchPatternQuotesEveryWord() {
        #expect(ClipboardStore.searchPattern("foo ba\"r") == "\"foo\"* \"ba\"* \"r\"*")
        #expect(ClipboardStore.searchPattern("Zürich") == "\"Zürich\"*")
        #expect(ClipboardStore.searchPattern(" - ") == nil)
    }

    @Test func searchCanBeNarrowedToAKind() async throws {
        let store = try store()
        _ = try await store.record(ClipboardItem(kind: .text, text: "example site", date: clock.now))
        let link = try await store.record(ClipboardItem(kind: .link, text: "https://example.com", date: clock.now)).id!
        #expect(try await store.search("example", kind: .link).map(\.id) == [link])
        #expect(try await store.search("example").count == 2)
    }

    // MARK: Observation

    @Test func latestUpdatesEmitsOnChanges() async throws {
        let store = try store()
        try await copy("before", into: store)
        let clock = self.clock
        let values = try await withTimeout {
            var seen: [[String]] = []
            for try await rows in store.latestUpdates(limit: 10) {
                seen.append(rows.map(\.preview))
                switch seen.count {
                case 1:
                    clock.advance(by: 1)
                    _ = try await store.record(text("after", at: clock.now))
                case 2:
                    try await store.delete(id: rows[0].id)
                default:
                    return seen
                }
            }
            return seen
        }
        #expect(values == [["before"], ["after", "before"], ["before"]])
    }

    @Test func latestUpdatesIgnoresChangesOutsideTheList() async throws {
        let store = try store()
        try await copy("watched", into: store)
        let values = try await withTimeout {
            var seen: [[String]] = []
            for try await rows in store.latestUpdates(limit: 10) {
                seen.append(rows.map(\.preview))
                if seen.count == 1 {
                    // Not a clipboard change: no new value.
                    try await UsageLogStore(database: store.database).insert([UsageRecord(date: Date(), provider: "p", source: "s", model: "m")])
                    try await RunHistoryStore(database: store.database).save(RunRecord(action: "a", input: "", output: ""))
                    _ = try await store.record(text("then this", at: Date(timeIntervalSince1970: 1_900_000_000)))
                } else {
                    return seen
                }
            }
            return seen
        }
        #expect(values == [["watched"], ["then this", "watched"]])
    }

    @Test func endingTheIterationStopsTheObservation() async throws {
        let store = try store()
        try await withTimeout {
            for try await _ in store.latestUpdates() { break }
        }
        _ = try await copy("after the end", into: store)
    }

    // MARK: Performance

    @Test func searchingTenThousandEntriesTakesUnderTenMilliseconds() async throws {
        let folder = try TemporaryDirectory()
        let database = try await FrogDatabase.open(directory: folder.url)
        let store = try store(retention: ClipboardRetention(maxCount: 20_000, maxAge: nil), database: database)

        let words = ["meeting", "invoice", "project", "frog", "deploy", "release", "notes", "design", "budget",
                     "kitchen", "garden", "Zürich", "café", "résumé", "server", "window", "clipboard", "search",
                     "database", "swift", "keyboard", "shortcut", "monitor", "battery", "language", "model"]
        var generator = SystemRandomNumberGenerator()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let items = (0..<10_000).map { index -> ClipboardItem in
            let count = Int.random(in: 5...40, using: &generator)
            let body = (0..<count).map { _ in words.randomElement(using: &generator)! }.joined(separator: " ")
            return ClipboardItem(text: "\(body) number\(index)", source: ClipboardSource(name: index % 3 == 0 ? "Safari" : "Notes"),
                                 date: start.addingTimeInterval(Double(index)))
        }
        let inserting = ContinuousClock.now
        try await withThrowingTaskGroup(of: Void.self) { group in
            // Recording is serialized by the database; a few at once is what bursts of copies look like.
            for chunk in stride(from: 0, to: items.count, by: 2_500) {
                let slice = items[chunk..<chunk + 2_500]
                group.addTask { for item in slice { _ = try await store.record(item) } }
            }
            try await group.waitForAll()
        }
        let insertDuration = ContinuousClock.now - inserting
        #expect(try await store.count() == 10_000)

        var worst = Duration.zero
        for query in ["frog", "z", "caf", "meeting invoice", "number9999", "resume deploy", "safari kit", "swift mod"] {
            var best = Duration.seconds(1)
            for _ in 0..<5 {
                let began = ContinuousClock.now
                let rows = try await store.search(query, limit: 100)
                best = min(best, ContinuousClock.now - began)
                #expect(!rows.isEmpty, "\(query)")
            }
            worst = max(worst, best)
        }
        let listing = ContinuousClock.now
        _ = try await store.latest(limit: 200)
        let listDuration = ContinuousClock.now - listing
        print("10k inserts: \(insertDuration); slowest search: \(worst); latest 200: \(listDuration)")
        #expect(worst < .milliseconds(10))
        #expect(listDuration < .milliseconds(10))
    }
}
