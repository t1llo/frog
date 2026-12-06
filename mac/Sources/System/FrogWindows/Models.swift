public import CoreGraphics
public import Foundation

/// A window's identity for as long as it exists. It survives title changes, moves, its app replacing the
/// Accessibility element (some apps do when a Space becomes visible) and a scan that misses it for a moment.
public struct WindowID: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static func < (left: WindowID, right: WindowID) -> Bool { left.rawValue < right.rawValue }
    public var description: String { "w\(rawValue)" }
}

/// A running app a person can switch to: a regular app from an `.app` bundle.
public struct RunningApp: Sendable, Equatable, Identifiable {
    public var pid: pid_t
    public var name: String
    public var bundleID: String?
    public var bundleURL: URL?
    public var isHidden: Bool
    public var id: pid_t { pid }

    public init(pid: pid_t, name: String, bundleID: String? = nil, bundleURL: URL? = nil, isHidden: Bool = false) {
        self.pid = pid; self.name = name; self.bundleID = bundleID; self.bundleURL = bundleURL; self.isHidden = isHidden
    }

    /// Widgets, XPC services, agents and helpers are not apps to switch to.
    public static func isSwitchable(regular: Bool, terminated: Bool, bundleURL: URL?) -> Bool {
        regular && !terminated && bundleURL?.pathExtension == "app"
    }
}

/// One window as the switcher and window management see it. A finished value: reading it costs nothing.
public struct WindowInfo: Sendable, Equatable, Identifiable {
    public var id: WindowID
    public var pid: pid_t
    /// WindowServer's number (`CGWindowID`), when known.
    public var number: UInt32?
    public var appName: String
    public var bundleID: String?
    /// The title, trimmed; empty when the window has none.
    public var title: String
    /// Accessibility coordinates (origin top left of the primary display); nil when unknown.
    public var frame: CGRect?
    public var isMinimized: Bool
    public var isFullScreen: Bool
    /// Its app is hidden.
    public var isAppHidden: Bool
    /// False for a window parked on another Desktop (Space).
    public var isOnCurrentSpace: Bool

    public init(id: WindowID, pid: pid_t, number: UInt32? = nil, appName: String, bundleID: String? = nil,
                title: String = "", frame: CGRect? = nil, isMinimized: Bool = false, isFullScreen: Bool = false,
                isAppHidden: Bool = false, isOnCurrentSpace: Bool = true) {
        self.id = id; self.pid = pid; self.number = number; self.appName = appName; self.bundleID = bundleID
        self.title = title; self.frame = frame; self.isMinimized = isMinimized; self.isFullScreen = isFullScreen
        self.isAppHidden = isAppHidden; self.isOnCurrentSpace = isOnCurrentSpace
    }

    /// The title to show: the window's own, else a stand-in.
    public var displayTitle: String {
        if !title.isEmpty { return title }
        return isOnCurrentSpace ? "Untitled window" : "Window on another Desktop"
    }
}

/// The window list at one moment, most recently used first. Built off the main thread and handed over whole.
public struct WindowListSnapshot: Sendable, Equatable {
    /// Most recently focused first; windows never focused while Frog ran follow in front-to-back order.
    public var windows: [WindowInfo]
    /// The focused window of the frontmost app, when known.
    public var focused: WindowID?
    /// The frontmost app other than Frog.
    public var frontPID: pid_t?
    /// Goes up with every change.
    public var generation: UInt64
    /// False when some app did not answer: its windows are the ones last read, for up to 30 s.
    public var isComplete: Bool
    /// False until the first scan finished (or when Accessibility is not allowed).
    public var isReady: Bool

    public init(windows: [WindowInfo] = [], focused: WindowID? = nil, frontPID: pid_t? = nil, generation: UInt64 = 0,
                isComplete: Bool = true, isReady: Bool = false) {
        self.windows = windows; self.focused = focused; self.frontPID = frontPID; self.generation = generation
        self.isComplete = isComplete; self.isReady = isReady
    }

    public static let empty = WindowListSnapshot()

    public func window(_ id: WindowID) -> WindowInfo? { windows.first { $0.id == id } }
}

/// One display in Accessibility coordinates (origin top left of the primary display).
public struct DisplayInfo: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var frame: CGRect
    /// Without the menu bar and the Dock.
    public var visibleFrame: CGRect

    public init(id: String, name: String, frame: CGRect, visibleFrame: CGRect) {
        self.id = id; self.name = name; self.frame = frame; self.visibleFrame = visibleFrame
    }

    /// Names a display the same way on every Mac it is plugged into, without its serial number.
    public var signature: String { "\(name) \(Int(frame.width))×\(Int(frame.height))" }

    /// Left to right, and top to bottom where displays share a left edge. Every list of displays windows move
    /// between is in this order.
    public static func ordered(_ displays: [DisplayInfo]) -> [DisplayInfo] {
        displays.sorted { left, right in
            if left.visibleFrame.minX == right.visibleFrame.minX { return left.visibleFrame.minY < right.visibleFrame.minY }
            return left.visibleFrame.minX < right.visibleFrame.minX
        }
    }
}

/// What a window allows, read before moving it.
public struct WindowState: Sendable, Equatable {
    public var fullScreen: Bool
    public var minimized: Bool
    public var movable: Bool
    public var resizable: Bool
    public init(fullScreen: Bool = false, minimized: Bool = false, movable: Bool = true, resizable: Bool = true) {
        self.fullScreen = fullScreen; self.minimized = minimized; self.movable = movable; self.resizable = resizable
    }
}

/// Why a window action did not happen, in words a person can act on.
public enum WindowError: Error, Sendable, Equatable, CustomStringConvertible {
    case notTrusted
    case noWindow
    case windowGone
    case fullScreen
    case notMovable
    case notResizable
    case noFrame
    case noPreviousFrame
    case appNotResponding
    case failed

    public var description: String {
        switch self {
        case .notTrusted: "Allow Accessibility in Settings → Permissions to move windows."
        case .noWindow: "There is no focused window."
        case .windowGone: "That window closed."
        case .fullScreen: "Exit full screen before moving or resizing this window."
        case .notMovable: "This window does not allow its position to be changed."
        case .notResizable: "This window does not allow resizing."
        case .noFrame: "macOS could not read this window's size or display."
        case .noPreviousFrame: "There is no previous size for this window yet."
        case .appNotResponding: "The app is not responding."
        case .failed: "macOS could not apply this window action. The app may not support it."
        }
    }
}
