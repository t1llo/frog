import AppKit
import FrogAccessibility
import FrogCore
import FrogIntelligence
import FrogKit
import FrogPower
import FrogStorage

/// App-level flags persisted in `settings.json` under `"app"`.
struct FrogAppState: FeatureSettings {
    static let id = FeatureID(rawValue: "app")
    var chromiumAccessibilityResetDone = false

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        chromiumAccessibilityResetDone = (try? container.decodeIfPresent(Bool.self, forKey: .chromiumAccessibilityResetDone)) ?? false
    }
}

/// Runs the one-time Chromium accessibility reset for apps left in screen-reader mode by Frog 1.0.31–1.0.33.
/// Pure enough to test without Accessibility or running apps.
@MainActor
enum ChromiumResetRunner {
    struct AppCandidate: Sendable, Equatable {
        let pid: pid_t
        let bundleURL: URL
        let bundleID: String?
    }

    static func runIfNeeded(
        settings: SettingsStore,
        isTrusted: Bool,
        isVoiceOverEnabled: Bool,
        runningApps: () -> [AppCandidate],
        reset: @escaping @Sendable (pid_t) async -> Void
    ) -> Task<Void, Never>? {
        let box = settings.box(for: FrogAppState.id, FrogAppState.self)
        // Without Accessibility no earlier Frog could have switched an app either; try again on a later launch.
        guard !box.value.chromiumAccessibilityResetDone, isTrusted else { return nil }
        box.value.chromiumAccessibilityResetDone = true
        guard !isVoiceOverEnabled else { return nil }
        let pids = runningApps().compactMap { app -> pid_t? in
            ChromiumAccessibility.needsReset(bundleURL: app.bundleURL, bundleID: app.bundleID) ? app.pid : nil
        }
        guard !pids.isEmpty else { return nil }
        return Task.detached(priority: .utility) {
            for pid in pids { await reset(pid) }
        }
    }
}

/// Coordinates safe termination: stops all running features, flushes settings, then calls `PowerService.prepareToQuit()`.
/// If macOS sleep cannot be restored, asks the user whether to quit anyway or cancel (restarting features on cancel).
@MainActor
final class QuitCoordinator {
    private var inFlight = false

