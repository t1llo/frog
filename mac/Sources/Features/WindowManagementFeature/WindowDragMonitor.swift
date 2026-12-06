import AppKit
import CoreGraphics
import FrogCore
import FrogInput

/// Where a drag monitor's mouse events come from, so tests drive it without a real mouse.
@MainActor
protocol MouseEventSource: AnyObject {
    /// Installs a global monitor for `kinds`; the handler gets each event's kind, the pointer in Accessibility
    /// coordinates, the event's time and the Shift and Option keys. Returns a token for `remove`.
    func install(_ kinds: MouseEventKinds, handler: @escaping @MainActor (MouseEvent) -> Void) -> AnyObject?
    func remove(_ token: AnyObject)
    /// Whether the left button is down now, for a release that never arrived.
    var leftButtonDown: Bool { get }
    /// The pointer now, in Accessibility coordinates.
    var pointer: CGPoint { get }
}

struct MouseEventKinds: OptionSet, Sendable {
    let rawValue: Int
    static let down = Self(rawValue: 1 << 0)
    static let dragged = Self(rawValue: 1 << 1)
    static let up = Self(rawValue: 1 << 2)
    static let modifiers = Self(rawValue: 1 << 3)
}

struct MouseEvent: Sendable, Equatable {
    enum Kind: Sendable, Equatable { case down, dragged, up, modifiers }
    var kind: Kind
    var point: CGPoint
    var time: TimeInterval
    var shift = false
    var option = false
}

/// The real mouse: one `NSEvent` global monitor. Its handler converts the point and hands the event on; nothing else.
@MainActor
final class LiveMouseEventSource: MouseEventSource {
    /// The top edge of the primary display in Cocoa coordinates, kept current as displays change.
    private var primaryTop: CGFloat = NSScreen.screens.first?.frame.maxY ?? 0
    private var screens: (any NSObjectProtocol)?

    init() {
        screens = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                         object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.primaryTop = NSScreen.screens.first?.frame.maxY ?? 0 }
        }
    }

    isolated deinit {
        if let screens { NotificationCenter.default.removeObserver(screens) }
    }

    func install(_ kinds: MouseEventKinds, handler: @escaping @MainActor (MouseEvent) -> Void) -> AnyObject? {
        var mask: NSEvent.EventTypeMask = []
        if kinds.contains(.down) { mask.insert(.leftMouseDown) }
        if kinds.contains(.dragged) { mask.insert(.leftMouseDragged) }
        if kinds.contains(.up) { mask.insert(.leftMouseUp) }
        if kinds.contains(.modifiers) { mask.insert(.flagsChanged) }
        let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                let kind: MouseEvent.Kind
                switch event.type {
                case .leftMouseDown: kind = .down
                case .leftMouseDragged: kind = .dragged
                case .leftMouseUp: kind = .up
                case .flagsChanged: kind = .modifiers
                default: return
                }
                let flags = event.modifierFlags
                handler(MouseEvent(kind: kind, point: self.pointer, time: event.timestamp,
                                   shift: flags.contains(.shift), option: flags.contains(.option)))
            }
        }
        return monitor as AnyObject?
    }

    func remove(_ token: AnyObject) { NSEvent.removeMonitor(token) }

    var leftButtonDown: Bool { NSEvent.pressedMouseButtons & 1 != 0 }

    var pointer: CGPoint {
        let location = NSEvent.mouseLocation
        return CGPoint(x: location.x, y: primaryTop - location.y)
    }
}

/// Watches the mouse system-wide while drag to snap or the zone overlay is on, and feeds a `WindowDragTracker`.
/// One global monitor for the left button (and, for the overlay, Shift and Option); each event costs a distance test.
/// Escape cancels a snap through FrogInput, subscribed only while a window is being dragged. A release that never
/// arrives (the button let go over Frog's own window, an event lost) is noticed by a check every quarter second,
/// which runs only during a drag.
@MainActor
final class WindowDragMonitor {
    let tracker: WindowDragTracker
    let watchesModifiers: Bool
    private let source: any MouseEventSource
    private let escape: @MainActor (@escaping @MainActor () -> Void) -> InputSubscription?
    private var monitor: AnyObject?
    private var escapeToken: InputSubscription?
    private var watchdog: Task<Void, Never>?
    let watchdogInterval: Duration

