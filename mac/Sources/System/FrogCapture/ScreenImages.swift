import CoreGraphics
import Foundation
import FrogCore
import ScreenCaptureKit

/// Images of windows and displays through ScreenCaptureKit, off the main actor. Screen Recording is asked for only
/// when an image is first wanted, never at launch.
actor ScreenImages {
    private let log = Log(category: "capture")
    /// Whether this run already asked; macOS shows its prompt only once anyway.
    private var asked = false

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    static func requestPermission() -> Bool {
        CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
    }

    private func ensurePermission() throws {
        if Self.hasPermission { return }
        if !asked {
            asked = true
            if Self.requestPermission() { return }
        }
        throw CaptureError.permissionDenied
    }

    func window(_ id: CGWindowID, options: ImageCaptureOptions) async throws -> CGImage {
        try ensurePermission()
        let content = try await shareableContent()
        guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.windowNotFound(id) }
        return try await image(of: window, options: options)
    }

    func windows(_ ids: [CGWindowID], options: ImageCaptureOptions) async throws -> [CGWindowID: CGImage] {
        try ensurePermission()
        let content = try await shareableContent()
        let wanted = Set(ids)
        var images: [CGWindowID: CGImage] = [:]
        for window in content.windows where wanted.contains(window.windowID) {
            do {
                images[window.windowID] = try await image(of: window, options: options)
            } catch {
                log.debug("Window \(window.windowID) not captured: \(error)")
            }
        }
        return images
    }

    func display(_ id: CGDirectDisplayID, options: ImageCaptureOptions) async throws -> CGImage {
        try ensurePermission()
        let content = try await shareableContent()
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.displayNotFound(id) }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        return try await capture(filter, options: options)
    }

    private func shareableContent() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            if !Self.hasPermission { throw CaptureError.permissionDenied }
            throw CaptureError.failed(error.localizedDescription)
        }
    }

    private func image(of window: SCWindow, options: ImageCaptureOptions) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        return try await capture(filter, options: options)
    }

    private func capture(_ filter: SCContentFilter, options: ImageCaptureOptions) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        let size = Self.pixelSize(points: filter.contentRect.size, scale: CGFloat(filter.pointPixelScale),
                                  fitting: options.maxPixelSize)
        configuration.width = size.width
        configuration.height = size.height
        configuration.showsCursor = options.showsCursor
        configuration.ignoreShadowsSingleWindow = options.ignoresShadow
        configuration.capturesAudio = false
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            throw CaptureError.failed(error.localizedDescription)
        }
    }

    /// The pixel size for `points` at `scale`, scaled down to fit `fitting`, keeping the aspect ratio. At least 1×1.
    static func pixelSize(points: CGSize, scale: CGFloat, fitting: CGSize?) -> (width: Int, height: Int) {
        var width = max(1, points.width * max(scale, 1))
        var height = max(1, points.height * max(scale, 1))
        if let fitting, fitting.width > 0, fitting.height > 0 {
            let factor = min(1, fitting.width / width, fitting.height / height)
            width *= factor
            height *= factor
        }
        return (max(1, Int(width.rounded())), max(1, Int(height.rounded())))
    }
}