    func shouldTerminate(
        stopAll: @escaping @MainActor () async -> Void,
        restartEnabled: @escaping @MainActor () async -> Void,
        flushSettings: @escaping @MainActor () -> Void,
        prepareToQuit: @escaping @MainActor () async -> (restored: Bool, detail: String?),
        confirmQuitAnyway: @escaping @MainActor (String?) -> Bool,
        reply: @escaping @MainActor (Bool) -> Void
    ) {
        guard !inFlight else { return }
        inFlight = true
        Task { @MainActor [weak self] in
            await stopAll()
            flushSettings()
            let (restored, detail) = await prepareToQuit()
            if restored {
                reply(true)
                return
            }
            let quitAnyway = confirmQuitAnyway(detail)
            if quitAnyway {
                reply(true)
            } else {
                await restartEnabled()
                self?.inFlight = false
                reply(false)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var environment: AppEnvironment?
    private(set) var statusItem: StatusItemController?
    /// Built the first time Settings opens, never at launch.
    private var settingsWindow: SettingsWindowController?
    private let quitCoordinator = QuitCoordinator()
    private let log = Log(category: "app")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The menu bar item first, before anything else is built.
        let statusItem = StatusItemController()
        self.statusItem = statusItem
        let launch = Date().timeIntervalSince(Perf.processStart) * 1000
        Perf.record("launch to menu bar", milliseconds: launch)
        Perf.event("menu bar item shown")
        log.info("Menu bar item after \(Int(launch)) ms")

        _ = LegacySettingsImporter.importIfNeeded(
            from: LegacySettingsImporter.legacySupportDirectory,
            to: FileSettingsPersistence.standard().url
        )

        let environment = AppEnvironment()
        self.environment = environment
        environment.connectShortcutDirectory()
        FrogAppearance.shared.attach(environment.settings)
        statusItem.menu.runningFeatures = { [weak environment] in
            guard let host = environment?.features else { return [] }
            return host.catalog.map { $0.info }.filter { host.running[$0.id] != nil }
        }
        statusItem.menu.openSettings = { [weak self] route in self?.showSettings(route) }
        environment.services.register((any AppNavigation).self, self)
        // Features that predate `AppNavigation` ask for their page with this notification.
        NotificationCenter.default.addObserver(forName: .frogOpenFeaturePage, object: nil, queue: .main) { [weak self] note in
            let id = note.userInfo?["feature"] as? String
            MainActor.assumeIsolated { self?.showSettings(id.map { FeatureID(rawValue: $0) }) }
        }
        NSApp.mainMenu = MainMenu.build(target: self)
        runChromiumReset(using: environment)
        importLegacyRunHistoryIfNeeded(using: environment)
        Task { await environment.features.startEnabled() }
    }

    private func importLegacyRunHistoryIfNeeded(using environment: AppEnvironment) {
        let legacyDirectory = LegacySettingsImporter.legacySupportDirectory
        let historyURL = legacyDirectory.appendingPathComponent(LegacyImporter.runHistoryFileName)
        guard FileManager.default.fileExists(atPath: historyURL.path),
              let storage = environment.services.resolveIfPresent(StorageProvider.self) else {
            return
        }
        Task.detached(priority: .utility) {
            _ = try? await LegacyImporter(database: try await storage.database()).importRunHistory(from: legacyDirectory)
        }
    }

    private func runChromiumReset(using environment: AppEnvironment) {
        guard let ax = environment.services.resolveIfPresent((any AccessibilityService).self) else { return }
        _ = ChromiumResetRunner.runIfNeeded(
            settings: environment.settings,
            isTrusted: ax.isTrusted,
            isVoiceOverEnabled: NSWorkspace.shared.isVoiceOverEnabled,
            runningApps: {
                NSWorkspace.shared.runningApplications.compactMap { app in
                    guard app.activationPolicy == .regular, let url = app.bundleURL else { return nil }
                    return ChromiumResetRunner.AppCandidate(
                        pid: app.processIdentifier, bundleURL: url, bundleID: app.bundleIdentifier)
                }
            },
            reset: { pid in await ax.resetAccessibilityMode(pid: pid) }
        )
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let environment else { return .terminateNow }
        quitCoordinator.shouldTerminate(
            stopAll: { await environment.features.stopAll() },
            restartEnabled: { await environment.features.startEnabled() },
            flushSettings: { environment.settings.flush() },
            prepareToQuit: {
                guard let power = environment.services.resolveIfPresent((any PowerService).self) else {
                    return (true, nil)
                }
                let restored = await power.prepareToQuit()
                return (restored, power.lidClosedSleep.error)
            },
            confirmQuitAnyway: { detail in
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Restore sleep before quitting"
                alert.informativeText = detail ?? "Frog could not restore macOS sleep. Turn off Stay awake before quitting, or quit anyway."
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Quit Anyway")
                return alert.runModal() == .alertSecondButtonReturn
            },
            reply: { allow in sender.reply(toApplicationShouldTerminate: allow) }
        )
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        environment?.settings.flush()
    }

    /// Opening Frog again (Finder, Spotlight, `open`) shows Settings, as there is no other window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings(nil as SettingsRoute?)
        return false
    }

    func showSettings(_ route: SettingsRoute?) {
        guard let environment else { return }
        let controller = settingsWindow ?? Perf.measureSync("build settings window") {
            let manager = environment.services.resolveIfPresent(ModelManager.self)
            return SettingsWindowController(
                model: SettingsModel(host: environment.features, settings: environment.settings, modelManager: manager))
        }
        settingsWindow = controller
        controller.show(route)
    }

    @objc func showSettingsAction(_ sender: Any?) { showSettings(nil as SettingsRoute?) }
}

extension AppDelegate: AppNavigation {
    func showSettings(_ feature: FeatureID?) {
        showSettings(feature.map { SettingsRoute.feature($0) } ?? .general)
    }
}

extension Notification.Name {
    /// Posted by a feature (userInfo["feature"]: its id) to have its settings page opened.
    static let frogOpenFeaturePage = Notification.Name("xyz.beffa.frog.openFeaturePage")
}

/// The app's main menu, shown while the settings window makes Frog a regular app. Its Edit menu also gives every
/// text field (in panels too) cut, copy, paste and undo.
@MainActor
enum MainMenu {
    static func build(target: AppDelegate) -> NSMenu {
        let main = NSMenu()

        let app = NSMenu(title: "Frog")
        app.addItem(withTitle: "About Frog", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let settings = app.addItem(withTitle: "Settings…", action: #selector(AppDelegate.showSettingsAction(_:)), keyEquivalent: ",")
        settings.target = target
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Frog", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Frog", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu(app))

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu(edit))

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        main.addItem(submenu(window))
        NSApp.windowsMenu = window
        return main
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
