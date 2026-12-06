public import AppKit
public import SwiftUI

/// Frog's face as a template image: the menu bar icon and the mark in footers and the sidebar. Drawn by code (the
/// same paths as scripts/make-menu-icon.swift), lazily at whatever scale it lands on, so it costs nothing at launch.
public enum FrogMenuIcon {
    /// 22 by 18 points, a template image for the status item.
    @MainActor public static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
            draw()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Frog"
        return image
    }()

    /// Draws the face into the current context in a 22 by 18 point box.
    public static func draw() {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        NSColor.black.setFill()
        NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 20, height: 13)).fill()
        NSBezierPath(ovalIn: NSRect(x: 3, y: 9, width: 7, height: 8)).fill()
        NSBezierPath(ovalIn: NSRect(x: 12, y: 9, width: 7, height: 8)).fill()
        context.compositingOperation = .destinationOut
        for x in [CGFloat(5.4), 14.4] { NSBezierPath(ovalIn: NSRect(x: x, y: 12, width: 2.2, height: 2.6)).fill() }
        let smile = NSBezierPath()
        smile.move(to: NSPoint(x: 6, y: 7))
        smile.curve(to: NSPoint(x: 16, y: 7), controlPoint1: NSPoint(x: 8, y: 3), controlPoint2: NSPoint(x: 14, y: 3))
        smile.lineWidth = 1.2
        smile.lineCapStyle = .round
        NSColor.black.setStroke()
        smile.stroke()
        context.restoreGraphicsState()
    }
}

/// Frog's mark in a view: the face on a tile in the accent, for the sidebar's top row and the About section.
public struct FrogMark: View {
    var size: CGFloat
    public init(size: CGFloat = 28) { self.size = size }

    public var body: some View {
        Image(nsImage: FrogMenuIcon.image).renderingMode(.template).resizable().aspectRatio(contentMode: .fit)
            .foregroundStyle(FrogStyle.onAccent)
            .padding(size * 0.2)
            .frame(width: size, height: size)
            .background(FrogStyle.accent.gradient, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}
