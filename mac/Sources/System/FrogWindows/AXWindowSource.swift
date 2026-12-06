public import AppKit
public import FrogAccessibility
import FrogCore

/// The live window source: windows through `AccessibilityService` (on its own thread, with timeouts and the
/// per-app circuit breaker), app changes from NSWorkspace, stacking and parked windows from WindowServer.
public actor AXWindowSource: WindowSource {
    public typealias Handle = AXElement

    private let ax: any AccessibilityService
    public nonisolated let events: AsyncStream<WindowSourceEvent<AXElement>>
    private nonisolated let continuation: AsyncStream<WindowSourceEvent<AXElement>>.Continuation
    private nonisolated let ownPID = ProcessInfo.processInfo.processIdentifier
    private nonisolated let workspaceTokens: WorkspaceTokens
    private var observations: [pid_t: (observation: AXObservation, task: Task<Void, Never>)] = [:]

    private static let appNotifications: [AXNotification] = [
        .windowCreated, .focusedWindowChanged, .mainWindowChanged, .applicationHidden, .applicationShown,
    ]
    private static let windowNotifications: [AXNotification] = [
        .elementDestroyed, .windowMoved, .windowResized, .titleChanged, .windowMiniaturized, .windowDeminiaturized,
    ]

    public init(accessibility: any AccessibilityService) {
        ax = accessibility
        let (events, continuation) = AsyncStream<WindowSourceEvent<AXElement>>.makeStream(bufferingPolicy: .bufferingNewest(1024))
        self.events = events
        self.continuation = continuation
        workspaceTokens = WorkspaceTokens(continuation: continuation, ownPID: ProcessInfo.processInfo.processIdentifier)
    }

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
        guard let observation = try? await ax.observe(pid: pid) else { return }
        try? await ax.watch(ax.application(pid), for: Self.appNotifications, in: observation)
        let continuation = continuation
        let task = Task {
            for await event in observation.events {
                switch event.notification {
                case .windowCreated: continuation.yield(.windowCreated(pid, event.element))
                case .elementDestroyed: continuation.yield(.windowDestroyed(pid, event.element))
                case .focusedWindowChanged, .mainWindowChanged: continuation.yield(.focusChanged(pid))
                case .applicationHidden: continuation.yield(.appHidden(pid))
                case .applicationShown: continuation.yield(.appShown(pid))
                default: continuation.yield(.windowChanged(pid, event.element))
                }
            }
        }
        observations[pid] = (observation, task)
    }

    public func unwatch(pid: pid_t) async {
        guard let entry = observations.removeValue(forKey: pid) else { return }
        entry.task.cancel()
        await ax.cancel(entry.observation)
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

/// The NSWorkspace observers, turned into source events. Removed when the source goes away.
final class WorkspaceTokens: @unchecked Sendable {
    private var tokens: [any NSObjectProtocol] = []

    init(continuation: AsyncStream<WindowSourceEvent<AXElement>>.Continuation, ownPID: pid_t) {
        let center = NSWorkspace.shared.notificationCenter
        @Sendable func app(_ note: Notification) -> NSRunningApplication? {
            note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        }
        func observe(_ name: Notification.Name, _ body: @escaping @Sendable (Notification) -> Void) {
            tokens.append(center.addObserver(forName: name, object: nil, queue: nil, using: body))
        }
        observe(NSWorkspace.didLaunchApplicationNotification) { note in
            guard let running = app(note), let launched = AXWindowSource.app(running, own: ownPID) else { return }
            continuation.yield(.appLaunched(launched))
        }
        observe(NSWorkspace.didTerminateApplicationNotification) { note in
            guard let pid = app(note)?.processIdentifier else { return }
            continuation.yield(.appTerminated(pid))
        }
        observe(NSWorkspace.didActivateApplicationNotification) { note in
            guard let pid = app(note)?.processIdentifier, pid != ownPID else { return }
            continuation.yield(.appActivated(pid))
        }
        observe(NSWorkspace.didHideApplicationNotification) { note in
            guard let pid = app(note)?.processIdentifier else { return }
            continuation.yield(.appHidden(pid))
        }
        observe(NSWorkspace.didUnhideApplicationNotification) { note in
            guard let pid = app(note)?.processIdentifier else { return }
            continuation.yield(.appShown(pid))
        }
        observe(NSWorkspace.activeSpaceDidChangeNotification) { _ in continuation.yield(.spaceChanged) }
        observe(NSWorkspace.didWakeNotification) { _ in continuation.yield(.spaceChanged) }
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens { center.removeObserver(token) }
    }
}
