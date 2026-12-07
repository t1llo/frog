public import FrogCore
public import SwiftUI
import AppKit
import FrogApps
import FrogInput
import FrogKit

/// The command bar: a keyboard panel that finds apps, every feature's commands, System Settings panes, Mac commands,
/// files, calculations and conversions as you type, ranked by what you picked before.
@MainActor
public final class CommandBarFeature: Feature {
    public static let info = FeatureInfo(id: "command-bar", name: "Command bar", symbol: "magnifyingglass", group: .keyboard,
                                         summary: "Find apps, files and actions")
    /// The action the global shortcut is registered for, also offered to Shortcuts.
    public static let openAction: ActionID = "command-bar.open"

    private let context: FeatureContext
    private let settings: SettingsBox<CommandBarSettings>
    private let pageState = CommandBarPageState()
    private let icons = CommandIconCache()
    private let field = CommandFieldHandle()
    private(set) var model: CommandBarModel?
    private var panel: PrebuiltPanel<CommandBarView>?
    private var shortcut: InputSubscription?
    private var preloading: Task<Void, Never>?

    public init(context: FeatureContext) {
        self.context = context
        settings = context.settings(CommandBarSettings.self)
    }

    public func start() async {
        guard model == nil else { return }
        let model = CommandBarModel(settings: settings, dependencies: makeDependencies())
        self.model = model
        let icons = icons, field = field
        let panel = PrebuiltPanel(size: CommandBarView.size, perfName: "command bar panel") {
            CommandBarView(model: model, icons: icons, field: field)
        }
        panel.onHide = { [weak model, weak field] in
            model?.close()
            field?.clear()
        }
        panel.panel.onCancel = { [weak model] in model?.cancel() }
        model.requestHide = { [weak panel] in panel?.hide() }
        self.panel = panel
        context.actions.register([
            Action(id: Self.openAction, title: "Open the command bar", keywords: ["search", "launcher", "spotlight"],
                   symbol: "magnifyingglass", surfaces: [.shortcut]) { [weak self] _ in self?.toggle() },
        ], owner: Self.info.id)
        registerShortcut()
        model.warm()
        // Reads the icons the opening list shows right after warming settles, and prewarms the panel.
        if NSApp?.isRunning == true {
            preloading = Task { [weak self] in
                guard let self, !Task.isCancelled, let panel = self.panel, let model = self.model else { return }
                await model.settled()
                guard !Task.isCancelled else { return }
                await icons.preload(model.openingIconKeys)
                if !panel.isShown { panel.prewarm() }
            }
        }
    }

    public func stop() async {
        shortcut?.cancel(); shortcut = nil
        preloading?.cancel(); preloading = nil
        pageState.shortcutProblem = nil
        panel?.hide()
        model?.stop()
        model?.requestHide = {}
        panel?.onHide = nil
        panel?.panel.onCancel = nil
        panel?.panel.onResignKey = nil
        panel?.panel.contentView = nil
        panel?.panel.close()
        panel = nil
        model = nil
        field.clear()
        field.field = nil
        icons.clear()
        context.actions.removeAll(owner: Self.info.id)
    }

    public func settingsView() -> AnyView {
        AnyView(CommandBarPage(settings: settings, state: pageState, input: context.service((any InputService).self),
                               setShortcut: { [weak self] in self?.setShortcut($0) },
                               setLearning: { [weak self] on in self?.setLearning(on) },
                               resetRanking: { [weak self] in self?.resetRanking() }))
    }

    // MARK: Showing

    /// The shortcut: opens the bar, or closes it when it is open.
    public func toggle() {
        guard let panel, let model else { return }
        if panel.isShown { panel.hide(); return }
        Perf.measureSync("shortcut to command bar") {
            model.open()
            let missingIcons = model.openingIconKeys.filter { icons.cached($0) == nil }
            if !missingIcons.isEmpty {
                Task { [icons] in await icons.preload(missingIcons) }
            }
            // Lay out the fresh rows before ordering front, so the first frame already lists them.
            panel.panel.contentView?.layoutSubtreeIfNeeded()
            panel.show()
            field.focus(text: model.query)
        }
    }

    /// Configured global shortcut shown in Frog's main menu bar popover.
    public var activeShortcut: KeyCombo? { settings.value.shortcut }

