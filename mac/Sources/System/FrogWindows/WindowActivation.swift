public import Foundation

/// Bringing a chosen window to the front, as a sequence of steps that each stop when the choice is no longer current
/// (`isCurrent` false: the person pressed another key, chose another window) or the task was cancelled. Pure: the
/// steps are closures, so the order and its retries are tested without apps.
public enum WindowActivation {
    /// Activates the window's app and raises the window.
    ///
    /// - `prepare`: before anything visible, select the window's Desktop and find its element.
    /// - `request`: ask macOS to bring the app forward (`NSRunningApplication.activate`). Started early, so the OS
    ///   transition overlaps the window's own Accessibility work. A same-app choice needs no request, unless the app
    ///   must follow another one asked for earlier that has yet to arrive (`expectsAnother`).
    /// - `raiseAfterRequest`: the first raise once the app was asked to come forward. It no longer stops for
    ///   `isCurrent`: input after the request does not keep the app away, so it must not keep the chosen window away.
    /// - `bringForward`: when activation was only a request and another app still owns focus, set the app's
    ///   Accessibility `AXFrontmost`, since a switcher choice is explicit intent.
    public static func perform(
        raise: () async -> Bool,
        request: () -> Bool,
        bringForward: () async -> Bool,
        isFrontmost: () -> Bool,
        expectsAnother: () -> Bool = { false },
        prepare: (() async -> Bool)? = nil,
        isCurrent: () -> Bool = { true },
        raiseAfterRequest: (() async -> Bool)? = nil,
        pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(20)) },
        isolation: isolated (any Actor)? = #isolation
    ) async -> Bool {
        guard !Task.isCancelled, isCurrent() else { return false }
        if let prepare {
            guard await prepare(), !Task.isCancelled, isCurrent() else { return false }
        }
        let asks = !isFrontmost() || expectsAnother()
        let requested = asks ? request() : true
        let committed = asks && requested ? raiseAfterRequest : nil
        if committed == nil { guard !Task.isCancelled, isCurrent() else { return false } }
        let raisedInFront = isFrontmost()
        let raised: Bool
        if let committed { raised = await committed() } else { raised = await raise() }
        guard raised, !Task.isCancelled, isCurrent() else { return false }
        if raisedInFront { return isFrontmost() }
        if !isFrontmost() {
            // Activation is a request, not proof of foreground ownership.
            let forwarded = await bringForward()
            guard !Task.isCancelled, isCurrent(), requested || forwarded else { return false }
            for _ in 0..<15 {
                guard !Task.isCancelled, isCurrent() else { return false }
                if isFrontmost() { break }
                do { try await pause() } catch { return false }
            }
        }
        guard !Task.isCancelled, isCurrent(), isFrontmost() else { return false }
        // The window was raised already. Raising it again keeps the app's own arrival from covering it; an app slow
        // to answer that does not undo a switch that went through.
        _ = await raise()
        guard !Task.isCancelled, isCurrent() else { return false }
        return isFrontmost()
    }
}

/// How a raise went.
public enum RaiseOutcome: Sendable, Equatable {
    case raised
    /// The app did not answer in time; the raise may still arrive.
    case noAnswer
    /// The window refused or is gone.
    case refused
}

/// Raising one window: check it is still the window, unminimize it, raise it, make it main. An owner busy coming
/// forward may not answer at first; it gets one second for all of it, and each wait stops for input.
public struct WindowRaise<Handle: Sendable>: Sendable {
    /// Nil: its owner did not answer (busy coming forward, say), which says nothing about the window.
    public var isWindow: @Sendable (Handle) async -> Bool?
    public var isMinimized: @Sendable (Handle) async -> Bool
    public var unminimize: @Sendable (Handle) async -> Bool
    public var raise: @Sendable (Handle) async -> RaiseOutcome
    public var makeMain: @Sendable (Handle) async -> Void
    /// The window found again by its WindowServer number: some apps replace the element when its Space comes into
    /// sight. Never another window of the app.
    public var resolve: @Sendable () async -> Handle?
    public var pause: @Sendable () async throws -> Void
    public var now: @Sendable () -> ContinuousClock.Instant
    public var budget: Duration

