import AppKit
import FrogCore
import FrogKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var environment: AppEnvironment?
    private(set) var statusItem: StatusItemController?
    /// Built the first time Settings opens, never at launch.
    private var settingsWindow: SettingsWindowController?
    private let log = Log(category: "app")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The menu bar item first, before anything else is built.
        let statusItem = StatusItemController()
        self.statusItem = statusItem
        let launch = Date().timeIntervalSince(Perf.processStart) * 1000
        Perf.record("launch to menu bar", milliseconds: launch)
        Perf.event("menu bar item shown")
        log.info("Menu bar item after \(Int(launch)) ms")

        let environment = AppEnvironment()
        self.environment = environment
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
        Task { await environment.features.startEnabled() }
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
            SettingsWindowController(model: SettingsModel(host: environment.features, settings: environment.settings))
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
