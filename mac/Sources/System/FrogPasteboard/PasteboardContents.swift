public import Foundation

/// One pasteboard item as raw data, type by type, in the order its app declared them.
public struct PasteboardItem: Sendable, Equatable {
    public var types: [String]
    public var data: [String: Data]

    public init(types: [String] = [], data: [String: Data] = [:]) {
        self.types = types
        self.data = data
    }

    /// An item from `(type, data)` pairs, keeping their order.
    public init(_ pairs: [(String, Data)]) {
        types = pairs.map(\.0)
        data = Dictionary(pairs, uniquingKeysWith: { _, last in last })
    }

    public mutating func set(_ value: Data, for type: String) {
        if data[type] == nil { types.append(type) }
        data[type] = value
    }

    public var byteCount: Int { data.values.reduce(0) { $0 + $1.count } }
}

/// Everything on a pasteboard, raw: what a restore puts back and what clipboard history can paste again exactly.
public struct PasteboardContents: Sendable, Equatable {
    public var items: [PasteboardItem]
    public init(items: [PasteboardItem] = []) { self.items = items }

    public var isEmpty: Bool { items.isEmpty }
    public var allTypes: Set<String> { Set(items.flatMap(\.types)) }
    public var byteCount: Int { items.reduce(0) { $0 + $1.byteCount } }

    /// Marked by its app as a secret (concealed, transient, generated): never put back by a restore, so that a
    /// password manager's own clearing is not undone.
    public var isMarkedSecret: Bool { !allTypes.isDisjoint(with: PasteboardType.secretMarkers) }
}

/// What a feature asks Frog to put on the pasteboard.
public enum PasteboardContent: Sendable, Equatable {
    case text(String)
    /// Text with formatting; apps that cannot read RTF or HTML take the plain text.
    case richText(plain: String, rtf: Data?, html: Data?)
    /// An image, as PNG and/or TIFF. Give both for the widest reach (older apps read only TIFF).
    case image(png: Data?, tiff: Data?)
    case files([URL])
    /// Raw contents, such as a clipboard history entry pasted exactly as it was copied.
    case contents(PasteboardContents)

    /// The raw items for this content, without Frog's marks.
    public var contents: PasteboardContents {
        switch self {
        case .text(let text):
            return PasteboardContents(items: [PasteboardItem([(PasteboardType.string, Data(text.utf8))])])
        case .richText(let plain, let rtf, let html):
            var item = PasteboardItem()
            if let rtf { item.set(rtf, for: PasteboardType.rtf) }
            if let html { item.set(html, for: PasteboardType.html) }
            item.set(Data(plain.utf8), for: PasteboardType.string)
            return PasteboardContents(items: [item])
        case .image(let png, let tiff):
            var item = PasteboardItem()
            if let png { item.set(png, for: PasteboardType.png) }
            if let tiff { item.set(tiff, for: PasteboardType.tiff) }
            return PasteboardContents(items: [item])
        case .files(let urls):
            return PasteboardContents(items: urls.map { PasteboardItem([(PasteboardType.fileURL, Data($0.absoluteString.utf8))]) })
        case .contents(let contents):
            return contents
        }
    }
}

/// How a write treats clipboard history and other Macs.
public struct WriteOptions: Sendable, Equatable {
    public enum History: Sendable, Equatable {
        /// The watcher does not report the write (a paste helper, a restore).
        case skip
        /// The watcher reports it with `fromFrog`, so history keeps it (a result Frog produced).
        case record
    }

    public var history: History
    /// Marked concealed and kept on this Mac: never stored by any clipboard manager, never sent over Handoff.
    public var concealed: Bool
    /// Written as the source app (`org.nspasteboard.source`).
    public var sourceBundleID: String?

    public init(history: History = .skip, concealed: Bool = false, sourceBundleID: String? = WriteOptions.frogBundleID) {
        self.history = history
        self.concealed = concealed
        self.sourceBundleID = sourceBundleID
    }

    public static let frogBundleID = Bundle.main.bundleIdentifier ?? "xyz.beffa.frog"

    /// `contents` with Frog's marks added to its first item.
    public func marked(_ contents: PasteboardContents) -> PasteboardContents {
        var marked = contents
        if marked.items.isEmpty { marked.items = [PasteboardItem()] }
        marked.items[0].set(Data(), for: PasteboardType.frogWrite)
        if history == .record { marked.items[0].set(Data(), for: PasteboardType.frogRecord) }
        if concealed { marked.items[0].set(Data(), for: PasteboardType.concealed) }
        if let sourceBundleID, marked.items[0].data[PasteboardType.source] == nil {
            marked.items[0].set(Data(sourceBundleID.utf8), for: PasteboardType.source)
        }
        return marked
    }
}
