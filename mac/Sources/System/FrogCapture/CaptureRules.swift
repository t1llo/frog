public import Foundation

/// What Frog knows about a file it was told about, read without opening it.
public struct CaptureFileInfo: Sendable, Equatable {
    public var isRegularFile: Bool
    public var size: Int
    public var created: Date?
    /// `com.apple.metadata:kMDItemIsScreenCapture`, which macOS puts on every screenshot and screen recording.
    public var hasScreenCaptureMark: Bool

    public init(isRegularFile: Bool = true, size: Int, created: Date?, hasScreenCaptureMark: Bool) {
        self.isRegularFile = isRegularFile
        self.size = size
        self.created = created
        self.hasScreenCaptureMark = hasScreenCaptureMark
    }
}

/// How Frog tells a screenshot from any other file. Pure, so every rule is tested without a screen.
public enum CaptureRules {
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif", "bmp"]
    public static let movieExtensions: Set<String> = ["mov", "mp4"]
    /// A screenshot is new; one created longer ago that was renamed, moved or touched is not.
    public static let freshness: TimeInterval = 60
    public static let screenCaptureMark = "com.apple.metadata:kMDItemIsScreenCapture"

    /// The names macOS gives screenshots and recordings in the languages Frog's people use, before the date.
    /// Only a fallback for a file whose mark is not written yet.
    public static let defaultPrefixes = [
        "Screenshot", "Screen Shot", "Screen Recording",
        "Bildschirmfoto", "Bildschirmaufnahme",
        "Capture d’écran", "Capture d'écran", "Enregistrement de l’écran",
        "Captura de pantalla", "Grabación de pantalla",
        "Istantanea schermo", "Registrazione schermo", "Schermata",
        "Skärmavbild", "Schermafbeelding",
    ]

    public static func kind(of url: URL) -> CaptureKind? {
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) { return .screenshot }
        if movieExtensions.contains(ext) { return .recording }
        return nil
    }

    /// Whether `name` (without extension) reads like a name macOS gives a screenshot: a known prefix (or the one set
    /// with `defaults write com.apple.screencapture name`), a space and a date.
    public static func isCaptureName(_ name: String, customPrefix: String? = nil) -> Bool {
        let prefixes = defaultPrefixes + [customPrefix].compactMap { $0?.isEmpty == false ? $0 : nil }
        for prefix in prefixes where name.hasPrefix(prefix + " ") {
            let rest = name.dropFirst(prefix.count + 1)
            if rest.prefixMatch(of: /\d{4}-\d{2}-\d{2}/) != nil { return true }
        }
        return false
    }

    /// Whether `url` lies in screencaptureui's temporary folder under `temporaryRoot` (both resolved paths).
    public static func isInTemporaryFolder(_ url: URL, temporaryRoot: URL) -> Bool {
        let path = url.path
        return path.hasPrefix(temporaryRoot.path + "/") && path.contains("screencaptureui")
    }

    /// The capture at `url`, or nil when it is not one macOS's screenshot tool wrote just now. `url`,
    /// `temporaryRoot` and `saveFolder` are resolved (no symlinks), as FSEvents reports them.
    ///
    /// - An image in screencaptureui's temporary folder is a screenshot whose thumbnail is floating.
    /// - In the save folder a file counts when it carries the screen-capture mark, or, while the mark is not written
    ///   yet, when its name reads like one macOS gives. Other images there are left alone.
    /// - Recordings count only in the save folder: in the temporary folder they are still being recorded.
    /// - Hidden files (macOS writes `.Screenshot …` first, then renames it) and old files never count.
    public static func classify(_ url: URL, info: CaptureFileInfo, temporaryRoot: URL, saveFolder: URL,
                                namePrefix: String?, now: Date) -> CapturedFile? {
        let fileName = url.lastPathComponent
        guard info.isRegularFile, !fileName.hasPrefix("."), let kind = kind(of: url) else { return nil }
        let isTemporary = isInTemporaryFolder(url, temporaryRoot: temporaryRoot)
        let inSaveFolder = url.deletingLastPathComponent().standardizedFileURL.path == saveFolder.standardizedFileURL.path
        if isTemporary {
            guard kind == .screenshot else { return nil }
        } else {
            guard inSaveFolder else { return nil }
            let name = url.deletingPathExtension().lastPathComponent
            guard info.hasScreenCaptureMark || isCaptureName(name, customPrefix: namePrefix) else { return nil }
        }
        let age = now.timeIntervalSince(info.created ?? now)
        // A little slack the other way: file systems round creation dates.
        guard age < freshness, age > -5 else { return nil }
        let finalURL = isTemporary ? saveFolder.appendingPathComponent(fileName) : url
        return CapturedFile(url: url, kind: kind, isTemporary: isTemporary, finalURL: finalURL, date: now)
    }

    /// Whether a file's last bytes close its format, so it is not still being written. `nil` when the format has no
    /// trailer to check (TIFF, HEIC, GIF, BMP, movies), in which case a steady size decides.
    public static func hasClosingTrailer(_ trailer: Data, fileExtension: String) -> Bool? {
        switch fileExtension.lowercased() {
        case "png":
            // The IEND chunk: length 0, "IEND", its CRC.
            return trailer.suffix(12) == Data([0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
        case "jpg", "jpeg":
            // End of image, possibly followed by padding zeros.
            let bytes = Array(trailer)
            guard let last = bytes.lastIndex(where: { $0 != 0 }), last >= 1 else { return false }
            return bytes[last - 1] == 0xFF && bytes[last] == 0xD9
        default:
            return nil
        }
    }
}

extension URL {
    /// The path with every symlink resolved, as FSEvents reports paths: `/private/var/…`, not `/var/…`.
    /// (`resolvingSymlinksInPath()` strips `/private` again, which made paths under the temporary folder never match.)
    var realPath: URL {
        guard let resolved = realpath(path, nil) else { return standardizedFileURL }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: hasDirectoryPath)
    }
}
