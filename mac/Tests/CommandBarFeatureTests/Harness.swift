import AppKit
import Foundation
import FrogApps
import FrogCore
@testable import CommandBarFeature

/// Files a test hands out, recording what was asked and when a search was dropped.
final class FakeFiles: FileSearching, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: [FileHit]] = [:]
    private var asked: [String] = []
    private var dropped = 0
    /// Searches stay open (as a slow Spotlight would) until they are cancelled.
    var hangs = false

    func answer(_ text: String, _ hits: [FileHit]) { lock.withLock { answers[text] = hits } }
    var searches: [String] { lock.withLock { asked } }
    var cancelled: Int { lock.withLock { dropped } }

    func search(_ text: String) -> AsyncStream<[FileHit]> {
        let hits = lock.withLock { () -> [FileHit] in
            asked.append(text)
            return answers[text] ?? []
        }
        let hangs = hangs
        return AsyncStream { continuation in
            continuation.onTermination = { [weak self] termination in
                if case .cancelled = termination { self?.lock.withLock { self?.dropped += 1 } }
            }
            continuation.yield(hits)
            if !hangs { continuation.finish() }
        }
    }
}

@MainActor
final class FakeSystem: SystemCommandPerforming {
    var performed: [SystemCommand] = []
    func perform(_ command: SystemCommand, frontApp: pid_t?) async throws { performed.append(command) }
}

@MainActor
final class FakeApps: AppsService {
    var opened: [URL] = []
    func installedApps() async -> [AppInfo] { [] }
    func open(_ app: AppInfo) async throws { opened.append(app.url) }
    func open(bundleID: String) async throws { opened.append(URL(string: "bundle:\(bundleID)")!) }
    func open(url: URL) async throws { opened.append(url) }
    func icon(for app: AppInfo, size: CGFloat) -> NSImage { NSImage() }
}

let sampleApps: [CatalogApp] = [
    CatalogApp(path: "/Applications/Safari.app", bundleID: "com.apple.Safari", name: "Safari"),
    CatalogApp(path: "/System/Applications/Calendar.app", bundleID: "com.apple.iCal", name: "Calendar"),
    CatalogApp(path: "/System/Applications/Calculator.app", bundleID: "com.apple.calculator", name: "Calculator"),
    CatalogApp(path: "/Applications/Visual Studio Code.app", bundleID: "com.microsoft.VSCode", name: "Visual Studio Code",
               alternativeNames: ["Code"]),
    CatalogApp(path: "/System/Applications/Utilities/Terminal.app", bundleID: "com.apple.Terminal", name: "Terminal"),
]

/// A command bar wired to fakes.
@MainActor
final class Harness {
    let registry = ActionRegistry()
    let store: SettingsStore
    let settings: SettingsBox<CommandBarSettings>
    let files = FakeFiles()
    let system = FakeSystem()
    var opened: [String] = []
    var copied: [String] = []
    var revealed: [URL] = []
    var reports: [String] = []
    var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var hides = 0
    private(set) var model: CommandBarModel!

    init(apps: [CatalogApp] = sampleApps, panes: [SystemSetting] = SystemSettingsCatalog.defaults,
         settingsJSON: String? = nil, legacy: CommandChoices? = nil) {
        let data = settingsJSON.map { Data("{\"features\": {\"command-bar\": \($0)}}".utf8) }
        store = SettingsStore(persistence: MemorySettingsPersistence(data), debounce: .seconds(3_600))
        settings = store.box(for: CommandBarFeature.info.id, CommandBarSettings.self)
        let dependencies = CommandBarDependencies(
            registry: registry,
            apps: AppCatalog { apps },
            settingsIndex: MacSettingsIndex { panes },
            files: files,
            system: system,
            openApp: { [unowned self] app in opened.append(app.path) },
            openURL: { [unowned self] url in opened.append(url.path) },
            openSetting: { [unowned self] setting in opened.append(setting.id); return true },
            reveal: { [unowned self] urls in revealed += urls },
            copy: { [unowned self] text in copied.append(text) },
            existingFile: { id in id.hasPrefix("file:") ? FileHit(path: String(id.dropFirst(5)), isFolder: false) : nil },
            now: { Date(timeIntervalSinceReferenceDate: 800_000_000) },
            waitForRelease: {},
            frontmostApp: { 42 },
            legacyChoices: { legacy },
            report: { [unowned self] message in reports.append(message) },
            fileDelay: .milliseconds(1))
        model = CommandBarModel(settings: settings, dependencies: dependencies)
        model.requestHide = { [unowned self] in
            hides += 1
            model.close()
        }
    }

    /// Warms the bar and opens it, with every background read landed.
    func open() async {
        model.warm()
        await model.settled()
        model.open()
        await model.settled()
    }

    func type(_ text: String) async {
        model.query = text
        await model.settled()
    }

    /// Runs the selected row (or `index`) and waits for its work.
    func choose(_ index: Int? = nil, secondary: Bool = false) async {
        model.choose(index ?? model.selection, secondary: secondary)
        await model.delivery?.value
    }

    var ids: [String] { model.results.map(\.id) }
    var titles: [String] { model.results.map(\.record.title) }

    func addAction(_ id: ActionID, _ title: String, subtitle: String? = nil, keywords: [String] = [], owner: FeatureID = "explain",
                   surfaces: Set<ActionSurface> = [.commandBar, .shortcut], ran: @escaping @MainActor (ActionInput) -> Void = { _ in }) {
        registry.register([Action(id: id, title: title, subtitle: subtitle, keywords: keywords, symbol: "sparkles",
                                  surfaces: surfaces) { input in ran(input) }], owner: owner)
    }
}
