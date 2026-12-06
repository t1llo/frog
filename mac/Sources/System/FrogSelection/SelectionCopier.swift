import Foundation
import FrogCore
public import FrogPasteboard

/// Reads the selection by sending Copy, and gives the person their clipboard back right after.
///
/// What the old app learned:
/// - Only a fresh change made after this Copy counts. Some apps clear the clipboard and supply the text a moment
///   later, so a changed count without text yet means "keep looking", up to `attempts` × `poll` (1.2 s).
/// - The original is put back only if the clipboard still shows the copy: anything copied meanwhile wins.
/// - A busy app can answer Copy seconds after Frog gave up. Its text would then silently replace the clipboard, so a
///   late answer is undone too, for `lateWatch` (5 s), but only while the person has not typed, clicked or switched
///   apps since (then the change may be theirs).
/// - Copied text marked secret (a password field in a web page) or matching secret patterns is never returned.
/// - VS Code and the editors built on it copy the whole line when nothing is selected; that is no selection.
public actor SelectionCopier {
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    public struct Timing: Sendable, Equatable {
        public var poll: Duration
        public var attempts: Int
        public var lateWatch: Duration
        public init(poll: Duration = .milliseconds(20), attempts: Int = 60, lateWatch: Duration = .seconds(5)) {
            self.poll = poll; self.attempts = attempts; self.lateWatch = lateWatch
        }
    }

    private let clipboard: any SelectionClipboard
    private let system: any SelectionSystem
    private let timing: Timing
    private let sleep: Sleep
    private var lateCopyWatch: Task<Bool, Never>?
    private var lateWatchPausedHistory = false
    private var lateWatchToken = 0
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(clipboard: any SelectionClipboard, system: any SelectionSystem, timing: Timing = Timing(),
                sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.clipboard = clipboard
        self.system = system
        self.timing = timing
        self.sleep = sleep
    }

    isolated deinit {
        lateWatchToken += 1
        lateCopyWatch?.cancel()
        lateCopyWatch = nil
        if lateWatchPausedHistory {
            lateWatchPausedHistory = false
            let clipboard = clipboard
            Task { await clipboard.resumeHistory() }
        }
    }

    /// Cancels any pending late-copy watch (for example before Frog leaves a replacement on the clipboard).
    public func cancelLateCopyWatch() async {
        lateWatchToken += 1
        lateCopyWatch?.cancel()
        lateCopyWatch = nil
        if lateWatchPausedHistory {
            lateWatchPausedHistory = false
            await clipboard.resumeHistory()
        }
    }

    /// Copies the selection of `target` and returns its text; the clipboard is as it was when this returns.
    public func copy(from target: PasteTarget) async throws(SelectionError) -> String {
        await beginExclusive()
        defer { endExclusive() }
        // An answer that arrives from now on belongs to this request.
        await cancelLateCopyWatch()
        await clipboard.pauseHistory()
        let original = await clipboard.takeOriginalSnapshot()
        let before = clipboard.changeCount
        let outcome = await run(target: target, original: original, before: before)
        await clipboard.resumeHistory()
        return try outcome.get()
    }

    /// The late-answer watch of the last copy that gave up, if one runs. Finishes true when it put the clipboard back.
    public var pendingLateCopyWatch: Task<Bool, Never>? { lateCopyWatch }

    private func beginExclusive() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func endExclusive() {
        if !waiters.isEmpty {
            waiters.removeFirst().resume()
        } else {
            busy = false
        }
    }

    private func run(target: PasteTarget, original: SavedClipboard?, before: Int) async -> Result<String, SelectionError> {
        do {
            try await clipboard.sendCopy(to: target)
        } catch {
            // Nothing was copied: only restore when this copy cancelled and took over a pending paste restore.
            if let original, original.fromPendingRestore {
                await clipboard.restore(original.contents, ifChangeCount: before)
            }
            return .failure(error == .passwordField ? .secureField : .copyFailed(error))
        }
        let sent = system.inputCounters()
        // Run the bounded post-Copy wait in an uncancelled task so caller cancellation never turns the wait into a
        // 0 ms busy-spin, while still restoring any write the target app makes.
        return await Task {
            await self.waitForCopy(target: target, original: original?.contents, before: before, sent: sent)
        }.value
    }

    private func waitForCopy(target: PasteTarget, original: PasteboardContents?, before: Int,
                             sent: [UInt32]) async -> Result<String, SelectionError> {
        var copied: Int?
        for _ in 0..<timing.attempts {
            let count = clipboard.changeCount
            if count != before {
                copied = count
                if let decided = inspect() {
                    if let original { await clipboard.restore(original, ifChangeCount: count) }
                    return decided
                }
            }
            try? await sleep(timing.poll)
        }
        if let copied {
            if let original { await clipboard.restore(original, ifChangeCount: copied) }
            return .failure(.copiedNoText)
        }
        if let original { await watchForLateCopy(before: before, original: original, pid: target.pid, sent: sent) }
        return .failure(.nothingCopied)
    }

    /// What the copy holds: nil while there is no text yet.
    private func inspect() -> Result<String, SelectionError>? {
        let types = clipboard.types()
        if !types.isDisjoint(with: PasteboardType.secretMarkers) { return .failure(.secureField) }
        guard let text = clipboard.text(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if SecretText.detect(text) != nil { return .failure(.secureField) }
        if CopyMarkers.isWholeLineCopy(types: types, data: clipboard.data) { return .failure(.noSelection) }
        return .success(text)
    }

    private func watchForLateCopy(before: Int, original: PasteboardContents, pid: pid_t, sent: [UInt32]) async {
        await clipboard.pauseHistory()
        lateWatchPausedHistory = true
        lateWatchToken += 1
        let token = lateWatchToken
        let clipboard = clipboard, system = system, sleep = sleep, poll = timing.poll
        let rounds = max(1, Int(timing.lateWatch / poll))
        lateCopyWatch = Task { [weak self] in
            var restored = false
            var sawUserChange = false
            for _ in 0..<rounds {
                do { try await sleep(poll) } catch { break }
                if Task.isCancelled { break }
                let count = clipboard.changeCount
                if count != before {
                    // Never overwrite Frog's own writes (for example a replacement left on the clipboard).
                    if clipboard.types().contains(PasteboardType.frogWrite) {
                        sawUserChange = true
                        break
                    }
                    // The answer to this Copy only while nothing was typed or clicked since and the app is still in front.
                    guard system.inputCounters() == sent, await system.frontmostApp()?.pid == pid else {
                        sawUserChange = true
                        break
                    }
                    // Restore even for non-text late copies so the person's clipboard is not clobbered.
                    restored = await clipboard.restore(original, ifChangeCount: count)
                    break
                }
                if system.inputCounters() != sent { break }
                if await system.frontmostApp()?.pid != pid { break }
            }
            await self?.finishLateCopyWatch(token: token, settleCurrent: !sawUserChange)
            return restored
        }
    }

    private func finishLateCopyWatch(token: Int, settleCurrent: Bool) async {
        guard lateWatchToken == token else { return }
        if lateWatchPausedHistory {
            lateWatchPausedHistory = false
            await clipboard.resumeHistory(settleCurrent: settleCurrent)
        }
    }
}

/// Marks apps leave on a copy.
enum CopyMarkers {
    /// Chromium packs web custom types (VS Code's `vscode-editor-data`) into this one.
    static let chromiumCustomData = "org.chromium.web-custom-data"
    static let vsCodeEditorData = "vscode-editor-data"
    private static let needle = "\"isFromEmptySelection\":true"

    /// VS Code (and Cursor, Windsurf…) copy the current line when nothing is selected and say so in their editor data.
    static func isWholeLineCopy(types: Set<String>, data: (String) -> Data?) -> Bool {
        for type in [vsCodeEditorData, chromiumCustomData] where types.contains(type) {
            guard let raw = data(type) else { continue }
            if raw.range(of: Data(needle.utf8)) != nil { return true }
            if let utf16 = needle.data(using: .utf16LittleEndian), raw.range(of: utf16) != nil { return true }
        }
        return false
    }
}
