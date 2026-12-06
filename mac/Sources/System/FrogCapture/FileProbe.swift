public import Foundation
import ImageIO

/// Reads what the rules need about a file. The live one uses `lstat` and `getxattr`; tests pass a fake.
public protocol CaptureFileProbe: Sendable {
    /// Nil when there is no file at `url` (it was moved or deleted).
    func info(_ url: URL) -> CaptureFileInfo?
    /// Up to `count` bytes from the end of the file.
    func trailer(_ url: URL, count: Int) -> Data?
    /// Whether ImageIO reads the whole image, for formats without a trailer to check.
    func isCompleteImage(_ url: URL) -> Bool
}

public struct LiveFileProbe: CaptureFileProbe {
    public init() {}

    public func info(_ url: URL) -> CaptureFileInfo? {
        var status = stat()
        guard lstat(url.path, &status) == 0 else { return nil }
        let isFile = (status.st_mode & S_IFMT) == S_IFREG
        let birth = status.st_birthtimespec
        let created = Date(timeIntervalSince1970: TimeInterval(birth.tv_sec) + TimeInterval(birth.tv_nsec) / 1e9)
        let marked = getxattr(url.path, CaptureRules.screenCaptureMark, nil, 0, 0, XATTR_NOFOLLOW) > 0
        return CaptureFileInfo(isRegularFile: isFile, size: Int(status.st_size), created: created, hasScreenCaptureMark: marked)
    }

    public func trailer(_ url: URL, count: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        try? handle.seek(toOffset: end > UInt64(count) ? end - UInt64(count) : 0)
        return try? handle.readToEnd()
    }

    public func isCompleteImage(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return false }
        return CGImageSourceGetStatus(source) == .statusComplete && CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }
}

/// Waits until a capture is fully written: macOS's event for a file can come while it is still being written.
public struct WriteSettle: Sendable {
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    /// Between two looks at the file.
    public var interval: Duration
    /// How long a screenshot may take to finish.
    public var screenshotTimeout: Duration
    /// How long a recording may take to finish (macOS moves a finished recording into place, so this is a margin).
    public var recordingTimeout: Duration

    public init(interval: Duration = .milliseconds(100), screenshotTimeout: Duration = .seconds(5),
                recordingTimeout: Duration = .seconds(30)) {
        self.interval = interval
        self.screenshotTimeout = screenshotTimeout
        self.recordingTimeout = recordingTimeout
    }

    /// Whether the file at `file.url` is complete within the timeout. A PNG or JPEG is complete as soon as its
    /// closing marker is there; other formats once their size holds still between two looks (and, for images, ImageIO
    /// reads them whole). False at once when the file is gone, and when cancelled.
    public func waitUntilWritten(_ file: CapturedFile, probe: any CaptureFileProbe, sleep: Sleep) async -> Bool {
        let timeout = file.kind == .screenshot ? screenshotTimeout : recordingTimeout
        let ext = file.url.pathExtension
        var elapsed = Duration.zero
        var lastSize: Int?
        while true {
            guard let info = probe.info(file.url), info.isRegularFile else { return false }
            if info.size > 0 {
                if file.kind == .screenshot, let trailer = probe.trailer(file.url, count: 64),
                   let closed = CaptureRules.hasClosingTrailer(trailer, fileExtension: ext) {
                    if closed { return true }
                } else if info.size == lastSize, file.kind == .recording || probe.isCompleteImage(file.url) {
                    return true
                }
                lastSize = info.size
            } else {
                lastSize = nil
            }
            guard elapsed < timeout else { return false }
            do { try await sleep(interval) } catch { return false }
            elapsed += interval
        }
    }
}
