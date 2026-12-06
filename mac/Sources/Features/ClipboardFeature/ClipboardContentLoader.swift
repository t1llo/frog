import Foundation
import FrogPasteboard
import FrogStorage

/// Why an item could not be pasted or copied.
enum ClipboardError: Error, LocalizedError, Equatable {
    /// The entry was deleted, expired or cleared before it was pasted.
    case gone
    /// The history is not open (the database did not open).
    case unavailable

    var errorDescription: String? {
        switch self {
        case .gone: "That item is no longer in the clipboard history."
        case .unavailable: "Clipboard history is not available right now."
        }
    }
}

/// How a chosen item goes back on the pasteboard.
enum PasteMode: Sendable, Equatable {
    /// As it was copied: formatting, images and files included.
    case original
    /// Its plain text only (⇧↩). An image has none and pastes as the image.
    case plainText
}

/// Builds what to put on the pasteboard for a stored entry, loading its payloads only now, one at a time.
enum ClipboardContentLoader {
    @concurrent
    static func content(id: Int64, mode: PasteMode, store: ClipboardStore) async throws -> PasteboardContent {
        guard let entry = try await store.entry(id: id) else { throw ClipboardError.gone }
        return try await content(entry: entry, mode: mode) { type in try await store.payload(entryID: id, type: type) }
    }

    /// `payload` loads one payload's bytes by type.
    static func content(entry: ClipboardEntry, mode: PasteMode,
                        payload: (String) async throws -> Data?) async throws -> PasteboardContent {
        let types = entry.payloads.map(\.type)
        switch entry.row.kind {
        case .text:
            guard mode == .original, entry.row.isRichText else { return .text(entry.text) }
            let rtf = types.contains(ClipboardPayload.rtf) ? try await payload(ClipboardPayload.rtf) : nil
            let html = types.contains(ClipboardPayload.html) ? try await payload(ClipboardPayload.html) : nil
            if rtf == nil && html == nil { return .text(entry.text) }
            return .richText(plain: entry.text, rtf: rtf, html: html)
        case .link:
            return .text(entry.text)
        case .files:
            let paths = entry.text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            if mode == .plainText || paths.isEmpty { return .text(entry.text) }
            return .files(paths.map { URL(fileURLWithPath: $0) })
        case .image:
            // Every stored representation but Frog's own thumbnail, in the order they were copied.
            var item = PasteboardItem()
            for type in types where type != ClipboardPayload.thumbnail {
                if let data = try await payload(type) { item.set(data, for: type) }
            }
            guard !item.types.isEmpty else { throw ClipboardError.gone }
            return .contents(PasteboardContents(items: [item]))
        }
    }
}
