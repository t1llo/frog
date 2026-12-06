import AppKit
import Foundation
import Testing
@testable import FrogApps

@Suite struct AppCatalogTests {
    /// A folder of fake app bundles, removed when the test ends.
    final class Folder {
        let root: URL
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("frog-apps-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        @discardableResult
        func app(_ relative: String, id: String?, name: String? = nil, displayName: String? = nil) throws -> URL {
            let url = root.appendingPathComponent(relative, isDirectory: true)
            let contents = url.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            var info: [String: Any] = ["CFBundlePackageType": "APPL"]
            info["CFBundleIdentifier"] = id
            info["CFBundleName"] = name
            info["CFBundleDisplayName"] = displayName
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            return url
        }
    }

    /// Finder's name is the folder name without its extension, as for most apps.
    func shown(_ path: String) -> String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }

    @Test func findsNestedAppsOnceWithTheirOtherNamesAndSkipsWhatIsNoApp() throws {
        let folder = try Folder()
        try folder.app("Zeta.app", id: "com.example.zeta", name: "ZetaBundle")
        try folder.app("Suite/Tools/Alpha.app", id: "com.example.alpha", displayName: "Alpha Pro")
        try folder.app("a/b/c/d/Deep.app", id: "com.example.deep")
        try folder.app("NoID.app", id: nil)
        try folder.app(".Hidden.app", id: "com.example.hidden")
        try FileManager.default.createSymbolicLink(at: folder.root.appendingPathComponent("Link.app"),
                                                   withDestinationURL: folder.root.appendingPathComponent("Zeta.app"))
        let apps = AppCatalogScanner.scan(roots: [folder.root, folder.root], includeFinder: false, displayName: shown)
        #expect(apps.map(\.name) == ["Alpha", "Zeta"])
        #expect(apps.map(\.bundleID) == ["com.example.alpha", "com.example.zeta"])
        #expect(apps[0].alternativeNames == ["Alpha Pro"])
        #expect(apps[1].alternativeNames == ["ZetaBundle"])
        #expect(apps[1].path == folder.root.appendingPathComponent("Zeta.app").resolvingSymlinksInPath().standardizedFileURL.path)
        // Finder's ".app" when it shows every extension is dropped.
        let withExtension = AppCatalogScanner.scan(roots: [folder.root], includeFinder: false) { self.shown($0) + ".app" }
        #expect(withExtension.map(\.name) == ["Alpha", "Zeta"])
        #expect(AppCatalogScanner.scan(roots: [folder.root.appendingPathComponent("missing")], includeFinder: false).isEmpty)
    }

    @Test func theCatalogueSharesAScanAndAnswersFromMemoryWhileFresh() async {
        let counter = Counter()
        let catalog = AppCatalog(freshFor: .seconds(60)) {
            counter.increment()
            return [CatalogApp(path: "/A.app", bundleID: "a", name: "A")]
        }
        async let first = catalog.load()
        async let second = catalog.load()
        let (a, b) = await (first, second)
        #expect(a == b)
        _ = await catalog.load()
        #expect(counter.value == 1)
        await catalog.invalidate()
        _ = await catalog.load()
        #expect(counter.value == 2)
        let stale = AppCatalog(freshFor: .zero) { counter.increment(); return [] }
        _ = await stale.load()
        _ = await stale.load()
        #expect(counter.value == 4)
    }

    @Test func invalidatingDuringAnInFlightScanTriggersANewScanNextLoad() async {
        let counter = Counter()
        let (entered, enterContinuation) = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        let catalog = AppCatalog(freshFor: .seconds(60)) {
            let n = counter.incrementAndGet()
            if n == 1 {
                enterContinuation.yield()
                enterContinuation.finish()
                _ = release.wait(timeout: .now() + 2)
            }
            return [CatalogApp(path: "/App\(n).app", bundleID: "com.example.app\(n)", name: "App \(n)")]
        }
        let first = Task { await catalog.load() }
        for await _ in entered {}
        await catalog.invalidate()
        release.signal()
        let initial = await first.value
        #expect(initial.map(\.name) == ["App 1"])
        let refreshed = await catalog.load()
        #expect(refreshed.map(\.name) == ["App 2"])
        #expect(counter.value == 2)
    }

    @Test @MainActor func liveAppsServiceInvalidationDuringInFlightScanDoesNotCacheStaleResults() async throws {
        let folder = try Folder()
        let root = folder.root
        let counter = Counter()
        let (entered, enterContinuation) = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        let service = LiveAppsService(roots: [root]) { _ in
            let n = counter.incrementAndGet()
            if n == 1 {
                enterContinuation.yield()
                enterContinuation.finish()
                _ = release.wait(timeout: .now() + 2)
            }
            return [AppInfo(bundleID: "com.example.v\(n)", name: "App \(n)",
                            url: root.appendingPathComponent("App\(n).app"))]
        }

        let first = Task { await service.installedApps() }
        for await _ in entered {}
        service.invalidateCache()
        release.signal()
        let initial = await first.value
        #expect(initial.map(\.name) == ["App 1"])

        let second = await service.installedApps()
        #expect(second.map(\.name) == ["App 2"])
        #expect(counter.value == 2)
    }

    @Test @MainActor func liveAppsServiceDeallocatesAndCancelsWatchers() async throws {
        let folder = try Folder()
        weak var weakService: LiveAppsService?
        do {
            let service = LiveAppsService(roots: [folder.root]) { _ in [] }
            weakService = service
            _ = await service.installedApps()
        }
        #expect(weakService == nil)
    }

    @Test @MainActor func activationPolicyOpenURLFailureAndAppSuffixStripping() async throws {
        #expect(AppActivation.requiresForeground(for: .regular))
        #expect(!AppActivation.requiresForeground(for: .accessory))
        #expect(!AppActivation.requiresForeground(for: .prohibited))

        let service = LiveAppsService(roots: []) { _ in [] }
        let missing = URL(fileURLWithPath: "/nonexistent-frog-test-\(UUID().uuidString).txt")
        await #expect(throws: AppsError.couldNotOpen(missing)) {
            try await service.open(url: missing)
        }

        #expect(AppScanner.stripAppExtension("My.app.Tool.app") == "My.app.Tool")
        #expect(AppScanner.stripAppExtension("foo.apple.app") == "foo.apple")
        #expect(AppScanner.stripAppExtension("Upper.APP") == "Upper")
        #expect(AppScanner.stripAppExtension("PlainName") == "PlainName")

        let folder = try Folder()
        try folder.app("My.app.Tool.app", id: "com.example.myapptool")
        let scanned = AppScanner.scan(roots: [folder.root])
        #expect(scanned.map(\.name) == ["My.app.Tool"])
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    func incrementAndGet() -> Int { lock.withLock { count += 1; return count } }
    var value: Int { lock.withLock { count } }
}
