import CoreGraphics
import Foundation
import FrogCore
import FrogWindows
import Synchronization
@testable import WindowManagementFeature

/// Windows by number, moved by a `WindowMover` the way Accessibility would: one write per frame.
final class FixtureAccess: WindowFrameAccess, @unchecked Sendable {
    enum Write: Equatable { case frame(DragWindow, CGRect) }
    private let lock = NSLock()
    private var _windows: [DragWindow: CGRect] = [:]
    private var _writes: [Write] = []

    var isTrusted: Bool { true }

    var writes: [Write] {
        get { lock.withLock { _writes } }
        set { lock.withLock { _writes = newValue } }
    }

    subscript(window: DragWindow) -> CGRect? {
        get { lock.withLock { _windows[window] } }
        set { lock.withLock { _windows[window] = newValue } }
    }

    func frame(of window: DragWindow) async throws(WindowError) -> CGRect {
        guard let frame = self[window] else { throw .windowGone }
        return frame
    }

    func state(of window: DragWindow) async -> WindowState { WindowState() }

    func setFrame(_ frame: CGRect, of window: DragWindow, resize: Bool) async throws(WindowError) {
        lock.withLock {
            _writes.append(.frame(window, frame))
            _windows[window] = frame
        }
    }

    func setMinimized(_ minimized: Bool, of window: DragWindow) async throws(WindowError) {}
    func setFullScreen(_ fullScreen: Bool, of window: DragWindow) async throws(WindowError) {}
}

extension DragWindow {
    var id: WindowID { WindowID(rawValue: UInt64(number)) }
}

/// A `WindowService` that records what it is asked and moves windows held in memory.
final class FakeWindowService: WindowService, @unchecked Sendable {
    struct Perform: Equatable {
        var action: WindowAction
        var id: WindowID?
        var displays: [DisplayInfo]?
        var options: WindowLayoutOptions
        var from: CGRect?
    }
    struct Place: Equatable { var id: WindowID?; var from: CGRect; var to: CGRect }
    struct FrameWrite: Equatable { var id: WindowID?; var frame: CGRect }

    private let lock = NSLock()
    private var _snapshot = WindowListSnapshot(isReady: true)
    private var _performs: [Perform] = []
    private var _places: [Place] = []
    private var _frameWrites: [FrameWrite] = []
    private var _forgotten: [WindowID] = []
    private var _frames: [WindowID: CGRect] = [:]
    private var _starts = 0
    private var _stops = 0
    private var _error: WindowError?
    private var _history: [WindowID: WindowFrameHistory.Entry] = [:]
    private var _targetWindowDelay: Duration = .zero
    private var _stopDelay: Duration = .zero
    /// The window a nil id means.
    var focused: WindowID?
    /// Optional real `WindowMover` hook so integration tests can verify Restore history end-to-end.
    var defaultDisplays: [DisplayInfo] = [Displays.laptop]

    var snapshot: WindowListSnapshot {
        get { lock.withLock { _snapshot } }
        set { lock.withLock { _snapshot = newValue } }
    }
    var performs: [Perform] { lock.withLock { _performs } }
    var places: [Place] { lock.withLock { _places } }
    var frameWrites: [FrameWrite] { lock.withLock { _frameWrites } }
    var forgotten: [WindowID] { lock.withLock { _forgotten } }
    var starts: Int { lock.withLock { _starts } }
    var stops: Int { lock.withLock { _stops } }
    var error: WindowError? {
        get { lock.withLock { _error } }
        set { lock.withLock { _error = newValue } }
    }
    func setFrame(_ frame: CGRect, of id: WindowID) { lock.withLock { _frames[id] = frame } }
    func frame(of id: WindowID) -> CGRect? { lock.withLock { _frames[id] } }
    func setHistory(_ entry: WindowFrameHistory.Entry) { lock.withLock { _history[entry.window] = entry } }
    func setTargetWindowDelay(_ delay: Duration) { lock.withLock { _targetWindowDelay = delay } }
    func setStopDelay(_ delay: Duration) { lock.withLock { _stopDelay = delay } }

    func updates() -> AsyncStream<WindowListSnapshot> { AsyncStream { $0.yield(snapshot); $0.finish() } }
    func start() async { lock.withLock { _starts += 1 } }
    func stop() async {
        let delay = lock.withLock { _stopDelay }
        if delay > .zero { try? await Task.sleep(for: delay) }
        lock.withLock { _stops += 1 }
    }
    func refresh(ifOlderThan maxAge: Duration) async {}
    func focus(_ id: WindowID, isCurrent: @escaping @Sendable () -> Bool) async -> Bool { true }
    func targetWindow() async -> WindowInfo? {
        let delay = lock.withLock { _targetWindowDelay }
        if delay > .zero { try? await Task.sleep(for: delay) }
        return focused.flatMap { snapshot.window($0) }
    }

