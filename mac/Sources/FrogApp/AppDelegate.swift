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
    var legacyHistoryImportDone = false

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        chromiumAccessibilityResetDone = (try? container.decodeIfPresent(Bool.self, forKey: .chromiumAccessibilityResetDone)) ?? false
        legacyHistoryImportDone = (try? container.decodeIfPresent(Bool.self, forKey: .legacyHistoryImportDone)) ?? false
    }
}

/// Runs the one-time import of legacy `history.json` into SQLite without opening the database when no legacy file
/// exists or after the import has already run.
@MainActor
enum LegacyRunHistoryImportRunner {
    static func runIfNeeded(
        settings: SettingsStore,
        legacyDirectory: URL,
        storage: StorageProvider?,
        log: Log = Log(category: "app")
    ) -> Task<Void, Never>? {
        let box = settings.box(for: FrogAppState.id, FrogAppState.self)
        guard !box.value.legacyHistoryImportDone else { return nil }

        let historyURL = legacyDirectory.appendingPathComponent(LegacyImporter.runHistoryFileName)
        guard FileManager.default.fileExists(atPath: historyURL.path) else {
            box.value.legacyHistoryImportDone = true
            return nil
        }

        guard let storage else { return nil }

        return Task.detached(priority: .utility) {
            let database: FrogDatabase
            do {
                database = try await storage.database()
            } catch {
                log.error("Could not open database for legacy run history import: \(error)")
                return
            }

            do {
                let count = try await LegacyImporter(database: database).importRunHistory(from: legacyDirectory)
                if let count {
                    log.info("Imported \(count) legacy run history entries")
                }
                await MainActor.run {
                    box.value.legacyHistoryImportDone = true
                }
            } catch let error as LegacyImporter.ImportError {
                log.error("Legacy run history unreadable; skipping future attempts: \(error)")
                await MainActor.run {
                    box.value.legacyHistoryImportDone = true
                }
            } catch let error as CocoaError where error.isFileError {
                log.error("Legacy run history file unreadable; skipping future attempts: \(error)")
                await MainActor.run {
                    box.value.legacyHistoryImportDone = true
                }
            } catch {
                log.error("Legacy run history import failed: \(error)")
            }
        }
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
        if isVoiceOverEnabled {
            box.value.chromiumAccessibilityResetDone = true
            return nil
        }
        let candidates = runningApps()
        guard !candidates.isEmpty else {
            box.value.chromiumAccessibilityResetDone = true
            return nil
        }
        return Task.detached(priority: .utility) {
            for app in candidates {
                if Task.isCancelled { return }
                guard ChromiumAccessibility.needsReset(bundleURL: app.bundleURL, bundleID: app.bundleID) else { continue }
                await reset(app.pid)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                box.value.chromiumAccessibilityResetDone = true
            }
        }
    }
}

/// Forwards `AppNavigation` weakly so `AppEnvironment.services` does not retain `AppDelegate`.
@MainActor
final class WeakAppNavigation: AppNavigation {
    private weak var target: (any AppNavigation)?

    init(_ target: any AppNavigation) {
        self.target = target
    }

    func showSettings(_ feature: FeatureID?) {
        target?.showSettings(feature)
    }
}

/// Coordinates safe termination: checks `PowerService.prepareToQuit()` first so cancelling leaves running features
/// (including an active Stay awake session) intact. Once quit is confirmed, awaits/cancels startup, stops all
/// features, and flushes settings.
@MainActor
final class QuitCoordinator {
    private var inFlight = false

