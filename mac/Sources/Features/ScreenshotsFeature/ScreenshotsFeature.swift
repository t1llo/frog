import AppKit
public import FrogCore
public import SwiftUI
import FrogCapture
import FrogKit
import FrogPasteboard

/// Copies every screenshot taken with macOS's own tool (⇧⌘3, ⇧⌘4, ⇧⌘5) to the clipboard, so it pastes straight into
/// an agent or a chat. The watch runs only while the feature is on; idle, it costs nothing. Off by default, as in the
/// old app: it replaces the clipboard on every screenshot.
@MainActor
public final class ScreenshotsFeature: Feature {
    public static let info = FeatureInfo(id: "screenshots", name: "Screenshots", symbol: "camera.viewfinder", group: .tools,
                                         summary: "Copy every screenshot to the clipboard", enabledByDefault: false)
    static let copyLatestID: ActionID = "screenshots.copy-latest"

    private let context: FeatureContext
    let settings: SettingsBox<ScreenshotsSettings>
    let model = ScreenshotsModel()
    private var watch: Task<Void, Never>?
    private var policy = CopyPolicy()
    private let now: @Sendable () -> Date
    private let playSound: @MainActor () -> Void

    public convenience init(context: FeatureContext) {
        self.init(context: context, now: { Date() }, playSound: { NSSound(named: "Tink")?.play() })
    }

    init(context: FeatureContext, now: @escaping @Sendable () -> Date, playSound: @escaping @MainActor () -> Void) {
        self.context = context
        self.now = now
        self.playSound = playSound
        settings = context.settings(ScreenshotsSettings.self)
    }

    private var capture: any CaptureService { context.service((any CaptureService).self) }
    private var pasteboard: any PasteboardService { context.service((any PasteboardService).self) }

    public func start() async {
        guard watch == nil else { return }
        context.actions.register([
            Action(id: Self.copyLatestID, title: "Copy the latest screenshot", keywords: ["screenshot", "screen capture",
                   "clipboard", "paste", "image"], symbol: Self.info.symbol) { [weak self] _ in
                try await self?.copyLatest()
            },
        ], owner: Self.info.id)
        let stream = capture.captures()
        watch = Task { [weak self] in
            for await file in stream {
                guard let self, !Task.isCancelled else { return }
                await received(file)
            }
        }
        model.isWatching = true
        Task { await refreshLocation() }
    }

    public func stop() async {
        watch?.cancel()
        watch = nil
        policy = CopyPolicy()
        model.isWatching = false
        context.actions.removeAll(owner: Self.info.id)
    }

    public func settingsView() -> AnyView {
        AnyView(ScreenshotsPage(feature: self, model: model, settings: settings))
    }

    // MARK: Copying

    /// A new capture from the service: on the clipboard if the policy says so.
    func received(_ file: CapturedFile) async {
        guard policy.shouldCopy(file, settings: settings.value, now: now()) else { return }
        do {
            try await copy(file)
        } catch {
            policy.forget(file)
            context.log.error("Screenshot not copied: \(error.localizedDescription)")
        }
    }

    /// Copies the newest screenshot in the save folder again, for the command bar and Shortcuts.
    func copyLatest() async throws {
        guard let latest = await capture.latestScreenshot() else {
            let folder = await capture.location().folder
            throw ScreenshotError.noScreenshot((folder.path as NSString).abbreviatingWithTildeInPath)
        }
        try await copy(latest)
    }

    private func copy(_ file: CapturedFile) async throws {
        let includeFile = settings.value.copyFile
        let content = try await Self.makeContent(file, includeFile: includeFile)
        // Switched off while the image was read: leave the clipboard alone.
        try Task.checkCancellation()
        // Recorded, so clipboard history keeps the screenshot as it kept any copy before.
        try await pasteboard.write(content, options: WriteOptions(history: .record))
        model.lastCopied = ScreenshotsModel.Copied(name: file.name, time: now())
        if settings.value.playSound { playSound() }
        await refreshLocation()
    }

    @concurrent
    private static func makeContent(_ file: CapturedFile, includeFile: Bool) async throws -> PasteboardContent {
        try ScreenshotClip.content(for: file, includeFile: includeFile)
    }

    func refreshLocation() async {
        model.location = await capture.location()
    }

    func showSaveFolder() {
        guard let folder = model.location?.folder else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
}

/// What the page shows: the last copy and where macOS saves screenshots.
@MainActor
@Observable
final class ScreenshotsModel {
    struct Copied: Equatable {
        let name: String
        let time: Date
    }

    var lastCopied: Copied?
    var location: CaptureLocation?
    var isWatching = false
    /// The result of the page's Copy button, when it failed.
    var message: String?
}
