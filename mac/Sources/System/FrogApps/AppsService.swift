public import AppKit
import ApplicationServices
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

public enum AppsError: Error, Equatable, LocalizedError {
    case notInstalled(String)
    case didNotActivate(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let id):
            "\(id) isn't installed."
        case .didNotActivate(let name):
            "\(name) opened, but macOS did not bring it forward. Check Accessibility permission in Settings."
        }
    }
}

/// Brings an opened application reliably into the foreground: unhides it, requests activation, and falls back to
/// Accessibility `AXFrontmost` (with a 0.1 s timeout) when macOS leaves another app in front. Pure over its
/// closures so the activation order and retries can be tested without launching real apps.
public enum AppActivation {
    public static func bringForward(
        unhide: () -> Void,
        activate: () -> Bool,
        axFrontmost: () async -> Bool,
        isFrontmost: () -> Bool,
        pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(20)) },
        maxPolls: Int = 15,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> Bool {
        try Task.checkCancellation()
        unhide()
        if isFrontmost() { return true }
        let requested = activate()
        try Task.checkCancellation()
        if isFrontmost() { return true }
        // Activation is a request, not proof of foreground ownership.
        let forwarded = await axFrontmost()
        try Task.checkCancellation()
        guard requested || forwarded else { return false }
        for _ in 0..<maxPolls {
            try Task.checkCancellation()
            if isFrontmost() { return true }
            try await pause()
        }
        try Task.checkCancellation()
        return isFrontmost()
    }
}

private actor ApplicationForeground {
    static let shared = ApplicationForeground()

    func request(pid: pid_t) -> Bool {
        guard !Task.isCancelled, AXIsProcessTrusted() else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        return AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success
    }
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
        try await openApplication(at: app.url, name: app.name)
    }

    public func open(bundleID: String) async throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw AppsError.notInstalled(bundleID)
        }
        try await open(AppInfo(bundleID: bundleID, name: url.deletingPathExtension().lastPathComponent, url: url))
    }

    public func open(url: URL) async throws {
        if url.isFileURL, url.pathExtension == "app" {
            try await openApplication(at: url, name: url.deletingPathExtension().lastPathComponent)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    private func openApplication(at url: URL, name: String) async throws {
        try Task.checkCancellation()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.hides = false
        // Launch Services sends reopen even when the process already exists.
        let running = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        let pid = running.processIdentifier
        let activated = try await AppActivation.bringForward(
            unhide: { running.unhide() },
            activate: { running.activate() },
            axFrontmost: { await ApplicationForeground.shared.request(pid: pid) },
            isFrontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid })
        guard activated else { throw AppsError.didNotActivate(name) }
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
