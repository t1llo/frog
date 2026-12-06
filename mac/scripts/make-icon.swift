// Renders the app icon's iconset from one square PNG (the same approach as the old scripts/make-icon.swift).
// Usage: swift make-icon.swift <source.png> <destination.iconset>
import AppKit
import Foundation

let arguments = CommandLine.arguments.dropFirst()
guard arguments.count == 2, let sourcePath = arguments.first, let destinationPath = arguments.last else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <source.png> <destination.iconset>\n".utf8))
    exit(2)
}
guard let source = NSImage(contentsOfFile: sourcePath) else {
    FileHandle.standardError.write(Data("Missing icon source \(sourcePath)\n".utf8))
    exit(1)
}
let destination = URL(fileURLWithPath: destinationPath, isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

func png(size: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    source.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try png(size: size).write(to: destination.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(size: size * 2).write(to: destination.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
