import AppKit
public import CoreGraphics
public import FrogAccessibility
import FrogCore
import Synchronization

/// A lease that keeps a `WindowService` running until released (or dropped). Multiple features may hold leases at
/// once; the service starts on the first lease and stops only when the last one is released.
public final class WindowLease: Sendable {
    private let releaseAction: Mutex<(@Sendable () async -> Void)?>

    public init(onRelease: @escaping @Sendable () async -> Void) {
        releaseAction = Mutex(onRelease)
    }

    /// Releases this lease. Safe to call more than once.
    public func release() async {
        let action = releaseAction.withLock { value -> (@Sendable () async -> Void)? in
            defer { value = nil }
            return value
        }
        await action?()
    }

    public var isReleased: Bool { releaseAction.withLock { $0 == nil } }

    deinit {
        let action = releaseAction.withLock { value -> (@Sendable () async -> Void)? in
            defer { value = nil }
            return value
        }
        if let action { Task { await action() } }
    }
}

/// Reference-counted lifecycle for a shared `WindowService`. Serializes start and stop transitions so stopping one
/// consumer while another still holds a lease leaves the service running, and stopping the last one tears it down
/// cleanly even if leases change while the initial scan is in flight.
public actor WindowServiceLifecycle {
    private var leases = 0
    private var running = false
    private var startTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private let onStart: @Sendable () async -> Void
    private let onStop: @Sendable () async -> Void

    public init(onStart: @escaping @Sendable () async -> Void, onStop: @escaping @Sendable () async -> Void) {
        self.onStart = onStart
        self.onStop = onStop
    }

    public var leaseCount: Int { leases }
    public var isRunning: Bool { running }

    public func acquire() async {
        leases += 1
        while leases > 0 {
            if let task = stopTask {
                await task.value
                continue
            }
            if let task = startTask {
                await task.value
                continue
            }
            if running { return }
            let task = Task {
                await self.onStart()
                self.finishStart()
            }
            startTask = task
            await task.value
        }
        await ensureStoppedIfUnused()
    }

    public func release() async {
        guard leases > 0 else { return }
        leases -= 1
        await ensureStoppedIfUnused()
    }

    private func ensureStoppedIfUnused() async {
        while leases == 0 {
            if let task = startTask {
                await task.value
                continue
            }
            if let task = stopTask {
                await task.value
                continue
            }
            if !running { return }
            let task = Task {
                await self.onStop()
                self.finishStop()
            }
            stopTask = task
            await task.value
        }
    }

    private func finishStart() {
        running = true
        startTask = nil
    }

    private func finishStop() {
        running = false
        stopTask = nil
    }
}

/// Acquires a `WindowLease` lazily on demand and releases it after `idleTimeout` of inactivity. Calling `withLease`
/// again while leased reuses the lease and resets the idle timer.
public actor IdleWindowLease {
    private let windows: any WindowService
    private let idleTimeout: Duration
    private var lease: WindowLease?
    private var acquiring: Task<WindowLease, Never>?
    private var idleTimer: Task<Void, Never>?
    private var activeCalls = 0
    private var pendingRelease = false

    public init(windows: any WindowService, idleTimeout: Duration = .seconds(300)) {
        self.windows = windows
        self.idleTimeout = idleTimeout
    }

    deinit {
        idleTimer?.cancel()
    }

    public var isLeased: Bool { lease != nil }

    public func withLease<T: Sendable>(_ operation: @Sendable () async -> T) async -> T {
        activeCalls += 1
        pendingRelease = false
        idleTimer?.cancel()
        idleTimer = nil
        _ = await ensureLease()
        let result = await operation()
        activeCalls -= 1
        if activeCalls == 0 {
            if pendingRelease {
                pendingRelease = false
                await releaseIfIdle()
            } else {
                scheduleIdleRelease()
            }
        }
        return result
    }

    /// Immediately releases any held lease, or defers release until active `withLease` calls complete.
    public func releaseNow() async {
        idleTimer?.cancel()
        idleTimer = nil
        guard activeCalls == 0 else {
            pendingRelease = true
            return
        }
        pendingRelease = false
        if let acquiring {
            let acquired = await acquiring.value
            if self.acquiring == acquiring { self.acquiring = nil }
            guard activeCalls == 0 else {
                if !acquired.isReleased { lease = acquired }
                pendingRelease = true
                return
            }
            lease = nil
            await acquired.release()
            return
        }
        if let current = lease {
            lease = nil
            await current.release()
        }
    }

    private func ensureLease() async -> WindowLease {
        while true {
            if let lease, !lease.isReleased { return lease }
            if let acquiring {
                let acquired = await acquiring.value
                if !acquired.isReleased {
                    if lease == nil { lease = acquired }
                    return acquired
                }
                continue
            }
            let windows = windows
            let task = Task { await windows.lease() }
            acquiring = task
            let acquired = await task.value
            if acquiring == task { acquiring = nil }
            if !acquired.isReleased {
                lease = acquired
                return acquired
            }
        }
    }

    private func scheduleIdleRelease() {
        idleTimer?.cancel()
        let timeout = idleTimeout
        idleTimer = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, !Task.isCancelled else { return }
            await self.releaseIfIdle()
        }
    }

    private func releaseIfIdle() async {
        guard activeCalls == 0 else { return }
        idleTimer = nil
        guard let current = lease else { return }
        lease = nil
        await current.release()
    }
}

