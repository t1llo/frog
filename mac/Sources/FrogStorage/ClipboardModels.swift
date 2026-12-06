public import Foundation

/// What a clipboard entry holds, decided by whoever reads the pasteboard.
public enum ClipboardKind: String, Sendable, Codable, CaseIterable {
    /// Plain or rich text; rich text carries its RTF or HTML as payloads.
    case text
    /// A single web address.
    case link
    /// An image; its bytes are a payload (PNG, TIFF, JPEG…), its text may be empty.
    case image
    /// Files copied in Finder; the text is their paths, one per line.
    case files
}

/// The app a copy was made in.
public struct ClipboardSource: Sendable, Hashable, Codable {
    public var bundleID: String?
    public var name: String?

    public init(bundleID: String? = nil, name: String? = nil) {
        self.bundleID = bundleID
        self.name = name
    }
}

/// One representation of a copy besides its plain text: RTF, HTML, an image, a thumbnail the feature made.
public struct ClipboardPayload: Sendable, Hashable {
    /// The pasteboard type (UTI) it was read as, such as `public.rtf`, `public.html` or `public.png`.
    public var type: String
    public var data: Data

    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }

    public static let rtf = "public.rtf"
    public static let html = "public.html"
    public static let png = "public.png"
    public static let tiff = "public.tiff"
    public static let jpeg = "public.jpeg"
    /// A small preview image the Clipboard feature makes for lists; Frog's own type.
    public static let thumbnail = "xyz.beffa.frog.thumbnail"
}

/// A copy to record, as the pasteboard watcher read it.
public struct ClipboardItem: Sendable {
    public var kind: ClipboardKind
    /// The plain text: the copied text, the address of a link, the file paths (one per line), or empty.
    public var text: String
    public var payloads: [ClipboardPayload]
    public var source: ClipboardSource?
    /// Every type the pasteboard item declared. A concealed, transient or generated mark among them keeps the
    /// copy out of the history (see `ClipboardSecrecy`).
    public var pasteboardTypes: [String]
    public var date: Date

    public init(kind: ClipboardKind = .text, text: String, payloads: [ClipboardPayload] = [],
                source: ClipboardSource? = nil, pasteboardTypes: [String] = [], date: Date = Date()) {
        self.kind = kind
        self.text = text
        self.payloads = payloads
        self.source = source
        self.pasteboardTypes = pasteboardTypes
        self.date = date
    }

    /// Files copied in Finder, as one entry.
    public static func files(_ urls: [URL], source: ClipboardSource? = nil, pasteboardTypes: [String] = [],
                             date: Date = Date()) -> ClipboardItem {
        ClipboardItem(kind: .files, text: urls.map(\.path).joined(separator: "\n"), source: source,
                      pasteboardTypes: pasteboardTypes, date: date)
    }
}

/// A clipboard entry as lists show it: no full text and no payloads, so a list of hundreds loads in a moment.
public struct ClipboardRow: Sendable, Hashable, Identifiable {
    public var id: Int64
    public var kind: ClipboardKind
    /// One line of at most `ClipboardStore.previewLength` characters.
    public var preview: String
    /// The payload types it has, such as `public.html` or `public.png`.
    public var formats: [String]
    public var source: ClipboardSource?
    /// When it was first copied, and when last (the list's order).
    public var firstCopiedAt: Date
    public var copiedAt: Date
    public var copyCount: Int
    public var pinned: Bool
    /// Its text and payloads together, in bytes.
    public var byteSize: Int

    public var isRichText: Bool { formats.contains(ClipboardPayload.rtf) || formats.contains(ClipboardPayload.html) }
    public var hasThumbnail: Bool { formats.contains(ClipboardPayload.thumbnail) }
}

/// A whole entry: the row, its full text and what payloads it has. The payload bytes load one at a time with
/// `ClipboardStore.payload(entryID:type:)`.
public struct ClipboardEntry: Sendable, Hashable, Identifiable {
    public var row: ClipboardRow
    public var text: String
    public var payloads: [Payload]

    public var id: Int64 { row.id }

    public struct Payload: Sendable, Hashable {
        public var type: String
        public var byteCount: Int
        /// Whether its bytes live in a file next to the database rather than inside it.
        public var isExternal: Bool
    }
}

/// How much history is kept. Pinned entries are never removed by any of these limits, and do not count toward
/// them.
public struct ClipboardRetention: Sendable, Hashable, Codable {
    /// How many unpinned entries are kept; the oldest go first.
    public var maxCount: Int
    /// How long an unpinned entry is kept since it was last copied; nil keeps them regardless of age.
    public var maxAge: TimeInterval?
    /// The most all unpinned entries may take together, text and payloads; the oldest go first, never the newest.
    public var maxBytes: Int

    public init(maxCount: Int = 500, maxAge: TimeInterval? = 30 * 86_400, maxBytes: Int = 512 * 1024 * 1024) {
        self.maxCount = max(1, maxCount)
        self.maxAge = maxAge
        self.maxBytes = max(1, maxBytes)
    }

    public static let `default` = ClipboardRetention()
}

/// The largest copies the history accepts.
public struct ClipboardLimits: Sendable, Hashable {
    /// Longer text is not recorded (the old app's limit).
    public var maxTextBytes: Int
    /// A larger payload is left out of the entry; an image entry without any image left is not recorded.
    public var maxPayloadBytes: Int
    /// Payloads up to this size stay inside the database, larger ones go to a file next to it. SQLite reads and
    /// writes blobs under ~100 KB faster than the file system does, and larger ones slower, while large blobs
    /// also bloat the database and its WAL.
    public var inlinePayloadBytes: Int

    public init(maxTextBytes: Int = 512 * 1024, maxPayloadBytes: Int = 32 * 1024 * 1024,
                inlinePayloadBytes: Int = 128 * 1024) {
        self.maxTextBytes = maxTextBytes
        self.maxPayloadBytes = maxPayloadBytes
        self.inlinePayloadBytes = inlinePayloadBytes
    }

    public static let `default` = ClipboardLimits()
}

/// What `ClipboardStore.record` did with a copy.
public enum ClipboardRecordResult: Sendable, Hashable {
    /// A new entry.
    case inserted(id: Int64)
    /// The same content was in the history already; it moved to the top with this copy's source and payloads.
    case moved(id: Int64)
    /// Not recorded.
    case rejected(ClipboardRejection)

    public var id: Int64? {
        switch self {
        case .inserted(let id), .moved(let id): id
        case .rejected: nil
        }
    }
}

public enum ClipboardRejection: Sendable, Hashable {
    /// The pasteboard item carries a concealed, transient or generated mark.
    case markedSecret
    /// The text looks like a password, key or token.
    case looksSecret(ClipboardSecret)
    /// Nothing to keep: empty text and no image or files.
    case empty
    /// Larger than `ClipboardLimits` allow.
    case tooLarge
    /// Immediately pruned by retention (for example older than `ClipboardRetention.maxAge`).
    case expired
}
