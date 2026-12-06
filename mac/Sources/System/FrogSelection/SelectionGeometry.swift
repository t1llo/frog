public import CoreGraphics
import Foundation

/// The displays, in Cocoa coordinates (origin bottom left of the primary display), read without AppKit so it works
/// off the main actor.
public struct ScreenLayout: Sendable, Equatable {
    /// Each display's frame, Cocoa coordinates.
    public var frames: [CGRect]
    /// The primary display's height: Accessibility's y axis runs down from its top.
    public var primaryHeight: CGFloat

    public init(frames: [CGRect], primaryHeight: CGFloat) {
        self.frames = frames
        self.primaryHeight = primaryHeight
    }

    /// The height of the display that shows most of `rect`, else the primary's.
    public func height(showing rect: CGRect?) -> CGFloat {
        guard let rect else { return primaryHeight }
        let best = frames.max { lhs, rhs in
            let a = lhs.intersection(rect), b = rhs.intersection(rect)
            return a.width * a.height < b.width * b.height
        }
        guard let best, !best.intersection(rect).isNull else { return primaryHeight }
        return best.height
    }
}

/// Accessibility rectangles to Cocoa ones.
public enum AXGeometry {
    /// Larger than any arrangement of displays; apps that report nonsense often report huge values.
    static let largestSide: CGFloat = 100_000

    /// The Cocoa rectangle for an Accessibility rectangle (origin top left of the primary display, y down), or nil
    /// when the app reported an empty, negative, non-finite or absurd size, or a place on no display. A caret's zero
    /// width is kept, since apps report an insertion point that way.
    public static func cocoaRect(_ axRect: CGRect, screens: ScreenLayout) -> CGRect? {
        let values = [axRect.origin.x, axRect.origin.y, axRect.size.width, axRect.size.height, screens.primaryHeight]
        guard values.allSatisfy(\.isFinite) else { return nil }
        // CGRect.width and height standardize negative sizes away, so read the stored size.
        let width = axRect.size.width, height = axRect.size.height
        guard width >= 0, height > 0, width <= largestSide, height <= largestSide else { return nil }
        let rect = CGRect(x: axRect.origin.x, y: screens.primaryHeight - axRect.origin.y - height, width: width, height: height)
        // An empty rectangle intersects nothing, so a caret is tested with a width of one point.
        let probe = CGRect(x: rect.minX, y: rect.minY, width: max(width, 1), height: height)
        guard screens.frames.contains(where: { $0.intersects(probe) }) else { return nil }
        return rect
    }
}

/// Where panels and the bubble go next to a selection.
public enum SelectionAnchor {
    /// The selection's rectangle, or its last character's when the selection is taller than half of its screen (a
    /// panel beside a whole page helps nobody) or reports no rectangle of its own.
    public static func choose(union: CGRect?, last: @autoclosure () -> CGRect?, screenHeight: CGFloat) -> CGRect? {
        if let union, union.height <= screenHeight / 2 { return union }
        return last()
    }

    /// A zero-width line at the right edge of the last character, as tall as the whole selection. Nil without the
    /// last character.
    public static func end(_ last: CGRect?, selection: CGRect?) -> CGRect? {
        guard let last else { return nil }
        let bottom = min(last.minY, selection?.minY ?? last.minY)
        let top = max(last.maxY, selection?.maxY ?? last.maxY)
        return CGRect(x: last.maxX, y: bottom, width: 0, height: top - bottom)
    }
}
