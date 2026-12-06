public import Foundation
public import FrogPasteboard

/// The pasteboard as the selection service uses it: copy the selection and put the person's clipboard back, paste a
/// replacement. The live one goes through FrogPasteboard (its per-app paste strategies and its restorer); tests use
/// `FakeSelectionClipboard`.
public protocol SelectionClipboard: Sendable {
    var changeCount: Int { get }
    /// Plain text of the clipboard now.
    func text() -> String?
    /// Every type on the clipboard now (no data), to recognise secrets and app markers.
    func types() -> Set<String>
    /// Raw data of one type of the first item.
    func data(_ type: String) -> Data?
    /// What to put back after a copy: the clipboard now, or, when a paste's restore is still waiting, the person's
    /// clipboard that restore would have put back (which the copy takes over). Nil: nothing to put back.
    func takeOriginal() async -> PasteboardContents?
    /// Puts `original` back if the clipboard still has `changeCount` (anything copied since wins). Clipboard history
    /// does not take it for a copy. True when written.
    @discardableResult
    func restore(_ original: PasteboardContents, ifChangeCount changeCount: Int) async -> Bool
    /// Clipboard history ignores changes until `resumeHistory`: the selection Frog copies is not the person's copy.
    func pauseHistory() async
    func resumeHistory() async
    /// Sends ⌘C (or the app's Edit ▸ Copy) to `target` the way its family needs.
    func sendCopy(to target: PasteTarget) async throws(PasteError)
    /// Pastes `text` into `target` and puts the clipboard back once the app has read it. Returns the family whose
    /// strategy pasted.
    func paste(_ text: String, into target: PasteTarget) async throws(PasteError) -> AppFamily
    /// Leaves `text` on the clipboard, for a replace that could not go in.
    func leave(_ text: String) async
}

/// The live clipboard over FrogPasteboard. Reads and change counts go to the general pasteboard directly (cheap,
/// thread-safe); restores go through the pasteboard service's watcher so history never records them.
public final class LiveSelectionClipboard: SelectionClipboard {
    private let service: any PasteboardService
    private let access: any PasteboardAccess

    public init(service: any PasteboardService, access: any PasteboardAccess = SystemPasteboard.general) {
        self.service = service
        self.access = access
    }

    private var live: LivePasteboardService? { service as? LivePasteboardService }

    public var changeCount: Int { access.changeCount }

    public func text() -> String? { access.string(item: 0, type: PasteboardType.string) }

    public func types() -> Set<String> { Set(access.itemTypes().flatMap { $0 }) }

    public func data(_ type: String) -> Data? { access.data(item: 0, type: type) }

    public func takeOriginal() async -> PasteboardContents? {
        if let restorer = live?.restorer, await restorer.hasPendingRestore {
            // That restore would have left a secret original alone, so the clipboard as it is now stays.
            if case .contents(let contents) = await restorer.takeOriginal() { return contents }
        }
        // Everything, secrets too: the copy is undone within a moment, so a password manager's clearing is not undone.
        return access.readAll()
    }

    @discardableResult
    public func restore(_ original: PasteboardContents, ifChangeCount changeCount: Int) async -> Bool {
        // A secret goes back kept on this Mac (off Handoff), as it was meant to be.
        let localOnly = original.isMarkedSecret
        if let watcher = live?.watcher {
            return await watcher.write(original, localOnly: localOnly, reported: false, ifChangeCount: changeCount) != nil
        }
        guard access.changeCount == changeCount else { return false }
        return access.write(original, localOnly: localOnly) != nil
    }

    /// Pauses the pasteboard watcher's reporting, so the selection Frog copies never lands in clipboard history.
    public func pauseHistory() async { await live?.watcher.beginOwnChanges() }
    public func resumeHistory() async { await live?.watcher.endOwnChanges() }

    public func sendCopy(to target: PasteTarget) async throws(PasteError) {
        do {
            try await service.sendCommand("c", to: target)
        } catch let error as PasteError {
            throw error
        } catch {
            throw .couldNotPost
        }
    }

    public func paste(_ text: String, into target: PasteTarget) async throws(PasteError) -> AppFamily {
        do {
            return try await service.paste(.text(text), into: target, options: .transient).family
        } catch let error as PasteError {
            throw error
        } catch {
            throw .couldNotPost
        }
    }

    public func leave(_ text: String) async {
        _ = try? await service.write(.text(text), options: WriteOptions(history: .record))
    }
}
