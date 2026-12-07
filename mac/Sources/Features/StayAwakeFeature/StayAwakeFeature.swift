public import Foundation
import AppKit
public import FrogCore
import FrogInput
import FrogKit
import FrogMenuBar
import FrogPower
public import Observation
public import SwiftUI

/// The menu bar item as the feature uses it, so tests can count without putting anything in the menu bar.
@MainActor
public protocol StayAwakeMenuBarPresence: AnyObject {
    var isVisible: Bool { get set }
    func closePopup()
}

public extension StayAwakeMenuBarPresence {
    func closePopup() {}
}

extension MenuBarItem: StayAwakeMenuBarPresence {}

public enum StayAwakeActionError: LocalizedError, Equatable {
    case invalidLength(String)

    public var errorDescription: String? {
        switch self {
        case .invalidLength(let text): "\u{201C}\(text)\u{201D} is not a length. Type minutes, 1h30m or until 17:30."
        }
    }
}

/// Keep the Mac and its screen awake: for a while, until a time, or until turned off; optionally with the lid closed.
@MainActor
@Observable
public final class StayAwakeFeature: Feature {
    public static let info = FeatureInfo(id: "stay-awake", name: "Stay awake", symbol: "cup.and.saucer", group: .status,
                                         summary: "Keep the Mac and its screen awake")

    public static let toggleAction: ActionID = "stay-awake.toggle"
    public static let onAction: ActionID = "stay-awake.on"
    public static let offAction: ActionID = "stay-awake.off"

    /// Why the shortcut could not be registered, as a sentence for the page.
    public private(set) var shortcutProblem: String?

    @ObservationIgnored public let model: StayAwakeModel
    @ObservationIgnored public let settings: SettingsBox<StayAwakeSettings>
    @ObservationIgnored private let context: FeatureContext
    @ObservationIgnored private let input: (any InputService)?
    @ObservationIgnored private let makeMenuBarItem: @MainActor (StayAwakeFeature) -> any StayAwakeMenuBarPresence
    @ObservationIgnored private(set) var menuBarItem: (any StayAwakeMenuBarPresence)?
    @ObservationIgnored private var shortcutToken: InputSubscription?
    @ObservationIgnored private var registeredShortcut: KeyCombo?
    @ObservationIgnored private var resumeTask: Task<Void, Never>?
    @ObservationIgnored private var terminateObserver: (any NSObjectProtocol)?
    @ObservationIgnored private(set) var isRunning = false

    public convenience init(context: FeatureContext) {
        self.init(context: context, clock: .live,
                  store: FileSessionRecordStore(url: AppDirectories.support.appendingPathComponent("stay-awake-state.json")),
                  menuBarItem: Self.makeLiveMenuBarItem)
    }

    static func makeLiveMenuBarItem(_ feature: StayAwakeFeature) -> MenuBarItem {
        let model = feature.model, settings = feature.settings
        return MenuBarItem(id: "stay-awake",
                           label: { StayAwakeItemLabel(model: model, settings: settings) },
                           popup: { [weak feature] in
                               if let feature {
                                   StayAwakePopup(
                                       feature: feature,
                                       model: model,
                                       settings: settings,
                                       openPage: { [weak feature] in feature?.context.showOwnPage() },
                                       close: { [weak feature] in feature?.menuBarItem?.closePopup() }
                                   )
                               }
                           })
    }

    /// For tests: a clock, where the session record goes, and a stand-in for the menu bar item.
    public init(context: FeatureContext, clock: StayAwakeClock, store: any SessionRecordStore,
                menuBarItem: @escaping @MainActor (StayAwakeFeature) -> any StayAwakeMenuBarPresence) {
        self.context = context
        settings = context.settings(StayAwakeSettings.self)
        input = context.services.resolveIfPresent((any InputService).self)
        model = StayAwakeModel(power: context.service((any PowerService).self), clock: clock, store: store)
        makeMenuBarItem = menuBarItem
    }

