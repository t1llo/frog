import Foundation
import Testing
@testable import FrogPasteboard

@Suite struct RestorerTests {
    let board = InMemoryPasteboard()
    let sleep = TestSleep()
    let watcher: PasteboardWatcher
    let restorer: ClipboardRestorer

    init() {
        board.copy(text: "the person's clipboard")
        watcher = PasteboardWatcher(access: board)
        restorer = ClipboardRestorer(access: board, watcher: watcher, sleep: sleep.function)
    }

    private func frogWrites(_ value: String) async -> Int {
        await watcher.write(WriteOptions().marked(text(value)), localOnly: false, reported: false)!
    }

    @Test func theOriginalComesBackAfterTheDelay() async {
        let original = await restorer.takeOriginal()
        let count = await frogWrites("dictated")
        await restorer.schedule(original, writtenCount: count, after: .milliseconds(600))
        #expect(await restorer.settle() == true)
        #expect(sleep.slept == [.milliseconds(600)])
        #expect(board.contents == text("the person's clipboard"))
        #expect(await watcher.tick() == nil, "The restore is not a new copy")
    }

    @Test func aCopyMadeMeanwhileWins() async {
        let original = await restorer.takeOriginal()
        let count = await frogWrites("dictated")
        sleep.onSleep { _ in board.copy(text: "copied meanwhile") }
        await restorer.schedule(original, writtenCount: count, after: .milliseconds(600))
        #expect(await restorer.settle() == false)
        #expect(board.contents == text("copied meanwhile"))
    }

    @Test func aSecretIsNeverPutBack() async {
        board.copy(text: "hunter2", extra: [(PasteboardType.concealed, Data())])
        let original = await restorer.takeOriginal()
        #expect(original == .none)
        let count = await frogWrites("dictated")
        await restorer.schedule(original, writtenCount: count, after: .milliseconds(600))
        #expect(await restorer.settle() == false)
        #expect(board.contents.items[0].data[PasteboardType.string] == Data("dictated".utf8))
    }

    @Test func twoQuickPastesGiveBackThePersonsClipboardNotTheFirstPaste() async {
        // The first restore is still waiting when the second paste begins.
        let gate = AsyncStream<Void>.makeStream()
        let slowRestorer = ClipboardRestorer(access: board, watcher: watcher, sleep: { _ in
            for await _ in gate.stream { return }
            throw CancellationError()
        })
        let first = await slowRestorer.takeOriginal()
        let firstCount = await frogWrites("first")
        let pending = await slowRestorer.schedule(first, writtenCount: firstCount, after: .milliseconds(600))

        let second = await slowRestorer.takeOriginal()
        #expect(second == .contents(text("the person's clipboard")))
        #expect(await pending.value == false, "The first restore was called off")
        #expect(await slowRestorer.hasPendingRestore == false)
        gate.continuation.finish()
    }

    @Test func restoringAnEmptyClipboardEmptiesIt() async {
        let empty = InMemoryPasteboard()
        let watcher = PasteboardWatcher(access: empty)
        let restorer = ClipboardRestorer(access: empty, watcher: watcher, sleep: sleep.function)
        let original = await restorer.takeOriginal()
        let count = await watcher.write(text("x"), localOnly: false, reported: false)!
        await restorer.schedule(original, writtenCount: count, after: .zero)
        #expect(await restorer.settle() == true)
        #expect(empty.contents.isEmpty)
    }
}

@Suite struct WatcherTests {
    @Test func ticksReportOnlyNewCopies() async {
        let board = InMemoryPasteboard()
        board.copy(text: "before")
        let watcher = PasteboardWatcher(access: board, frontmost: { SourceApp(bundleID: "com.apple.Notes", name: "Notes") })
        #expect(await watcher.tick() == nil, "What was there before is not reported")
        board.copy(text: "new")
        let snapshot = await watcher.tick()
        #expect(snapshot?.text == "new")
        #expect(snapshot?.source?.name == "Notes")
        #expect(await watcher.tick() == nil)
    }

    @Test func changesDuringFrogsOwnCopyAreNeverReported() async {
        let board = InMemoryPasteboard()
        let watcher = PasteboardWatcher(access: board)
        #expect(await watcher.tick() == nil)
        await watcher.beginOwnChanges()
        await watcher.beginOwnChanges()
        board.copy(text: "the selection Frog copied")
        #expect(await watcher.tick() == nil)
        await watcher.endOwnChanges()
        #expect(await watcher.tick() == nil, "Still paused: the calls nest")
        board.copy(text: "the person's clipboard, put back")
        await watcher.endOwnChanges()
        #expect(await watcher.tick() == nil, "What the pause left behind counts as seen")
        board.copy(text: "a real copy")
        #expect(await watcher.tick()?.text == "a real copy")
        await watcher.endOwnChanges()
        board.copy(text: "an unbalanced end changes nothing")
        #expect(await watcher.tick()?.text == "an unbalanced end changes nothing")
    }

