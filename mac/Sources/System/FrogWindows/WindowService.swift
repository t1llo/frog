import AppKit
public import CoreGraphics
public import FrogAccessibility
import FrogCore
import Synchronization

/// Windows for the switcher, window switching and window management: one warm list shared by all of them, focus,
/// layouts and Restore. Everything it returns is a finished Sendable value.
public protocol WindowService: Sendable {
    /// The latest window list, from memory. Instant.
    var snapshot: WindowListSnapshot { get }
    /// The current list, then every new one.
    func updates() -> AsyncStream<WindowListSnapshot>
    /// Scans once and starts following changes. Call when the first feature that needs windows starts.
    func start() async
    func stop() async
    /// Reads every app again when the last full scan is older than `maxAge`.
    func refresh(ifOlderThan maxAge: Duration) async

    /// Brings a listed window forward: its Desktop, its app, unminimized and raised. Stops as soon as `isCurrent`
    /// returns false (another key pressed, another window chosen). True when it is in front.
    func focus(_ id: WindowID, isCurrent: @escaping @Sendable () -> Bool) async -> Bool
    /// The window actions apply to: the focused window of the frontmost app other than Frog, read now.
    func targetWindow() async -> WindowInfo?
    /// Applies a layout to a window (the target window when `id` is nil).
    func perform(_ action: WindowAction, on id: WindowID?, options: WindowLayoutOptions) async throws(WindowError)
    /// Gives a window the frame `change` makes of its current one, with history so Restore returns it.
    func place(_ id: WindowID?, frame change: @escaping @Sendable (CGRect) -> CGRect) async throws(WindowError) -> CGRect
    /// Where an action would put a window, without moving it.
    func preview(_ action: WindowAction, on id: WindowID?, options: WindowLayoutOptions) async -> CGRect?
    /// What Restore would return the window to.
    func lastMove(of id: WindowID) async -> WindowFrameHistory.Entry?
    /// The connected displays, ordered.
    func displays() async -> [DisplayInfo]
}

extension WindowService {
    public func focus(_ id: WindowID) async -> Bool { await focus(id, isCurrent: { true }) }
    public func perform(_ action: WindowAction, options: WindowLayoutOptions = .plain) async throws(WindowError) {
        try await perform(action, on: nil, options: options)
    }
}

/// The live window service.
public final class LiveWindowService: WindowService {
    public let inventory: WindowInventory<AXWindowSource>
    private let mover: WindowMover<AXFrameAccess>
    private let ax: any AccessibilityService
    private let log = Log(category: "windows")
    private let trustWatch = Mutex<Task<Void, Never>?>(nil)

    public init(accessibility: any AccessibilityService) {
        ax = accessibility
        inventory = WindowInventory(source: AXWindowSource(accessibility: accessibility))
        mover = WindowMover(access: AXFrameAccess(ax: accessibility))
    }

    public var snapshot: WindowListSnapshot { inventory.snapshot }
    public func updates() -> AsyncStream<WindowListSnapshot> { inventory.updates() }
    public func start() async {
        await inventory.start()
        // Accessibility allowed after launch: read everything then.
        let inventory = inventory
        let task = Task {
            var wasTrusted = AccessibilityPermission.isTrusted
            for await trusted in AccessibilityPermission.changes() {
                if trusted && !wasTrusted { await inventory.refresh() }
                wasTrusted = trusted
            }
        }
        trustWatch.withLock { $0?.cancel(); $0 = task }
    }

    public func stop() async {
        trustWatch.withLock { $0?.cancel(); $0 = nil }
        await inventory.stop()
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
        guard let pid = inventory.snapshot.frontPID,
              let handle = try? await ax.focusedWindow(of: pid),
              let id = await inventory.id(of: handle, pid: pid) else { return nil }
        return (id, handle)
    }

    public func perform(_ action: WindowAction, on id: WindowID?, options: WindowLayoutOptions) async throws(WindowError) {
        guard ax.isTrusted else { throw .notTrusted }
        guard let target = await target(id) else { throw id == nil ? .noWindow : .windowGone }
        let displays = await displays()
        try await mover.apply(action, to: target.handle, id: target.id, displays: displays, options: options)
    }

    public func place(_ id: WindowID?, frame change: @escaping @Sendable (CGRect) -> CGRect) async throws(WindowError) -> CGRect {
        guard ax.isTrusted else { throw .notTrusted }
        guard let target = await target(id) else { throw id == nil ? .noWindow : .windowGone }
        return try await mover.place(target.handle, id: target.id, frame: change)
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
