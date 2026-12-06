public import AppKit
import Darwin
import FrogCore

/// An installed application.
public struct AppInfo: Hashable, Sendable, Identifiable {
    public var id: String { bundleID ?? url.path }
    public let bundleID: String?
    public let name: String
    public let url: URL

    public init(bundleID: String?, name: String, url: URL) {
        self.bundleID = bundleID
        self.name = name
        self.url = url
    }
}

/// Installed apps, opening apps and files, and app icons. Features resolve it as `(any AppsService).self`.
@MainActor
public protocol AppsService: AnyObject {
    /// Every installed app, scanned off the main actor and cached; rescanned when an Applications folder changes.
    func installedApps() async -> [AppInfo]
    /// Opens (or brings forward) an app.
    func open(_ app: AppInfo) async throws
    func open(bundleID: String) async throws
    /// Opens a file or URL with its default app.
    func open(url: URL) async throws
    /// A small icon, cached.
    func icon(for app: AppInfo, size: CGFloat) -> NSImage
}

public enum AppsError: Error, Equatable {
    case notInstalled(String)
}

@MainActor
public final class LiveAppsService: AppsService {
    public static let defaultRoots: [URL] = [
        URL(fileURLWithPath: "/Applications"),
        URL(fileURLWithPath: "/Applications/Utilities"),
        URL(fileURLWithPath: "/System/Applications"),
        URL(fileURLWithPath: "/System/Applications/Utilities"),
        URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app").deletingLastPathComponent(),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
    ]

    private let roots: [URL]
    private var cache: [AppInfo]?
    private var scan: Task<[AppInfo], Never>?
    private var watchers: [any DispatchSourceFileSystemObject] = []
    private let icons = NSCache<NSString, NSImage>()
    private let log = Log(category: "apps")

    public init(roots: [URL] = LiveAppsService.defaultRoots) {
        self.roots = roots
        icons.countLimit = 400
    }

    public func installedApps() async -> [AppInfo] {
        if let cache { return cache }
        if let scan { return await scan.value }
        let roots = roots
        let task = Task.detached(priority: .userInitiated) { AppScanner.scan(roots: roots) }
        scan = task
        let apps = await task.value
        cache = apps
        scan = nil
        watchFolders()
        return apps
    }

    public func open(_ app: AppInfo) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: configuration)
    }

    public func open(bundleID: String) async throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw AppsError.notInstalled(bundleID)
        }
        try await open(AppInfo(bundleID: bundleID, name: url.deletingPathExtension().lastPathComponent, url: url))
    }

    public func open(url: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        if url.isFileURL, url.pathExtension == "app" {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    public func icon(for app: AppInfo, size: CGFloat) -> NSImage {
        let key = "\(app.url.path)#\(Int(size))" as NSString
        if let cached = icons.object(forKey: key) { return cached }
        let image = NSWorkspace.shared.icon(forFile: app.url.path)
        image.size = NSSize(width: size, height: size)
        icons.setObject(image, forKey: key)
        return image
    }

    /// Drops the cache when an Applications folder changes, so the next read rescans.
    private func watchFolders() {
        guard watchers.isEmpty else { return }
        for root in roots {
            let descriptor = Darwin.open(root.path, O_EVTONLY)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete],
                                                                   queue: .global(qos: .utility))
            source.setEventHandler { [weak self] in
                Task { @MainActor in self?.cache = nil }
            }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            watchers.append(source)
        }
    }
}

/// Reads app bundles from folders. Pure enough to test with a temporary folder.
public enum AppScanner {
    public static func scan(roots: [URL]) -> [AppInfo] {
        var seen = Set<String>()
        var apps: [AppInfo] = []
        let manager = FileManager.default
        for root in roots {
            guard let items = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                               options: [.skipsHiddenFiles]) else { continue }
            for url in items where url.pathExtension == "app" {
                let bundle = Bundle(url: url)
                let bundleID = bundle?.bundleIdentifier
                let key = bundleID ?? url.path
                guard seen.insert(key).inserted else { continue }
                let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? manager.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                apps.append(AppInfo(bundleID: bundleID, name: name, url: url))
            }
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
