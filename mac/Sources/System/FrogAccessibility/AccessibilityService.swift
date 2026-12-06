public import ApplicationServices
import Foundation

/// Every Accessibility call Frog makes on other apps. The live service (`LiveAccessibilityService`) runs each call on
/// its own thread, never the main thread, bounds each by a messaging timeout, and skips apps that timed out recently.
///
/// Reads respect the per-app circuit breaker and throw `.unresponsive` for a skipped app. Writes and actions are
/// what the person asked for (move this window, raise that one), so they always go through, still bounded by the
/// timeout. Every method throws only `AccessibilityError`.
public protocol AccessibilityService: Sendable {
    /// Whether Frog may use Accessibility now. Cheap.
    var isTrusted: Bool { get }
    /// The application element of `pid`. Creating it sends nothing to the app.
    func application(_ pid: pid_t) -> AXElement
    /// The system-wide element, to ask which app or element has keyboard focus.
    func systemWide() -> AXElement
    /// Whether `pid` timed out recently and is skipped by reads. For ordering work so that answering apps go first.
    func isUnresponsive(_ pid: pid_t) -> Bool

    func read<Value>(_ attribute: AXAttribute<Value>, of element: AXElement) async throws(AccessibilityError) -> Value
    func read<Parameter, Value>(_ attribute: AXParameterizedAttribute<Parameter, Value>, _ parameter: Parameter,
                                of element: AXElement) async throws(AccessibilityError) -> Value
    func write<Value>(_ attribute: AXAttribute<Value>, _ value: Value, of element: AXElement) async throws(AccessibilityError)
    func isSettable<Value>(_ attribute: AXAttribute<Value>, of element: AXElement) async throws(AccessibilityError) -> Bool
    func perform(_ action: AXAction, on element: AXElement) async throws(AccessibilityError)

    /// A window's position and size, read together. Accessibility coordinates: origin top left of the primary display.
    func frame(of window: AXElement) async throws(AccessibilityError) -> CGRect
    /// Moves a window: position, then size when `resize`, then position again. Position first permits moving from a
    /// smaller display; repeating it handles apps that adjust the size. Switches Chromium's enhanced interface off
    /// for the move (and back on after), since with it on those apps animate and settle at another size.
    func setFrame(_ frame: CGRect, of window: AXElement, resize: Bool) async throws(AccessibilityError)
    /// What a window is, in one round trip.
    func windowInfo(of window: AXElement) async throws(AccessibilityError) -> AXWindowInfo
    /// Every window of an app with its info. Stops at the first window that times out (the app's windows share one
    /// connection, so the rest would time out too) and returns what it read, with `complete` false.
    func windows(of pid: pid_t) async throws(AccessibilityError) -> AXWindowList
    /// WindowServer's number for a window (`CGWindowID`), which stays the same while the window exists.
    func windowNumber(of window: AXElement) async -> UInt32?
    /// The window of `pid` with WindowServer number `number`, if Accessibility lists it now.
    func window(of pid: pid_t, number: UInt32) async throws(AccessibilityError) -> AXElement?

    /// Starts observing an app. Add elements to watch with `watch`; events arrive on `events` until the
    /// observation is cancelled or the stream is dropped.
    func observe(pid: pid_t) async throws(AccessibilityError) -> AXObservation
    /// Watches `element` for `notifications`. Notifications the element does not support are skipped.
    func watch(_ element: AXElement, for notifications: [AXNotification], in observation: AXObservation) async throws(AccessibilityError)
    /// Stops watching `element` (a window that closed, say).
    func unwatch(_ element: AXElement, in observation: AXObservation) async
    func cancel(_ observation: AXObservation) async

    /// Switches an app's full accessibility mode (`AXManualAccessibility` and `AXEnhancedUserInterface`) off. See
    /// `ChromiumAccessibility`: Frog never switches it on.
    func resetAccessibilityMode(pid: pid_t) async
}

/// What a window is, read in one round trip.
public struct AXWindowInfo: Sendable, Equatable {
    public var element: AXElement
    /// WindowServer's number for the window, when it lends one.
    public var number: UInt32?
    public var role: String?
    public var subrole: String?
    public var identifier: String?
    public var title: String?
    public var minimized: Bool
    public var fullScreen: Bool
    public var main: Bool
    /// Nil when the app did not report a usable position and size.
    public var frame: CGRect?

    public init(element: AXElement, number: UInt32? = nil, role: String? = kAXWindowRole, subrole: String? = nil,
                identifier: String? = nil, title: String? = nil, minimized: Bool = false, fullScreen: Bool = false,
                main: Bool = false, frame: CGRect? = nil) {
        self.element = element; self.number = number; self.role = role; self.subrole = subrole
        self.identifier = identifier; self.title = title; self.minimized = minimized; self.fullScreen = fullScreen
        self.main = main; self.frame = frame
    }

    public var pid: pid_t { element.pid }

    /// A standard or dialog window a person would switch to: not a palette, sheet-less floating panel or tooltip.
    public var isStandardWindow: Bool {
        role == kAXWindowRole && !["AXFloatingWindow", "AXSystemFloatingWindow", "AXSystemDialog"].contains(subrole ?? "")
    }
}

/// An app's windows as one read found them.
public struct AXWindowList: Sendable, Equatable {
    public var windows: [AXWindowInfo]
    /// False when the app stopped answering partway: windows not listed may still exist.
    public var complete: Bool
    public init(windows: [AXWindowInfo], complete: Bool) { self.windows = windows; self.complete = complete }
}

/// One Accessibility notification.
public struct AXEvent: Sendable {
    public var notification: AXNotification
    /// The element it is about: the new window for `windowCreated`, the closed one for `elementDestroyed`.
    public var element: AXElement
    public var pid: pid_t
    public init(notification: AXNotification, element: AXElement, pid: pid_t) {
        self.notification = notification; self.element = element; self.pid = pid
    }
}

/// An observer on one app. Its events arrive on the Accessibility thread and are delivered through `events`.
public final class AXObservation: Sendable, Hashable {
    public let id: UInt64
    public let pid: pid_t
    public let events: AsyncStream<AXEvent>

    public init(id: UInt64, pid: pid_t, events: AsyncStream<AXEvent>) {
        self.id = id; self.pid = pid; self.events = events
    }

    public static func == (left: AXObservation, right: AXObservation) -> Bool { left.id == right.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension AccessibilityService {
    /// A read that treats "not there" (no value, unsupported) as nil and throws the rest.
    public func value<Value>(_ attribute: AXAttribute<Value>, of element: AXElement) async throws(AccessibilityError) -> Value? {
        do throws(AccessibilityError) {
            return try await read(attribute, of: element)
        } catch {
            if error.isAbsent { return nil }
            throw error
        }
    }

    /// The app's focused window, else its main window.
    public func focusedWindow(of pid: pid_t) async throws(AccessibilityError) -> AXElement? {
        let app = application(pid)
        if let window = try await value(.focusedWindow, of: app) { return window }
        return try await value(.mainWindow, of: app)
    }

    /// The app that has keyboard focus, by pid.
    public func focusedApplicationPID() async throws(AccessibilityError) -> pid_t? {
        try await value(.focusedApplication, of: systemWide())?.pid
    }
}
