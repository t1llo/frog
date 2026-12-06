public import Foundation
import AppKit
import Synchronization

/// How a paste treats the person's clipboard.
public struct PasteOptions: Sendable, Equatable {
    /// Put back what the clipboard held before, once the target has read it (dictation, writing). Without it the
    /// pasted content stays on the clipboard (clipboard history, screenshots).
    public var restore: Bool
    /// Whether clipboard history reports the pasted content as a new copy.
    public var history: WriteOptions.History
    /// Mark the pasted content concealed and keep it on this Mac.
    public var concealed: Bool
    /// Overrides the family's restore delay.
    public var restoreDelay: Duration?

    public init(restore: Bool = false, history: WriteOptions.History = .skip, concealed: Bool = false,
                restoreDelay: Duration? = nil) {
        self.restore = restore; self.history = history; self.concealed = concealed; self.restoreDelay = restoreDelay
    }

    /// Dictation and writing: paste, then give the person their clipboard back.
    public static let transient = PasteOptions(restore: true)
    /// Clipboard history: paste the chosen item and leave it on the clipboard, without recording it again.
    public static let keep = PasteOptions(restore: false)
}

/// The pasteboard: new copies as they happen, typed reads, Frog's writes, and pasting into other apps.
public protocol PasteboardService: AnyObject, Sendable {
    /// New copies, one stream per subscriber. Watching runs only while a stream is open. Secrets arrive redacted
    /// (`kind == .redacted`), Frog's own writes not at all unless written with `history: .record`.
    func changes() -> AsyncStream<PasteboardSnapshot>
    /// What the pasteboard holds now. Reads off the main actor.
    func read() async -> PasteboardSnapshot?
    /// Everything on it now, raw.
    func readContents() async -> PasteboardContents
    /// Puts `content` on the pasteboard, marked as Frog's. Returns the new change count.
    @discardableResult
    func write(_ content: PasteboardContent, options: WriteOptions) async throws -> Int
    /// The app in front now, to paste into later. Capture it before a Frog panel opens.
    func captureTarget() async -> PasteTarget?
    /// Writes `content`, pastes it into `target` (or the app in front) with the app's strategy, and restores the
    /// previous clipboard afterwards if asked. On failure the content stays on the clipboard and the error says so.
    @discardableResult
    func paste(_ content: PasteboardContent, into target: PasteTarget?, options: PasteOptions) async throws -> PasteReport
    /// Sends ⌘ plus `letter` to `target` the way its family needs ("c" for the selection service's Copy fallback).
    @discardableResult
    func sendCommand(_ letter: Character, to target: PasteTarget?) async throws -> PasteReport
}

/// The live service. Build it once in the composition root and register it under `PasteboardService`.
public final class LivePasteboardService: PasteboardService {
    public let watcher: PasteboardWatcher
    public let restorer: ClipboardRestorer
    public let paster: Paster
    private let access: any PasteboardAccess
    private let limits: ReadLimits
    private let frontmost: FrontmostTracker?
    private let activity: SystemActivityObserver?

    /// - Parameters:
    ///   - observeSystem: Pause the watch on sleep, screen lock and session switch, and record the app in front as the
    ///     source of copies. Off in tests.
    public init(access: any PasteboardAccess = SystemPasteboard.general, interval: Duration = .milliseconds(500),
                limits: ReadLimits = ReadLimits(), system: any PasteSystem = LivePasteSystem(),
                poster: any KeyEventPoster = CGEventPoster(), observeSystem: Bool = true) {
        self.access = access
        self.limits = limits
        let frontmost = observeSystem ? FrontmostTracker() : nil
        self.frontmost = frontmost
        watcher = PasteboardWatcher(access: access, interval: interval, limits: limits,
                                    frontmost: { frontmost?.current })
        restorer = ClipboardRestorer(access: access, watcher: watcher)
        paster = Paster(system: system, poster: poster)
        activity = observeSystem ? SystemActivityObserver(watcher: watcher) : nil
    }

    /// For tests: every part given.
    public init(access: any PasteboardAccess, watcher: PasteboardWatcher, restorer: ClipboardRestorer, paster: Paster,
                limits: ReadLimits = ReadLimits()) {
        self.access = access; self.watcher = watcher; self.restorer = restorer; self.paster = paster; self.limits = limits
        frontmost = nil; activity = nil
    }

