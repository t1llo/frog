public import Foundation
public import FrogPasteboard
import AppKit
import Carbon
import CoreGraphics

/// What reading and replacing a selection asks the Mac besides Accessibility and the pasteboard. The live one asks
/// AppKit (on the main actor, briefly) and Core Graphics (from any thread); tests pass a fake.
public protocol SelectionSystem: Sendable {
    var ownPID: pid_t { get }
    func frontmostApp() async -> SelectionApp?
    /// The window-server number of the app's frontmost normal window.
    func frontWindowID(pid: pid_t) -> UInt32?
    /// Physical modifier keys are down (the shortcut that started the capture is still held).
    func modifiersHeld() -> Bool
    /// A selection is being made right now: the left mouse button or Shift is down.
    func selectionGestureInProgress() -> Bool
    func secureInputEnabled() -> Bool
    /// Counts of key presses, clicks and scrolls since login. A change says the person did something.
    func inputCounters() -> [UInt32]
    func screens() -> ScreenLayout
}

public struct LiveSelectionSystem: SelectionSystem {
    private let paste = LivePasteSystem()

    public init() {}

    public var ownPID: pid_t { ProcessInfo.processInfo.processIdentifier }

    public func frontmostApp() async -> SelectionApp? {
        let found = await MainActor.run { () -> SelectionApp? in
            guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
            return SelectionApp(pid: app.processIdentifier, bundleID: app.bundleIdentifier, name: app.localizedName,
                                bundleURL: app.bundleURL)
        }
        guard var app = found else { return nil }
        // Read from the bundle's files once per app, off the main actor.
        let target = PasteTarget(pid: app.pid, bundleID: app.bundleID, name: app.name, bundleURL: app.bundleURL)
        app.family = PasteStrategySelector.family(bundleID: app.bundleID, traits: paste.traits(of: target))
        return app
    }

    public func frontWindowID(pid: pid_t) -> UInt32? { paste.frontWindowID(pid: pid) }

    public func modifiersHeld() -> Bool {
        // Physical keys, not flags left on synthetic events: shift, control, option, command (both sides).
        [56, 60, 59, 62, 58, 61, 55, 54].contains { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0)) }
    }

    public func selectionGestureInProgress() -> Bool {
        CGEventSource.buttonState(.combinedSessionState, button: .left)
            || CGEventSource.flagsState(.combinedSessionState).contains(.maskShift)
    }

    public func secureInputEnabled() -> Bool { IsSecureEventInputEnabled() }

    public func inputCounters() -> [UInt32] {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel]
            .map { CGEventSource.counterForEventType(.combinedSessionState, eventType: $0) }
    }

    public func screens() -> ScreenLayout {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return ScreenLayout(frames: [], primaryHeight: CGDisplayBounds(CGMainDisplayID()).height)
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        _ = CGGetActiveDisplayList(count, &displays, &count)
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        // Core Graphics bounds run down from the primary display's top; Cocoa's run up from its bottom.
        let frames = displays.prefix(Int(count)).map { display -> CGRect in
            let bounds = CGDisplayBounds(display)
            return CGRect(x: bounds.minX, y: primaryHeight - bounds.maxY, width: bounds.width, height: bounds.height)
        }
        return ScreenLayout(frames: frames, primaryHeight: primaryHeight)
    }
}
