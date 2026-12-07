import AppKit
import FrogCore
import FrogKit
import FrogMenuBar
import SwiftUI

@MainActor
private final class WeakStatusControllerBox {
    weak var value: StatusItemController?
}

/// Frog's main menu bar item: installed immediately at launch before `AppEnvironment` is built so the icon appears
/// in the menu bar within milliseconds. Left-click opens the tabbed `FrogStatusMenu` popover (constructed lazily on
/// first click); right-click opens the lightweight `StatusMenu` context menu.
@MainActor
final class StatusItemController {
    let menuBarItem: MenuBarItem
    let menu = StatusMenu()
    weak var environment: AppEnvironment?
    var openSettings: (SettingsRoute?) -> Void = { _ in } {
        didSet { menu.openSettings = openSettings }
    }
    var installReadyUpdate: () -> Void = {} {
        didSet { menu.installReadyUpdate = installReadyUpdate }
    }

    init() {
        let box = WeakStatusControllerBox()
        let item = MenuBarItem(id: "main") {
            Image(nsImage: FrogMenuIcon.image)
                .renderingMode(.template)
                .foregroundStyle(.primary)
        } popup: {
            LiveFrogStatusMenu(
                environment: box.value?.environment,
                openSettings: { route in box.value?.openSettings(route) },
                installUpdate: { box.value?.installReadyUpdate() },
                close: { box.value?.menuBarItem.closePopup() }
            )
        }
        item.toolTip = "Frog"
        item.accessibilityLabel = "Frog"
        self.menuBarItem = item
        box.value = self
        item.secondaryMenu = { [weak self] in
            guard let self else { return nil }
            self.menu.rebuild()
            return self.menu.menu
        }
        item.isVisible = true
    }
}

/// The menu under Frog's menu bar item: Settings…, the features that are running (each opens its page), and Quit.
/// Its rows are made when it opens, so it costs nothing until then and is never stale.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu()
    /// The features to list, read when the menu opens. Nil until the app's environment is built.
    var runningFeatures: (() -> [FeatureInfo])?
    var openSettings: (SettingsRoute?) -> Void = { _ in }
    var readyUpdateVersion: (() -> String?)?
    var installReadyUpdate: () -> Void = {}

    override init() {
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func menuNeedsUpdate(_ menu: NSMenu) { rebuild() }

    func rebuild() {
        menu.removeAllItems()
        if let version = readyUpdateVersion?(), !version.isEmpty {
            let update = NSMenuItem(
                title: "Update to \(version) is ready…",
                action: #selector(installReadyUpdateItem(_:)),
                keyEquivalent: ""
            )
            update.target = self
            update.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
            menu.addItem(update)
            menu.addItem(.separator())
        }
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettingsItem(_:)), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.sectionHeader(title: "Running"))
        let running = runningFeatures?() ?? []
        if running.isEmpty {
            let none = NSMenuItem(title: "No features are on", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for info in running {
            let row = NSMenuItem(title: info.name, action: #selector(openFeature(_:)), keyEquivalent: "")
            row.target = self
            row.representedObject = info.id.rawValue
            row.image = NSImage(systemSymbolName: info.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
            row.toolTip = info.summary
            menu.addItem(row)
        }

        menu.addItem(.sectionHeader(title: "Frog"))
        let quit = NSMenuItem(title: "Quit Frog", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
    }

    @objc private func openSettingsItem(_ sender: Any?) { openSettings(nil) }

    @objc private func installReadyUpdateItem(_ sender: Any?) { installReadyUpdate() }

    @objc func openFeature(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        openSettings(.feature(FeatureID(rawValue: raw)))
    }
}