    func perform(_ action: WindowAction, on id: WindowID?, displays: [DisplayInfo]?, options: WindowLayoutOptions,
                 from start: CGRect?) async throws(WindowError) {
        try? await Task.sleep(for: .milliseconds(1))
        let result = lock.withLock { () -> Result<Void, WindowError> in
            _performs.append(Perform(action: action, id: id, displays: displays, options: options, from: start))
            if let _error { return .failure(_error) }
            if let key = id ?? focused, let current = _frames[key] {
                let targetDisplays = (displays ?? defaultDisplays).map(\.visibleFrame)
                let saved = _history[key]
                do throws(WindowError) {
                    if let plan = try WindowLayoutPlan.plan(action, current: current, start: start,
                                                            displays: targetDisplays, options: options, saved: saved) {
                        _frames[key] = plan.target
                        var history = WindowFrameHistory()
                        history.record(key, before: plan.before,
                                       move: .init(target: plan.target, applied: plan.target),
                                       action: action, step: plan.step)
                        _history[key] = history.entry(for: key)
                    }
                } catch {
                    return .failure(error)
                }
            }
            return .success(())
        }
        try result.get()
    }

    func place(_ id: WindowID?, frame change: @escaping @Sendable (CGRect) -> CGRect) async throws(WindowError) -> CGRect {
        let key = id ?? focused
        let result = lock.withLock { () -> Result<CGRect, WindowError> in
            if let _error { return .failure(_error) }
            guard let key, let current = _frames[key] else { return .failure(.noWindow) }
            let target = change(current)
            _frames[key] = target
            _places.append(Place(id: id, from: current, to: target))
            return .success(target)
        }
        return try result.get()
    }

    func setFrame(_ frame: CGRect, on id: WindowID?) async throws(WindowError) {
        let key = id ?? focused
        let result = lock.withLock { () -> Result<Void, WindowError> in
            if let _error { return .failure(_error) }
            guard let key else { return .failure(.noWindow) }
            _frames[key] = frame
            _frameWrites.append(FrameWrite(id: id, frame: frame))
            return .success(())
        }
        try result.get()
    }

    func forget(_ id: WindowID) async {
        lock.withLock {
            _forgotten.append(id)
            _history[id] = nil
        }
    }

    func preview(_ action: WindowAction, on id: WindowID?, options: WindowLayoutOptions) async -> CGRect? { nil }
    func lastMove(of id: WindowID) async -> WindowFrameHistory.Entry? { lock.withLock { _history[id] } }
    func displays() async -> [DisplayInfo] { defaultDisplays }
}

/// A mouse driven by the test.
@MainActor
final class FakeMouse: MouseEventSource {
    private(set) var handler: (@MainActor (MouseEvent) -> Void)?
    private(set) var kinds: MouseEventKinds = []
    private(set) var installs = 0
    var leftButtonDown = false
    var pointer = CGPoint.zero
    private final class Token {}

    var installed: Bool { handler != nil }

    func install(_ kinds: MouseEventKinds, handler: @escaping @MainActor (MouseEvent) -> Void) -> AnyObject? {
        precondition(self.handler == nil, "One monitor at a time")
        installs += 1
        self.kinds = kinds
        self.handler = handler
        return Token()
    }

    func remove(_ token: AnyObject) {
        handler = nil
        kinds = []
    }

    func send(_ kind: MouseEvent.Kind, _ point: CGPoint, time: TimeInterval, shift: Bool = false) {
        pointer = point
        if kind == .down { leftButtonDown = true }
        if kind == .up { leftButtonDown = false }
        handler?(MouseEvent(kind: kind, point: point, time: time, shift: shift))
    }
}

enum Displays {
    static let laptop = DisplayInfo(id: "laptop", name: "Built-in Display", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                    visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))
    static let right = DisplayInfo(id: "right", name: "Studio Display", frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440),
                                   visibleFrame: CGRect(x: 1440, y: 25, width: 2560, height: 1415))
}

extension MacWindowManagerSettings {
    /// Every setting off unless named, as the old app's initializer had it.
    static func allOff(stageManager: Bool = false, edgeTiling: Bool = false, topEdgeTiling: Bool = false,
                       optionAccelerator: Bool = false) -> MacWindowManagerSettings {
        MacWindowManagerSettings(stageManager: stageManager, edgeTiling: edgeTiling, topEdgeTiling: topEdgeTiling,
                                 optionAccelerator: optionAccelerator)
    }
}