    @Test func frogsWritesAreNotReportedUnlessRecorded() async {
        let board = InMemoryPasteboard()
        let watcher = PasteboardWatcher(access: board)
        _ = await watcher.write(text("restored, unmarked"), localOnly: false, reported: false)
        #expect(await watcher.tick() == nil)
        _ = await watcher.write(WriteOptions(history: .record).marked(text("a result")), localOnly: false, reported: true)
        #expect(await watcher.tick()?.flags.contains(.fromFrog) == true)
    }

    @Test func theTimerRunsOnlyWhileSomeoneListensAndTheMacIsAwake() async throws {
        let board = InMemoryPasteboard()
        let watcher = PasteboardWatcher(access: board, interval: .milliseconds(5),
                                        sleep: { try await Task.sleep(for: $0) })
        #expect(await watcher.isRunning == false)
        let task = Task {
            for await snapshot in watcher.changes() { return snapshot.text }
            return nil
        }
        try await waitUntil { await watcher.isRunning }
        await watcher.setScreenLocked(true)
        #expect(await watcher.isRunning == false)
        await watcher.setScreenLocked(false)
        await watcher.setAsleep(true)
        #expect(await watcher.isRunning == false)
        await watcher.setAsleep(false)
        #expect(await watcher.isRunning)

        board.copy(text: "copied")
        #expect(await task.value == "copied")
        try await waitUntil { await watcher.isRunning == false }
        #expect(await watcher.subscriberCount == 0)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Timed out")
    }
}

@Suite struct ServiceTests {
    let log = EventLog()
    let board = InMemoryPasteboard()
    let sleep: TestSleep
    let system: FakePasteSystem
    let poster: RecordingPoster
    let service: LivePasteboardService

    init() {
        sleep = TestSleep(log: log)
        system = FakePasteSystem(log: log, frontmost: .chrome)
        poster = RecordingPoster(log: log)
        board.copy(text: "the person's clipboard")
        let watcher = PasteboardWatcher(access: board)
        service = LivePasteboardService(access: board, watcher: watcher,
                                        restorer: ClipboardRestorer(access: board, watcher: watcher, sleep: sleep.function),
                                        paster: Paster(system: system, poster: poster, sleep: sleep.function))
    }

    @Test func dictationPastesAndGivesTheClipboardBack() async throws {
        let seenAtPaste = LockedValue<Data?>(nil)
        sleep.onSleep { [board] _ in
            if seenAtPaste.value == nil { seenAtPaste.value = board.contents.items.first?.data[PasteboardType.string] }
        }
        let report = try await service.paste(.text("dictated text"), into: .chrome, options: .transient)
        #expect(seenAtPaste.value == Data("dictated text".utf8), "The app reads Frog's text")
        #expect(await service.restorer.settle() == true)
        #expect(sleep.slept.last == report.restoreDelay)
        #expect(report.restoreDelay == PasteStrategy.for(.chromium).restoreAfterKey)
        #expect(board.contents == text("the person's clipboard"))
        #expect(await service.watcher.tick() == nil, "Neither the paste nor the restore is a copy")
    }

    @Test func clipboardHistoryLeavesThePastedItem() async throws {
        try await service.paste(.text("from history"), into: .chrome, options: .keep)
        #expect(await service.restorer.hasPendingRestore == false)
        #expect(board.contents.items[0].data[PasteboardType.string] == Data("from history".utf8))
    }

    @Test func aRefusedPasteLeavesTheContentCopied() async {
        system.update { $0.secureInput = true }
        await #expect(throws: PasteError.secureInput) {
            try await service.paste(.text("dictated"), into: .chrome, options: .transient)
        }
        #expect(board.contents.items[0].data[PasteboardType.string] == Data("dictated".utf8))
        #expect(poster.strokes.isEmpty)
    }

    @Test func aConcealedWriteStaysOnThisMac() async throws {
        try await service.write(.text("secret"), options: WriteOptions(concealed: true))
        #expect(board.lastWriteWasLocalOnly)
        #expect(board.contents.isMarkedSecret)
    }
}

/// A value tests mutate from `@Sendable` closures.
final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@Suite struct SystemPasteboardTests {
    /// A named private pasteboard: the general one is never touched.
    @Test func writesAndReadsAPrivatePasteboard() throws {
        let board = SystemPasteboard(name: "xyz.beffa.frog.tests.\(UUID().uuidString)")
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let contents = WriteOptions(history: .skip, sourceBundleID: "xyz.beffa.frog").marked(
            PasteboardContent.richText(plain: "Bold", rtf: Data("{\\rtf1 Bold}".utf8), html: nil).contents)
        let count = try #require(board.write(contents, localOnly: false))
        #expect(count != before)
        #expect(board.string(item: 0, type: PasteboardType.string) == "Bold")
        let all = board.readAll()
        #expect(all.allTypes.isSuperset(of: [PasteboardType.rtf, PasteboardType.string, PasteboardType.frogWrite]))
        #expect(SnapshotReader.read(board) == .ownWrite)

        _ = board.write(text("plain"), localOnly: false)
        guard case .snapshot(let snapshot) = SnapshotReader.read(board) else { Issue.record("no snapshot"); return }
        #expect(snapshot.text == "plain")
    }
}
