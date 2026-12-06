public import FrogCore
public import SwiftUI
import FrogInput
import FrogKit
import FrogWindows
import Observation

/// Switch between windows, not apps: hold the shortcut's modifiers (⌘Tab by default), press its key to step,
/// Shift to go back, release to switch; type to search. Show window list opens the same list with no key held.
@MainActor
public final class WindowSwitcherFeature: Feature {
    public static let info = FeatureInfo(id: "window-switcher", name: "Window switcher", symbol: "macwindow.on.rectangle", group: .windows,
                                         summary: "Switch between windows, not apps")
    /// The held switcher's chord, as the shortcut recorder knows it.
    public static let switchAction: ActionID = "window-switcher.switch"
    /// Opens the list with no key held, for the command bar and Shortcuts. The id the old app gave it.
    public static let showListAction: ActionID = "window-switcher.show"

    private let context: FeatureContext
    private let settings: SettingsBox<WindowSwitcherSettings>
    let model = SwitcherModel()
    private(set) var controller: WindowSwitcherController?
    private var leaseTask: Task<WindowLease, Never>?
    private var stopTask: Task<Void, Never>?
    private var prewarm: Task<Void, Never>?
    private var watchGeneration = 0
    private var lifecycleGeneration = 0
    /// Builds the panel. Tests swap in a fake so nothing is put on screen.
    var makePresenter: @MainActor (SwitcherModel) -> any SwitcherPresenter = { PanelSwitcherPresenter(model: $0) }
    /// Checks whether the chord's modifiers are physically held. Tests override so hardware state is never read.
    var areModifiersDown: @MainActor (KeyCombo.Modifiers) -> Bool = WindowSwitcherController.modifiersPhysicallyDown
    /// Tests replace the workspace observers' source of truth.
    var observesWorkspace = true

    public init(context: FeatureContext) {
        self.context = context
        settings = context.settings(WindowSwitcherSettings.self)
    }

    private var windows: any WindowService { context.service((any WindowService).self) }
    private var input: any InputService { context.service((any InputService).self) }

    public func start() async {
        guard controller == nil || stopTask != nil else { return }
        let targetGeneration = lifecycleGeneration &+ 1
        lifecycleGeneration = targetGeneration
        if let stopTask {
            await stopTask.value
            guard lifecycleGeneration == targetGeneration else { return }
        }
        guard controller == nil else { return }
        let controller = WindowSwitcherController(model: model, windows: windows, input: input, makePresenter: makePresenter)
        controller.observesWorkspace = observesWorkspace
        controller.areModifiersDown = areModifiersDown
        controller.start(settings: settings.value)
        self.controller = controller
        context.actions.register([
            Action(id: Self.showListAction, title: "Show window list", subtitle: "Type to search, Return switches",
                   keywords: ["window", "windows", "switcher", "switch", "list"], symbol: Self.info.symbol) { [weak self] _ in
                self?.controller?.showList()
            },
        ], owner: Self.info.id)
        watchSettings()
        // The window list is read once and then kept warm by the service; scanning every app is not start's work.
        let windows = windows
        leaseTask = Task { await windows.lease() }
        if let panel = controller.presenter as? PanelSwitcherPresenter {
            prewarm = Task { [weak panel] in
                await Task.yield()
                guard !Task.isCancelled else { return }
                panel?.prewarm()
            }
        }
    }

    public func stop() async {
        lifecycleGeneration &+= 1
        watchGeneration += 1
        prewarm?.cancel(); prewarm = nil
        context.actions.removeAll(owner: Self.info.id)
        controller?.stop()
        controller = nil
        let pendingLease = leaseTask
        leaseTask = nil
        let previousStop = stopTask
        let task = Task {
            await previousStop?.value
            if let pendingLease {
                let lease = await pendingLease.value
                await lease.release()
            }
        }
        stopTask = task
        await task.value
        if stopTask == task { stopTask = nil }
    }

    public func settingsView() -> AnyView {
        AnyView(WindowSwitcherPage(settings: settings, input: input, model: model))
    }

    /// Re-applies the settings after every change for as long as the feature runs.
    private func watchSettings() {
        let generation = watchGeneration
        withObservationTracking {
            _ = settings.value
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.watchGeneration == generation, let controller = self.controller else { return }
                controller.apply(self.settings.value)
                self.watchSettings()
            }
        }
    }
}
