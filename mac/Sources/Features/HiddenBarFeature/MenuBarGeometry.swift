public import AppKit

/// Frog's own helper items in the menu bar, right to left: the arrow, the divider and the optional double divider.
public enum HelperItem: String, CaseIterable, Sendable {
    case toggle, divider, permanentDivider

    /// Stable names, so macOS keeps each helper where it was put across launches. The old app's names, so positions
    /// the person arranged there carry over.
    public var autosaveName: String { "Frog.MenuBarOrganizer.\(rawValue)" }

    /// Width while revealed. Where the system pads every status item itself, the helper gives that much back so it
    /// takes no more room than before.
    public func revealedLength(padding: CGFloat) -> CGFloat {
        self == .toggle ? max(12, 24 - padding) : max(8, 18 - padding)
    }
}

/// One display, as far as the menu bar goes.
public struct MenuBarScreen: Equatable, Sendable {
    public var frame: CGRect
    /// The notch splits the visible strip; the arrow must fit entirely in one side.
    public var menuRegions: [CGRect]

    public init(frame: CGRect, menuRegions: [CGRect]) {
        self.frame = frame
        self.menuRegions = menuRegions
    }

    /// The bar is as tall as the space the screen reserves for it: 30 points on an external display in macOS 26,
    /// more than the status-bar thickness. An auto-hidden bar reserves nothing, so the thickness is the floor.
    public init(frame: CGRect, visibleFrame: CGRect, safeAreaTop: CGFloat, thickness: CGFloat, notchSides: (CGRect, CGRect)?) {
        let height = max(thickness, safeAreaTop, frame.maxY - visibleFrame.maxY)
        let band = CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
        self.init(frame: frame, menuRegions: notchSides.map { [$0.0, $0.1] } ?? [band])
    }

    public func menuBarContains(_ point: CGPoint, thickness: CGFloat) -> Bool {
        point.x >= frame.minX && point.x <= frame.maxX && point.y <= frame.maxY &&
            point.y >= frame.maxY - max(thickness, menuRegions.map(\.height).max() ?? 0)
    }
}

/// What the hidden bar needs to know about the Mac at one moment. Read fresh on every tick; tests make their own.
public struct MenuBarEnvironment: Sendable {
    public var screens: [MenuBarScreen]
    public var pointerInMenuBar = false
    public var mouseDown = false
    /// The name of another menu-bar organizer that is running (Hidden Bar, Ice, Bartender), which would fight Frog's.
    public var competingOrganizer: String?
    /// Whether growing a status item's length still pushes the items left of it out of sight.
    public var supportsLengthTechnique = true
    /// What the system adds around each status item's own length.
    public var statusItemPadding: CGFloat = 0

    public init(screens: [MenuBarScreen], pointerInMenuBar: Bool = false, mouseDown: Bool = false,
                competingOrganizer: String? = nil, supportsLengthTechnique: Bool = true, statusItemPadding: CGFloat = 0) {
        self.screens = screens
        self.pointerInMenuBar = pointerInMenuBar
        self.mouseDown = mouseDown
        self.competingOrganizer = competingOrganizer
        self.supportsLengthTechnique = supportsLengthTechnique
        self.statusItemPadding = statusItemPadding
    }

    /// macOS 26 surrounds every status item with 8 points on each side.
    public static let systemStatusItemPadding: CGFloat =
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? 16 : 0

    /// The length that pushes everything left of a divider off every display: twice the widest screen, bounded.
    public var collapsedLength: CGFloat {
        min(10_000, max(500, (screens.map(\.frame.width).max() ?? 2500) * 2))
    }

    /// Other organizers by bundle identifier. Two of them inflating spacers in one bar hide each other's arrows.
    static let competitors: [(bundleID: String, name: String)] = [
        ("com.dwarvesv.minimalbar", "Hidden Bar"),
        ("com.jordanbaird.Ice", "Ice"),
        ("com.surteesstudios.Bartender", "Bartender"),
    ]

    /// The old app found macOS 27's menu bar without the public spacing technique and left the bar alone there.
    static var lengthTechniqueSupported: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27
    }

    @MainActor
    static func live() -> Self {
        let pointer = NSEvent.mouseLocation
        let thickness = NSStatusBar.system.thickness
        let screens = NSScreen.screens.map { screen in
            var notchSides: (CGRect, CGRect)?
            if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea { notchSides = (left, right) }
            return MenuBarScreen(frame: screen.frame, visibleFrame: screen.visibleFrame, safeAreaTop: screen.safeAreaInsets.top,
                                 thickness: thickness, notchSides: notchSides)
        }
        // One LaunchServices query per competitor, not one round trip per running app.
        let competitor = competitors.first {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty
        }?.name
        return Self(screens: screens, pointerInMenuBar: screens.contains { $0.menuBarContains(pointer, thickness: thickness) },
                    mouseDown: NSEvent.pressedMouseButtons != 0, competingOrganizer: competitor,
                    supportsLengthTechnique: lengthTechniqueSupported, statusItemPadding: systemStatusItemPadding)
    }
}
