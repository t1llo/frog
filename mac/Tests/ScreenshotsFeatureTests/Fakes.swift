import CoreGraphics
import Foundation
import FrogCapture
import FrogCore
import FrogPasteboard
import ImageIO
import UniformTypeIdentifiers

/// A capture service fed by hand.
final class FakeCapture: CaptureService, @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<CapturedFile>.Continuation] = [:]
    var currentLocation: CaptureLocation
    var latest: CapturedFile?

    init(folder: URL) { currentLocation = CaptureLocation(folder: folder) }

    func captures() -> AsyncStream<CapturedFile> {
        let (stream, continuation) = AsyncStream.makeStream(of: CapturedFile.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            lock.withLock { _ = self.continuations.removeValue(forKey: id) }
        }
        lock.withLock { continuations[id] = continuation }
        return stream
    }

    var listeners: Int { lock.withLock { continuations.count } }

    func send(_ file: CapturedFile) {
        lock.withLock { Array(continuations.values) }.forEach { $0.yield(file) }
    }

    func location() async -> CaptureLocation { lock.withLock { currentLocation } }
    func latestScreenshot() async -> CapturedFile? { lock.withLock { latest } }
    var hasScreenRecordingPermission: Bool { false }
    func requestScreenRecordingPermission() -> Bool { false }
    func captureWindow(_ id: CGWindowID, options: ImageCaptureOptions) async throws -> CGImage { throw CaptureError.permissionDenied }
    func captureWindows(_ ids: [CGWindowID], options: ImageCaptureOptions) async throws -> [CGWindowID: CGImage] { [:] }
    func captureDisplay(_ id: CGDirectDisplayID, options: ImageCaptureOptions) async throws -> CGImage { throw CaptureError.permissionDenied }
}

/// A pasteboard that only records what was written.
final class RecordingPasteboard: PasteboardService, @unchecked Sendable {
    private let lock = NSLock()
    private var _writes: [(content: PasteboardContent, options: WriteOptions)] = []
    var writes: [(content: PasteboardContent, options: WriteOptions)] { lock.withLock { _writes } }

    func changes() -> AsyncStream<PasteboardSnapshot> { AsyncStream { $0.finish() } }
    func read() async -> PasteboardSnapshot? { nil }
    func readContents() async -> PasteboardContents { PasteboardContents() }
    func write(_ content: PasteboardContent, options: WriteOptions) async throws -> Int {
        lock.withLock { _writes.append((content, options)); return _writes.count }
    }
    func captureTarget() async -> PasteTarget? { nil }
    func paste(_ content: PasteboardContent, into target: PasteTarget?, options: PasteOptions) async throws -> PasteReport {
        throw CancellationError()
    }
    func sendCommand(_ letter: Character, to target: PasteTarget?) async throws -> PasteReport { throw CancellationError() }
}

final class Folder: @unchecked Sendable {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("frog-shots-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

enum Fixture {
    static func image(_ type: UTType, width: Int = 8, height: Int = 6) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.7, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    static func capture(_ name: String, in folder: URL, data: Data? = nil, kind: CaptureKind = .screenshot,
                        temporary: Bool = false) throws -> CapturedFile {
        let final = folder.appendingPathComponent(name)
        let url = temporary ? folder.appendingPathComponent("tmp-" + UUID().uuidString).appendingPathComponent(name) : final
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (data ?? image(.png)).write(to: url)
        return CapturedFile(url: url, kind: kind, isTemporary: temporary, finalURL: final, date: Date())
    }
}

@MainActor
func eventually(_ timeout: Duration = .seconds(3), _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}
