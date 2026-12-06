public import Foundation
import FrogCore
import Synchronization

/// The warm window list. Scans every app once at start, then follows changes from the source's events (Accessibility
/// observers, NSWorkspace) instead of polling, and publishes a finished `WindowListSnapshot` after each change.
/// `snapshot` reads the latest one from memory, from any thread, without waiting.
public actor WindowInventory<Source: WindowSource> {
    public typealias Handle = Source.Handle

    public struct Configuration: Sendable {
        /// Move, resize and title events for one window within this time are read once.
        public var coalescing: Duration
        /// How long the windows of an app that stopped answering are still listed as last read.
        public var staleRetention: Duration
        public init(coalescing: Duration = .milliseconds(60), staleRetention: Duration = .seconds(30)) {
            self.coalescing = coalescing
            self.staleRetention = staleRetention
        }
    }

    private let source: Source
    private let configuration: Configuration
    private let now: @Sendable () -> ContinuousClock.Instant
    private let log = Log(category: "windows")

    private var identities = WindowIdentities<Handle>()
    private var recency = WindowRecency()
    private var apps: [pid_t: RunningApp] = [:]
    private var windows: [WindowID: WindowInfo] = [:]
    private var readAt: [WindowID: ContinuousClock.Instant] = [:]
    /// Apps whose last read was cut short.
    private var incomplete: Set<pid_t> = []
    private var stack: [UInt32] = []
    private var focused: WindowID?
    private var frontPID: pid_t?
    private var generation: UInt64 = 0
    private var ready = false
    private(set) var lastFullScan: ContinuousClock.Instant?

    private var eventTask: Task<Void, Never>?
    private var pendingChanges: [Handle: pid_t] = [:]
    private var flushTask: Task<Void, Never>?

    private nonisolated let published = Mutex(WindowListSnapshot.empty)
    private nonisolated let subscribers = Subscribers<WindowListSnapshot>()

    public init(source: Source, configuration: Configuration = .init(),
                now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.source = source
        self.configuration = configuration
        self.now = now
    }

    // MARK: Reading

    /// The latest list, from memory.
    public nonisolated var snapshot: WindowListSnapshot { published.withLock { $0 } }

    /// The current list, then every new one. Only the newest is kept for a slow reader.
    public nonisolated func updates() -> AsyncStream<WindowListSnapshot> {
        subscribers.subscribe(current: snapshot)
    }

    /// The live handle of a listed window, for activation and moves.
    public func handle(of id: WindowID) -> Handle? { identities.handle(id) }

    /// The id of a window by its handle, adding it to the list when it is new and switchable (the focused window of
    /// an app whose windows were not read yet, say).
    public func id(of handle: Handle, pid: pid_t) async -> WindowID? {
        if let id = identities.match(handle: handle, pid: pid, number: nil) { return id }
        let hadApp = apps[pid] != nil
        guard case .window(let window) = await source.describe(handle, pid: pid), window.isSwitchable else { return nil }
        if hadApp, apps[pid] == nil { return nil }
        let isNew = identities.match(handle: handle, pid: pid, number: window.number) == nil
        let id = merge(window, pid: pid, onCurrentSpace: true)
        if isNew { await source.watch(window: handle, pid: pid) }
        publish()
        return id
    }

    // MARK: Running

    /// Scans every app and starts following changes. Calling it again does nothing.
    public func start() async {
        guard eventTask == nil else { return }
        let events = source.events
        eventTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                await self.handle(event)
            }
        }
        await scanAll(watch: true)
    }

    public func stop() async {
        eventTask?.cancel(); eventTask = nil
        flushTask?.cancel(); flushTask = nil
        pendingChanges = [:]
        for pid in apps.keys { await source.unwatch(pid: pid) }
    }

    /// Reads every app's windows again when the last full scan is older than `maxAge` (or there was none). The
    /// switcher calls this as it opens; with observers running it rarely finds anything new.
    public func refresh(ifOlderThan maxAge: Duration = .zero) async {
        if let lastFullScan, lastFullScan.duration(to: now()) < maxAge { return }
        await scanAll(watch: false)
    }

    /// A window was brought forward by Frog: it leads the list now, before its app's own notification arrives.
    public func noteFocused(_ id: WindowID) {
        guard let window = windows[id] else { return }
        focused = id
        frontPID = window.pid
        recency.noteFocused(id)
        publish()
    }

    // MARK: Scanning

    private func scanAll(watch: Bool) async {
        guard source.isTrusted else {
            ready = false
            publish()
            return
        }
        let running = await source.runningApps()
        let runningPIDs = Set(running.map(\.pid))
        for pid in apps.keys where !runningPIDs.contains(pid) { await removeApp(pid) }
        frontPID = await source.frontmostPID().flatMap { runningPIDs.contains($0) ? $0 : nil } ?? frontPID
        // The front app first; apps that did not answer lately last, so they hold up nobody.
        let ordered = running.sorted { rank($0.pid) < rank($1.pid) }
        for app in ordered {
            guard !Task.isCancelled else { return }
            let isNew = apps[app.pid] == nil
            apps[app.pid] = app
            if watch || isNew { await source.watch(pid: app.pid) }
            await scan(app.pid)
        }
        await readStackAndOffSpace()
        if let frontPID { await readFocus(of: frontPID) }
        identities.pruneRetired(at: now())
        lastFullScan = now()
        ready = true
        publish()
    }

    private func rank(_ pid: pid_t) -> Int {
        if pid == frontPID { return 0 }
        return source.isUnresponsive(pid) ? 2 : 1
    }

    /// Reads one app's windows and merges them into the list.
    private func scan(_ pid: pid_t) async {
        guard apps[pid] != nil else { return }
        guard let list = await source.windows(of: pid) else {
            guard apps[pid] != nil else { return }
            incomplete.insert(pid)
            dropStale(of: pid)
            return
        }
        guard apps[pid] != nil else { return }
        var seen = Set<WindowID>()
        for window in list.windows where window.isSwitchable {
            guard let app = apps[pid] else { return }
            let isNew = identities.match(handle: window.handle, pid: pid, number: window.number) == nil
            let id = merge(window, pid: pid, onCurrentSpace: true, app: app)
            seen.insert(id)
            if isNew {
                await source.watch(window: window.handle, pid: pid)
                guard apps[pid] != nil else { return }
            }
        }
        guard apps[pid] != nil else { return }
        if list.complete {
            incomplete.remove(pid)
            // Not listed while the app runs: retired by number, so it keeps its id if a scan missed it.
            for id in identities.ids(of: pid) where !seen.contains(id) {
                if windows[id]?.isOnCurrentSpace == false { continue }
                retire(id)
            }
        } else {
            incomplete.insert(pid)
            dropStale(of: pid)
        }
    }

    @discardableResult
    private func merge(_ window: SourceWindow<Handle>, pid: pid_t, onCurrentSpace: Bool, app: RunningApp? = nil) -> WindowID {
        let id = identities.resolve(handle: window.handle, pid: pid, number: window.number)
        let app = app ?? apps[pid]
        let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        windows[id] = WindowInfo(id: id, pid: pid, number: window.number ?? identities.entry(id)?.number,
                                 appName: app?.name ?? "Application", bundleID: app?.bundleID, title: title,
                                 frame: window.frame, isMinimized: window.minimized, isFullScreen: window.fullScreen,
                                 isAppHidden: app?.isHidden ?? false, isOnCurrentSpace: onCurrentSpace)
        readAt[id] = now()
        return id
    }

    private func retire(_ id: WindowID) {
        identities.retire(id, at: now())
        windows[id] = nil
        readAt[id] = nil
        if focused == id { focused = nil }
        // Its turn stays in `recency` while it is retired, so a window that comes back keeps its place.
    }

    private func forget(_ id: WindowID) {
        identities.remove(id)
        windows[id] = nil
        readAt[id] = nil
        recency.remove(id)
        if focused == id { focused = nil }
    }

    /// An app that did not answer keeps the windows last read, but not for longer than `staleRetention`.
    private func dropStale(of pid: pid_t) {
        let limit = now()
        for id in identities.ids(of: pid) {
            guard let read = readAt[id], read.duration(to: limit) >= configuration.staleRetention else { continue }
            retire(id)
        }
    }

    private func removeApp(_ pid: pid_t) async {
        for id in identities.ids(of: pid) { forget(id) }
        identities.removeApp(pid)
        apps[pid] = nil
        incomplete.remove(pid)
        if frontPID == pid { frontPID = nil }
        await source.unwatch(pid: pid)
    }

    /// WindowServer's stacking order, and windows parked on other Desktops, which Accessibility may not list.
    private func readStackAndOffSpace() async {
        stack = await source.stack().map(\.number)
        let known = Set(windows.values.compactMap(\.number))
        let parked = await source.offSpaceWindows(owners: Set(apps.keys), known: known)
        var parkedIDs = Set<WindowID>()
        for server in parked {
            guard let app = apps[server.pid] else { continue }
            let id = identities.resolve(handle: nil, pid: server.pid, number: server.number)
            parkedIDs.insert(id)
            let previous = windows[id]
            let title = server.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            windows[id] = WindowInfo(id: id, pid: server.pid, number: server.number, appName: app.name,
                                     bundleID: app.bundleID, title: (title?.isEmpty == false ? title : nil) ?? previous?.title ?? "",
                                     frame: previous?.frame, isMinimized: previous?.isMinimized ?? false,
                                     isFullScreen: previous?.isFullScreen ?? false, isAppHidden: app.isHidden,
                                     isOnCurrentSpace: false)
            readAt[id] = now()
        }
        // A window parked earlier and not parked now, nor listed by Accessibility, has closed or moved into sight
        // (where the next scan of its app finds it).
        for (id, window) in windows where !window.isOnCurrentSpace && !parkedIDs.contains(id) { retire(id) }
    }

    private func readFocus(of pid: pid_t) async {
        guard apps[pid] != nil else { return }
        guard let handle = await source.focusedWindow(of: pid) else { return }
        guard apps[pid] != nil else { return }
        guard let id = await id(of: handle, pid: pid) else { return }
        guard apps[pid] != nil else { return }
        focused = id
        recency.noteFocused(id)
    }

    // MARK: Events

    func handle(_ event: WindowSourceEvent<Handle>) async {
        switch event {
        case .appLaunched(let app):
            guard apps[app.pid] == nil else { return }
            apps[app.pid] = app
            await source.watch(pid: app.pid)
            await scan(app.pid)
        case .appTerminated(let pid):
            guard apps[pid] != nil else { return }
            await removeApp(pid)
        case .appActivated(let pid):
            guard apps[pid] != nil else { return }
            frontPID = pid
            publish()
            await readFocus(of: pid)
        case .appHidden(let pid), .appShown(let pid):
            guard var app = apps[pid] else { return }
            app.isHidden = { if case .appHidden = event { true } else { false } }()
            apps[pid] = app
            for id in identities.ids(of: pid) { windows[id]?.isAppHidden = app.isHidden }
        case .spaceChanged:
            stack = await source.stack().map(\.number)
            await scanAll(watch: false)
            return
        case .windowCreated(let pid, let handle):
            guard apps[pid] != nil else { return }
            guard case .window(let window) = await source.describe(handle, pid: pid), window.isSwitchable else { return }
            guard apps[pid] != nil else { return }
            let isNew = identities.match(handle: handle, pid: pid, number: window.number) == nil
            merge(window, pid: pid, onCurrentSpace: true)
            if isNew { await source.watch(window: handle, pid: pid) }
            stack = await source.stack().map(\.number)
        case .windowDestroyed(let pid, let handle):
            if let id = identities.match(handle: handle, pid: pid, number: nil) { forget(id) }
            await source.unwatch(window: handle, pid: pid)
        case .windowChanged(let pid, let handle):
            pendingChanges[handle] = pid
            scheduleFlush()
            return
        case .focusChanged(let pid):
            // Only the front app's focus is a use of a window; a background app changing its key window is not.
            guard pid == frontPID else { return }
            await readFocus(of: pid)
            stack = await source.stack().map(\.number)
        }
        publish()
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        let delay = configuration.coalescing
        flushTask = Task { [weak self] in
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await self?.flushChanges()
        }
    }

    /// Reads each window that changed since the last flush once.
    func flushChanges() async {
        flushTask = nil
        let changes = pendingChanges
        pendingChanges = [:]
        for (handle, pid) in changes {
            guard apps[pid] != nil else { continue }
            switch await source.describe(handle, pid: pid) {
            case .window(let window):
                guard apps[pid] != nil, window.isSwitchable else { continue }
                merge(window, pid: pid, onCurrentSpace: true)
            case .gone:
                guard apps[pid] != nil else { continue }
                if let id = identities.match(handle: handle, pid: pid, number: nil) { forget(id) }
            case .noAnswer:
                continue
            }
        }
        if !changes.isEmpty { publish() }
    }

    // MARK: Publishing

    private func publish() {
        generation &+= 1
        let live = Set(windows.keys)
        recency.keep(only: live.union(identities.entries.keys).union(recency.order.filter { identities.isRetired($0) }))
        let ordered = recency.sorted(windows.values.sorted { $0.id < $1.id }, stack: stack)
        let snapshot = WindowListSnapshot(windows: ordered, focused: focused.flatMap { live.contains($0) ? $0 : nil },
                                          frontPID: frontPID, generation: generation,
                                          isComplete: incomplete.isEmpty, isReady: ready)
        published.withLock { $0 = snapshot }
        subscribers.send(snapshot)
    }
}

/// Streams of the latest value, one per reader. Only the newest value is kept for a slow reader.
final class Subscribers<Value: Sendable>: Sendable {
    private let continuations = Mutex<[UInt64: AsyncStream<Value>.Continuation]>([:])
    private let next = Atomic<UInt64>(0)

    func subscribe(current: Value) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = next.wrappingAdd(1, ordering: .relaxed).newValue
        continuations.withLock { $0[id] = continuation }
        continuation.yield(current)
        continuation.onTermination = { [weak self] _ in _ = self?.continuations.withLock { $0.removeValue(forKey: id) } }
        return stream
    }

    func send(_ value: Value) {
        for continuation in continuations.withLock({ Array($0.values) }) { continuation.yield(value) }
    }
}
