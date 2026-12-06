public import CoreGraphics

/// Places the floating answer panel next to a text selection, near the pointer, or centred on the display.
/// Every value is in Cocoa screen coordinates: origin at the bottom left of the primary display, y growing upwards.
public enum ExplainPanelPlacement {
    public static let width: CGFloat = 360
    public static let tallest: CGFloat = 480
    public static let defaultHeight: CGFloat = 200

    public struct Result: Equatable, Sendable {
        public var frame: CGRect
        /// The panel sits above its anchor rather than below it.
        public var above: Bool
        /// The visible frame of the display the panel is on.
        public var screen: CGRect

        public init(frame: CGRect, above: Bool, screen: CGRect) {
            self.frame = frame
            self.above = above
            self.screen = screen
        }
    }

    /// Below `anchor` when it fits, else above it, else on the side with more room.
    /// Without `anchor`, opens just below and to the right of `pointer`, or centred on the screen if `pointer` is nil.
    /// Always clamped inside the chosen display's visible frame with `margin`.
    public static func place(size: CGSize, anchor: CGRect?, pointer: CGPoint?, screens: [CGRect],
                             gap: CGFloat = 8, margin: CGFloat = 8) -> Result {
        if anchor == nil, pointer == nil {
            let screen = screens.first ?? .zero
            let origin = CGPoint(x: (screen.midX - size.width / 2).rounded(),
                                 y: (screen.midY - size.height / 2).rounded())
            let frame = CGRect(origin: origin, size: size)
            return Result(frame: clamp(frame, in: screen, margin: margin), above: false, screen: screen)
        }
        let resolvedPointer = pointer ?? .zero
        let resolvedAnchor = anchor ?? pointerAnchor(resolvedPointer)
        let screen = visibleFrame(for: resolvedAnchor, pointer: pointer, screens: screens)
        let belowY = resolvedAnchor.minY - gap - size.height
        let aboveY = resolvedAnchor.maxY + gap
        let roomBelow = belowY - (screen.minY + margin)
        let roomAbove = (screen.maxY - margin) - (aboveY + size.height)
        let above = roomBelow < 0 && (roomAbove >= 0 || roomAbove > roomBelow)
        let frame = CGRect(x: resolvedAnchor.minX, y: above ? aboveY : belowY, width: size.width, height: size.height)
        return Result(frame: clamp(frame, in: screen, margin: margin), above: above, screen: screen)
    }

    /// The tallest panel that fits above or below the anchor without covering it, on the display `place` picks.
    public static func room(anchor: CGRect?, pointer: CGPoint?, screens: [CGRect], gap: CGFloat = 8,
                            margin: CGFloat = 8) -> CGFloat {
        let resolvedAnchor: CGRect
        if let anchor {
            resolvedAnchor = anchor
        } else if let pointer {
            resolvedAnchor = pointerAnchor(pointer)
        } else {
            let screen = screens.first ?? .zero
            return max(0, screen.height - 2 * margin)
        }
        let screen = visibleFrame(for: resolvedAnchor, pointer: pointer, screens: screens)
        let below = resolvedAnchor.minY - gap - (screen.minY + margin)
        let above = (screen.maxY - margin) - (resolvedAnchor.maxY + gap)
        return max(below, above, 0)
    }

    /// A panel whose content changed height: one below its anchor keeps its top edge, one above keeps its bottom edge.
    public static func resized(_ current: Result, height: CGFloat, margin: CGFloat = 8) -> Result {
        var frame = current.frame
        if !current.above { frame.origin.y = current.frame.maxY - height }
        frame.size.height = height
        return Result(frame: clamp(frame, in: current.screen, margin: margin), above: current.above, screen: current.screen)
    }

    /// At most `tallest`, and at most 60% of the display's visible height.
    public static func maxHeight(on screen: CGRect) -> CGFloat {
        guard screen.height > 0 else { return tallest }
        return min(tallest, (screen.height * 0.6).rounded(.down))
    }

    /// Whether the panel was dragged away from its placed frame.
    public static func moved(_ frame: CGRect, from placed: CGRect) -> Bool {
        abs(frame.minX - placed.minX) > 0.5 || abs(frame.minY - placed.minY) > 0.5
    }

    /// Without an anchor, the panel opens just below and to the right of the pointer.
    private static func pointerAnchor(_ pointer: CGPoint) -> CGRect {
        CGRect(x: pointer.x + 12, y: pointer.y - 12, width: 0, height: 0)
    }

    /// The display containing the anchor's middle, else the nearest one, else the pointer's, else the first.
    static func visibleFrame(for anchor: CGRect, pointer: CGPoint?, screens: [CGRect]) -> CGRect {
        let middle = CGPoint(x: anchor.midX, y: anchor.midY)
        if let containing = screens.first(where: { $0.contains(middle) }) { return containing }
        let nearest = screens.map { (screen: $0, distance: distance(from: middle, to: $0)) }
            .filter { $0.distance.isFinite }
            .min { $0.distance < $1.distance }
        if let nearest { return nearest.screen }
        if let pointer, let containing = screens.first(where: { $0.contains(pointer) }) { return containing }
        return screens.first ?? .zero
    }

    static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Keeps the frame inside the visible frame; a panel too large for it keeps its left and top edges on screen.
    public static func clamp(_ frame: CGRect, in screen: CGRect, margin: CGFloat) -> CGRect {
        guard !screen.isEmpty else { return frame }
        var frame = frame
        frame.origin.x = max(min(frame.minX, screen.maxX - margin - frame.width), screen.minX + margin)
        frame.origin.y = min(max(frame.minY, screen.minY + margin), screen.maxY - margin - frame.height)
        return frame
    }
}
