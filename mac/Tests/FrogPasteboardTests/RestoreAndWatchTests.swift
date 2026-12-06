import AppKit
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
        #expect(empty.lastWriteWasLocalOnly)
    }

    @Test func aNewCopyDuringPendingRestoreIsPreservedInsteadOfClobbered() async {
        let gate = AsyncStream<Void>.makeStream()
        let slowRestorer = ClipboardRestorer(access: board, watcher: watcher, sleep: { _ in
            for await _ in gate.stream { return }
            throw CancellationError()
        })
        let first = await slowRestorer.takeOriginal()
        let firstCount = await frogWrites("first")
        let pending = await slowRestorer.schedule(first, writtenCount: firstCount, after: .milliseconds(600))

        // While the first restore is waiting, the person copies something new.
        board.copy(text: "user's brand new copy")

        let second = await slowRestorer.takeOriginal()
        #expect(second == .contents(text("user's brand new copy")))
        #expect(await pending.value == false, "The stale pending restore was cancelled")
        gate.continuation.finish()
    }

    @Test func takePendingOriginalIfUnchangedDistinguishesRefusedSecretFromChangedClipboard() async {
        let gate = AsyncStream<Void>.makeStream()
        let slowRestorer = ClipboardRestorer(access: board, watcher: watcher, sleep: { _ in
            for await _ in gate.stream { return }
            throw CancellationError()
        })
        #expect(await slowRestorer.takePendingOriginalIfUnchanged() == nil)

        // Schedule a pending restore for a refused secret (.none).
        board.copy(text: "hunter2", extra: [(PasteboardType.concealed, Data())])
        let secretOriginal = await slowRestorer.takeOriginal()
        #expect(secretOriginal == .none)
        let written = await frogWrites("dictated")
        await slowRestorer.schedule(secretOriginal, writtenCount: written, after: .milliseconds(600))
        // Unchanged clipboard: returns .some(.none) so callers do NOT fall through to readAll().
        #expect(await slowRestorer.takePendingOriginalIfUnchanged() == .some(.none))
        #expect(await slowRestorer.hasPendingRestore == false)

        // Schedule a pending restore with normal contents, then user copies something new.
        board.copy(text: "before")
        let normalOriginal = await slowRestorer.takeOriginal()
        let written2 = await frogWrites("dictated 2")
        await slowRestorer.schedule(normalOriginal, writtenCount: written2, after: .milliseconds(600))
        board.copy(text: "copied meanwhile")
        #expect(await slowRestorer.takePendingOriginalIfUnchanged() == nil)
        gate.continuation.finish()
    }

    @Test func markedSecretsAndPasswordManagersAreNeverReadEagerlyByRestorer() async {
        let reads = LockedValue<[String]>([])
        board.setOnRead { type in reads.value.append(type) }

        // 1. Marked concealed secret: plain text must not be read.
        board.copy(text: "super-secret", extra: [(PasteboardType.concealed, Data())])
        #expect(await restorer.takeOriginal() == .none)
        #expect(!reads.value.contains(PasteboardType.string))

        // 2. Unmarked copy from a password manager via org.nspasteboard.source.
        reads.value = []
        board.copy(text: "my.username", extra: [(PasteboardType.source, Data("com.bitwarden.desktop".utf8))])
        #expect(await restorer.takeOriginal() == .none)
        #expect(!reads.value.contains(PasteboardType.string))

        // 3. Unmarked copy when a password manager is frontmost.
        reads.value = []
        board.copy(text: "keepass-user")
        let pmRestorer = ClipboardRestorer(
            access: board, watcher: watcher, sleep: sleep.function,
            frontmost: { SourceApp(bundleID: "org.keepassxc.keepassxc", name: "KeePassXC") }
        )
        #expect(await pmRestorer.takeOriginal() == .none)
        #expect(!reads.value.contains(PasteboardType.string))
    }

    @Test func unmarkedSecretTextIsRefusedAndRestoresAreLocalOnly() async {
        board.copy(text: "gh" + "p_" + String(repeating: "aB3dE5", count: 7))
        #expect(await restorer.takeOriginal() == .none)

        board.copy(text: "ordinary clipboard text")
        let original = await restorer.takeOriginal()
        let count = await frogWrites("dictated")
        await restorer.schedule(original, writtenCount: count, after: .zero)
        #expect(await restorer.settle() == true)
        #expect(board.lastWriteWasLocalOnly, "Restored clipboard must stay local-only (off Universal Clipboard)")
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

    @Test func aCopyLandingBetweenCountCheckAndSnapshotReadIsNotEmittedTwice() async {
        /// Advances `changeCount` once right when SnapshotReader starts reading (after `needsRead` saw the earlier count).
        final class ShiftingPasteboard: PasteboardAccess, @unchecked Sendable {
            private let base = InMemoryPasteboard()
            private let shifted = LockedValue<Bool>(false)
            private let countReads = LockedValue<Int>(0)

            init() { base.copy(text: "initial") }

            func copyFirst() { base.copy(text: "first") }

            var changeCount: Int {
                let n = countReads.value
                countReads.value = n + 1
                // On the second changeCount check inside the first tick (inside SnapshotReader.read), land another copy.
                if n == 2, !shifted.value {
                    shifted.value = true
                    base.copy(text: "second")
                }
                return base.changeCount
            }

            func itemTypes() -> [[String]] { base.itemTypes() }
            func data(item: Int, type: String) -> Data? { base.data(item: item, type: type) }
            func string(item: Int, type: String) -> String? { base.string(item: item, type: type) }
            func write(_ contents: PasteboardContents, localOnly: Bool) -> Int? { base.write(contents, localOnly: localOnly) }
        }

        let board = ShiftingPasteboard()
        let watcher = PasteboardWatcher(access: board) // countReads == 0 -> settled = 1
        board.copyFirst() // count = 2
        // tick() reads count (n=1 -> 2), then SnapshotReader.read reads count (n=2 -> shifts to 3 and reads "second").
        let first = await watcher.tick()
        #expect(first?.text == "second")
        #expect(first?.changeCount == 3)
        // Next tick sees count == 3, which must already be settled so it is NOT emitted a second time.
        #expect(await watcher.tick() == nil)
    }

    @Test func systemActivityObserverAppliesRapidNotificationsInOrder() async throws {
        let board = InMemoryPasteboard()
        let watcher = PasteboardWatcher(access: board, interval: .milliseconds(5),
                                        sleep: { try await Task.sleep(for: $0) })
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        let observer = SystemActivityObserver(watcher: watcher, workspace: workspace, distributed: distributed)
        defer { _ = observer }

        let stream = watcher.changes()
        let reader = Task { for await _ in stream {} }
        defer { reader.cancel() }
        try await waitUntil { await watcher.isRunning }

        // Fire rapid sleep/wake and lock/unlock pairs ending awake and unlocked.
        for _ in 0..<20 {
            workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
            workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
            distributed.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
            distributed.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        }
        // End with screen locked.
        distributed.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        try await waitUntil { await watcher.isRunning == false }

        // End unlocked again.
        distributed.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        try await waitUntil { await watcher.isRunning }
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

    @Test func overlappingPastesAreSerializedInFIFOOrder() async throws {
        let firstEntered = AsyncStream<Void>.makeStream()
        let releaseFirst = AsyncStream<Void>.makeStream()
        let paste1TextSeen = LockedValue<String?>(nil)
        let order = LockedValue<[String]>([])
        let sleepCount = LockedValue<Int>(0)

        let gatedSleep: @Sendable (Duration) async throws -> Void = { [board] _ in
            let n = sleepCount.value
            sleepCount.value = n + 1
            if n == 0 {
                // First paste is in its settle sleep, with "first" on the pasteboard.
                firstEntered.continuation.yield()
                firstEntered.continuation.finish()
                for await _ in releaseFirst.stream { break }
                paste1TextSeen.value = board.string(item: 0, type: PasteboardType.string)
            }
        }
        let watcher = PasteboardWatcher(access: board)
        let restorer = ClipboardRestorer(access: board, watcher: watcher, sleep: { _ in })
        let paster = Paster(system: system, poster: poster, sleep: gatedSleep)
        let serialized = LivePasteboardService(access: board, watcher: watcher, restorer: restorer, paster: paster)

        let t1 = Task {
            let report = try await serialized.paste(.text("first"), into: .chrome, options: .transient)
            order.value.append("first")
            return report
        }
        for await _ in firstEntered.stream {}

        let t2 = Task {
            let report = try await serialized.paste(.text("second"), into: .chrome, options: .transient)
            order.value.append("second")
            return report
        }
        // Give t2 a chance to run; it must block on the serial lock without touching the pasteboard.
        try await Task.sleep(for: .milliseconds(30))
        #expect(board.string(item: 0, type: PasteboardType.string) == "first")

        releaseFirst.continuation.yield()
        releaseFirst.continuation.finish()
        _ = try await t1.value
        _ = try await t2.value

        #expect(paste1TextSeen.value == "first", "Second paste must not overwrite pasteboard during first paste")
        #expect(order.value == ["first", "second"])
        _ = await restorer.settle()
        #expect(board.contents == text("the person's clipboard"))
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

        let current = board.changeCount
        #expect(board.write(text("stale"), localOnly: true, ifChangeCount: current - 1) == nil)
        #expect(board.string(item: 0, type: PasteboardType.string) == "plain")
        let updated = try #require(board.write(text("matched"), localOnly: true, ifChangeCount: current))
        #expect(updated != current)
        #expect(board.string(item: 0, type: PasteboardType.string) == "matched")
    }
}
