public import AppKit
public import FrogAccessibility
import FrogCore
import Synchronization

/// The live window source: windows through `AccessibilityService` (on its own thread, with timeouts and the
/// per-app circuit breaker), app changes from NSWorkspace, stacking and parked windows from WindowServer.
public actor AXWindowSource: WindowSource {
    public typealias Handle = AXElement

    private enum ObservationEntry {
        case starting(token: UInt64)
        case active(observation: AXObservation, task: Task<Void, Never>)

        var observation: AXObservation? {
            if case .active(let observation, _) = self { return observation }
            return nil
        }
    }

    private let ax: any AccessibilityService
    private nonisolated let broadcaster = EventBroadcaster<WindowSourceEvent<AXElement>>(bufferingPolicy: .bufferingNewest(1024))
    private nonisolated let ownPID = ProcessInfo.processInfo.processIdentifier
    private nonisolated let workspaceTokens: WorkspaceTokens
    private var observations: [pid_t: ObservationEntry] = [:]
    private var nextWatchToken: UInt64 = 1

    private static let appNotifications: [AXNotification] = [
        .windowCreated, .focusedWindowChanged, .mainWindowChanged, .applicationHidden, .applicationShown,
    ]
    private static let windowNotifications: [AXNotification] = [
        .elementDestroyed, .windowMoved, .windowResized, .titleChanged, .windowMiniaturized, .windowDeminiaturized,
    ]

    public init(accessibility: any AccessibilityService) {
        ax = accessibility
        let broadcaster = broadcaster
        workspaceTokens = WorkspaceTokens(send: { broadcaster.send($0) }, ownPID: ProcessInfo.processInfo.processIdentifier)
    }

    /// A fresh event stream for each consumer; unsubscribes cleanly when the consumer stops iterating.
    public nonisolated var events: AsyncStream<WindowSourceEvent<AXElement>> { broadcaster.subscribe() }

    public nonisolated var isTrusted: Bool { ax.isTrusted }
    public nonisolated func isUnresponsive(_ pid: pid_t) -> Bool { ax.isUnresponsive(pid) }

    public func runningApps() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.compactMap { Self.app($0, own: ownPID) }
    }

    static func app(_ app: NSRunningApplication, own: pid_t) -> RunningApp? {
        guard app.processIdentifier != own,
              RunningApp.isSwitchable(regular: app.activationPolicy == .regular, terminated: app.isTerminated,
                                      bundleURL: app.bundleURL) else { return nil }
        return RunningApp(pid: app.processIdentifier, name: app.localizedName ?? "Application",
                          bundleID: app.bundleIdentifier, bundleURL: app.bundleURL, isHidden: app.isHidden)
    }

    public func frontmostPID() -> pid_t? {
        NSWorkspace.shared.frontmostApplication.map(\.processIdentifier).flatMap { $0 == ownPID ? nil : $0 }
    }

    public func windows(of pid: pid_t) async -> SourceWindowList<AXElement>? {
        do throws(AccessibilityError) {
            let list = try await ax.windows(of: pid)
            return SourceWindowList(windows: list.windows.map(Self.window), complete: list.complete)
        } catch {
            // An app without windows may answer "no value"; that is an empty list, not silence.
            if error.isAbsent { return SourceWindowList(windows: []) }
            return nil
        }
    }

    public func describe(_ handle: AXElement, pid: pid_t) async -> SourceReading<AXElement> {
        do throws(AccessibilityError) {
            return .window(Self.window(try await ax.windowInfo(of: handle)))
        } catch {
            return error == .invalidElement || error.isAbsent ? .gone : .noAnswer
        }
    }

    static func window(_ info: AXWindowInfo) -> SourceWindow<AXElement> {
        SourceWindow(handle: info.element, number: info.number, title: info.title, frame: info.frame,
                     minimized: info.minimized, fullScreen: info.fullScreen,
                     isSwitchable: info.isStandardWindow)
    }

    public func focusedWindow(of pid: pid_t) async -> AXElement? {
        try? await ax.focusedWindow(of: pid)
    }

    public func stack() -> [ServerWindow] { WindowSpaces.stack() }

    public func offSpaceWindows(owners: Set<pid_t>, known: Set<UInt32>) -> [ServerWindow] {
        WindowSpaces.offSpaceWindows(owners: owners, known: known)
    }

    public func watch(pid: pid_t) async {
        guard observations[pid] == nil else { return }
        let token = nextWatchToken
        nextWatchToken &+= 1
        observations[pid] = .starting(token: token)
        guard let observation = try? await ax.observe(pid: pid) else {
            if case .starting(let current) = observations[pid], current == token { observations[pid] = nil }
            return
        }
        guard case .starting(let current) = observations[pid], current == token else {
            await ax.cancel(observation)
            return
        }
        try? await ax.watch(ax.application(pid), for: Self.appNotifications, in: observation)
        guard case .starting(let currentAfterWatch) = observations[pid], currentAfterWatch == token else {
            await ax.cancel(observation)
            return
        }
        let broadcaster = broadcaster
        let task = Task {
            for await event in observation.events {
                switch event.notification {
                case .windowCreated: broadcaster.send(.windowCreated(pid, event.element))
                case .elementDestroyed: broadcaster.send(.windowDestroyed(pid, event.element))
                case .focusedWindowChanged, .mainWindowChanged: broadcaster.send(.focusChanged(pid))
                case .applicationHidden: broadcaster.send(.appHidden(pid))
                case .applicationShown: broadcaster.send(.appShown(pid))
                default: broadcaster.send(.windowChanged(pid, event.element))
                }
            }
        }
        observations[pid] = .active(observation: observation, task: task)
    }

    public func unwatch(pid: pid_t) async {
        guard let entry = observations.removeValue(forKey: pid) else { return }
        if case .active(let observation, let task) = entry {
            task.cancel()
            await ax.cancel(observation)
        }
    }

    public func watch(window: AXElement, pid: pid_t) async {
        guard let observation = observations[pid]?.observation else { return }
        try? await ax.watch(window, for: Self.windowNotifications, in: observation)
    }

    public func unwatch(window: AXElement, pid: pid_t) async {
        guard let observation = observations[pid]?.observation else { return }
        await ax.unwatch(window, in: observation)
    }
}

