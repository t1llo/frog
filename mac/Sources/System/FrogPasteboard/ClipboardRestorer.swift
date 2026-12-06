/// Puts the person's clipboard back after Frog pasted through it (dictation, writing).
///
/// The sequence, learned the hard way in the old app:
/// 1. Before writing, keep what the clipboard holds. A secret (concealed, transient) is not kept: putting it back
///    would undo its password manager's clearing.
/// 2. If an earlier restore is still waiting, cancel it and take over *its* original. Two quick pastes in a row must
///    give back the person's clipboard, not the first paste's text.
/// 3. After the paste, wait for the target app to read the pasteboard, then put the original back, but only if the
///    pasteboard still holds Frog's write. Anything copied meanwhile wins.
/// 4. The restore is written through the watcher, so history does not take it for a new copy.
public actor ClipboardRestorer {
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    /// What a paste session keeps to put back.
    public enum Original: Sendable, Equatable {
        case contents(PasteboardContents)
        /// A secret, or a paste that asked for no restore: leave whatever ends up there.
        case none
    }

    private let access: any PasteboardAccess
    private let watcher: PasteboardWatcher
    private let sleep: Sleep
    private var pending: (token: Int, original: Original, task: Task<Bool, Never>)?
    private var nextToken = 0

    public init(access: any PasteboardAccess, watcher: PasteboardWatcher,
                sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.access = access
        self.watcher = watcher
        self.sleep = sleep
    }

    /// Step 1 and 2: the original to restore after the next write. Call it before writing.
    public func takeOriginal() -> Original {
        if let pending {
            pending.task.cancel()
            self.pending = nil
            return pending.original
        }
        let contents = access.readAll()
        return contents.isMarkedSecret ? .none : .contents(contents)
    }

    /// Step 3 and 4: after `delay`, puts `original` back if the pasteboard still shows `writtenCount`. The returned
    /// task finishes true when it restored.
    @discardableResult
    public func schedule(_ original: Original, writtenCount: Int, after delay: Duration) -> Task<Bool, Never> {
        pending?.task.cancel()
        nextToken += 1
        let token = nextToken
        let task = Task { [sleep] in
            do { try await sleep(delay) } catch { return false }
            return await self.restore(original, writtenCount: writtenCount, token: token)
        }
        pending = (token, original, task)
        return task
    }

    /// Waits for the restore in flight, if any. For tests and for callers that must not overlap one.
    @discardableResult
    public func settle() async -> Bool? {
        guard let task = pending?.task else { return nil }
        return await task.value
    }

    public var hasPendingRestore: Bool { pending != nil }

    private func restore(_ original: Original, writtenCount: Int, token: Int) async -> Bool {
        guard !Task.isCancelled, pending?.token == token else { return false }
        pending = nil
        guard case .contents(let contents) = original else { return false }
        return await watcher.write(contents, localOnly: false, reported: false, ifChangeCount: writtenCount) != nil
    }
}
