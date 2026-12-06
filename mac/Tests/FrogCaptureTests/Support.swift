import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import FrogCapture

/// A temporary folder tree for one test: `T/TemporaryItems` and a save folder, resolved as FSEvents reports them.
final class Folders: @unchecked Sendable {
    let root: URL
    let temporaryRoot: URL
    let screencaptureui: URL
    let desktop: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("frog-capture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let resolved = root.realPath
        temporaryRoot = resolved.appendingPathComponent("T/TemporaryItems")
        screencaptureui = temporaryRoot.appendingPathComponent("NSIRD_screencaptureui_ab12CD")
        desktop = resolved.appendingPathComponent("Desktop")
        for folder in [screencaptureui, desktop] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }
}

enum Fixture {
    /// A small, complete PNG.
    static func png(width: Int = 8, height: Int = 8) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.7, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    @discardableResult
    static func write(_ data: Data, to url: URL, marked: Bool) throws -> URL {
        try data.write(to: url)
        if marked { mark(url) }
        return url
    }

    /// The screen-capture mark, as macOS writes it.
    static func mark(_ url: URL) {
        let value = try! PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        _ = value.withUnsafeBytes { setxattr(url.path, CaptureRules.screenCaptureMark, $0.baseAddress, value.count, 0, 0) }
    }
}

final class FakeSubscription: CaptureSubscription, @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false
    var cancelled: Bool { lock.withLock { _cancelled } }
    func cancel() { lock.withLock { _cancelled = true } }
}

/// File events fired by hand.
final class FakeEvents: FileEventSource, @unchecked Sendable {
    private let lock = NSLock()
    private var watches: [(folders: [URL], handler: @Sendable ([String]) -> Void, subscription: FakeSubscription)] = []

    func watch(_ folders: [URL], onChange: @escaping @Sendable ([String]) -> Void) -> any CaptureSubscription {
        let subscription = FakeSubscription()
        lock.withLock { watches.append((folders, onChange, subscription)) }
        return subscription
    }

    /// The folders (as paths) of every watch not cancelled.
    var active: [[String]] { lock.withLock { watches.filter { !$0.subscription.cancelled }.map { $0.folders.map(\.path) } } }
    var count: Int { lock.withLock { watches.count } }

    /// Fires `paths` on the active watches (or, with `stale`, on cancelled ones too, as a late FSEvents callback).
    func fire(_ paths: [URL], includingCancelled: Bool = false) {
        let handlers = lock.withLock { watches.filter { includingCancelled || !$0.subscription.cancelled }.map(\.handler) }
        handlers.forEach { $0(paths.map(\.path)) }
    }
}

/// Screenshot preferences changed by hand.
final class FakeLocation: CaptureLocationSource, @unchecked Sendable {
    private let lock = NSLock()
    private var location: CaptureLocation
    private var handlers: [(handler: @Sendable () -> Void, subscription: FakeSubscription)] = []

    init(_ location: CaptureLocation) { self.location = location }

    func current() -> CaptureLocation { lock.withLock { location } }

    func watch(_ onChange: @escaping @Sendable () -> Void) -> any CaptureSubscription {
        let subscription = FakeSubscription()
        lock.withLock { handlers.append((onChange, subscription)) }
        return subscription
    }

    var activeWatches: Int { lock.withLock { handlers.filter { !$0.subscription.cancelled }.count } }

    /// The preference changes without word, as when cfprefsd has not written its file yet.
    func changeSilently(to new: CaptureLocation) { lock.withLock { location = new } }

    func change(to new: CaptureLocation) {
        let active = lock.withLock { () -> [@Sendable () -> Void] in
            location = new
            return handlers.filter { !$0.subscription.cancelled }.map(\.handler)
        }
        active.forEach { $0() }
    }
}

/// A sleep that takes no time: it records each wait and runs a step the test gives for it, such as finishing a file.
final class FakeSleep: @unchecked Sendable {
    private let lock = NSLock()
    private var _slept: [Duration] = []
    private let step: @Sendable (Int) -> Void

    init(step: @escaping @Sendable (Int) -> Void = { _ in }) { self.step = step }

    var slept: [Duration] { lock.withLock { _slept } }
    var elapsed: Duration { slept.reduce(.zero, +) }

    var function: WriteSettle.Sleep {
        { [self] duration in
            try Task.checkCancellation()
            let index = lock.withLock { _slept.append(duration); return _slept.count }
            step(index)
            await Task.yield()
        }
    }
}

/// Waits (in real time, briefly) until `condition` holds.
func eventually(_ timeout: Duration = .seconds(3), _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

/// Collects what a stream yields.
final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var _files: [CapturedFile] = []
    var files: [CapturedFile] { lock.withLock { _files } }
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<CapturedFile>) {
        task = Task { [weak self] in
            for await file in stream {
                guard let self else { return }
                lock.withLock { _files.append(file) }
            }
        }
    }

    func cancel() { task?.cancel() }
}
