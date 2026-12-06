public import Foundation

/// An installed application as the command bar searches it: the name Finder shows, plus the bundle and file names
/// that differ from it (an app is found under any of them).
public struct CatalogApp: Hashable, Sendable, Identifiable {
    /// The app's resolved, standardised path. Stable across scans, so learned choices keep pointing at it.
    public var id: String { path }
    public let path: String
    public let bundleID: String
    public let name: String
    public let alternativeNames: [String]

    public init(path: String, bundleID: String, name: String, alternativeNames: [String] = []) {
        self.path = path
        self.bundleID = bundleID
        self.name = name
        self.alternativeNames = alternativeNames
    }

    public var url: URL { URL(fileURLWithPath: path) }
}

/// Finds installed applications in the usual folders, as the old app's catalogue did: apps nested up to three
/// folders deep (suites), Safari in the system cryptex, Finder, each once by its resolved path. Pure enough to test
/// with a temporary folder; runs off the main actor.
public enum AppCatalogScanner {
    public static let defaultRoots: [URL] = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Library/CoreServices/Applications", isDirectory: true),
    ]

    static let finderPath = "/System/Library/CoreServices/Finder.app"

    /// `displayName` gives the name Finder shows for a path (which also registers a bundle Launch Services did not
    /// know yet). `includeFinder` adds Finder, which lives outside every Applications folder.
    public static func scan(roots: [URL] = defaultRoots, includeFinder: Bool = true,
                            displayName: (String) -> String = { FileManager.default.displayName(atPath: $0) }) -> [CatalogApp] {
        let manager = FileManager.default
        var seen = Set<String>()
        var apps: [CatalogApp] = []
        for root in roots {
            guard let contents = manager.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            // Links to apps (Safari's in /Applications is hidden) are read before the recursive walk.
            var urls = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            while let item = contents.nextObject() {
                // Suites nest their apps up to three folders deep. Below that are documents and helpers, by the thousand.
                if contents.level > 3 { contents.skipDescendants() }
                if let url = item as? URL { urls.append(url) }
            }
            for url in urls where url.pathExtension.lowercased() == "app" {
                let path = url.resolvingSymlinksInPath().standardizedFileURL.path
                guard !seen.contains(path), let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier else { continue }
                seen.insert(path)
                apps.append(app(path: path, bundle: bundle, bundleID: bundleID, displayName: displayName))
            }
        }
        if includeFinder, manager.fileExists(atPath: finderPath), seen.insert(finderPath).inserted {
            apps.append(CatalogApp(path: finderPath, bundleID: "com.apple.finder", name: "Finder"))
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func app(path: String, bundle: Bundle, bundleID: String,
                            displayName: (String) -> String) -> CatalogApp {
        // Finder appends the extension when it is set to show all of them.
        let shown = displayName(path)
        let name = shown.lowercased().hasSuffix(".app") ? String(shown.dropLast(4)) : shown
        var listed: Set<String> = [name]
        let others = (["CFBundleDisplayName", "CFBundleName"].compactMap { bundle.object(forInfoDictionaryKey: $0) as? String }
            + [URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent])
            .filter { !$0.isEmpty && listed.insert($0).inserted }
        return CatalogApp(path: path, bundleID: bundleID, name: name, alternativeNames: others)
    }
}

/// The installed applications, scanned off the main actor. Callers that arrive during a scan share it, and a scan
/// younger than `freshFor` is answered from memory, so opening the command bar often never scans twice a minute.
public actor AppCatalog {
    private let scan: @Sendable () -> [CatalogApp]
    private let freshFor: Duration
    private var apps: [CatalogApp] = []
    private var scannedAt: ContinuousClock.Instant?
    private var pending: Task<[CatalogApp], Never>?
    private var generation = 0

    public init(freshFor: Duration = .seconds(60), scan: @escaping @Sendable () -> [CatalogApp] = { AppCatalogScanner.scan() }) {
        self.freshFor = freshFor
        self.scan = scan
    }

    /// The apps from the last scan, or a new scan when that one is stale.
    public func load() async -> [CatalogApp] {
        if let scannedAt, scannedAt.duration(to: .now) < freshFor { return apps }
        if let pending { return await pending.value }
        let scan = scan
        let startedGeneration = generation
        let task = Task.detached(priority: .utility) { scan() }
        pending = task
        let found = await task.value
        apps = found
        scannedAt = generation == startedGeneration ? .now : nil
        pending = nil
        return found
    }

    /// The next `load()` scans again.
    public func invalidate() {
        generation &+= 1
        scannedAt = nil
    }
}
