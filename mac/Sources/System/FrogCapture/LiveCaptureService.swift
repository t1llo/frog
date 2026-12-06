public import CoreGraphics
import Foundation

/// The live service. Build it once in the composition root and register it under `CaptureService`. Building it
/// costs nothing: the watch starts with the first `captures()` stream, ScreenCaptureKit with the first capture.
public final class LiveCaptureService: CaptureService {
    public let watcher: CaptureWatcher
    private let images: ScreenImages

    public init(environment: CaptureEnvironment = CaptureEnvironment()) {
        watcher = CaptureWatcher(environment: environment)
        images = ScreenImages()
    }

    public func captures() -> AsyncStream<CapturedFile> { watcher.captures() }

    public func location() async -> CaptureLocation { await watcher.location() }

    public func latestScreenshot() async -> CapturedFile? { await watcher.latestScreenshot() }

    public var hasScreenRecordingPermission: Bool { ScreenImages.hasPermission }

    @discardableResult
    public func requestScreenRecordingPermission() -> Bool { ScreenImages.requestPermission() }

    public func captureWindow(_ id: CGWindowID, options: ImageCaptureOptions) async throws -> CGImage {
        try await images.window(id, options: options)
    }

    public func captureWindows(_ ids: [CGWindowID], options: ImageCaptureOptions) async throws -> [CGWindowID: CGImage] {
        try await images.windows(ids, options: options)
    }

    public func captureDisplay(_ id: CGDirectDisplayID, options: ImageCaptureOptions) async throws -> CGImage {
        try await images.display(id, options: options)
    }
}