    func shouldTerminate(
        prepareToQuit: @escaping @MainActor () async -> (restored: Bool, detail: String?),
        confirmQuitAnyway: @escaping @MainActor (String?) -> Bool,
        finishStartup: @escaping @MainActor () async -> Void = {},
        stopAll: @escaping @MainActor () async -> Void,
        flushSettings: @escaping @MainActor () -> Void,
        reply: @escaping @MainActor (Bool) -> Void
    ) {
        guard !inFlight else { return }
        inFlight = true
        Task { @MainActor [weak self] in
            let (restored, detail) = await prepareToQuit()
            if !restored {
                let quitAnyway = confirmQuitAnyway(detail)
                if !quitAnyway {
                    self?.inFlight = false
                    reply(false)
                    return
                }
            }
            await finishStartup()
            await stopAll()
            flushSettings()
            reply(true)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var environment: AppEnvironment?
    private(set) var statusItem: StatusItemController?
    /// Built the first time Settings opens, never at launch; torn down on close while preserving `lastSettingsRoute`.
    private(set) var settingsWindow: SettingsWindowController?
    private(set) var lastSettingsRoute: SettingsRoute = .general
    private var startupTask: Task<Void, Never>?
    private var chromiumResetTask: Task<Void, Never>?
    private var openFeatureObserver: (any NSObjectProtocol)?
    private let quitCoordinator = QuitCoordinator()
    private let log = Log(category: "app")

    override init() {
        super.init()
    }

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init()
    }

    isolated deinit {
        startupTask?.cancel()
        chromiumResetTask?.cancel()
        if let openFeatureObserver {
            NotificationCenter.default.removeObserver(openFeatureObserver)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The menu bar item first, before anything else is built.
        let statusItem = StatusItemController()
        self.statusItem = statusItem
        let launch = Date().timeIntervalSince(Perf.processStart) * 1000
        Perf.record("launch to menu bar", milliseconds: launch)
        Perf.event("menu bar item shown")
        log.info("Menu bar item after \(Int(launch)) ms")

        _ = LegacySettingsImporter.importIfNeeded(
            from: LegacySettingsImporter.legacyConfigDirectory,
            to: FileSettingsPersistence.standard().url
        )

        let environment = AppEnvironment()
        self.environment = environment
        environment.connectShortcutDirectory()
        FrogAppearance.shared.attach(environment.settings)
        statusItem.environment = environment
        statusItem.menu.runningFeatures = { [weak environment] in
            guard let host = environment?.features else { return [] }
            return host.catalog.map { $0.info }.filter { host.running[$0.id] != nil }
        }
        statusItem.openSettings = { [weak self] route in self?.showSettings(route) }
        statusItem.menu.readyUpdateVersion = { UpdateService.shared.readyVersion }
        statusItem.installReadyUpdate = { UpdateService.shared.installReadyUpdate() }
        environment.services.register((any AppNavigation).self, WeakAppNavigation(self))
        installOpenFeatureObserver()
        NSApp.mainMenu = MainMenu.build(target: self)
        UpdateService.shared.start()
        runChromiumReset(using: environment)
        importLegacyRunHistoryIfNeeded(using: environment)
        startupTask = Task { [weak self] in
            await environment.features.startEnabled()
            self?.startupTask = nil
        }
    }

    /// Features that predate `AppNavigation` ask for their page with `.frogOpenFeaturePage`.
    func installOpenFeatureObserver() {
        if let openFeatureObserver {
            NotificationCenter.default.removeObserver(openFeatureObserver)
        }
        openFeatureObserver = NotificationCenter.default.addObserver(
            forName: .frogOpenFeaturePage, object: nil, queue: .main
        ) { [weak self] note in
            let id = note.userInfo?["feature"] as? String
            MainActor.assumeIsolated { self?.showSettings(id.map { FeatureID(rawValue: $0) }) }
        }
    }

    private func importLegacyRunHistoryIfNeeded(using environment: AppEnvironment) {
        _ = LegacyRunHistoryImportRunner.runIfNeeded(
            settings: environment.settings,
            legacyDirectory: LegacySettingsImporter.legacySupportDirectory,
            storage: environment.services.resolveIfPresent(StorageProvider.self),
            log: log
        )
    }

    private func runChromiumReset(using environment: AppEnvironment) {
        guard let ax = environment.services.resolveIfPresent((any AccessibilityService).self) else { return }
        chromiumResetTask = ChromiumResetRunner.runIfNeeded(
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
            prepareToQuit: {
                guard let power = environment.services.resolveIfPresent((any PowerService).self) else {
                    return (true, nil)
                }
                let restored = await power.prepareToQuit()
                return (restored, power.lidClosedSleep.error)
            },
            confirmQuitAnyway: { detail in
                NSApp?.activate()
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Restore sleep before quitting"
                alert.informativeText = detail ?? "Frog could not restore macOS sleep. Turn off Stay awake before quitting, or quit anyway."
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Quit Anyway")
                return alert.runModal() == .alertSecondButtonReturn
            },
            finishStartup: { [weak self] in
                if let task = self?.startupTask {
                    task.cancel()
                    await task.value
                    self?.startupTask = nil
                }
            },
            stopAll: { await environment.features.stopAll() },
            flushSettings: { environment.settings.flush() },
            reply: { allow in sender.reply(toApplicationShouldTerminate: allow) }
        )
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        startupTask?.cancel()
        startupTask = nil
        chromiumResetTask?.cancel()
        chromiumResetTask = nil
        if let openFeatureObserver {
            NotificationCenter.default.removeObserver(openFeatureObserver)
            self.openFeatureObserver = nil
        }
        environment?.settings.flush()
    }

    /// Opening Frog again (Finder, Spotlight, `open`) shows Settings, as there is no other window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings(nil as SettingsRoute?)
        return false
    }

    func showSettings(_ route: SettingsRoute?) {
        guard let environment else { return }
        if let existing = settingsWindow {
            existing.show(route)
            return
        }
        let targetRoute = route ?? lastSettingsRoute
        let controller = Perf.measureSync("build settings window") {
            let manager = environment.services.resolveIfPresent(ModelManager.self)
            let model = SettingsModel(host: environment.features, settings: environment.settings, modelManager: manager)
            model.route = targetRoute
            let created = SettingsWindowController(model: model)
            created.onClose = { [weak self] closedRoute in
                self?.lastSettingsRoute = closedRoute
                self?.settingsWindow = nil
            }
            return created
        }
        settingsWindow = controller
        controller.show(targetRoute)
    }

    @objc func showSettingsAction(_ sender: Any?) { showSettings(nil as SettingsRoute?) }
    @objc func checkForUpdatesAction(_ sender: Any?) { UpdateService.shared.check() }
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
        let updates = app.addItem(withTitle: "Check for Updates…", action: #selector(AppDelegate.checkForUpdatesAction(_:)), keyEquivalent: "")
        updates.target = target
        app.addItem(.separator())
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
        NSApp?.windowsMenu = window
        return main
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
