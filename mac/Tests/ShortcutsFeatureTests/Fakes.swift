import AppKit
import Foundation
import FrogApps
import FrogCore
import FrogInput
@testable import ShortcutsFeature

@MainActor
final class FakeApps: AppsService {
    var installed: [AppInfo] = []
    private(set) var opened: [AppInfo] = []
    private(set) var openedURLs: [URL] = []
    var openError: (any Error)?

    func installedApps() async -> [AppInfo] { installed }
    func open(_ app: AppInfo) async throws {
        if let openError { throw openError }
        opened.append(app)
    }
    func open(bundleID: String) async throws { throw AppsError.notInstalled(bundleID) }
    func open(url: URL) async throws { openedURLs.append(url) }
    func icon(for app: AppInfo, size: CGFloat) -> NSImage { NSImage(size: NSSize(width: size, height: size)) }
}

@MainActor
final class FakeSwitcher: AppSwitching {
    /// Apps that can be found, by name.
    var locations: [String: URL] = [:]
    var frontmost: (url: URL, pid: pid_t)?
    private(set) var hidden: [pid_t] = []
    private(set) var broughtForward: [URL] = []
    var frontmostHides = true
    private(set) var hideFrontmostCalls = 0

    func resolve(_ app: AppTarget) -> URL? { locations[app.name] }
    func frontmostProcess(of app: AppTarget, at url: URL) -> pid_t? { frontmost?.url == url ? frontmost?.pid : nil }
    func hide(_ pid: pid_t) { hidden.append(pid) }
    func bringForward(_ app: AppTarget, at url: URL) { broughtForward.append(url) }
    func hideFrontmostApp() -> Bool { hideFrontmostCalls += 1; return frontmostHides }
}

@MainActor
final class FakeCycler: AppWindowCycling {
    var answer: Bool
    private(set) var asked: [pid_t] = []
    init(answer: Bool) { self.answer = answer }
    func focusNextWindow(of pid: pid_t) async -> Bool { asked.append(pid); return answer }
}

@MainActor
final class FakePanel: ReferencePresenting {
    private(set) var isShown = false
    private(set) var shows: [CGFloat] = []
    private(set) var hides = 0
    private(set) var tearDowns = 0
    func show(height: CGFloat) { isShown = true; shows.append(height) }
    func hide() { if isShown { hides += 1 }; isShown = false }
    func tearDown() { hide(); tearDowns += 1 }
}

@MainActor
final class FakeDirectory: ShortcutDirectory {
    var shortcuts: [RegisteredShortcut] = []
    var infos: [FeatureID: FeatureInfo] = [:]
    func registeredShortcuts() -> [RegisteredShortcut] { shortcuts }
    func featureInfo(_ id: FeatureID) -> FeatureInfo? { infos[id] }
}

/// A feature with fakes for everything it reaches.
@MainActor
final class Harness {
    let input = FakeInputService()
    let apps = FakeApps()
    let switcher = FakeSwitcher()
    let panel = FakePanel()
    let actions = ActionRegistry()
    let persistence: MemorySettingsPersistence
    let store: SettingsStore
    let services = Services()
    let workspaceCenter = NotificationCenter()
    var modifiersDown = true
    var heldWatchdogInterval: Duration = .milliseconds(20)
    private(set) var locks = 0
    private(set) var panelsMade = 0
    var feature: ShortcutsFeature!

    init(settings: ShortcutsSettings? = nil, json: String? = nil) {
        var data: Data?
        if let json { data = Data(json.utf8) }
        if let settings {
            let value = try! JSONValue(encoding: settings)
            let file: [String: JSONValue] = ["version": .number(1), "enabled": .object([:]),
                                              "features": .object(["shortcuts": value])]
            data = try! JSONEncoder().encode(file)
        }
        persistence = MemorySettingsPersistence(data)
        store = SettingsStore(persistence: persistence, debounce: .milliseconds(1))
        services.register((any InputService).self, input)
        services.register((any AppsService).self, apps)
        feature = makeFeature()
    }

    func makeFeature() -> ShortcutsFeature {
        let context = FeatureContext(id: ShortcutsFeature.info.id, services: services, actions: actions, settingsStore: store)
        let environment = ShortcutsEnvironment(
            switcher: switcher,
            lockScreen: { [weak self] in self?.locks += 1 },
            makePanel: { [weak self] _ in
                self?.panelsMade += 1
                return self!.panel
            },
            maximumPanelHeight: { 600 },
            areModifiersDown: { [weak self] _ in self?.modifiersDown ?? true },
            heldWatchdogInterval: heldWatchdogInterval,
            workspaceCenter: workspaceCenter)
        return ShortcutsFeature(context: context, environment: environment)
    }

    var settings: ShortcutsSettings {
        get { feature.settings.value }
        set { feature.settings.value = newValue }
    }

    /// Lets observation callbacks and shortcut runs finish.
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func registeredActions() -> Set<ActionID> { Set(input.registrations.map(\.action)) }

    func combo(of binding: UUID) -> KeyCombo? {
        input.registrations.first { $0.action.rawValue == ShortcutBinding.inputPrefix + binding.uuidString }?.combo
    }
}

enum Keys {
    static let optionS = KeyCombo(keyCode: 1, modifiers: .option)
    static let optionT = KeyCombo(keyCode: 17, modifiers: .option)
    static let controlOptionL = KeyCombo(keyCode: 37, modifiers: [.control, .option])
    static let commandShiftV = KeyCombo(keyCode: 9, modifiers: [.command, .shift])
    static let controlOptionSlash = KeyCombo(keyCode: 44, modifiers: [.control, .option])
}

/// An action another feature offers, which records its runs.
@MainActor
final class Recorder {
    private(set) var runs: [ActionInput.Source] = []
    func action(_ id: ActionID, title: String = "Open history", surfaces: Set<ActionSurface> = [.commandBar, .shortcut],
                defaultShortcut: KeyCombo? = nil, fails: Bool = false) -> Action {
        Action(id: id, title: title, symbol: "doc.on.clipboard", surfaces: surfaces, defaultShortcut: defaultShortcut) { [weak self] input in
            self?.runs.append(input.source)
            if fails { throw TestFailure.boom }
        }
    }
}

enum TestFailure: LocalizedError {
    case boom
    var errorDescription: String? { "It broke." }
}
