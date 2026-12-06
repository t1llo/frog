import AppKit
import FrogCore
import FrogPasteboard
import FrogStorage
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// Turns a pasteboard snapshot into what the history stores. Pure, so the rules are tested without a pasteboard.
enum ClipboardCapture {
    /// Why a copy was not kept, for the log and tests.
    enum Skip: Error, Equatable, Sendable {
        case secret, ignoredApp, kindOff, nothingToKeep
    }

    /// The store's kind for a pasteboard kind; nil for what history never keeps.
    static func kind(of kind: PasteboardKind) -> ClipboardKind? {
        switch kind {
        case .text, .richText: .text
        case .link: .link
        case .image: .image
        case .files: .files
        case .redacted, .other: nil
        }
    }

    /// Whether to keep the copy at all, before anything is converted.
    static func skip(_ snapshot: PasteboardSnapshot, policy: RecordingPolicy) -> Skip? {
        guard snapshot.isStorable, !SecretMarkers.isMarkedSecret(snapshot.types) else { return .secret }
        if let bundleID = snapshot.source?.bundleID, policy.ignoredBundleIDs.contains(bundleID) { return .ignoredApp }
        guard let kind = kind(of: snapshot.kind) else { return .nothingToKeep }
        guard policy.kinds.contains(kind) else { return .kindOff }
        return nil
    }

    /// The item to record, without a thumbnail (the recorder adds one for an image), or why not.
    static func item(from snapshot: PasteboardSnapshot, policy: RecordingPolicy,
                     sourceName: (String) -> String? = { _ in nil }) -> Result<ClipboardItem, Skip> {
        if let skip = skip(snapshot, policy: policy) { return .failure(skip) }
        var source: ClipboardSource?
        if let app = snapshot.source, app.bundleID != nil || app.name != nil {
            source = ClipboardSource(bundleID: app.bundleID, name: app.name ?? app.bundleID.flatMap(sourceName))
        }
        let types = snapshot.types
        switch snapshot.kind {
        case .text, .richText:
            guard let text = snapshot.text else { return .failure(.nothingToKeep) }
            var payloads: [ClipboardPayload] = []
            if let rtf = snapshot.rtf { payloads.append(ClipboardPayload(type: ClipboardPayload.rtf, data: rtf)) }
            if let html = snapshot.html { payloads.append(ClipboardPayload(type: ClipboardPayload.html, data: html)) }
            return .success(ClipboardItem(kind: .text, text: text, payloads: payloads, source: source,
                                          pasteboardTypes: types, date: snapshot.date))
        case .link:
            guard let text = snapshot.text ?? snapshot.urls.first?.absoluteString else { return .failure(.nothingToKeep) }
            return .success(ClipboardItem(kind: .link, text: text, source: source, pasteboardTypes: types, date: snapshot.date))
        case .image:
            var payloads: [ClipboardPayload] = []
            if let png = snapshot.png { payloads.append(ClipboardPayload(type: ClipboardPayload.png, data: png)) }
            if let tiff = snapshot.tiff { payloads.append(ClipboardPayload(type: ClipboardPayload.tiff, data: tiff)) }
            guard !payloads.isEmpty else { return .failure(.nothingToKeep) }
            return .success(ClipboardItem(kind: .image, text: "", payloads: payloads, source: source,
                                          pasteboardTypes: types, date: snapshot.date))
        case .files:
            guard !snapshot.fileURLs.isEmpty else { return .failure(.nothingToKeep) }
            return .success(.files(snapshot.fileURLs, source: source, pasteboardTypes: types, date: snapshot.date))
        case .redacted, .other:
            return .failure(.nothingToKeep)
        }
    }

    /// What an image entry says in lists and search: "Image 1200 × 800".
    static func imageText(width: Int?, height: Int?) -> String {
        guard let width, let height, width > 0, height > 0 else { return "Image" }
        return "Image \(width) × \(height)"
    }
}

/// A small PNG of an image for the history's preview, made with ImageIO off the main actor.
enum Thumbnail {
    /// The longest side, in pixels: sharp in the preview card on a Retina display.
    static let maxPixels = 640

    struct Made: Sendable {
        var png: Data
        var width: Int
        var height: Int
    }

    /// The image's own size and a thumbnail of it; nil when ImageIO can't read it.
    static func make(from data: Data, maxPixels: Int = Thumbnail.maxPixels) -> Made? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        var height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        if let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue, orientation >= 5 {
            swap(&width, &height)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Made(png: output as Data, width: width > 0 ? width : image.width, height: height > 0 ? height : image.height)
    }
}

/// Records copies into the store, one at a time, never on the main actor.
final class ClipboardRecorder: Sendable {
    let store: ClipboardStore
    private let policyState: Mutex<RecordingPolicy>
    private let names = Mutex<[String: String?]>([:])
    private let log = Log(category: "clipboard")
    /// How an app's name is found from its bundle ID when the copy names only the ID.
    private let lookUpName: @Sendable (String) -> String?

    init(store: ClipboardStore, policy: RecordingPolicy,
         lookUpName: @escaping @Sendable (String) -> String? = ClipboardRecorder.appName) {
        self.store = store
        self.policyState = Mutex(policy)
        self.lookUpName = lookUpName
    }

    var policy: RecordingPolicy {
        get { policyState.withLock { $0 } }
        set { policyState.withLock { $0 = newValue } }
    }

    /// Records every copy `stream` delivers until it ends or the task is cancelled.
    @concurrent
    func run(_ stream: AsyncStream<PasteboardSnapshot>) async {
        for await snapshot in stream {
            guard !Task.isCancelled else { return }
            await record(snapshot)
        }
    }

    /// Records one copy. Returns what the store did, or nil when it was skipped before the store.
    @concurrent
    @discardableResult
    func record(_ snapshot: PasteboardSnapshot) async -> ClipboardRecordResult? {
        let item: ClipboardItem
        switch ClipboardCapture.item(from: snapshot, policy: policy, sourceName: name(of:)) {
        case .success(var value):
            if value.kind == .image {
                // The original first, so the thumbnail is made from the best copy there is.
                let original = value.payloads.first { $0.type == ClipboardPayload.png } ?? value.payloads.first
                if let original, let thumbnail = Thumbnail.make(from: original.data) {
                    value.payloads.append(ClipboardPayload(type: ClipboardPayload.thumbnail, data: thumbnail.png))
                    value.text = ClipboardCapture.imageText(width: thumbnail.width, height: thumbnail.height)
                } else {
                    value.text = ClipboardCapture.imageText(width: nil, height: nil)
                }
            }
            item = value
        case .failure(let skip):
            if skip == .secret { log.debug("A secret copy was not kept") }
            return nil
        }
        do {
            let result = try await store.record(item)
            if case .rejected(let reason) = result { log.debug("Copy not kept: \(reason)") }
            return result
        } catch {
            log.error("Could not record a copy: \(error.localizedDescription)")
            return nil
        }
    }

    private func name(of bundleID: String) -> String? {
        if let known = names.withLock({ $0[bundleID] }) { return known }
        let found = lookUpName(bundleID)
        names.withLock { $0[bundleID] = found }
        return found
    }

    /// The app's name as Finder shows it, from its bundle ID.
    @Sendable static func appName(bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}
