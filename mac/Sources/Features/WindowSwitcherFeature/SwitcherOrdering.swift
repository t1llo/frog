public import Foundation
public import FrogWindows

/// Which windows the switcher lists, beside the ones on the current Desktop.
public struct SwitcherInclusion: Sendable, Equatable {
    public var minimized: Bool
    public var otherSpaces: Bool
    public var hiddenApps: Bool

    public init(minimized: Bool = true, otherSpaces: Bool = true, hiddenApps: Bool = true) {
        self.minimized = minimized; self.otherSpaces = otherSpaces; self.hiddenApps = hiddenApps
    }

    public func includes(_ window: WindowInfo) -> Bool {
        if window.isMinimized && !minimized { return false }
        if !window.isOnCurrentSpace && !otherSpaces { return false }
        if window.isAppHidden && !hiddenApps { return false }
        return true
    }
}

/// The list a session opens on, frozen while it is open.
public struct SwitcherList: Sendable, Equatable {
    /// The window in front first, then most recently used.
    public var windows: [WindowInfo]
    /// The window in front, which the selection starts after.
    public var current: WindowID?
    /// False when some app did not answer: its windows are the ones last read.
    public var isComplete: Bool

    public init(windows: [WindowInfo], current: WindowID?, isComplete: Bool = true) {
        self.windows = windows; self.current = current; self.isComplete = isComplete
    }

    public static let empty = SwitcherList(windows: [], current: nil)
}

public enum SwitcherOrdering {
    /// Orders a snapshot for a session. `frontPID` is the app taken to be in front: the one the switcher last asked
    /// for when macOS has not reported it yet, else the one reported. `chosen` is the window the switcher last brought
    /// forward, which leads its app even before its focus is recorded, so a quick second press goes back to the
    /// window before it rather than to another window of the same app.
    public static func list(_ snapshot: WindowListSnapshot, include: SwitcherInclusion, frontPID: pid_t?,
                            chosen: WindowID? = nil) -> SwitcherList {
        var seen = Set<WindowID>()
        var windows = snapshot.windows.filter { seen.insert($0.id).inserted }
        let front: WindowInfo? = frontPID.flatMap { pid in
            windows.first { $0.id == chosen && $0.pid == pid }
                ?? windows.first { $0.id == snapshot.focused && $0.pid == pid }
                ?? windows.first { $0.pid == pid && !$0.isMinimized && $0.isOnCurrentSpace && !$0.isAppHidden }
        }
        windows = windows.filter { $0.id == front?.id || include.includes($0) }
        if let front, let index = windows.firstIndex(where: { $0.id == front.id }), index > 0 {
            windows.remove(at: index)
            windows.insert(front, at: 0)
        }
        return SwitcherList(windows: windows, current: front?.id, isComplete: snapshot.isComplete)
    }
}
