public import FrogCore
public import SwiftUI
import AppKit
import FrogAccessibility
import FrogInput
import FrogKit
import Observation

/// What the feature builds its organizer from. The composition root registers nothing: without an entry the feature
/// uses the real menu bar. Tests register one with fake status items and a clock.
@MainActor
public struct HiddenBarSystem {
    public var makeOrganizer: @MainActor () -> MenuBarOrganizer

    public init(makeOrganizer: @escaping @MainActor () -> MenuBarOrganizer) {
        self.makeOrganizer = makeOrganizer
    }

    public static let live = HiddenBarSystem { MenuBarOrganizer() }
}

/// Tuck menu-bar icons out of sight: an arrow and a divider of Frog's own in the menu bar; icons left of the divider hide
/// when the arrow is clicked, the shortcut is pressed or the delay runs out.
@MainActor
public final class HiddenBarFeature: Feature {
    public static let info = FeatureInfo(id: "hidden-bar", name: "Hidden bar", symbol: "menubar.arrow.up.rectangle", group: .status,
                                         summary: "Tuck menu-bar icons out of sight", enabledByDefault: false)

    /// Posted with the feature's id as `object` when the arrow's menu, or a click that can't hide, asks for this page.
    /// The composition root opens Settings on the page.
    public static let openSettingsNotification = Notification.Name("xyz.beffa.frog.openFeatureSettings")

    public enum ActionIDs {
        public static let toggle: ActionID = "hidden-bar.toggle"
        public static let show: ActionID = "hidden-bar.show"
        public static let hide: ActionID = "hidden-bar.hide"
        public static let arrange: ActionID = "hidden-bar.arrange"
    }

    private let context: FeatureContext
    private let settings: SettingsBox<HiddenBarSettings>
    let model: HiddenBarModel
    private var input: (any InputService)? { context.services.resolveIfPresent((any InputService).self) }
    private var shortcutToken: InputSubscription?
    private var registeredShortcut: KeyCombo?
    private var termination: (any NSObjectProtocol)?
    private var running = false
    private var observationGeneration = 0

    public init(context: FeatureContext) {
        self.context = context
        settings = context.settings(HiddenBarSettings.self)
        model = HiddenBarModel(accessibility: context.services.resolveIfPresent((any AccessibilityService).self))
    }

    public func start() async {
        guard !running else { return }
        running = true
        let system = context.services.resolveIfPresent(HiddenBarSystem.self) ?? .live
        let organizer = system.makeOrganizer()
        let id = Self.info.id
        organizer.onShowSettings = {
            NotificationCenter.default.post(name: HiddenBarFeature.openSettingsNotification, object: id.rawValue)
        }
        organizer.onSettingsChange = { [weak self] value in self?.settings.value = value }
        model.attach(organizer)
        // Quitting doesn't stop features; the helpers give back their room before Frog exits, so no inflated spacer
        // is ever remembered.
        termination = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.organizer?.stop() }
        }
        context.actions.register(actions(), owner: id)
        apply()
        observeSettings()
    }

    public func stop() async {
        guard running else { return }
        running = false
        observationGeneration += 1
        if let termination { NotificationCenter.default.removeObserver(termination) }
        termination = nil
        shortcutToken?.cancel()
        shortcutToken = nil
        registeredShortcut = nil
        context.actions.removeAll(owner: Self.info.id)
        model.stopPreview()
        model.organizer?.stop()
        model.attach(nil)
        model.shortcutError = nil
    }

    public func settingsView() -> AnyView {
        AnyView(HiddenBarPage(model: model, settings: settings, input: input))
    }

    // MARK: Settings

    /// Re-applies the settings whenever they change, from the page, the arrow's menu or anywhere else.
    private func observeSettings() {
        let generation = observationGeneration
        withObservationTracking {
            _ = settings.value
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.running, self.observationGeneration == generation else { return }
                self.apply()
                self.observeSettings()
            }
        }
    }

    private func apply() {
        guard running else { return }
        let normalized = settings.value.normalized
        if normalized != settings.value { settings.value = normalized }
        model.organizer?.configure(enabled: true, settings: normalized)
        registerShortcut(normalized.shortcut)
    }

    private func registerShortcut(_ combo: KeyCombo?) {
        guard combo != registeredShortcut else { return }
        shortcutToken?.cancel()
        shortcutToken = nil
        registeredShortcut = combo
        model.shortcutError = nil
        guard let combo, let input else { return }
        do {
            shortcutToken = try input.register(combo, for: ActionIDs.toggle) { [weak self] in self?.model.organizer?.toggle() }
        } catch {
            model.shortcutError = error.description
        }
    }

    // MARK: Actions

    private func actions() -> [Action] {
        [Action(id: ActionIDs.toggle, title: "Show or hide menu-bar icons", keywords: ["hidden bar", "menu bar", "icons"],
                symbol: "menubar.rectangle") { [weak self] _ in try self?.run { $0.toggle() } },
         Action(id: ActionIDs.show, title: "Show hidden icons", keywords: ["hidden bar", "menu bar", "icons", "reveal"],
                symbol: "menubar.arrow.down.rectangle", surfaces: [.shortcut]) { [weak self] _ in try self?.run { $0.reveal() } },
         Action(id: ActionIDs.hide, title: "Hide menu-bar icons", keywords: ["hidden bar", "menu bar", "icons", "collapse"],
                symbol: "menubar.arrow.up.rectangle", surfaces: [.shortcut]) { [weak self] _ in try self?.run { $0.hide() } },
         Action(id: ActionIDs.arrange, title: "Arrange menu-bar icons", keywords: ["hidden bar", "menu bar", "icons", "arrange"],
                symbol: "rectangle.and.hand.point.up.left", surfaces: [.commandBar]) { [weak self] _ in
             try self?.run { $0.setEditingArrangement(!$0.isEditingArrangement) }
         }]
    }

    private func run(_ change: (MenuBarOrganizer) -> Void) throws(HiddenBarError) {
        guard let organizer = model.organizer, organizer.isInstalled else {
            throw HiddenBarError(message: model.organizer?.issue ?? "Hidden bar has no arrow in the menu bar right now.")
        }
        change(organizer)
    }
}

public struct HiddenBarError: Error, LocalizedError, CustomStringConvertible, Equatable {
    public let message: String
    public var errorDescription: String? { message }
    public var description: String { message }
}
