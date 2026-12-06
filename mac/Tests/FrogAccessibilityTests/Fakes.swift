import CoreGraphics
import Foundation
import Synchronization
@testable import FrogWindows

/// A window source with scripted apps and windows. Handles are strings.
final class FakeSource: WindowSource, @unchecked Sendable {
    typealias Handle = String

    struct Window {
        var handle: String
        var pid: pid_t
        var number: UInt32?
        var title: String
        var frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        var minimized = false
        var switchable = true
    }

    private let lock = NSLock()
    private var _apps: [RunningApp] = []
    private var _windows: [Window] = []
    private var _front: pid_t?
    private var _silent: Set<pid_t> = []
    private var _parked: [ServerWindow] = []
    private var _stack: [UInt32] = []
    private var _focused: [pid_t: String] = [:]
    private(set) var watchedApps: Set<pid_t> = []
    private(set) var watchedWindows: Set<String> = []
    var onWindowsOf: (@Sendable (pid_t) async -> Void)?
    var onDescribe: (@Sendable (String, pid_t) async -> Void)?
    var onFocusedWindow: (@Sendable (pid_t) async -> Void)?

    private let broadcaster = EventBroadcaster<WindowSourceEvent<String>>()
    var events: AsyncStream<WindowSourceEvent<String>> { broadcaster.subscribe() }
    var isTrusted: Bool { true }

    init() {}

    func send(_ event: WindowSourceEvent<String>) { broadcaster.send(event) }

    func set(apps: [RunningApp]? = nil, windows: [Window]? = nil, front: pid_t?? = nil, silent: Set<pid_t>? = nil,
             parked: [ServerWindow]? = nil, stack: [UInt32]? = nil, focused: [pid_t: String]? = nil) {
        lock.withLock {
            if let apps { _apps = apps }
            if let windows { _windows = windows }
            if let front { _front = front }
            if let silent { _silent = silent }
            if let parked { _parked = parked }
            if let stack { _stack = stack }
            if let focused { _focused = focused }
        }
    }

    func update(_ handle: String, _ change: (inout Window) -> Void) {
        lock.withLock { if let index = _windows.firstIndex(where: { $0.handle == handle }) { change(&_windows[index]) } }
    }

    func remove(_ handle: String) { lock.withLock { _windows.removeAll { $0.handle == handle } } }

    private func source(_ window: Window) -> SourceWindow<String> {
        SourceWindow(handle: window.handle, number: window.number, title: window.title, frame: window.frame,
                     minimized: window.minimized, isSwitchable: window.switchable)
    }

    func runningApps() async -> [RunningApp] { lock.withLock { _apps } }
    func frontmostPID() async -> pid_t? { lock.withLock { _front } }
    func windows(of pid: pid_t) async -> SourceWindowList<String>? {
        if let hook = lock.withLock({ onWindowsOf }) { await hook(pid) }
        return lock.withLock {
            if _silent.contains(pid) { return nil }
            return SourceWindowList(windows: _windows.filter { $0.pid == pid }.map(source))
        }
    }
    func describe(_ handle: String, pid: pid_t) async -> SourceReading<String> {
        if let hook = lock.withLock({ onDescribe }) { await hook(handle, pid) }
        return lock.withLock {
            if _silent.contains(pid) { return .noAnswer }
            guard let window = _windows.first(where: { $0.handle == handle }) else { return .gone }
            return .window(source(window))
        }
    }
    func focusedWindow(of pid: pid_t) async -> String? {
        if let hook = lock.withLock({ onFocusedWindow }) { await hook(pid) }
        return lock.withLock { _focused[pid] }
    }
    func stack() async -> [ServerWindow] { lock.withLock { _stack.map { ServerWindow(number: $0, pid: 0) } } }
    func offSpaceWindows(owners: Set<pid_t>, known: Set<UInt32>) async -> [ServerWindow] {
        lock.withLock { _parked.filter { owners.contains($0.pid) && !known.contains($0.number) } }
    }
    func isUnresponsive(_ pid: pid_t) -> Bool { lock.withLock { _silent.contains(pid) } }
    func watch(pid: pid_t) async { _ = lock.withLock { watchedApps.insert(pid) } }
    func unwatch(pid: pid_t) async { _ = lock.withLock { watchedApps.remove(pid) } }
    func watch(window: String, pid: pid_t) async { _ = lock.withLock { watchedWindows.insert(window) } }
    func unwatch(window: String, pid: pid_t) async { _ = lock.withLock { watchedWindows.remove(window) } }
}

/// A clock tests move by hand.
final class TestClock: Sendable {
    private let instant = Mutex(ContinuousClock.now)
    var now: ContinuousClock.Instant { instant.withLock { $0 } }
    func advance(_ duration: Duration) { instant.withLock { $0 = $0.advanced(by: duration) } }
}

/// Window frames in memory.
actor FakeFrameAccess: WindowFrameAccess {
    nonisolated var isTrusted: Bool { true }
    var frames: [String: CGRect] = [:]
    var states: [String: WindowState] = [:]
    var minimized: Set<String> = []
    var writes = 0
    /// Apps that keep to a grid: sizes are rounded down to it.
    var grid: CGFloat = 1

    init(frames: [String: CGRect]) { self.frames = frames }

    func setState(_ state: WindowState, for window: String) { states[window] = state }
    func setGrid(_ grid: CGFloat) { self.grid = grid }

    func frame(of window: String) async throws(WindowError) -> CGRect {
        guard let frame = frames[window] else { throw .windowGone }
        return frame
    }
    func state(of window: String) async -> WindowState { states[window] ?? WindowState() }
    func setFrame(_ frame: CGRect, of window: String, resize: Bool) async throws(WindowError) {
        writes += 1
        var frame = frame
        if resize { frame.size = CGSize(width: (frame.width / grid).rounded(.down) * grid, height: (frame.height / grid).rounded(.down) * grid) }
        else { frame.size = frames[window]?.size ?? frame.size }
        frames[window] = frame
    }
    func setMinimized(_ value: Bool, of window: String) async throws(WindowError) {
        if value { minimized.insert(window) } else { minimized.remove(window) }
    }
    func setFullScreen(_ fullScreen: Bool, of window: String) async throws(WindowError) {
        states[window, default: WindowState()].fullScreen = fullScreen
    }
}