    public init(isWindow: @escaping @Sendable (Handle) async -> Bool?, isMinimized: @escaping @Sendable (Handle) async -> Bool,
                unminimize: @escaping @Sendable (Handle) async -> Bool, raise: @escaping @Sendable (Handle) async -> RaiseOutcome,
                makeMain: @escaping @Sendable (Handle) async -> Void, resolve: @escaping @Sendable () async -> Handle?,
                pause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(40)) },
                now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }, budget: Duration = .seconds(1)) {
        self.isWindow = isWindow; self.isMinimized = isMinimized; self.unminimize = unminimize; self.raise = raise
        self.makeMain = makeMain; self.resolve = resolve; self.pause = pause; self.now = now; self.budget = budget
    }

    /// Raises `handle` (or the window found again by `resolve` when it is nil or stale). `committed`: the app was
    /// asked to come forward already, so the first attempt goes through whatever input follows; later retries
    /// still stop. Returns the handle raised, nil when it was not.
    public func run(_ handle: Handle?, committed: Bool = false, isCurrent: () -> Bool,
                    isolation: isolated (any Actor)? = #isolation) async -> Handle? {
        var finishing = committed
        func eligible() -> Bool { finishing || (!Task.isCancelled && isCurrent()) }
        let deadline = now().advanced(by: budget)
        guard eligible() else { return nil }
        var target = handle
        if target == nil { target = await resolve() }
        guard var target, eligible() else { return nil }
        var valid = await isWindow(target)
        if valid == nil { finishing = false }
        while valid == nil, eligible(), now() < deadline {
            do { try await pause() } catch { return nil }
            guard eligible() else { return nil }
            valid = await isWindow(target)
        }
        if valid != true {
            guard eligible(), let found = await resolve(), eligible() else { return nil }
            target = found
            guard await isWindow(target) == true, eligible() else { return nil }
        }
        let minimized = await isMinimized(target)
        guard eligible() else { return nil }
        if minimized {
            guard await unminimize(target), eligible() else { return nil }
        }
        var outcome = await raise(target)
        // A raise retried after the person moved on would cover the window chosen since.
        if outcome != .raised { finishing = false }
        // Restoring animates, and its owner may not answer until the window is back; any other owner that has not
        // answered yet gets the same wait. A window that refuses is not raised again.
        while outcome != .raised, minimized || outcome == .noAnswer, eligible(), now() < deadline {
            do { try await pause() } catch { return nil }
            guard eligible() else { return nil }
            outcome = await raise(target)
        }
        guard outcome == .raised, eligible() else { return nil }
        await makeMain(target)
        return eligible() ? target : nil
    }
}

/// Apps asked to come forward that macOS has not reported in front yet. Until then NSWorkspace still names the app
/// being left, and the report can arrive after the next Command-Tab opened the list or chose another window.
public struct FrontRequests: Sendable {
    private var pending: [(pid: pid_t, at: ContinuousClock.Instant)] = []

    public init() {}

    /// macOS may never bring an app forward; what it reports counts again after a second.
    private func awaited(_ now: ContinuousClock.Instant) -> [(pid: pid_t, at: ContinuousClock.Instant)] {
        pending.filter { $0.at.duration(to: now) < .seconds(1) }
    }

    public mutating func requested(_ pid: pid_t, at now: ContinuousClock.Instant = .now) { pending = awaited(now) + [(pid, now)] }
    public mutating func withdraw(_ pid: pid_t) { pending.removeAll { $0.pid == pid } }

    /// Whether an app reported in front comes forward on a request made here. Requests are answered in order; any
    /// other app coming forward ends the wait for all of them.
    public mutating func activated(_ pid: pid_t, at now: ContinuousClock.Instant = .now) -> Bool {
        pending = awaited(now)
        guard let answered = pending.firstIndex(where: { $0.pid == pid }) else { pending = []; return false }
        pending.removeSubrange(...answered)
        return true
    }

    /// The app to take as being in front: the last one asked for, else the one reported.
    public func front(_ reported: pid_t?, at now: ContinuousClock.Instant = .now) -> pid_t? { awaited(now).last?.pid ?? reported }
}