/// Windows for the switcher, window switching and window management: one warm list shared by all of them, focus,
/// layouts and Restore. Everything it returns is a finished Sendable value.
public protocol WindowService: Sendable {
    /// The latest window list, from memory. Instant.
    var snapshot: WindowListSnapshot { get }
    /// The current list, then every new one.
    func updates() -> AsyncStream<WindowListSnapshot>
    /// Acquires a lease that keeps the service running until released (or dropped).
    func lease() async -> WindowLease
    /// Reference-counted start: scans once on the first active consumer and starts following changes.
    func start() async
    /// Reference-counted stop: stops following changes only when the last active consumer stops.
    func stop() async
    /// Reads every app again when the last full scan is older than `maxAge`.
    func refresh(ifOlderThan maxAge: Duration) async

    /// Brings a listed window forward: its Desktop, its app, unminimized and raised. Stops as soon as `isCurrent`
    /// returns false (another key pressed, another window chosen). True when it is in front.
    func focus(_ id: WindowID, isCurrent: @escaping @Sendable () -> Bool) async -> Bool
    /// The window actions apply to: the focused window of the frontmost app other than Frog, read now.
    func targetWindow() async -> WindowInfo?
    /// Applies a layout to a window (the target window when `id` is nil). Pass `displays` to restrict the layout to
    /// specific displays (e.g. the display under the pointer during a snap) and `start` for the frame Restore should
    /// return to (where a drag began).
    func perform(_ action: WindowAction, on id: WindowID?, displays: [DisplayInfo]?, options: WindowLayoutOptions,
                 from start: CGRect?) async throws(WindowError)
    /// Gives a window the frame `change` makes of its current one, with history so Restore returns it.
    func place(_ id: WindowID?, frame change: @escaping @Sendable (CGRect) -> CGRect) async throws(WindowError) -> CGRect
    /// Moves and resizes a window to `frame` without recording it in Restore history (e.g. drag-away size restore).
    func setFrame(_ frame: CGRect, on id: WindowID?) async throws(WindowError)
    /// Forgets what Restore would return the window to.
    func forget(_ id: WindowID) async
    /// Where an action would put a window, without moving it.
    func preview(_ action: WindowAction, on id: WindowID?, options: WindowLayoutOptions) async -> CGRect?
    /// What Restore would return the window to.
    func lastMove(of id: WindowID) async -> WindowFrameHistory.Entry?
    /// The connected displays, ordered.
    func displays() async -> [DisplayInfo]
}

extension WindowService {
    public func lease() async -> WindowLease {
        await start()
        return WindowLease { await self.stop() }
    }
    public func focus(_ id: WindowID) async -> Bool { await focus(id, isCurrent: { true }) }
    public func perform(_ action: WindowAction, on id: WindowID?, options: WindowLayoutOptions) async throws(WindowError) {
        try await perform(action, on: id, displays: nil, options: options, from: nil)
    }
    public func perform(_ action: WindowAction, on id: WindowID?, options: WindowLayoutOptions,
                        from start: CGRect?) async throws(WindowError) {
        try await perform(action, on: id, displays: nil, options: options, from: start)
    }
    public func perform(_ action: WindowAction, options: WindowLayoutOptions = .plain) async throws(WindowError) {
        try await perform(action, on: nil, displays: nil, options: options, from: nil)
    }
}

private final class TrustWatch: Sendable {
    private let task = Mutex<Task<Void, Never>?>(nil)

