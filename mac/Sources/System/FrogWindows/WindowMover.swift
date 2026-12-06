public import CoreGraphics

/// The reads and writes moving a window needs. Live: `AXFrameAccess`; tests use a fake.
public protocol WindowFrameAccess: Sendable {
    associatedtype Handle: Hashable & Sendable
    var isTrusted: Bool { get }
    func frame(of window: Handle) async throws(WindowError) -> CGRect
    func state(of window: Handle) async -> WindowState
    func isFullScreen(of window: Handle) async throws(WindowError) -> Bool
    func setFrame(_ frame: CGRect, of window: Handle, resize: Bool) async throws(WindowError)
    func setMinimized(_ minimized: Bool, of window: Handle) async throws(WindowError)
    func setFullScreen(_ fullScreen: Bool, of window: Handle) async throws(WindowError)
}

extension WindowFrameAccess {
    public func isFullScreen(of window: Handle) async throws(WindowError) -> Bool {
        await state(of: window).fullScreen
    }
}

/// Moves windows to layouts and back. Keeps the bounded, in-memory history Restore returns to, keyed by `WindowID`.
public actor WindowMover<Access: WindowFrameAccess> {
    public typealias Handle = Access.Handle
    private let access: Access
    private var history = WindowFrameHistory()

    public init(access: Access) { self.access = access }

    /// What Restore would return the window to, and the action that moved it last.
    public func lastMove(of window: WindowID) -> WindowFrameHistory.Entry? { history.entry(for: window) }

    /// Forgets what Restore would return the window to.
    public func forget(_ window: WindowID) { history.remove(window) }

    /// Applies an action to a window. `displays` are the ones the action may use (for a snap, only the display under
    /// the pointer). `start`, for a snap, is where the window was when the drag began: Restore returns there.
    /// Returns where the app put the window, nil when it did not move.
    @discardableResult
    public func apply(_ action: WindowAction, to window: Handle, id: WindowID, displays: [DisplayInfo],
                      options: WindowLayoutOptions = .plain, from start: CGRect? = nil) async throws(WindowError) -> CGRect? {
        guard access.isTrusted else { throw .notTrusted }
        if action == .minimize {
            try await access.setMinimized(true, of: window)
            return nil
        }
        if action == .toggleFullScreen {
            let fullScreen = try await access.isFullScreen(of: window)
            try await access.setFullScreen(!fullScreen, of: window)
            return nil
        }
        let state = await access.state(of: window)
        guard !state.fullScreen else { throw .fullScreen }
        let current = try await access.frame(of: window)
        let saved = history.entry(for: id)
        guard let plan = try WindowLayoutPlan.plan(action, current: current, start: start, displays: displays.map(\.visibleFrame),
                                                   options: options, saved: saved) else { return nil }
        guard state.movable else { throw .notMovable }
        let resize = plan.target.size != current.size
        if resize, !state.resizable { throw .notResizable }
        try await access.setFrame(plan.target, of: window, resize: resize)
        let applied = (try? await access.frame(of: window)) ?? plan.target
        history.record(id, before: plan.before, move: .init(target: plan.target, applied: applied), action: action, step: plan.step)
        return applied
    }

    /// Gives a window the frame `change` makes of its current one, with the same checks and history as a layout, so
    /// Restore returns it to where it was. Returns where its app put it.
    @discardableResult
    public func place(_ window: Handle, id: WindowID, frame change: @Sendable (CGRect) -> CGRect) async throws(WindowError) -> CGRect {
        guard access.isTrusted else { throw .notTrusted }
        let state = await access.state(of: window)
        guard !state.fullScreen else { throw .fullScreen }
        let current = try await access.frame(of: window)
        let target = change(current)
        guard target != current else { return current }
        guard state.movable else { throw .notMovable }
        let resize = target.size != current.size
        if resize, !state.resizable { throw .notResizable }
        try await access.setFrame(target, of: window, resize: resize)
        let applied = (try? await access.frame(of: window)) ?? target
        // As with a layout: a window still where Frog put it keeps what Restore returns to.
        let saved = history.entry(for: id)
        let before = saved.flatMap { $0.action != .restore && WindowGeometry.close(current, $0.move.applied) ? $0.frame : nil } ?? current
        history.record(id, before: before, move: .init(target: target, applied: applied))
        return applied
    }

    /// Moves and resizes a window to `frame` without recording it in Restore history (for drag-away size restore).
    public func setFrame(_ frame: CGRect, of window: Handle) async throws(WindowError) {
        guard access.isTrusted else { throw .notTrusted }
        let state = await access.state(of: window)
        guard !state.fullScreen else { throw .fullScreen }
        let current = try await access.frame(of: window)
        guard frame != current else { return }
        guard state.movable else { throw .notMovable }
        let resize = frame.size != current.size
        if resize, !state.resizable { throw .notResizable }
        try await access.setFrame(frame, of: window, resize: resize)
    }

    /// Where an action would put the window; for Restore, the frame it would return to. Writes nothing.
    public func preview(_ action: WindowAction, of window: Handle, id: WindowID, displays: [DisplayInfo],
                        options: WindowLayoutOptions = .plain) async -> CGRect? {
        guard access.isTrusted, !(await access.state(of: window)).fullScreen,
              let current = try? await access.frame(of: window) else { return nil }
        let frames = displays.map(\.visibleFrame)
        return (try? WindowLayoutPlan.plan(action, current: current, displays: frames, options: options,
                                           saved: history.entry(for: id)))??.target
    }
}
