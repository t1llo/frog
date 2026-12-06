import AppKit

/// The divider's mark inside its status-item button: anchored to the trailing edge, so it stays next to the arrow
/// whatever the spacer's width, and never takes a click.
@MainActor
final class HelperDividerView: NSView {
    private let isDouble: Bool

    init(button: NSButton, isDouble: Bool, width: CGFloat = 18) {
        self.isDouble = isDouble
        super.init(frame: NSRect(x: button.bounds.width - width, y: 0, width: width, height: button.bounds.height))
        autoresizingMask = [.minXMargin, .height]
        button.addSubview(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var lineOrigins: [CGFloat] {
        let center = (bounds.width / 2).rounded(.down)
        return isDouble ? [center - 2, center + 2] : [center]
    }

    override func draw(_ dirtyRect: NSRect) {
        HelperMarks.drawDividers(at: lineOrigins, in: bounds, scale: window?.backingScaleFactor ?? 2)
    }
}

/// Hidden bar's marks, one stroke for all: the arrow, the divider and the double divider are drawn in the same colour
/// and thickness, and the dividers stand one height on whole pixels, so no mark reads heavier or blurred.
enum HelperMarks {
    /// The arrow's stroke and a divider's width, in points.
    static let stroke: CGFloat = 1.5
    /// A divider's height, the same for the single and the double one.
    static let dividerHeight: CGFloat = 12

    /// Draws divider lines whose leading edges are `origins`, snapped to the display's pixels.
    static func drawDividers(at origins: [CGFloat], in bounds: NSRect, scale: CGFloat) {
        let scale = max(1, scale)
        func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let width = max(1, (stroke * scale).rounded()) / scale
        let y = pixel((bounds.height - dividerHeight) / 2)
        NSColor.labelColor.setFill()
        for x in origins {
            NSBezierPath(roundedRect: NSRect(x: pixel(x), y: y, width: width, height: dividerHeight),
                         xRadius: width / 2, yRadius: width / 2).fill()
        }
    }

    /// The arrow: a chevron pointing left (shown, click to hide) or right (hidden, click to show). A template image.
    static func arrowImage(expanded: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 18), flipped: false) { _ in
            let path = NSBezierPath()
            path.lineWidth = stroke
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: NSPoint(x: expanded ? 4 : 8, y: 5))
            path.line(to: NSPoint(x: expanded ? 8 : 4, y: 9))
            path.line(to: NSPoint(x: expanded ? 4 : 8, y: 13))
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = expanded ? "Hide menu bar icons" : "Show hidden icons"
        return image
    }

    /// The divider as a template image, for pictures of the menu bar (the page's preview).
    static func dividerImage(double: Bool) -> NSImage {
        let width: CGFloat = double ? 8 : 4
        let image = NSImage(size: NSSize(width: width, height: 18), flipped: false) { rect in
            let center = (rect.width / 2).rounded(.down)
            drawDividers(at: double ? [center - 2.75, center + 1.25] : [center - 0.75], in: rect,
                         scale: NSGraphicsContext.current?.cgContext.userSpaceToDeviceSpaceTransform.a ?? 2)
            return true
        }
        image.isTemplate = true
        return image
    }
}