    public func start() async {
        guard !isRunning else { return }
        isRunning = true
        model.onSessionChange = { [weak self] in self?.updateMenuBar() }
        apply(previous: nil)
        // At launch the composition root has already done this; it runs once.
        model.lid.start()
        context.actions.register(actions(), owner: Self.info.id)
        registerShortcut()
        resumeTask = Task { [weak self] in await self?.model.resumeInterruptedSession() }
        terminateObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.applicationWillTerminate() }
        }
    }

    public func stop() async {
        guard isRunning else { return }
        isRunning = false
        resumeTask?.cancel()
        resumeTask = nil
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
        terminateObserver = nil
        shortcutToken?.cancel()
        shortcutToken = nil
        registeredShortcut = nil
        menuBarItem?.isVisible = false
        menuBarItem = nil
        context.actions.removeAll(owner: Self.info.id)
        await model.shutdown()
    }

    public func settingsView() -> AnyView {
        AnyView(StayAwakePage(feature: self, model: model, settings: settings, input: input))
    }

    /// Compact row for Frog's main menu bar popover.
    public func menuRow() -> AnyView {
        AnyView(StayAwakeMenuRow(feature: self))
    }

    // MARK: Changes from the page, the popup and actions

    public func setEnabled(_ on: Bool) {
        on ? model.turnOn(settings.value.chosenLength) : model.turnOff()
    }

    public func toggle() { setEnabled(!model.isEnabled) }

    /// Changes the settings. A new duration or end time applies to the session that runs, counted from now.
    public func update(_ edit: (inout StayAwakeSettings) -> Void) {
        var value = settings.value
        edit(&value)
        value = value.normalized
        let previous = settings.value
        guard value != previous else { return }
        settings.value = value
        apply(previous: previous)
    }

    /// A length typed into the custom field: the session's duration from now on.
    public func chooseCustom(_ minutes: Int) {
        update { $0.duration = .custom; $0.customMinutes = minutes }
        // The same length again still restarts the count, as choosing it says.
        if settings.value.duration == .custom, model.isEnabled, let deadline = model.deadline,
           abs(deadline.timeIntervalSince(model.now) - Double(minutes * 60)) > 1 {
            model.turnOn(settings.value.chosenLength)
        }
    }

    private func apply(previous: StayAwakeSettings?) {
        let value = settings.value
        model.configure(keepScreenOn: value.keepScreenOn, lidClosed: value.lidClosed)
        if let previous, model.isEnabled,
           (previous.duration, previous.until, previous.customMinutes) != (value.duration, value.until, value.customMinutes) {
            model.turnOn(value.chosenLength)
        }
        updateMenuBar()
        if previous != nil, previous?.shortcut != value.shortcut { registerShortcut() }
    }

    func updateMenuBar() {
        let value = settings.value
        let wanted = isRunning && value.menuBarItem && (value.menuBarWhileOff || model.isEnabled)
        if wanted {
            let item = menuBarItem ?? makeMenuBarItem(self)
            menuBarItem = item
            if !item.isVisible { item.isVisible = true }
        } else if let menuBarItem, menuBarItem.isVisible {
            menuBarItem.isVisible = false
        }
    }

    private func registerShortcut() {
        let combo = settings.value.shortcut
        guard isRunning, let input else { return }
        guard combo != registeredShortcut || shortcutToken == nil || combo == nil else { return }
        shortcutToken?.cancel()
        shortcutToken = nil
        registeredShortcut = nil
        shortcutProblem = nil
        guard let combo else { return }
        do {
            shortcutToken = try input.register(combo, for: Self.toggleAction) { [weak self] in self?.toggle() }
            registeredShortcut = combo
        } catch {
            shortcutProblem = error.description
            context.log.error("Shortcut not registered: \(error.description)")
        }
    }

    private func actions() -> [Action] {
        let keywords = ["caffeinate", "sleep", "awake", "coffee", "amphetamine", "insomnia", "display"]
        return [
            Action(id: Self.toggleAction, title: "Stay awake on or off", keywords: keywords, symbol: "cup.and.saucer") { [weak self] _ in
                guard let self else { return }
                self.toggle()
                await self.model.waitForLid()
            },
            Action(id: Self.onAction, title: "Stay awake", subtitle: "Type a length: 90, 1h30m or until 17:30",
                   keywords: keywords + ["on", "keep awake"], symbol: "cup.and.saucer.fill") { [weak self] input in
                guard let self else { return }
                let text = input.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if text.isEmpty {
                    self.model.turnOn(self.settings.value.chosenLength)
                } else {
                    guard let length = StayAwakeLength(text) else { throw StayAwakeActionError.invalidLength(text) }
                    self.model.turnOn(length)
                }
                await self.model.waitForLid()
            },
            Action(id: Self.offAction, title: "Let the Mac sleep", keywords: keywords + ["off", "stop"],
                   symbol: "moon.zzz") { [weak self] _ in
                guard let self else { return }
                self.model.turnOff()
                await self.model.waitForLid()
            },
        ]
    }

    isolated deinit {
        resumeTask?.cancel()
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
        shortcutToken?.cancel()
    }
}

/// The menu bar label, following the chosen style.
struct StayAwakeItemLabel: View {
    let model: StayAwakeModel
    let settings: SettingsBox<StayAwakeSettings>

    var body: some View {
        StayAwakeMenuBarLabel(model: model, style: settings.value.menuBarStyle)
    }
}
