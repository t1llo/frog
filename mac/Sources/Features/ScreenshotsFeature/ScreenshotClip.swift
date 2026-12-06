import Foundation
import FrogCapture
import FrogPasteboard
import ImageIO
import UniformTypeIdentifiers

enum ScreenshotError: Error, LocalizedError, Equatable {
    case unreadable(String)
    case noScreenshot(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): "\(name) could not be read"
        case .noScreenshot(let folder): "No screenshot in \(folder)"
        }
    }
}

/// What goes on the clipboard for a capture, built off the main actor.
enum ScreenshotClip {
    /// A screenshot as the image in its own format, PNG (when it was saved in another) and TIFF, which every app
    /// reads; with the file when asked. A recording as its file.
    static func content(for file: CapturedFile, includeFile: Bool) throws -> PasteboardContent {
        if file.kind == .recording { return .files([file.finalURL]) }
        guard let data = try? Data(contentsOf: file.url, options: .mappedIfSafe), !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
        else { throw ScreenshotError.unreadable(file.name) }

        var item = PasteboardItem()
        let ext = file.url.pathExtension.lowercased()
        switch ext {
        case "png": item.set(data, for: PasteboardType.png)
        case "jpg", "jpeg": item.set(data, for: PasteboardType.jpeg)
        case "heic": item.set(data, for: UTType.heic.identifier)
        default: break
        }
        if ext != "png", let png = encode(source, as: UTType.png) {
            item.set(png, for: PasteboardType.png)
        }
        if ext == "tif" || ext == "tiff" {
            item.set(data, for: PasteboardType.tiff)
        } else if let tiff = encode(source, as: UTType.tiff) {
            item.set(tiff, for: PasteboardType.tiff)
        }
        if includeFile {
            item.set(Data(file.finalURL.absoluteString.utf8), for: PasteboardType.fileURL)
        }
        return .contents(PasteboardContents(items: [item]))
    }

    /// The image re-encoded, keeping its resolution (a Retina screenshot stays 144 dpi). TIFF is LZW-compressed,
    /// which keeps a 5K screenshot to a few MB instead of 60.
    static func encode(_ source: CGImageSource, as type: UTType) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        var properties: [CFString: Any] = [:]
        if type == .tiff {
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5]
        }
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
