public import CoreGraphics
public import Foundation

/// What macOS's own screenshot tool (⇧⌘3, ⇧⌘4, ⇧⌘5) made.
public enum CaptureKind: String, Sendable, Equatable {
    case screenshot
    case recording
}

/// A new screenshot or screen recording, fully written.
///
/// macOS writes a screenshot twice: first to a temporary folder of `screencaptureui` while its thumbnail floats in
/// the corner, then to the save folder once the thumbnail goes away (at once when the thumbnail is off). Each copy is
/// reported once; both share `name`, so a consumer that wants the screenshot only once keys on it.
public struct CapturedFile: Sendable, Equatable {
    public let url: URL
    public let kind: CaptureKind
    /// In screencaptureui's temporary folder: it disappears when macOS moves it to `finalURL`.
    public let isTemporary: Bool
    /// Where the file ends up: the save folder.
    public let finalURL: URL
    /// When Frog noticed it was written.
    public let date: Date

    public init(url: URL, kind: CaptureKind, isTemporary: Bool, finalURL: URL, date: Date) {
        self.url = url
        self.kind = kind
        self.isTemporary = isTemporary
        self.finalURL = finalURL
        self.date = date
    }

    /// The file name without its extension, such as "Screenshot 2026-11-07 at 10.00.00".
    public var name: String { url.deletingPathExtension().lastPathComponent }
}

/// Where macOS puts screenshots, from Screenshot's Options (`com.apple.screencapture`).
public struct CaptureLocation: Sendable, Equatable {
    /// The save folder; the Desktop unless changed (or when the chosen folder is gone).
    public var folder: URL
    /// Where screenshots go: `file` (the save folder), `clipboard`, `preview`, `mail`, `messages`. Frog sees only
    /// screenshots saved as files.
    public var screenshotTarget: String
    /// Where screen recordings go, as `screenshotTarget`.
    public var recordingTarget: String
    /// The name screenshots start with when changed with `defaults write com.apple.screencapture name`.
    public var namePrefix: String?

    public init(folder: URL, screenshotTarget: String = "file", recordingTarget: String = "file", namePrefix: String? = nil) {
        self.folder = folder
        self.screenshotTarget = screenshotTarget
        self.recordingTarget = recordingTarget
        self.namePrefix = namePrefix
    }

    /// Whether macOS saves screenshots as files, which is what Frog watches.
    public var savesScreenshotsAsFiles: Bool { screenshotTarget == "file" }
}

/// Options for a ScreenCaptureKit image.
public struct ImageCaptureOptions: Sendable, Equatable {
    /// Scale the image down to fit, in pixels; nil for full resolution.
    public var maxPixelSize: CGSize?
    public var showsCursor: Bool
    /// Leave out the window's shadow (window captures only).
    public var ignoresShadow: Bool

    public init(maxPixelSize: CGSize? = nil, showsCursor: Bool = false, ignoresShadow: Bool = true) {
        self.maxPixelSize = maxPixelSize
        self.showsCursor = showsCursor
        self.ignoresShadow = ignoresShadow
    }
}

public enum CaptureError: Error, Equatable, LocalizedError {
    /// Screen Recording is not allowed in System Settings › Privacy & Security.
    case permissionDenied
    case windowNotFound(CGWindowID)
    case displayNotFound(CGDirectDisplayID)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied: "Allow Frog in System Settings › Privacy & Security › Screen & System Audio Recording."
        case .windowNotFound: "That window is gone."
        case .displayNotFound: "That display is gone."
        case .failed(let reason): "The screen could not be captured: \(reason)"
        }
    }
}

/// Screenshots and screen recordings as macOS's screenshot tool makes them, and images of windows and displays.
/// Features get it from their context as `CaptureService` and never touch FSEvents or ScreenCaptureKit themselves.
public protocol CaptureService: AnyObject, Sendable {
    /// New screenshots and screen recordings, each once it is fully written. Watching runs only while a stream is
    /// open; the last one to end stops it, so a feature that is off costs nothing.
    func captures() -> AsyncStream<CapturedFile>
    /// Where macOS saves screenshots now. Reads the system's preferences off the main actor.
    func location() async -> CaptureLocation
    /// The newest screenshot in the save folder, if any.
    func latestScreenshot() async -> CapturedFile?

    /// Whether Frog may capture the screen. Never asks.
    var hasScreenRecordingPermission: Bool { get }
    /// Asks for Screen Recording (macOS asks once; later it opens nothing). Returns whether it is allowed now.
    @discardableResult
    func requestScreenRecordingPermission() -> Bool
    /// An image of one window, even when covered or on another space. Asks for permission on first use.
    func captureWindow(_ id: CGWindowID, options: ImageCaptureOptions) async throws -> CGImage
    /// Images of several windows, fetching the list of shareable content once. Windows that are gone are left out.
    func captureWindows(_ ids: [CGWindowID], options: ImageCaptureOptions) async throws -> [CGWindowID: CGImage]
    /// An image of one display.
    func captureDisplay(_ id: CGDirectDisplayID, options: ImageCaptureOptions) async throws -> CGImage
}
