public import Foundation

/// A file or folder Spotlight found.
public struct FileHit: Hashable, Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let isFolder: Bool

    public init(path: String, isFolder: Bool) {
        self.path = path
        self.isFolder = isFolder
    }

    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { url.lastPathComponent }
    /// The folder it is in, with the home folder as `~`.
    public var location: String { (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }
}

/// Searches files by name. Each call is one search: the stream yields what is found so far, newest list in place of
/// the last, and ends when the search has finished. Cancelling the task that reads it (or dropping the stream) stops
/// the search at once.
public protocol FileSearching: Sendable {
    /// Empty `text` lists the documents used in the last week, most recent first.
    func search(_ text: String) -> AsyncStream<[FileHit]>
}

/// Files through Spotlight (`NSMetadataQuery`), entirely off the main actor: each search runs its queries on a
/// serial operation queue of its own, which also receives their notifications, and reads only the first rows.
public final class SpotlightFileSearch: FileSearching {
    private let scopes: [String]

    public init(scopes: [String] = [NSMetadataQueryUserHomeScope, NSMetadataQueryLocalComputerScope]) {
        self.scopes = scopes
    }

    /// Far more than is ever listed. Gathering past it only costs time.
    static let gatherLimit = 1_000

    static var documents: NSPredicate {
        NSPredicate(format: "(ANY kMDItemContentTypeTree == 'public.content' OR ANY kMDItemContentTypeTree == 'public.folder') AND NOT (ANY kMDItemContentTypeTree == 'com.apple.application-bundle')")
    }

    /// Every typed word in the name, or (without text) a use in the last week.
    static func predicate(text: String, now: Date = Date()) -> NSPredicate {
        let words = text.split(whereSeparator: \.isWhitespace).map { NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, String($0)) }
        let recent = NSPredicate(format: "kMDItemLastUsedDate > %@", now.addingTimeInterval(-7 * 86_400) as NSDate)
        // NSMetadataQuery raises on an AND with a single subpredicate, so every term stays at this level.
        return NSCompoundPredicate(andPredicateWithSubpredicates: [documents] + (words.isEmpty ? [recent] : words))
    }

    /// The queries that answer `text`, the one whose rows are listed first leading. Spotlight hands over what it finds
    /// in no useful order and only the first rows are read, so names that begin with the text, which rank highest, are
    /// asked for by themselves. Under three bytes the text is in a great share of all names and is looked for nowhere else.
    static func predicates(text: String, now: Date = Date()) -> [NSPredicate] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [predicate(text: text, now: now)] }
        let beginning = NSCompoundPredicate(andPredicateWithSubpredicates: [documents, NSPredicate(format: "%K BEGINSWITH[cd] %@", NSMetadataItemFSNameKey, text)])
        return text.utf8.count < 3 ? [beginning] : [beginning, predicate(text: text, now: now)]
    }

    /// How many rows of each query are read.
    static func readLimit(text: String) -> Int { text.isEmpty ? 8 : 200 }

    /// Every hit once, those of the leading query first.
    static func merged(_ passes: [[FileHit]]) -> [FileHit] {
        var listed = Set<String>()
        return passes.joined().filter { listed.insert($0.path).inserted }
    }

    public func search(_ text: String) -> AsyncStream<[FileHit]> {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let (stream, continuation) = AsyncStream.makeStream(of: [FileHit].self, bufferingPolicy: .bufferingNewest(1))
        let run = SpotlightRun(text: text, scopes: scopes, continuation: continuation)
        continuation.onTermination = { _ in run.cancel() }
        run.start()
        return stream
    }
}

/// One search: its queries, their observers and the rows each reported last. Touched only on its own serial queue.
private final class SpotlightRun: @unchecked Sendable {
    private struct Pass {
        let query: NSMetadataQuery
        var observers: [any NSObjectProtocol] = []
        var hits: [FileHit] = []
        var gathering = true
    }

    private let text: String
    private let scopes: [String]
    private let continuation: AsyncStream<[FileHit]>.Continuation
    private let queue: OperationQueue
    private var passes: [Pass] = []
    private var cancelled = false

    init(text: String, scopes: [String], continuation: AsyncStream<[FileHit]>.Continuation) {
        self.text = text
        self.scopes = scopes
        self.continuation = continuation
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        queue.name = "Frog file search"
    }

    func start() { queue.addOperation { self.begin() } }
    func cancel() { queue.addOperation { self.end() } }

    private func begin() {
        guard !cancelled else { return }
        for predicate in SpotlightFileSearch.predicates(text: text) {
            let query = NSMetadataQuery()
            query.searchScopes = scopes
            query.predicate = predicate
            query.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
            // Delivered with the results; asked of each row instead it is a round trip to Spotlight per row.
            query.valueListAttributes = [NSMetadataItemContentTypeTreeKey]
            query.notificationBatchingInterval = 0.1
            query.operationQueue = queue
            passes.append(Pass(query: query))
        }
        for index in passes.indices {
            let query = passes[index].query
            passes[index].observers = [Notification.Name.NSMetadataQueryGatheringProgress, .NSMetadataQueryDidFinishGathering].map { name in
                NotificationCenter.default.addObserver(forName: name, object: query, queue: queue) { [weak self] notification in
                    guard let query = notification.object as? NSMetadataQuery else { return }
                    self?.report(query, finished: notification.name == .NSMetadataQueryDidFinishGathering)
                }
            }
        }
        for index in passes.indices where !passes[index].query.start() { finish(index) }
        if !passes.contains(where: \.gathering) {
            continuation.yield(SpotlightFileSearch.merged(passes.map(\.hits)))
            end()
        }
    }

    private func report(_ query: NSMetadataQuery, finished: Bool) {
        guard !cancelled, let index = passes.firstIndex(where: { $0.query === query && $0.gathering }) else { return }
        query.disableUpdates()
        let limit = min(SpotlightFileSearch.readLimit(text: text), query.resultCount)
        passes[index].hits = (0..<limit).compactMap { row in
            guard let item = query.result(at: row) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { return nil }
            let types = item.value(forAttribute: NSMetadataItemContentTypeTreeKey) as? [String] ?? []
            return FileHit(path: path, isFolder: types.contains("public.folder"))
        }
        if finished || (!text.isEmpty && query.resultCount >= SpotlightFileSearch.gatherLimit) {
            finish(index)
        } else {
            query.enableUpdates()
        }
        continuation.yield(SpotlightFileSearch.merged(passes.map(\.hits)))
        if !passes.contains(where: \.gathering) { end() }
    }

    private func finish(_ index: Int) {
        passes[index].query.stop()
        passes[index].gathering = false
        for observer in passes[index].observers { NotificationCenter.default.removeObserver(observer) }
        passes[index].observers = []
    }

    private func end() {
        guard !cancelled else { return }
        cancelled = true
        for index in passes.indices where passes[index].gathering { finish(index) }
        passes = []
        continuation.finish()
    }
}
