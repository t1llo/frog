public import Foundation
import AppKit
import Synchronization

/// One pasteboard, as the watcher, the reader and the writer see it. The live one wraps an `NSPasteboard`; tests use
/// a named private pasteboard or `InMemoryPasteboard`, never the general one.
public protocol PasteboardAccess: Sendable {
    var changeCount: Int { get }
    /// The types of each item, in the order its app declared them.
    func itemTypes() -> [[String]]
    func data(item: Int, type: String) -> Data?
    /// Text of `type`, converted by the pasteboard where it can (UTF-16 plain text, for one).
    func string(item: Int, type: String) -> String?
    /// Replaces the contents. `localOnly` keeps them off Handoff and other Macs. Returns the new change count, or nil
    /// when the pasteboard refused the write.
    func write(_ contents: PasteboardContents, localOnly: Bool) -> Int?
    /// Replaces the contents only while `changeCount` matches `ifChangeCount` (when non-nil), checked atomically
    /// inside the pasteboard lock when supported. Returns the new change count, or nil if skipped or refused.
    func write(_ contents: PasteboardContents, localOnly: Bool, ifChangeCount: Int?) -> Int?
}

extension PasteboardAccess {
    public func write(_ contents: PasteboardContents, localOnly: Bool, ifChangeCount: Int?) -> Int? {
        if let ifChangeCount, changeCount != ifChangeCount { return nil }
        return write(contents, localOnly: localOnly)
    }

    /// Everything, raw, for a later restore. Reading promised data can take a while: never call it on the main actor.
    public func readAll() -> PasteboardContents {
        let types = itemTypes()
        return PasteboardContents(items: types.indices.map { index in
            PasteboardItem(types[index].compactMap { type in data(item: index, type: type).map { (type, $0) } })
        })
    }
}

/// An `NSPasteboard`, read and written one call at a time. `NSPasteboard` talks to the pasteboard server over IPC and
/// tolerates any thread; the lock keeps a read from seeing half of a write from this process.
public final class SystemPasteboard: PasteboardAccess, @unchecked Sendable {
    private let pasteboard: NSPasteboard
    private let lock = Mutex(())

    /// The pasteboard Copy and Paste use.
    public static let general = SystemPasteboard(NSPasteboard.general)

    /// A private pasteboard, for tests and scratch work.
    public convenience init(name: String) {
        self.init(NSPasteboard(name: NSPasteboard.Name(name)))
    }

    init(_ pasteboard: NSPasteboard) { self.pasteboard = pasteboard }

    public var name: String { pasteboard.name.rawValue }

    public var changeCount: Int { pasteboard.changeCount }

    public func itemTypes() -> [[String]] {
        lock.withLock { _ in (pasteboard.pasteboardItems ?? []).map { $0.types.map(\.rawValue) } }
    }

    public func data(item: Int, type: String) -> Data? {
        lock.withLock { _ in
            guard let items = pasteboard.pasteboardItems, items.indices.contains(item) else { return nil }
            return items[item].data(forType: NSPasteboard.PasteboardType(type))
        }
    }

    public func string(item: Int, type: String) -> String? {
        lock.withLock { _ in
            guard let items = pasteboard.pasteboardItems, items.indices.contains(item) else { return nil }
            return items[item].string(forType: NSPasteboard.PasteboardType(type))
        }
    }

    public func write(_ contents: PasteboardContents, localOnly: Bool) -> Int? {
        write(contents, localOnly: localOnly, ifChangeCount: nil)
    }

    public func write(_ contents: PasteboardContents, localOnly: Bool, ifChangeCount: Int?) -> Int? {
        lock.withLock { _ in
            if let ifChangeCount, pasteboard.changeCount != ifChangeCount { return nil }
            if localOnly { pasteboard.prepareForNewContents(with: .currentHostOnly) } else { pasteboard.clearContents() }
            guard !contents.items.isEmpty else { return pasteboard.changeCount }
            let items = contents.items.map { raw in
                let item = NSPasteboardItem()
                for type in raw.types { if let data = raw.data[type] { item.setData(data, forType: NSPasteboard.PasteboardType(type)) } }
                return item
            }
            return pasteboard.writeObjects(items) ? pasteboard.changeCount : nil
        }
    }

    /// Releases a private pasteboard's storage on the pasteboard server.
    public func releaseGlobally() { pasteboard.releaseGlobally() }
}

/// A pasteboard in memory, for tests and previews. `onRead` lets a test change the contents in the middle of a read.
public final class InMemoryPasteboard: PasteboardAccess, @unchecked Sendable {
    private struct State {
        var contents = PasteboardContents()
        var changeCount = 0
        var localOnly = false
        var writes = 0
    }
    private let state = Mutex(State())
    private let onRead = Mutex<(@Sendable (String) -> Void)?>(nil)

    /// Called on every data or string read, with the type read: lets a test copy in the middle of a read.
    public func setOnRead(_ handler: (@Sendable (String) -> Void)?) { onRead.withLock { $0 = handler } }

    public init(_ contents: PasteboardContents = PasteboardContents()) {
        state.withLock { $0.contents = contents }
    }

    public var changeCount: Int { state.withLock { $0.changeCount } }
    public var contents: PasteboardContents { state.withLock { $0.contents } }
    public var lastWriteWasLocalOnly: Bool { state.withLock { $0.localOnly } }
    /// Writes through `write(_:localOnly:)`, not `copy(_:)`.
    public var writeCount: Int { state.withLock { $0.writes } }

    /// What another app copying would do: new contents and a new change count.
    @discardableResult
    public func copy(_ contents: PasteboardContents) -> Int {
        state.withLock { $0.contents = contents; $0.changeCount += 1; return $0.changeCount }
    }

    @discardableResult
    public func copy(text: String, extra: [(String, Data)] = []) -> Int {
        copy(PasteboardContents(items: [PasteboardItem([(PasteboardType.string, Data(text.utf8))] + extra)]))
    }

    public func itemTypes() -> [[String]] { state.withLock { $0.contents.items.map(\.types) } }

    public func data(item: Int, type: String) -> Data? {
        onRead.withLock { $0 }?(type)
        return state.withLock { state in
            state.contents.items.indices.contains(item) ? state.contents.items[item].data[type] : nil
        }
    }

    public func string(item: Int, type: String) -> String? {
        data(item: item, type: type).flatMap { String(data: $0, encoding: .utf8) }
    }

    public func write(_ contents: PasteboardContents, localOnly: Bool) -> Int? {
        write(contents, localOnly: localOnly, ifChangeCount: nil)
    }

    public func write(_ contents: PasteboardContents, localOnly: Bool, ifChangeCount: Int?) -> Int? {
        state.withLock { state in
            if let ifChangeCount, state.changeCount != ifChangeCount { return nil }
            state.contents = contents; state.changeCount += 1; state.localOnly = localOnly; state.writes += 1
            return state.changeCount
        }
    }
}