/// Thread-safe multi-consumer `AsyncStream` broadcaster. Each call to `subscribe()` returns a fresh stream whose
/// termination cleans up its subscriber slot without affecting other or future consumers.
final class EventBroadcaster<Value: Sendable>: Sendable {
    private let continuations = Mutex<[UInt64: AsyncStream<Value>.Continuation]>([:])
    private let next = Atomic<UInt64>(0)
    private let bufferingPolicy: AsyncStream<Value>.Continuation.BufferingPolicy

    init(bufferingPolicy: AsyncStream<Value>.Continuation.BufferingPolicy = .unbounded) {
        self.bufferingPolicy = bufferingPolicy
    }

    func subscribe() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: bufferingPolicy)
        let id = next.wrappingAdd(1, ordering: .relaxed).newValue
        continuations.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.continuations.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }

    func send(_ value: Value) {
        for continuation in continuations.withLock({ Array($0.values) }) {
            continuation.yield(value)
        }
    }
}

/// The NSWorkspace observers, turned into source events. Removed when the source goes away.
final class WorkspaceTokens: @unchecked Sendable {
    private var tokens: [any NSObjectProtocol] = []

    init(send: @escaping @Sendable (WindowSourceEvent<AXElement>) -> Void, ownPID: pid_t) {
        let center = NSWorkspace.shared.notificationCenter
        @Sendable func app(_ note: Notification) -> NSRunningApplication? {
            note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        }
        func observe(_ name: Notification.Name, _ body: @escaping @Sendable (Notification) -> Void) {
            tokens.append(center.addObserver(forName: name, object: nil, queue: nil, using: body))
        }
        observe(NSWorkspace.didLaunchApplicationNotification) { note in
            guard let running = app(note), let launched = AXWindowSource.app(running, own: ownPID) else { return }
            send(.appLaunched(launched))
        }
        observe(NSWorkspace.didTerminateApplicationNotification) { note in
            guard let pid = app(note)?.processIdentifier else { return }
            send(.appTerminated(pid))
        }
        observe(NSWorkspace.didActivateApplicationNotification) { note in
            guard let pid = app(note)?.processIdentifier, pid != ownPID else { return }
            send(.appActivated(pid))
        }
        observe(NSWorkspace.didHideApplicationNotification) { note in
            guard let pid = app(note)?.processIdentifier else { return }
            send(.appHidden(pid))
        }
        observe(NSWorkspace.didUnhideApplicationNotification) { note in
            guard let pid = app(note)?.processIdentifier else { return }
            send(.appShown(pid))
        }
        observe(NSWorkspace.activeSpaceDidChangeNotification) { _ in send(.spaceChanged) }
        observe(NSWorkspace.didWakeNotification) { _ in send(.spaceChanged) }
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens { center.removeObserver(token) }
    }
}