    public func changes() -> AsyncStream<PasteboardSnapshot> { watcher.changes() }

    @concurrent public func read() async -> PasteboardSnapshot? {
        let source = frontmost?.current
        for _ in 0..<3 {
            switch SnapshotReader.read(access, limits: limits, frontmost: source) {
            case .snapshot(let snapshot): return snapshot
            case .ownWrite: return nil
            case .incomplete, .changedDuringRead: try? await Task.sleep(for: .milliseconds(20))
            }
        }
        return nil
    }

    @concurrent public func readContents() async -> PasteboardContents { access.readAll() }

    @discardableResult
    public func write(_ content: PasteboardContent, options: WriteOptions) async throws -> Int {
        guard let count = await watcher.write(options.marked(content.contents), localOnly: options.concealed,
                                              reported: options.history == .record) else { throw PasteError.writeFailed }
        return count
    }

    public func captureTarget() async -> PasteTarget? { await paster.captureTarget() }

    @discardableResult
    public func paste(_ content: PasteboardContent, into target: PasteTarget?, options: PasteOptions) async throws -> PasteReport {
        let original = options.restore ? await restorer.takeOriginal() : nil
        let count = try await write(content, options: WriteOptions(history: options.history, concealed: options.concealed))
        let report = try await paster.send("v", to: target)
        if let original {
            await restorer.schedule(original, writtenCount: count, after: options.restoreDelay ?? report.restoreDelay)
        }
        return report
    }

    @discardableResult
    public func sendCommand(_ letter: Character, to target: PasteTarget?) async throws -> PasteReport {
        try await paster.send(letter, to: target)
    }
}

/// The app in front, kept from activation notices so a background read never asks AppKit.
final class FrontmostTracker: Sendable {
    private let app: Mutex<SourceApp?>
    private let token: Mutex<Observation?>

    private struct Observation: @unchecked Sendable { let object: any NSObjectProtocol }

    init() {
        let front = NSWorkspace.shared.frontmostApplication
        app = Mutex(front.map { SourceApp(bundleID: $0.bundleIdentifier, name: $0.localizedName) })
        token = Mutex(nil)
        let object = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil
        ) { [weak self] notification in
            let running = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let source = running.map { SourceApp(bundleID: $0.bundleIdentifier, name: $0.localizedName) }
            self?.app.withLock { $0 = source }
        }
        token.withLock { $0 = Observation(object: object) }
    }

    var current: SourceApp? { app.withLock { $0 } }

    deinit {
        if let object = token.withLock({ $0?.object }) { NSWorkspace.shared.notificationCenter.removeObserver(object) }
    }
}

/// Pauses the watch while the Mac sleeps, the screen is locked or another user's session is in front.
final class SystemActivityObserver: Sendable {
    private struct Tokens: @unchecked Sendable {
        var workspace: [any NSObjectProtocol] = []
        var distributed: [any NSObjectProtocol] = []
    }
    private let tokens = Mutex(Tokens())

    init(watcher: PasteboardWatcher) {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        func on(_ center: NotificationCenter, _ name: Notification.Name,
                _ change: @escaping @Sendable (PasteboardWatcher) async -> Void) -> any NSObjectProtocol {
            center.addObserver(forName: name, object: nil, queue: nil) { _ in Task { await change(watcher) } }
        }
        let fromWorkspace = [
            on(workspace, NSWorkspace.willSleepNotification) { await $0.setAsleep(true) },
            on(workspace, NSWorkspace.didWakeNotification) { await $0.setAsleep(false) },
            on(workspace, NSWorkspace.sessionDidResignActiveNotification) { await $0.setSessionActive(false) },
            on(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { await $0.setSessionActive(true) },
        ]
        let fromDistributed = [
            on(distributed, Notification.Name("com.apple.screenIsLocked")) { await $0.setScreenLocked(true) },
            on(distributed, Notification.Name("com.apple.screenIsUnlocked")) { await $0.setScreenLocked(false) },
        ]
        tokens.withLock { $0 = Tokens(workspace: fromWorkspace, distributed: fromDistributed) }
    }

    deinit {
        let tokens = tokens.withLock { $0 }
        tokens.workspace.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        tokens.distributed.forEach { DistributedNotificationCenter.default().removeObserver($0) }
    }
}