    init(tracker: WindowDragTracker, watchesModifiers: Bool, source: any MouseEventSource,
         escape: @escaping @MainActor (@escaping @MainActor () -> Void) -> InputSubscription?,
         watchdogInterval: Duration = .milliseconds(250)) {
        self.tracker = tracker
        self.watchesModifiers = watchesModifiers
        self.source = source
        self.escape = escape
        self.watchdogInterval = watchdogInterval
    }

    var running: Bool { monitor != nil }
    var watchingEscape: Bool { escapeToken != nil }
    var watchingRelease: Bool { watchdog != nil }

    func start() {
        guard monitor == nil else { return }
        tracker.onChange = { [weak self] in self?.sync() }
        var kinds: MouseEventKinds = [.down, .dragged, .up]
        if watchesModifiers { kinds.insert(.modifiers) }
        monitor = source.install(kinds) { [weak self] event in self?.handle(event) }
    }

    func stop() {
        if let monitor { source.remove(monitor) }
        monitor = nil
        tracker.onChange = nil
        tracker.reset()
        stopWatchdog()
        escapeToken?.cancel()
        escapeToken = nil
    }

    func handle(_ event: MouseEvent) {
        switch event.kind {
        case .down:
            tracker.mouseDown(at: event.point, time: event.time)
        case .dragged:
            tracker.dragged(to: event.point, time: event.time)
            if watchesModifiers { tracker.modifiersChanged(shift: event.shift, option: event.option) }
        case .up:
            tracker.mouseUp(at: event.point, time: event.time)
        case .modifiers:
            tracker.modifiersChanged(shift: event.shift, option: event.option)
        }
    }

    private func sync() {
        if tracker.wantsRelease { startWatchdog() } else { stopWatchdog() }
        if tracker.wantsEscape {
            guard escapeToken == nil else { return }
            escapeToken = escape { [weak self] in
                self?.escapeToken = nil
                self?.tracker.escape()
            }
        } else {
            escapeToken?.cancel()
            escapeToken = nil
        }
    }

    private func startWatchdog() {
        guard watchdog == nil else { return }
        let interval = watchdogInterval
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                guard self.tracker.wantsRelease else { self.watchdog = nil; return }
                if !self.source.leftButtonDown {
                    self.watchdog = nil
                    self.tracker.mouseUp(at: self.source.pointer, time: ProcessInfo.processInfo.systemUptime)
                    return
                }
            }
        }
    }

    private func stopWatchdog() {
        watchdog?.cancel()
        watchdog = nil
    }
}

/// Reads windows from WindowServer's list, which follows a drag as it happens and never waits on the app: the window
/// under a point and one window's frame. Both run off the main thread. Coordinates are WindowServer's, which are
/// Accessibility's (origin top left of the primary display).
enum WindowServerWindows {
    /// The frontmost normal window under `point`, skipping Frog's own.
    static func window(at point: CGPoint) async -> (DragWindow, CGRect)? {
        let own = ProcessInfo.processInfo.processIdentifier
        return await Task.detached(priority: .userInitiated) { () -> (DragWindow, CGRect)? in
            guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                    as? [[String: Any]] else { return nil }
            return topmost(in: list, at: point, excluding: own)
        }.value
    }

    /// The frame of one window now, or nil when it is gone.
    static func frame(of window: DragWindow) async -> CGRect? {
        await Task.detached(priority: .userInitiated) { () -> CGRect? in
            guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.number)) as? [[String: Any]],
                  let info = list.first else { return nil }
            return bounds(info)
        }.value
    }

    /// The first window of a front-to-back list that is a normal window (layer 0, visible) holding the point.
    nonisolated static func topmost(in list: [[String: Any]], at point: CGPoint, excluding own: pid_t) -> (DragWindow, CGRect)? {
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let frame = bounds(info), frame.contains(point) else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0 { continue }
            // The first window that holds the point is the one under it, whoever owns it.
            guard pid != own else { return nil }
            return (DragWindow(pid: pid, number: number), frame)
        }
        return nil
    }

    nonisolated static func bounds(_ info: [String: Any]) -> CGRect? {
        guard let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: dictionary as CFDictionary) else { return nil }
        return rect
    }
}