    func start(inventory: WindowInventory<AXWindowSource>) {
        let watcher = Task {
            var wasTrusted = AccessibilityPermission.isTrusted
            for await trusted in AccessibilityPermission.changes() {
                if trusted && !wasTrusted { await inventory.refresh() }
                wasTrusted = trusted
            }
        }
        task.withLock { $0?.cancel(); $0 = watcher }
    }

    func stop() {
        task.withLock { $0?.cancel(); $0 = nil }
    }
}

/// The live window service.
public final class LiveWindowService: WindowService {
    public let inventory: WindowInventory<AXWindowSource>
    private let mover: WindowMover<AXFrameAccess>
    private let ax: any AccessibilityService
    private let log = Log(category: "windows")
    private let trustWatch = TrustWatch()
    private let lifecycle: WindowServiceLifecycle

    public init(accessibility: any AccessibilityService) {
        ax = accessibility
        let inventory = WindowInventory(source: AXWindowSource(accessibility: accessibility))
        self.inventory = inventory
        mover = WindowMover(access: AXFrameAccess(ax: accessibility))
        let trustWatch = trustWatch
        lifecycle = WindowServiceLifecycle(
            onStart: {
                await inventory.start()
                // Accessibility allowed after launch: read everything then.
                trustWatch.start(inventory: inventory)
            },
            onStop: {
                trustWatch.stop()
                await inventory.stop()
            })
    }

    public var snapshot: WindowListSnapshot { inventory.snapshot }
    public func updates() -> AsyncStream<WindowListSnapshot> { inventory.updates() }
    public func start() async { await lifecycle.acquire() }
    public func stop() async { await lifecycle.release() }
    public func lease() async -> WindowLease {
        await lifecycle.acquire()
        return WindowLease { [lifecycle] in await lifecycle.release() }
    }
    public func refresh(ifOlderThan maxAge: Duration) async { await inventory.refresh(ifOlderThan: maxAge) }

    // MARK: Focus

    public func focus(_ id: WindowID, isCurrent: @escaping @Sendable () -> Bool) async -> Bool {
        guard ax.isTrusted, let window = inventory.snapshot.window(id),
              let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated else { return false }
        let pid = window.pid, number = window.number, ax = ax
        var handle = await inventory.handle(of: id)
        let raise = WindowRaise<AXElement>(
            isWindow: { element in
                do throws(AccessibilityError) {
                    guard try await ax.read(.role, of: element) == kAXWindowRole else { return false }
                    guard let number else { return true }
                    return await ax.windowNumber(of: element) == number
                } catch {
                    return error.isUnresponsive ? nil : false
                }
            },
            isMinimized: { (try? await ax.read(.minimized, of: $0)) == true },
            unminimize: { (try? await ax.write(.minimized, false, of: $0)) != nil },
            raise: { element in
                do throws(AccessibilityError) {
                    try await ax.perform(.raise, on: element)
                    return .raised
                } catch {
                    return error.isUnresponsive ? .noAnswer : .refused
                }
            },
            makeMain: { try? await ax.write(.main, true, of: $0) },
            resolve: {
                guard let number else { return nil }
                return try? await ax.window(of: pid, number: number)
            })
        let activated = await WindowActivation.perform(
            raise: {
                guard let raised = await raise.run(handle, isCurrent: isCurrent) else { return false }
                handle = raised
                return true
            },
            request: {
                guard isCurrent() else { return false }
                if app.isHidden { app.unhide() }
                return isCurrent() && app.activate()
            },
            bringForward: { (try? await ax.write(.frontmost, true, of: ax.application(pid))) != nil },
            isFrontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid },
            prepare: {
                // A window on another Desktop: select its Desktop, then find its element, which Accessibility may
                // only list once it is in sight.
                if let number, !window.isOnCurrentSpace || handle == nil {
                    guard await WindowSpaces.reveal(number, pid: pid, isCurrent: isCurrent) else { return false }
                }
                if handle == nil, let number {
                    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
                    repeat {
                        guard !Task.isCancelled, isCurrent() else { return false }
                        handle = try? await ax.window(of: pid, number: number)
                        if handle != nil { break }
                        do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
                    } while ContinuousClock.now < deadline
                }
                return handle != nil
            },
            isCurrent: isCurrent,
            raiseAfterRequest: {
                guard let raised = await raise.run(handle, committed: true, isCurrent: isCurrent) else { return false }
                handle = raised
                return true
            })
        if activated {
            await inventory.noteFocused(id)
        } else {
            log.info("Could not bring window \(id) of app \(pid) forward.")
        }
        return activated
    }

    // MARK: Moving

    public func targetWindow() async -> WindowInfo? {
        guard let target = await target(nil) else { return nil }
        return inventory.snapshot.window(target.id)
    }

    /// The window and its handle: `id`, or the front app's focused window.
    private func target(_ id: WindowID?) async -> (id: WindowID, handle: AXElement)? {
        if let id {
            guard let handle = await inventory.handle(of: id) else { return nil }
            return (id, handle)
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let workspaceFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let pid = (workspaceFront != nil && workspaceFront != ownPID ? workspaceFront : nil) ?? inventory.snapshot.frontPID
        guard let pid,
              let handle = try? await ax.focusedWindow(of: pid),
              let id = await inventory.id(of: handle, pid: pid) else { return nil }
        return (id, handle)
    }

    public func perform(_ action: WindowAction, on id: WindowID?, displays: [DisplayInfo]?,
                        options: WindowLayoutOptions, from start: CGRect?) async throws(WindowError) {
        guard ax.isTrusted else { throw .notTrusted }
        guard let target = await target(id) else { throw id == nil ? .noWindow : .windowGone }
        let targetDisplays = if let displays { displays } else { await self.displays() }
        try await mover.apply(action, to: target.handle, id: target.id, displays: targetDisplays, options: options, from: start)
    }

    public func place(_ id: WindowID?, frame change: @escaping @Sendable (CGRect) -> CGRect) async throws(WindowError) -> CGRect {
        guard ax.isTrusted else { throw .notTrusted }
        guard let target = await target(id) else { throw id == nil ? .noWindow : .windowGone }
        return try await mover.place(target.handle, id: target.id, frame: change)
    }

    public func setFrame(_ frame: CGRect, on id: WindowID?) async throws(WindowError) {
        guard ax.isTrusted else { throw .notTrusted }
        guard let target = await target(id) else { throw id == nil ? .noWindow : .windowGone }
        try await mover.setFrame(frame, of: target.handle)
    }

    public func forget(_ id: WindowID) async {
        await mover.forget(id)
    }

    public func preview(_ action: WindowAction, on id: WindowID?, options: WindowLayoutOptions) async -> CGRect? {
        guard let target = await target(id) else { return nil }
        return await mover.preview(action, of: target.handle, id: target.id, displays: await displays(), options: options)
    }

    public func lastMove(of id: WindowID) async -> WindowFrameHistory.Entry? { await mover.lastMove(of: id) }

    public func displays() async -> [DisplayInfo] { await DisplayReader.current() }
}

