public import FrogCore
public import SwiftUI
import FrogInput
import FrogKit
import FrogPasteboard
import FrogStorage
import Observation

/// Clipboard history: while on, every copy that is not a secret goes into the database with the app it came from;
/// its shortcut opens a prebuilt panel to search, pin and paste them back into the app that was in front.
@MainActor
public final class ClipboardFeature: Feature {
    public static let info = FeatureInfo(id: "clipboard", name: "Clipboard", symbol: "doc.on.clipboard", group: .keyboard,
                                         summary: "Search and paste what you copied")

    static let openAction: ActionID = "clipboard.open"
    static let clearAction: ActionID = "clipboard.clear"

    private let context: FeatureContext
    let settings: SettingsBox<ClipboardSettings>
    let model: ClipboardModel
    let icons = AppIconCache()
    private let makePanel: @MainActor (ClipboardModel, AppIconCache) -> any ClipboardPanelHosting
    private(set) var panel: (any ClipboardPanelHosting)?
    private(set) var recorder: ClipboardRecorder?
    private var shortcut: InputSubscription?
    private var registeredCombo: KeyCombo?
    private var appliedRetention: ClipboardRetention?
    private var startup: Task<Void, Never>?
    private var recording: Task<Void, Never>?
    private var watchingSettings: Task<Void, Never>?
    private var prewarming: Task<Void, Never>?
    private var opening: Task<Void, Never>?
    private var running = false
    /// Rises on every start, so a database that opens after a stop and a new start is not attached twice.
    private var generation = 0
    private let log: Log

    public convenience init(context: FeatureContext) {
        self.init(context: context, makePanel: { LiveClipboardPanel(model: $0, icons: $1) })
    }

    init(context: FeatureContext, makePanel: @escaping @MainActor (ClipboardModel, AppIconCache) -> any ClipboardPanelHosting) {
        self.context = context
        self.makePanel = makePanel
        settings = context.settings(ClipboardSettings.self)
        model = ClipboardModel(pasteboard: context.service((any PasteboardService).self))
        log = context.log
    }

    // MARK: Starting and stopping

    public func start() async {
        guard !running else { return }
        running = true
        generation += 1
        let generation = generation
        let pasteboard = context.service((any PasteboardService).self)
        let provider = context.service(StorageProvider.self)

        context.actions.register(actions(), owner: Self.info.id)
        registerShortcut(settings.value.shortcut)
        let panel = makePanel(model, icons)
        self.panel = panel
        model.hidePanel = { [weak panel] in panel?.hide() }
        prewarming = Task { [weak panel] in
            // After launch has settled, so the first open finds the panel drawn.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            panel?.prewarm()
        }

        watchingSettings = Task { [weak self, settings] in
            for await value in Observations({ @MainActor in settings.value }) {
                guard !Task.isCancelled else { return }
                self?.apply(value)
            }
        }

        // Subscribed before the database opens, so a copy made meanwhile is not missed.
        let changes = pasteboard.changes()
        let initial = settings.value
        startup = Task { [weak self] in
            let store: ClipboardStore
            do {
                store = ClipboardStore(database: try await provider.database(), retention: initial.retention)
            } catch {
                self?.log.error("Clipboard history could not open its database: \(error.localizedDescription)")
                self?.model.markUnavailable()
                return
            }
            guard !Task.isCancelled, let self, self.running, self.generation == generation else { return }
            self.attach(store, changes: changes)
        }
    }

    private func attach(_ store: ClipboardStore, changes: AsyncStream<PasteboardSnapshot>) {
        let recorder = ClipboardRecorder(store: store, policy: settings.value.policy)
        self.recorder = recorder
        recording = Task.detached(priority: .utility) { await recorder.run(changes) }
        model.attach(store)
        appliedRetention = nil
        apply(settings.value)
    }

    public func stop() async {
        guard running else { return }
        running = false
        startup?.cancel(); startup = nil
        recording?.cancel(); recording = nil
        watchingSettings?.cancel(); watchingSettings = nil
        prewarming?.cancel(); prewarming = nil
        opening?.cancel(); opening = nil
        shortcut?.cancel(); shortcut = nil
        registeredCombo = nil
        appliedRetention = nil
        recorder = nil
        panel?.tearDown(); panel = nil
        model.hidePanel = {}
        model.detach()
        icons.clear()
        context.actions.removeAll(owner: Self.info.id)
    }

    public func settingsView() -> AnyView {
        AnyView(ClipboardPage(feature: self, input: context.service((any InputService).self)))
    }

    // MARK: Settings

    /// Brings the recorder, the store's limits and the shortcut in line with the settings.
    func apply(_ value: ClipboardSettings) {
        recorder?.policy = value.policy
        if let store = model.store, appliedRetention != value.retention {
            let retention = value.retention
            appliedRetention = retention
            store.retention = retention
            Task { [log] in
                do { try await store.applyRetention() } catch { log.error("Could not apply clipboard limits: \(error.localizedDescription)") }
            }
        }
        if value.shortcut != registeredCombo { registerShortcut(value.shortcut) }
    }

    private func registerShortcut(_ combo: KeyCombo?) {
        shortcut?.cancel(); shortcut = nil
        registeredCombo = combo
        model.shortcutProblem = nil
        guard running, let combo else { return }
        let input = context.service((any InputService).self)
        do {
            // Opens on the press, so the panel is there before the keys are up.
            shortcut = try input.register(combo, for: Self.openAction) { [weak self] in self?.togglePanel() }
        } catch {
            model.shortcutProblem = error.description
            log.info("Clipboard shortcut not registered: \(error.description)")
        }
    }

    // MARK: The panel

    /// The shortcut: opens the panel, or closes it when it is open.
    func togglePanel() {
        if panel?.isShown == true { panel?.hide() } else { openPanel() }
    }

    /// Configured global shortcut shown in Frog's main menu bar popover.
    public var activeShortcut: KeyCombo? { settings.value.shortcut }

    /// Captures the app in front first, then shows the panel, so Return pastes there.
    public func openPanel() {
        guard running, let panel, !panel.isShown, opening == nil else { return }
        let generation = generation
        opening = Task { [weak self] in
            guard let self else { return }
            await Perf.measure("shortcut to clipboard history") {
                await self.model.prepareToOpen()
                guard !Task.isCancelled, self.running, self.generation == generation else { return }
                panel.show()
            }
            if self.generation == generation && !Task.isCancelled {
                self.opening = nil
            }
        }
    }

    // MARK: Actions

    private func actions() -> [Action] {
        [
            Action(id: Self.openAction, title: "Clipboard", subtitle: "Search and paste what you copied",
                   keywords: ["paste", "copied", "history", "clipboard", "pasteboard"], symbol: "doc.on.clipboard",
                   defaultShortcut: settings.value.shortcut) { [weak self] _ in
                self?.openPanel()
            },
            Action(id: Self.clearAction, title: "Clear clipboard history", subtitle: "Pinned items stay",
                   keywords: ["forget", "delete", "copied", "clipboard", "erase"], symbol: "trash",
                   surfaces: [.commandBar]) { [weak self] _ in
                await self?.model.clear()
            },
        ]
    }
}
