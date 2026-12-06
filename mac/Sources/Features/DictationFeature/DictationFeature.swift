public import FrogCore
public import SwiftUI
import FrogInput
import FrogIntelligence
import FrogKit
import FrogPasteboard
import FrogStorage
import Observation

/// Speak instead of typing: hold or toggle a shortcut or modifier key to record, prewarm the speech model on key down,
/// show a minimal floating bean while listening, double-Escape to cancel, and paste directly into the focused app.
@MainActor
public final class DictationFeature: Feature {
    public static let info = FeatureInfo(
        id: "dictation",
        name: "Dictation",
        symbol: "waveform",
        group: .text,
        summary: "Speak instead of typing"
    )

    public static let toggleAction: ActionID = "dictation.toggle"
    public static let startAction: ActionID = "dictation.start"
    public static let stopAction: ActionID = "dictation.stop"
    public static let cancelAction: ActionID = "dictation.cancel"
    static let cancelShortcutAction: ActionID = "dictation.cancelShortcut"

    private let context: FeatureContext
    public let settings: SettingsBox<DictationSettings>
    public let model: DictationModel

    private let makePanel: @MainActor (DictationModel) -> any DictationPanelHosting
    private(set) var panel: (any DictationPanelHosting)?

    private var triggerSubscription: InputSubscription?
    private var appliedTrigger: TriggerRegistration?
    private var watchingSettings: Task<Void, Never>?
    private var prewarming: Task<Void, Never>?
    private var running = false
    private let log: Log

    private struct TriggerRegistration: Equatable {
        let trigger: DictationSettings.TriggerKind
        let shortcut: KeyCombo?
        let modifierKey: DictationSettings.ModifierKeyChoice
    }

    public convenience init(context: FeatureContext) {
        self.init(context: context, makePanel: { LiveDictationPanel(model: $0) })
    }

    init(context: FeatureContext, makePanel: @escaping @MainActor (DictationModel) -> any DictationPanelHosting) {
        self.context = context
        self.makePanel = makePanel
        let settings = context.settings(DictationSettings.self)
        self.settings = settings
        self.log = context.log
        self.model = DictationModel(
            settings: settings,
            input: context.service((any InputService).self),
            pasteboard: context.service((any PasteboardService).self),
            speech: context.service((any SpeechService).self),
            languageModel: context.services.resolveIfPresent((any LanguageModelService).self),
            storageProvider: context.service(StorageProvider.self),
            log: context.log
        )
    }

    // MARK: Lifecycle

    public func start() async {
        guard !running else { return }
        running = true

        context.actions.register(actions(), owner: Self.info.id)

        let panel = makePanel(model)
        self.panel = panel
        model.panel = panel

        registerTrigger(for: settings.value)

        prewarming = Task { [weak panel] in
            // Draw the floating bean once after launch settles so the first trigger hits warm layers.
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
    }

    public func stop() async {
        guard running else { return }
        running = false

        watchingSettings?.cancel(); watchingSettings = nil
        prewarming?.cancel(); prewarming = nil
        triggerSubscription?.cancel(); triggerSubscription = nil
        appliedTrigger = nil

        await model.shutdown()
        model.panel = nil
        panel?.tearDown()
        panel = nil

        context.actions.removeAll(owner: Self.info.id)
    }

    public func settingsView() -> AnyView {
        AnyView(
            DictationPage(
                model: model,
                input: context.service((any InputService).self),
                speech: context.service((any SpeechService).self),
                languageModel: context.services.resolveIfPresent((any LanguageModelService).self),
                modelManager: context.services.resolveIfPresent(ModelManager.self)
            )
        )
    }

    // MARK: Settings & trigger registration

    func apply(_ value: DictationSettings) {
        let next = TriggerRegistration(trigger: value.trigger, shortcut: value.shortcut, modifierKey: value.modifierKey)
        if next != appliedTrigger {
            registerTrigger(for: value)
        }
    }

    private func registerTrigger(for value: DictationSettings) {
        triggerSubscription?.cancel()
        triggerSubscription = nil
        model.setShortcutProblem(nil)

        let registration = TriggerRegistration(trigger: value.trigger, shortcut: value.shortcut, modifierKey: value.modifierKey)
        appliedTrigger = registration
        guard running else { return }

        let input = context.service((any InputService).self)
        switch value.trigger {
        case .shortcut:
            guard let combo = value.shortcut else { return }
            do {
                triggerSubscription = try input.register(
                    combo,
                    for: Self.toggleAction,
                    onPress: { [weak model] in model?.handleShortcut(pressed: true) },
                    onRelease: { [weak model] in model?.handleShortcut(pressed: false) }
                )
            } catch {
                model.setShortcutProblem(error.description)
                log.info("Dictation shortcut not registered: \(error.description)")
            }

        case .holdModifier:
            triggerSubscription = input.subscribe(.hold(value.modifierKey.modifierKeys)) { [weak model] event in
                model?.handleHoldGesture(event)
            }

        case .doubleTapModifier:
            triggerSubscription = input.subscribe(.doubleTap(value.modifierKey.modifierKeys)) { [weak model] event in
                if event == .doubleTapped {
                    model?.handleDoubleTapGesture()
                }
            }
        }
    }

    // MARK: Actions

    private func actions() -> [Action] {
        [
            Action(
                id: Self.toggleAction,
                title: "Start or stop dictation",
                subtitle: "Speak instead of typing",
                keywords: ["dictate", "record", "speak", "voice", "speech", "transcribe"],
                symbol: "waveform",
                surfaces: [.commandBar, .shortcut],
                defaultShortcut: DictationSettings.defaultShortcut
            ) { [weak model] _ in
                model?.toggle()
            },
            Action(
                id: Self.startAction,
                title: "Start dictation",
                subtitle: "Begin recording with the microphone",
                keywords: ["dictate", "record", "speak", "voice"],
                symbol: "mic",
                surfaces: [.commandBar, .shortcut]
            ) { [weak model] _ in
                model?.startSession(held: false)
            },
            Action(
                id: Self.stopAction,
                title: "Stop dictation",
                subtitle: "Finish recording and transcribe",
                keywords: ["finish", "transcribe", "dictation"],
                symbol: "stop.fill",
                surfaces: [.commandBar]
            ) { [weak model] _ in
                model?.stopRecording()
            },
            Action(
                id: Self.cancelAction,
                title: "Cancel dictation",
                subtitle: "Discard the active recording",
                keywords: ["discard", "abort", "recording", "dictation"],
                symbol: "xmark",
                surfaces: [.commandBar]
            ) { [weak model] _ in
                model?.cancelSession(reason: "cancelled")
            },
        ]
    }
}
