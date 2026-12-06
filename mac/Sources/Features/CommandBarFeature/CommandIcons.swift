import AppKit
import FrogApps
import UniformTypeIdentifiers

/// Row icons: read off the main actor one at a time (a fast scroll never floods the pool with icon I/O), drawn once
/// into a small bitmap so SwiftUI never resolves a lazy icon representation while drawing, and kept in memory.
@MainActor
final class CommandIconCache {
    private let cache = NSCache<NSString, NSImage>()
    private var loads: [String: Task<NSImage?, Never>] = [:]
    private let reader = IconReader()

    init() { cache.countLimit = 400 }

    /// What a row draws first. Only looks in the cache, so it never waits.
    func cached(_ key: String) -> NSImage? { cache.object(forKey: key as NSString) }

    func image(_ key: String) async -> NSImage? {
        if let cached = cached(key) { return cached }
        let task: Task<NSImage?, Never>
        if let pending = loads[key] {
            task = pending
        } else {
            let reader = reader
            task = Task.detached(priority: .utility) { await reader.image(for: key) }
            loads[key] = task
        }
        let image = await task.value
        if loads[key] == task { loads[key] = nil }
        if let image { cache.setObject(image, forKey: key as NSString) }
        return image
    }

    /// Reads icons the bar lists before anything is typed, so its first frame has them.
    func preload(_ keys: [String]) async {
        for key in keys where cached(key) == nil {
            guard !Task.isCancelled else { return }
            _ = await image(key)
        }
    }

    func clear() {
        for load in loads.values { load.cancel() }
        loads = [:]
        cache.removeAllObjects()
    }
}

private actor IconReader {
    func image(for key: String) -> NSImage? {
        guard !Task.isCancelled else { return nil }
        let image: NSImage
        if let identifier = SystemSettingIcon.typeIdentifier(fromKey: key) {
            // A type this Mac no longer declares would draw as a blank document.
            guard let type = UTType(identifier) else {
                return thumbnail(NSWorkspace.shared.icon(forFile: SystemSettingsCatalog.fallbackIconPath))
            }
            image = NSWorkspace.shared.icon(for: type)
        } else {
            image = NSWorkspace.shared.icon(forFile: key)
        }
        return Task.isCancelled ? nil : thumbnail(image)
    }

    /// A fixed 2x bitmap, which also bounds the cache by pixels and not only by count.
    private func thumbnail(_ image: NSImage) -> NSImage? {
        guard image.isValid,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return image }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: 48, height: 48))
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = NSSize(width: 24, height: 24)
        let small = NSImage(size: bitmap.size)
        small.addRepresentation(bitmap)
        return small
    }
}
