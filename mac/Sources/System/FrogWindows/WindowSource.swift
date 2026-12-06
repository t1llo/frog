public import CoreGraphics
import Foundation

/// One window as the source read it.
public struct SourceWindow<Handle: Hashable & Sendable>: Sendable {
    public var handle: Handle
    public var number: UInt32?
    public var title: String?
    public var frame: CGRect?
    public var minimized: Bool
    public var fullScreen: Bool
    /// A window to switch to: a standard window, not a palette or Frog's own panel.
    public var isSwitchable: Bool

    public init(handle: Handle, number: UInt32? = nil, title: String? = nil, frame: CGRect? = nil,
                minimized: Bool = false, fullScreen: Bool = false, isSwitchable: Bool = true) {
        self.handle = handle; self.number = number; self.title = title; self.frame = frame
        self.minimized = minimized; self.fullScreen = fullScreen; self.isSwitchable = isSwitchable
    }
}

/// An app's windows as one read found them; `complete` false when the app stopped answering partway.
public struct SourceWindowList<Handle: Hashable & Sendable>: Sendable {
    public var windows: [SourceWindow<Handle>]
    public var complete: Bool
    public init(windows: [SourceWindow<Handle>], complete: Bool = true) { self.windows = windows; self.complete = complete }
}

/// One window as WindowServer lists it (`CGWindowListCopyWindowInfo`).
public struct ServerWindow: Sendable, Equatable {
    public var number: UInt32
    public var pid: pid_t
    public var title: String?
    public var bounds: CGRect
    public init(number: UInt32, pid: pid_t, title: String? = nil, bounds: CGRect = .zero) {
        self.number = number; self.pid = pid; self.title = title; self.bounds = bounds
    }
}

/// The answer to reading one window.
public enum SourceReading<Handle: Hashable & Sendable>: Sendable {
    case window(SourceWindow<Handle>)
    /// The window closed.
    case gone
    /// Its app did not answer; nothing is known.
    case noAnswer
}

/// Something changed that the window list follows.
public enum WindowSourceEvent<Handle: Hashable & Sendable>: Sendable {
    case appLaunched(RunningApp)
    case appTerminated(pid_t)
    case appActivated(pid_t)
    case appHidden(pid_t)
    case appShown(pid_t)
    /// The Desktop changed, or the Mac woke: windows on the visible Spaces are different.
    case spaceChanged
    case windowCreated(pid_t, Handle)
    case windowDestroyed(pid_t, Handle)
    /// Moved, resized, retitled, minimized or restored.
    case windowChanged(pid_t, Handle)
    /// The app's focused or main window changed.
    case focusChanged(pid_t)
}

/// Where the window list comes from. The live source (`AXWindowSource`) reads Accessibility, NSWorkspace and
/// WindowServer; tests use a fake.
public protocol WindowSource: Sendable {
    associatedtype Handle: Hashable & Sendable

    var isTrusted: Bool { get }
    /// Every change, for as long as the source lives.
    var events: AsyncStream<WindowSourceEvent<Handle>> { get }
    func runningApps() async -> [RunningApp]
    func frontmostPID() async -> pid_t?
    /// Nil when the app did not answer at all.
    func windows(of pid: pid_t) async -> SourceWindowList<Handle>?
    func describe(_ handle: Handle, pid: pid_t) async -> SourceReading<Handle>
    func focusedWindow(of pid: pid_t) async -> Handle?
    /// On-screen windows, front to back.
    func stack() async -> [ServerWindow]
    /// Windows of `owners` parked on Desktops not in sight, leaving out the `known` numbers.
    func offSpaceWindows(owners: Set<pid_t>, known: Set<UInt32>) async -> [ServerWindow]
    func isUnresponsive(_ pid: pid_t) -> Bool
    func watch(pid: pid_t) async
    func unwatch(pid: pid_t) async
    func watch(window: Handle, pid: pid_t) async
    func unwatch(window: Handle, pid: pid_t) async
}