    var isShown: Bool { panel?.isShown ?? false }
    /// Why the shortcut is not registered, as the page shows it.
    var shortcutProblem: String? { pageState.shortcutProblem }

    // MARK: Settings

    private func registerShortcut() {
        shortcut?.cancel(); shortcut = nil
        pageState.shortcutProblem = nil
        guard model != nil, let combo = settings.value.shortcut else { return }
        let input = context.service((any InputService).self)
        do {
            shortcut = try input.register(combo, for: Self.openAction) { [weak self] in self?.toggle() }
        } catch {
            let message = describe(error)
            pageState.shortcutProblem = message
            context.log.error("Command bar shortcut not registered: \(message)")
        }
    }

    /// Names the conflicting Frog action by its title rather than its raw id when known.
    private func describe(_ error: ShortcutError) -> String {
        if case .takenByFrog(let holder) = error, let title = context.actions.action(holder)?.title {
            return "Frog already uses this shortcut for \(title)."
        }
        return error.description
    }

    func setShortcut(_ combo: KeyCombo?) {
        settings.value.shortcut = combo
        registerShortcut()
    }

    func setLearning(_ on: Bool) {
        if let model { model.setLearning(on) } else {
            settings.value.learnChoices = on
            if !on { settings.value.choices = CommandChoices() }
        }
    }

    func resetRanking() {
        if let model { model.resetRanking() } else { settings.value.choices = CommandChoices() }
    }

    // MARK: Services

    private func makeDependencies() -> CommandBarDependencies {
        let services = context.services
        let apps = context.service((any AppsService).self)
        let log = context.log
        let openURL: @MainActor (URL) async throws -> Void = { url in try await apps.open(url: url) }
        return CommandBarDependencies(
            registry: context.actions,
            apps: services.resolveIfPresent(AppCatalog.self) ?? AppCatalog(),
            settingsIndex: services.resolveIfPresent(MacSettingsIndex.self) ?? MacSettingsIndex(),
            files: services.resolveIfPresent((any FileSearching).self) ?? SpotlightFileSearch(),
            system: services.resolveIfPresent((any SystemCommandPerforming).self) ?? LiveSystemCommands(open: openURL),
            openApp: { app in
                // The copy that was listed opens while it is there; its identifier finds one that moved.
                if FileManager.default.fileExists(atPath: app.path) {
                    try await apps.open(AppInfo(bundleID: app.bundleID, name: app.name, url: app.url))
                } else {
                    try await apps.open(bundleID: app.bundleID)
                }
            },
            openURL: openURL,
            openSetting: { setting in MacSettingsNavigation.open(setting) { NSWorkspace.shared.open($0) } },
            reveal: { urls in NSWorkspace.shared.activateFileViewerSelecting(urls) },
            copy: { text in
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            },
            readClipboard: {
                let pasteboard = NSPasteboard.general
                let types = pasteboard.types?.map(\.rawValue) ?? []
                if SecretMarkers.isMarkedSecret(types) { return (nil, true) }
                return (pasteboard.string(forType: .string), false)
            },
            existingFile: LiveFiles.existing,
            now: { Date() },
            waitForRelease: LiveFiles.waitForModifierRelease,
            frontmostApp: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            legacyChoices: LiveFiles.legacyChoices,
            report: { message in
                log.error(message)
                NSSound.beep()
            })
    }
}

/// The live helpers the bar's dependencies use.
enum LiveFiles {
    /// A learned file as the file search lists it, or nil when it is gone.
    @Sendable static func existing(_ id: String) -> FileHit? {
        guard id.hasPrefix("file:") else { return nil }
        let path = String(id.dropFirst(5))
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &directory) else { return nil }
        let package = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
        return FileHit(path: path, isFolder: directory.boolValue && !package)
    }

    /// Waits, at most a second, until Command, Option, Control and Shift are up.
    @MainActor static func waitForModifierRelease() async {
        let held: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        for _ in 0..<100 {
            guard !NSEvent.modifierFlags.intersection(held).isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The old app's learned choices, from `~/Library/Application Support/Frog/command-choices.json`.
    @Sendable static func legacyChoices() -> CommandChoices? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Frog/command-choices.json")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? Int, size <= 1_024 * 1_024,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CommandChoices.self, from: data)
    }
}
