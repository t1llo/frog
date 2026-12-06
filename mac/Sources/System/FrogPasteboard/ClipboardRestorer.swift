import FrogCore
import Foundation

/// Puts the person's clipboard back after Frog pasted through it (dictation, writing).
///
/// The sequence, learned the hard way in the old app:
/// 1. Before writing, keep what the clipboard holds. A secret (concealed, transient, password manager, or secret text)
///    is not kept: putting it back would undo its password manager's clearing.
/// 2. If an earlier restore is still waiting and the clipboard still holds Frog's previous write, cancel it and take
///    over *its* original. Two quick pastes in a row must give back the person's clipboard, not the first paste's text;
///    if the person copied something new meanwhile, that new copy is preserved instead.
/// 3. After the paste, wait for the target app to read the pasteboard, then put the original back (kept local-only so
///    restores never sync over Universal Clipboard), but only if the pasteboard still holds Frog's write. Anything
///    copied meanwhile wins.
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
    private let frontmost: @Sendable () -> SourceApp?
    private var pending: (token: Int, writtenCount: Int, original: Original, task: Task<Bool, Never>)?
    private var nextToken = 0

    public init(access: any PasteboardAccess, watcher: PasteboardWatcher,
                sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
                frontmost: @escaping @Sendable () -> SourceApp? = { nil }) {
        self.access = access
        self.watcher = watcher
        self.sleep = sleep
        self.frontmost = frontmost
    }

    /// Atomically cancels any pending restore and returns its original iff the pasteboard still shows the write that
    /// scheduled it. Returns `nil` when no restore was pending or the pasteboard changed meanwhile; returns
    /// `.some(.none)` when the pending restore intentionally refused a secret original (so callers do not fall through
    /// to `readAll()`).
    public func takePendingOriginalIfUnchanged() -> Original? {
        guard let pending else { return nil }
        pending.task.cancel()
        self.pending = nil
        guard access.changeCount == pending.writtenCount else { return nil }
        return pending.original
    }

    /// Step 1 and 2: the original to restore after the next write. Call it before writing.
    public func takeOriginal() -> Original {
        if let original = takePendingOriginalIfUnchanged() {
            return original
        }
        return readSafeOriginal()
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
        pending = (token, writtenCount, original, task)
        return task
    }

    /// Waits for the restore in flight, if any. For tests and for callers that must not overlap one.
    @discardableResult
    public func settle() async -> Bool? {
        guard let task = pending?.task else { return nil }
        return await task.value
    }

    public var hasPendingRestore: Bool { pending != nil }

    private func readSafeOriginal() -> Original {
        // Inspect types and source metadata first so marked secrets and password-manager copies are never read eagerly.
        let itemTypes = access.itemTypes()
        let allTypes = Set(itemTypes.flatMap { $0 })
        let declaredSource = allTypes.contains(PasteboardType.source)
            ? access.string(item: 0, type: PasteboardType.source).flatMap { $0.isEmpty ? nil : $0 }
            : nil
        let sourceBundleID = declaredSource ?? frontmost()?.bundleID
        if PasteboardClassifier.markerFlags(types: allTypes, sourceBundleID: sourceBundleID).isSecret {
            return .none
        }

        let contents = access.readAll()
        if contents.isMarkedSecret { return .none }
        if let rawSource = contents.items.first?.data[PasteboardType.source],
           let bundleID = String(data: rawSource, encoding: .utf8),
           !bundleID.isEmpty, PasteboardType.passwordManagers.contains(bundleID) {
            return .none
        }
        for item in contents.items {
            if let data = item.data[PasteboardType.string],
               let text = String(data: data, encoding: .utf8),
               SecretText.detect(text) != nil {
                return .none
            }
        }
        return .contents(contents)
    }

    private func restore(_ original: Original, writtenCount: Int, token: Int) async -> Bool {
        guard !Task.isCancelled, pending?.token == token else { return false }
        pending = nil
        guard case .contents(let contents) = original else { return false }
        return await watcher.write(contents, localOnly: true, reported: false, ifChangeCount: writtenCount) != nil
    }
}
