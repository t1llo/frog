public import AppKit

/// Brings an app's next window forward. Shortcuts uses it when an app's shortcut is pressed while that app is in
/// front. The composition root registers one built on FrogWindows' `WindowService`
/// (`services.register((any AppWindowCycling).self, …)`); without one, the app hides instead.
@MainActor
public protocol AppWindowCycling: AnyObject {
    /// Focuses the window of `pid` that should come next. False when it has fewer than two windows to go through.
    func focusNextWindow(of pid: pid_t) async -> Bool
}

/// Which of an app's windows comes next, for an `AppWindowCycling`: the one used longest ago, so pressing again
/// and again goes through all of them, as ⌘` does. `windows` are in most-recently-used order.
public enum AppWindowCycle {
    public static func next<ID: Equatable>(in windows: [ID], focused: ID?) -> ID? {
        guard windows.count > 1 else { return nil }
        let candidate = windows.last
        return candidate == focused ? windows.first(where: { $0 != focused }) : candidate
    }
}

/// The running apps, as far as an app's shortcut needs them. Live it is `NSWorkspace` and `NSRunningApplication`;
/// tests pass a fake.
@MainActor
protocol AppSwitching: AnyObject {
    /// Where the app is now, or nil when it can't be found.
    func resolve(_ app: AppTarget) -> URL?
    /// The process of the app at `url` when it runs and is the frontmost app.
    func frontmostProcess(of app: AppTarget, at url: URL) -> pid_t?
    func hide(_ pid: pid_t)
    /// After opening: shows the app if it was hidden and brings it forward.
    func bringForward(_ app: AppTarget, at url: URL)
    /// Hides the frontmost app other than Frog.
    func hideFrontmostApp() -> Bool
}

/// Finds an app by its stored path, then by bundle ID, then by name. The stored copy wins while it is still the
/// app the binding names: copies such as Xcode and Xcode-beta share a bundle ID. Pure, so it is tested with fakes.
struct AppLocator: Sendable {
    var exists: @Sendable (URL) -> Bool
    var bundleID: @Sendable (URL) -> String?
    var lookup: @Sendable (String) -> URL?
    var folders: [URL]

    func resolve(_ app: AppTarget) -> URL? {
        if let path = app.path {
            let stored = URL(fileURLWithPath: path)
            if exists(stored), app.bundleID == nil || bundleID(stored) == app.bundleID { return stored }
        }
        if let id = app.bundleID, let url = lookup(id) { return url }
        let name = app.name.hasSuffix(".app") ? app.name : app.name + ".app"
        guard !app.name.isEmpty else { return nil }
        return folders.lazy.map { $0.appendingPathComponent(name) }.first(where: exists)
    }

    static let live = AppLocator(
        exists: { FileManager.default.fileExists(atPath: $0.path) },
        bundleID: { Bundle(url: $0)?.bundleIdentifier },
        lookup: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
        folders: ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                  NSHomeDirectory() + "/Applications"].map { URL(fileURLWithPath: $0, isDirectory: true) })
}

@MainActor
final class LiveAppSwitching: AppSwitching {
    private let locator: AppLocator

    init(locator: AppLocator = .live) { self.locator = locator }

    func resolve(_ app: AppTarget) -> URL? { locator.resolve(app) }

    func frontmostProcess(of app: AppTarget, at url: URL) -> pid_t? {
        guard let front = NSWorkspace.shared.frontmostApplication, matches(front, app, url) else { return nil }
        return front.processIdentifier
    }

    func hide(_ pid: pid_t) {
        NSRunningApplication(processIdentifier: pid)?.hide()
    }

    func bringForward(_ app: AppTarget, at url: URL) {
        // Opening activates, but an app that was hidden stays hidden on some versions of macOS, and an accessory
        // app's activation request can be ignored; ask again for the one copy that runs from `url`.
        guard let running = running(app, url) else { return }
        if running.isHidden { running.unhide() }
        if !running.isActive { running.activate() }
    }

    func hideFrontmostApp() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        return front.hide()
    }

    private func running(_ app: AppTarget, _ url: URL) -> NSRunningApplication? {
        let candidates = app.bundleID.map { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            ?? NSWorkspace.shared.runningApplications
        return candidates.first { matches($0, app, url) }
    }

    /// The same copy: by its bundle's location, or by bundle ID when the location isn't known.
    private func matches(_ running: NSRunningApplication, _ app: AppTarget, _ url: URL) -> Bool {
        if let bundle = running.bundleURL { return bundle.standardizedFileURL.path == url.standardizedFileURL.path }
        return app.bundleID != nil && running.bundleIdentifier == app.bundleID
    }
}
