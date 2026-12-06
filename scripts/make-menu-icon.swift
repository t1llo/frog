import AppKit
import CoreGraphics
import Foundation

// A filled, transparent template of the Satin Celadon frog silhouette used by the app icon.
// Render once into a packaged asset; status-item rendering need not draw paths.
let destination = CommandLine.arguments.dropFirst().first ?? "native/FrogApp/Resources/FrogMenuIcon.png"
let width = 66
let height = 54
let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: width,
    pixelsHigh: height,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
let nsCtx = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.current = nsCtx
let ctx = nsCtx.cgContext
ctx.setShouldAntialias(true)
ctx.setAllowsAntialiasing(true)

// Map the unified 108x108 icon coordinates (frog bounds x: 26..82, y: 32.2..76.0)
// into the 66x54 @3x template canvas (22x18 pt, displayed at 18x15 pt in the menu bar),
// flipping Y from SVG/Android top-down into AppKit bottom-up coordinates.
let scale: CGFloat = 1.09
let cx: CGFloat = 54.0
let cy: CGFloat = 54.1
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(
        x: CGFloat(width) / 2.0 + (x - cx) * scale,
        y: CGFloat(height) / 2.0 - (y - cy) * scale
    )
}

// Unified Satin Celadon frog head silhouette
let body = CGMutablePath()
body.move(to: pt(54, 39.2))
body.addCurve(to: pt(41.2, 32.2), control1: pt(49.9, 39.2), control2: pt(48.2, 32.2))
body.addCurve(to: pt(32.0, 44.4), control1: pt(34.3, 32.2), control2: pt(31.3, 37.8))
body.addCurve(to: pt(29.0, 52.5), control1: pt(32.3, 47.5), control2: pt(31.0, 49.4))
body.addCurve(to: pt(31.5, 68.5), control1: pt(26.0, 57.2), control2: pt(26.5, 63.7))
body.addCurve(to: pt(54.0, 76.0), control1: pt(37.0, 73.8), control2: pt(45.2, 76.0))
body.addCurve(to: pt(76.5, 68.5), control1: pt(62.8, 76.0), control2: pt(71.0, 73.8))
body.addCurve(to: pt(79.0, 52.5), control1: pt(81.5, 63.7), control2: pt(82.0, 57.2))
body.addCurve(to: pt(76.0, 44.4), control1: pt(77.0, 49.4), control2: pt(75.7, 47.5))
body.addCurve(to: pt(66.8, 32.2), control1: pt(76.7, 37.8), control2: pt(73.7, 32.2))
body.addCurve(to: pt(54.0, 39.2), control1: pt(59.8, 32.2), control2: pt(58.1, 39.2))
body.closeSubpath()

ctx.setFillColor(NSColor.black.cgColor)
ctx.addPath(body)
ctx.fillPath()

// Cut out eyes and smile so the template reads cleanly at 18x15 pt in light and dark menu bars.
ctx.setBlendMode(.clear)
let eyeRadius: CGFloat = 4.6 * scale
for ex in [CGFloat(41.2), CGFloat(66.8)] {
    let center = pt(ex, 42.0)
    ctx.fillEllipse(in: CGRect(
        x: center.x - eyeRadius,
        y: center.y - eyeRadius,
        width: eyeRadius * 2,
        height: eyeRadius * 2
    ))
}

let smile = CGMutablePath()
smile.move(to: pt(40.6, 56.0))
smile.addCurve(to: pt(67.4, 56.0), control1: pt(46.0, 62.6), control2: pt(62.0, 62.6))
ctx.addPath(smile)
ctx.setLineWidth(3.1 * scale)
ctx.setLineCap(.round)
ctx.setStrokeColor(NSColor.black.cgColor)
ctx.strokePath()

NSGraphicsContext.restoreGraphicsState()
bitmap.size = NSSize(width: 22, height: 18)
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: destination))
