import AppKit
import FrogAccessibility
import Observation

/// What the page shows: the organizer's state, a shortcut problem, and the picture of the bar.
@MainActor
@Observable
final class HiddenBarModel {
    var organizer: MenuBarOrganizer?
    var shortcutError: String?
    /// The bar as Accessibility last read it, nil until it could (the page then shows sample icons).
    private(set) var liveElements: [PreviewElement]?
    /// Pictures of Frog's own non-helper items, by the index `PreviewElement.frogItem` carries.
    private(set) var frogItemImages: [NSImage] = []

    @ObservationIgnored private let scanner: MenuBarScanner?
    @ObservationIgnored private let runningApps: @MainActor () -> [MenuBarScanner.App]
    @ObservationIgnored private let frogStatusItems: @MainActor ([CGRect]) -> [(frame: CGRect, image: NSImage)]
    @ObservationIgnored private var previewLoop: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var pageVisible = false

    init(accessibility: (any AccessibilityService)?,
         runningApps: (@MainActor () -> [MenuBarScanner.App])? = nil,
         frogStatusItems: (@MainActor ([CGRect]) -> [(frame: CGRect, image: NSImage)])? = nil) {
        scanner = accessibility.map { MenuBarScanner(accessibility: $0) }
        self.runningApps = runningApps ?? Self.liveRunningApps
        self.frogStatusItems = frogStatusItems ?? Self.liveFrogStatusItems
    }

    isolated deinit {
        previewLoop?.cancel()
        refreshTask?.cancel()
    }

    /// The page tells whether it can be seen. Out of sight it must not hold the icons open, and the picture stops
    /// being refreshed.
    func setPageVisible(_ visible: Bool) {
        guard pageVisible != visible else { return }
        pageVisible = visible
        organizer?.setSettingsVisible(visible)
        if visible { startPreview() } else { stopPreview() }
    }

    /// Reads the bar now and every few seconds while the page is visible. Nothing runs while it isn't.
    private func startPreview() {
        previewLoop?.cancel()
        previewLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshPreview()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    func stopPreview() {
        previewLoop?.cancel(); previewLoop = nil
        refreshTask?.cancel(); refreshTask = nil
    }

    /// A new organizer (the feature started again while the page may be open): it learns whether the page is seen.
    func attach(_ organizer: MenuBarOrganizer?) {
        self.organizer = organizer
        guard let organizer else {
            if liveElements != nil { liveElements = nil }
            if !frogItemImages.isEmpty { frogItemImages = [] }
            return
        }
        guard pageVisible else { return }
        organizer.setSettingsVisible(true)
        startPreview()
    }

    /// After the arrow changed the bar: WindowServer moves the items a moment later, so look once it has.
    func refreshSoon() {
        guard pageVisible else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1100))
            guard !Task.isCancelled else { return }
            await self?.refreshPreview()
        }
    }

    func refreshPreview() async {
        guard let scanner, scanner.accessibility.isTrusted, let organizer, organizer.isInstalled else {
            if liveElements != nil { liveElements = nil }
            if !frogItemImages.isEmpty { frogItemImages = [] }
            return
        }
        let apps = runningApps()
        let entries = await scanner.scan(apps)
        guard !Task.isCancelled, let organizer = self.organizer, organizer.isInstalled else { return }
        // Frog's own items, read here on the main actor where their windows live.
        let helperWindows = HelperItem.allCases.compactMap { organizer.helperFrame($0) }
        let frogItems = frogStatusItems(helperWindows)
        let elements = MenuBarArrangement.elements(entries: entries, frogItems: frogItems.map(\.frame),
                                                   arrow: organizer.helperFrame(.toggle), divider: organizer.helperFrame(.divider),
                                                   permanent: organizer.helperFrame(.permanentDivider))
        // Without any item of another app, Accessibility gave nothing useful: keep the sample picture.
        let live = elements.contains { if case .entry = $0 { true } else { false } } ? elements : nil
        if live != liveElements { liveElements = live }
        frogItemImages = live == nil ? [] : frogItems.map(\.image)
    }

    private static func liveRunningApps() -> [MenuBarScanner.App] {
        let own = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { app -> MenuBarScanner.App? in
            guard app.processIdentifier != own, !app.isTerminated else { return nil }
            return MenuBarScanner.App(pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                                      name: app.localizedName ?? app.bundleIdentifier ?? "App")
        }
    }

    private static func liveFrogStatusItems(excluding helperWindows: [CGRect]) -> [(frame: CGRect, image: NSImage)] {
        NSApp.windows.filter { window in
            window.className.contains("StatusBarWindow") && window.isVisible && !helperWindows.contains(window.frame)
        }.map { ($0.frame, snapshot($0)) }
    }

    /// A picture of one of Frog's own status items, drawn from its window.
    private static func snapshot(_ window: NSWindow) -> NSImage {
        guard let view = window.contentView, view.bounds.width > 0,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return NSImage() }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }
}
