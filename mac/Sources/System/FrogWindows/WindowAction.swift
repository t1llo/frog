public import CoreGraphics

/// Everything window management can do to a window.
public enum WindowAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case maximize, minimize, center, restore, nextDisplay, previousDisplay, toggleFullScreen
    case leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds
    case centeredSmall, centeredMedium, centeredLarge

    public var id: String { rawValue }

    /// The layout's one name, the same everywhere it is shown.
    public var title: String {
        switch self {
        case .leftHalf: "Left half"
        case .rightHalf: "Right half"
        case .topHalf: "Top half"
        case .bottomHalf: "Bottom half"
        case .topLeft: "Top left"
        case .topRight: "Top right"
        case .bottomLeft: "Bottom left"
        case .bottomRight: "Bottom right"
        case .maximize: "Maximize"
        case .minimize: "Minimize"
        case .center: "Center"
        case .restore: "Restore"
        case .nextDisplay: "Next display"
        case .previousDisplay: "Previous display"
        case .toggleFullScreen: "Full screen"
        case .leftThird: "Left third"
        case .centerThird: "Center third"
        case .rightThird: "Right third"
        case .leftTwoThirds: "Left two-thirds"
        case .rightTwoThirds: "Right two-thirds"
        case .centeredSmall: "Centered 50%"
        case .centeredMedium: "Centered 70%"
        case .centeredLarge: "Centered 90%"
        }
    }

    /// Other words search should find the layout by.
    public var keywords: [String] {
        switch self {
        case .topLeft, .topRight, .bottomLeft, .bottomRight: ["quarter"]
        case .maximize: ["fill", "display"]
        case .restore: ["previous size", "undo"]
        case .nextDisplay, .previousDisplay: ["move", "screen", "display"]
        case .toggleFullScreen: ["toggle"]
        case .leftTwoThirds, .rightTwoThirds: ["⅔"]
        case .centeredSmall: ["small"]
        case .centeredMedium: ["medium"]
        case .centeredLarge: ["large"]
        default: []
        }
    }

    /// An SF Symbol for the layout.
    public var symbol: String {
        switch self {
        case .leftHalf: "rectangle.lefthalf.filled"
        case .rightHalf: "rectangle.righthalf.filled"
        case .topHalf: "rectangle.tophalf.filled"
        case .bottomHalf: "rectangle.bottomhalf.filled"
        case .topLeft: "rectangle.inset.topleft.filled"
        case .topRight: "rectangle.inset.topright.filled"
        case .bottomLeft: "rectangle.inset.bottomleft.filled"
        case .bottomRight: "rectangle.inset.bottomright.filled"
        case .maximize: "rectangle.inset.filled"
        case .minimize: "minus.rectangle"
        case .center, .centeredSmall, .centeredMedium, .centeredLarge: "rectangle.center.inset.filled"
        case .restore: "arrow.uturn.backward"
        case .nextDisplay: "rectangle.righthalf.inset.filled.arrow.right"
        case .previousDisplay: "rectangle.lefthalf.inset.filled.arrow.left"
        case .toggleFullScreen: "arrow.up.left.and.arrow.down.right"
        case .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds: "rectangle.split.3x1"
        }
    }
}

/// How layouts use a display: room kept free for Stage Manager's strip, space around and between tiles, thirds
/// along a tall display and half sizes that cycle. The default changes nothing.
public struct WindowLayoutOptions: Equatable, Sendable, Codable {
    /// Space around the usable area and between tiles that meet inside it, in points.
    public var gap: CGFloat = 0
    /// Thirds run top to bottom on a display taller than wide.
    public var portraitThirds = false
    /// Kept free on the left of every display, where Stage Manager shows its strip.
    public var leadingInset: CGFloat = 0
    /// A half shortcut pressed again cycles the window through ½, ⅔ and ⅓.
    public var cycleSizes = false

    public static let plain = Self()
    /// The width of Stage Manager's strip of recent apps.
    public static let stageManagerInset: CGFloat = 190

    public init(gap: CGFloat = 0, portraitThirds: Bool = false, leadingInset: CGFloat = 0, cycleSizes: Bool = false) {
        self.gap = gap; self.portraitThirds = portraitThirds; self.leadingInset = leadingInset; self.cycleSizes = cycleSizes
    }

    /// The part of a display's visible frame layouts fill: without the leading inset, then without the gap on every
    /// side. Each is kept to a share of the display, so a narrow or short display still has room for a window.
    public func usableArea(_ visibleFrame: CGRect) -> CGRect {
        guard leadingInset > 0 || gap > 0 else { return visibleFrame }
        var area = visibleFrame
        let inset = min(max(0, leadingInset), area.width / 2)
        area.origin.x += inset
        area.size.width -= inset
        let space = min(max(0, gap), area.width / 4, area.height / 4)
        return area.insetBy(dx: space, dy: space)
    }

    /// A tile with half the gap taken from every edge that lies inside the area, so tiles that meet are one gap
    /// apart and tiles at the edge keep the area's own margin.
    public func spaced(_ tile: CGRect, in area: CGRect) -> CGRect {
        guard gap > 0 else { return tile }
        let half = gap / 2
        let minX = tile.minX + (abs(tile.minX - area.minX) <= 1 ? 0 : half)
        let maxX = tile.maxX - (abs(tile.maxX - area.maxX) <= 1 ? 0 : half)
        let minY = tile.minY + (abs(tile.minY - area.minY) <= 1 ? 0 : half)
        let maxY = tile.maxY - (abs(tile.maxY - area.maxY) <= 1 ? 0 : half)
        return CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
    }
}

/// The sizes a half steps through when pressed again on a window still where Frog put it: the width for left and
/// right, the height for top and bottom.
public enum WindowSizeCycle {
    public static let fractions: [CGFloat] = [1 / 2, 2 / 3, 1 / 3]

    public static func cycles(_ action: WindowAction) -> Bool {
        [.leftHalf, .rightHalf, .topHalf, .bottomHalf].contains(action)
    }

    public static func next(after step: Int) -> Int { (max(0, step) + 1) % fractions.count }
}
