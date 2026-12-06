import CoreGraphics
import Foundation
import FrogCore
import FrogInput
import FrogWindows
import Synchronization
@testable import WindowSwitcherFeature

/// A window service with a scripted list: nothing reads Accessibility, nothing moves.
final class FakeWindowService: WindowService, @unchecked Sendable {
    private let state = Mutex(State())
    private struct State {
        var snapshot = WindowListSnapshot.empty
        var continuations: [Int: AsyncStream<WindowListSnapshot>.Continuation] = [:]
        var next = 0
        var starts = 0
        var stops = 0
        var focused: [WindowID] = []
        var focusResult = true
        var focusDelay: Duration = .zero
        var stopDelay: Duration = .zero
    }

    init(_ snapshot: WindowListSnapshot = .empty) { state.withLock { $0.snapshot = snapshot } }

    var snapshot: WindowListSnapshot { state.withLock { $0.snapshot } }
    var starts: Int { state.withLock { $0.starts } }
    var stops: Int { state.withLock { $0.stops } }
    var focused: [WindowID] { state.withLock { $0.focused } }
    var subscribers: Int { state.withLock { $0.continuations.count } }

    func set(focusResult: Bool, delay: Duration = .zero) {
        state.withLock { $0.focusResult = focusResult; $0.focusDelay = delay }
    }

    func set(stopDelay: Duration) {
        state.withLock { $0.stopDelay = stopDelay }
    }

    /// Publishes a new list to every reader.
    func publish(_ snapshot: WindowListSnapshot) {
        let continuations = state.withLock { state in
            state.snapshot = snapshot
            return Array(state.continuations.values)
        }
        for continuation in continuations { continuation.yield(snapshot) }
    }

    func updates() -> AsyncStream<WindowListSnapshot> {
        let (stream, continuation) = AsyncStream<WindowListSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = state.withLock { state in
            state.next += 1
            state.continuations[state.next] = continuation
            return state.next
        }
        continuation.yield(snapshot)
        continuation.onTermination = { [weak self] _ in _ = self?.state.withLock { $0.continuations.removeValue(forKey: id) } }
        return stream
    }

    func start() async { state.withLock { $0.starts += 1 } }
    func stop() async {
        let delay = state.withLock { $0.stopDelay }
        if delay > .zero { try? await Task.sleep(for: delay) }
        state.withLock { $0.stops += 1 }
    }
    func refresh(ifOlderThan maxAge: Duration) async {}

    func focus(_ id: WindowID, isCurrent: @escaping @Sendable () -> Bool) async -> Bool {
        let (result, delay) = state.withLock { state in
            state.focused.append(id)
            return (state.focusResult, state.focusDelay)
        }
        if delay > .zero { try? await Task.sleep(for: delay) }
        return result && isCurrent()
    }

    func targetWindow() async -> WindowInfo? { nil }
    func perform(_ action: WindowAction, on id: WindowID?, displays: [DisplayInfo]?, options: WindowLayoutOptions,
                 from start: CGRect?) async throws(WindowError) {}
    func place(_ id: WindowID?, frame change: @escaping @Sendable (CGRect) -> CGRect) async throws(WindowError) -> CGRect { .zero }
    func setFrame(_ frame: CGRect, on id: WindowID?) async throws(WindowError) {}
    func forget(_ id: WindowID) async {}
    func preview(_ action: WindowAction, on id: WindowID?, options: WindowLayoutOptions) async -> CGRect? { nil }
    func lastMove(of id: WindowID) async -> WindowFrameHistory.Entry? { nil }
    func displays() async -> [DisplayInfo] { [] }
}

/// Records what the controller asks of the panel; nothing reaches the screen.
@MainActor
final class FakePresenter: SwitcherPresenter {
    var onHide: (() -> Void)?
    private(set) var isShown = false
    private(set) var shows: [Bool] = []
    private(set) var hides = 0
    private(set) var sizes: [CGSize] = []

    func show(takingKeyboard: Bool) { isShown = true; shows.append(takingKeyboard) }
    func hide() { if isShown { hides += 1 }; isShown = false }
    func resize(to size: CGSize) { sizes.append(size) }

    /// The panel closing on its own (Escape, losing the keyboard).
    func closeByItself() { isShown = false; onHide?() }
}

func window(_ raw: UInt64, pid: pid_t = 100, app: String = "App", title: String = "", minimized: Bool = false,
            hidden: Bool = false, otherSpace: Bool = false) -> WindowInfo {
    WindowInfo(id: WindowID(rawValue: raw), pid: pid, number: UInt32(raw), appName: app,
               title: title.isEmpty ? "Window \(raw)" : title, isMinimized: minimized, isAppHidden: hidden,
               isOnCurrentSpace: !otherSpace)
}

func id(_ raw: UInt64) -> WindowID { WindowID(rawValue: raw) }

func snapshot(_ windows: [WindowInfo], focused: UInt64? = nil, front: pid_t? = nil, ready: Bool = true,
              complete: Bool = true) -> WindowListSnapshot {
    WindowListSnapshot(windows: windows, focused: focused.map(id), frontPID: front, generation: 1, isComplete: complete,
                       isReady: ready)
}

/// Three apps: A (pid 1) with windows 1 and 4, B (pid 2) with 2, C (pid 3) with 3. Most recent first: 1, 2, 3, 4.
let sampleWindows = [
    window(1, pid: 1, app: "Safari", title: "Apple"),
    window(2, pid: 2, app: "Notes", title: "Groceries"),
    window(3, pid: 3, app: "Terminal", title: "zsh"),
    window(4, pid: 1, app: "Safari", title: "Swift Forums"),
]

extension Array where Element == SwitcherSession.Command {
    var focusedIDs: [WindowID] {
        compactMap { if case .focus(let window) = $0 { window.id } else { nil } }
    }
    var shows: Bool { contains(.showPanel) }
}