/// Window frames through Accessibility.
public struct AXFrameAccess: WindowFrameAccess {
    let ax: any AccessibilityService

    public var isTrusted: Bool { ax.isTrusted }

    public func frame(of window: AXElement) async throws(WindowError) -> CGRect {
        do throws(AccessibilityError) { return try await ax.frame(of: window) } catch { throw Self.map(error, or: .noFrame) }
    }

    public func state(of window: AXElement) async -> WindowState {
        WindowState(fullScreen: (try? await ax.read(.fullScreen, of: window)) ?? false,
                    minimized: (try? await ax.read(.minimized, of: window)) ?? false,
                    movable: (try? await ax.isSettable(.position, of: window)) ?? false,
                    resizable: (try? await ax.isSettable(.size, of: window)) ?? false)
    }

    public func isFullScreen(of window: AXElement) async throws(WindowError) -> Bool {
        do throws(AccessibilityError) { return try await ax.read(.fullScreen, of: window) } catch { throw Self.map(error) }
    }

    public func setFrame(_ frame: CGRect, of window: AXElement, resize: Bool) async throws(WindowError) {
        do throws(AccessibilityError) { try await ax.setFrame(frame, of: window, resize: resize) } catch { throw Self.map(error) }
    }

    public func setMinimized(_ minimized: Bool, of window: AXElement) async throws(WindowError) {
        do throws(AccessibilityError) { try await ax.write(.minimized, minimized, of: window) } catch { throw Self.map(error) }
    }

    public func setFullScreen(_ fullScreen: Bool, of window: AXElement) async throws(WindowError) {
        do throws(AccessibilityError) { try await ax.write(.fullScreen, fullScreen, of: window) } catch { throw Self.map(error) }
    }

    static func map(_ error: AccessibilityError, or fallback: WindowError = .failed) -> WindowError {
        switch error {
        case .notTrusted: .notTrusted
        case .invalidElement: .windowGone
        case .timedOut, .unresponsive: .appNotResponding
        default: fallback
        }
    }
}
