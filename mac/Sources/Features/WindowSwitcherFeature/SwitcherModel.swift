public import AppKit
public import FrogWindows
import Observation

/// One row as the panel draws it: only what it shows, so a window moving or resizing redraws nothing.
public struct SwitcherRow: Identifiable, Equatable, Sendable {
    public var id: WindowID
    public var pid: pid_t
    public var title: String
    public var appName: String
    public var isMinimized: Bool
    public var isAppHidden: Bool
    public var isOnOtherSpace: Bool

    public init(id: WindowID, pid: pid_t, title: String, appName: String, isMinimized: Bool = false,
                isAppHidden: Bool = false, isOnOtherSpace: Bool = false) {
        self.id = id; self.pid = pid; self.title = title; self.appName = appName
        self.isMinimized = isMinimized; self.isAppHidden = isAppHidden; self.isOnOtherSpace = isOnOtherSpace
    }

    public init(_ window: WindowInfo) {
        self.init(id: window.id, pid: window.pid, title: window.displayTitle, appName: window.appName,
                  isMinimized: window.isMinimized, isAppHidden: window.isAppHidden, isOnOtherSpace: !window.isOnCurrentSpace)
    }

    /// The window's state in words, so the markers need no legend: minimized first, then hidden, then elsewhere.
    public var badge: (title: String, symbol: String)? {
        if isMinimized { return ("Minimized", "arrow.down.right.and.arrow.up.left") }
        if isAppHidden { return ("Hidden", "eye.slash") }
        if isOnOtherSpace { return ("Other desktop", "rectangle.on.rectangle") }
        return nil
    }
}

/// One of the selected window's actions, listed over the footer by ⌘K.
public struct SwitcherRowAction: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case switchToWindow
        case copyTitle
        case hideApp
    }

    public let title: String
    public let keys: String
    public let kind: Kind

    public init(title: String, keys: String, kind: Kind) {
        self.title = title
        self.keys = keys
        self.kind = kind
    }
}

/// What the panel shows. The controller writes it; the panel's views read only the properties they draw.
@MainActor
@Observable
public final class SwitcherModel {
    public enum Mode: Sendable { case held, list }

    public var mode: Mode = .held
    public var rows: [SwitcherRow] = []
    public var selected: WindowID?
    public var query = ""
    public var isLoading = false
    /// Some app did not answer: its windows are the ones last read.
    public var isComplete = true
    /// Accessibility is off, so no window can be read.
    public var needsAccessibility = false
    public var icons: [pid_t: NSImage] = [:]
    /// The pointer moved the selection: the list must not scroll under it.
    public var selectionFromPointer = false
    /// Why the last switch failed, for the settings page.
    public var problem: String?
    /// The selected row's actions, listed over the footer by ⌘K.
    public var actionsShown = false
    public var actionSelection = 0

    public var selectedRow: SwitcherRow? { rows.first { $0.id == selected } }

    public var selectedActions: [SwitcherRowAction] {
        guard selectedRow != nil else { return [] }
        return [
            SwitcherRowAction(title: "Switch to window", keys: "↩", kind: .switchToWindow),
            SwitcherRowAction(title: "Copy window title", keys: "⌘C", kind: .copyTitle),
            SwitcherRowAction(title: "Hide app", keys: "⌘H", kind: .hideApp),
        ]
    }

    @ObservationIgnored var onChoose: (WindowID) -> Void = { _ in }
    @ObservationIgnored var onHover: (WindowID) -> Void = { _ in }
    @ObservationIgnored var onQuery: (String) -> Void = { _ in }
    @ObservationIgnored var onStep: (Bool) -> Void = { _ in }
    @ObservationIgnored var onCommit: () -> Void = {}
    @ObservationIgnored var onCancel: () -> Void = {}
    @ObservationIgnored var onToggleActions: () -> Void = {}
    @ObservationIgnored var onMoveAction: (Int) -> Void = { _ in }
    @ObservationIgnored var onRunAction: (SwitcherRowAction.Kind) -> Void = { _ in }

    public init() {}

    /// Sets a property only when its value changes, so an equal write invalidates nothing.
    func set<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<SwitcherModel, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }
}
