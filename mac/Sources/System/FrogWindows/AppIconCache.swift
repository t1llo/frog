public import AppKit

/// App icons for list rows. Each is drawn once into a small bitmap at row size, so an icon costs `bytesPerIcon`
/// however large the app's icon file is, and at most `limit` are kept: the least recently listed app goes first.
/// Loaded off the main thread, on first need.
@MainActor
public final class AppIconCache {
    public let pointSize: Int
    public let limit: Int
    public private(set) var images: [pid_t: NSImage] = [:]
    /// Least recently listed first.
    private var order: [pid_t] = []
    private var loading: Task<Void, Never>?
    private var pending: [pid_t] = []
    private var callbacks: [@MainActor ([pid_t: NSImage]) -> Void] = []
    private let load: @Sendable (pid_t) -> NSImage?

    public init(pointSize: Int = 20, limit: Int = 64,
                load: @escaping @Sendable (pid_t) -> NSImage? = { NSRunningApplication(processIdentifier: $0)?.icon }) {
        self.pointSize = pointSize
        self.limit = limit
        self.load = load
    }

    isolated deinit {
        loading?.cancel()
    }

    public var bytesPerIcon: Int { (pointSize * 2) * (pointSize * 2) * 4 }
    public var byteCount: Int { images.count * bytesPerIcon }

    public func icon(for pid: pid_t) -> NSImage? { images[pid] }

    /// Loads the icons of `pids` that are missing and calls `loaded` once they are in. Icons of apps no longer listed
    /// stay until the limit pushes them out, so an app that comes back needs no new load.
    public func request(_ pids: [pid_t], loaded: @escaping @MainActor ([pid_t: NSImage]) -> Void = { _ in }) {
        touch(pids)
        var seen = Set<pid_t>()
        let missing = pids.filter { images[$0] == nil && seen.insert($0).inserted }
        guard !missing.isEmpty else { return }
        callbacks.append(loaded)
        var union = pending.filter { images[$0] == nil }
        var unionSet = Set(union)
        var addedNew = false
        for pid in missing where unionSet.insert(pid).inserted {
            union.append(pid)
            addedNew = true
        }
        if loading != nil, !addedNew { return }
        pending = union
        loading?.cancel()
        let batch = pending, load = load, pixels = pointSize * 2
        loading = Task { [weak self] in
            let task = Task.detached(priority: .utility) { () -> [pid_t: Rendered] in
                var icons: [pid_t: Rendered] = [:]
                for pid in batch {
                    guard !Task.isCancelled else { break }
                    if let icon = load(pid).flatMap({ Self.rasterize($0, pixels: pixels) }) { icons[pid] = Rendered(image: icon) }
                }
                return icons
            }
            let icons = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled, let self else { return }
            self.loading = nil
            self.pending = []
            let callbacks = self.callbacks
            self.callbacks = []
            self.insert(icons.mapValues(\.image), listed: batch)
            for callback in callbacks { callback(self.images) }
        }
    }

    private func insert(_ icons: [pid_t: NSImage], listed: [pid_t]) {
        for (pid, icon) in icons { images[pid] = icon }
        touch(listed.filter { icons[$0] != nil })
        while images.count > limit, let oldest = order.first {
            order.removeFirst(); images[oldest] = nil
        }
    }

    public func clear() {
        loading?.cancel(); loading = nil
        pending = []; callbacks = []
        images = [:]; order = []
    }

    private func touch(_ pids: [pid_t]) {
        let listed = Set(pids)
        order.removeAll { listed.contains($0) }
        var seen = Set<pid_t>()
        order += pids.filter { images[$0] != nil && seen.insert($0).inserted }
    }

    /// The icon drawn once into a square bitmap, which also resolves its lazy representations here rather than while
    /// SwiftUI draws the row.
    nonisolated static func rasterize(_ image: NSImage, pixels: Int) -> NSImage? {
        guard image.isValid,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = NSSize(width: pixels / 2, height: pixels / 2)
        let icon = NSImage(size: bitmap.size)
        icon.addRepresentation(bitmap)
        return icon
    }
}

/// A finished bitmap image, handed from the loading task to the main actor and never changed after.
private struct Rendered: @unchecked Sendable { let image: NSImage }
