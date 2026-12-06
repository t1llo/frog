public import FrogCore
public import SwiftUI
import FrogInput
import FrogIntelligence
import FrogKit
import FrogPasteboard
import FrogSelection
import FrogStorage
import Observation

/// Ask about selected text: captures the selection with surrounding context before showing a prebuilt floating
/// answer panel, streams tokens live with follow-up questions, and stores completed conversations in run history.
@MainActor
public final class ExplainFeature: Feature {
    public static let info = FeatureInfo(
        id: "explain",
        name: "Explain",
        symbol: "questionmark.bubble",
        group: .text,
        summary: "Ask about selected text"
    )

    public static let selectionAction: ActionID = "explain.selection"
    public static let askAction: ActionID = "explain.ask"

    private let context: FeatureContext
    let settings: SettingsBox<ExplainSettings>
    private let makePanel: @MainActor () -> any ExplainPanelHosting
    private let pointer: @MainActor () -> CGPoint
    private let replyLanguage: () -> String
    private let updateInterval: Duration

    private var _controller: ExplainController?
    private var shortcutToken: InputSubscription?
    private var registeredCombo: KeyCombo?
    private var watchingSettings: Task<Void, Never>?
    private var prewarming: Task<Void, Never>?
    private var running = false
    private let log: Log

    public convenience init(context: FeatureContext) {
        self.init(context: context, makePanel: { LiveExplainPanel() })
    }

    init(context: FeatureContext,
         makePanel: @escaping @MainActor () -> any ExplainPanelHosting,
         pointer: @escaping @MainActor () -> CGPoint = { NSEvent.mouseLocation },
         replyLanguage: @escaping () -> String = { AnswerPrompt.replyLanguage(preferred: Locale.preferredLanguages) },
         updateInterval: Duration = .milliseconds(50)) {
        self.context = context
        self.makePanel = makePanel
        self.pointer = pointer
        self.replyLanguage = replyLanguage
        self.updateInterval = updateInterval
        settings = context.settings(ExplainSettings.self)
        log = context.log
    }

    /// Built lazily when `start()` runs (or when the settings page opens) so `init` stays cheap.
    var controller: ExplainController {
        if let existing = _controller { return existing }
        let created = buildController()
        _controller = created
        return created
    }

    private func buildController() -> ExplainController {
        ExplainController(
            selection: context.service((any SelectionService).self),
            languageModel: context.service((any LanguageModelService).self),
            pasteboard: context.service((any PasteboardService).self),
            input: context.service((any InputService).self),
            storage: context.service(StorageProvider.self),
            settings: settings,
            modelManager: context.services.resolveIfPresent(ModelManager.self),
            navigation: context.services.resolveIfPresent((any AppNavigation).self),
            panel: makePanel(),
            pointer: pointer,
            replyLanguage: replyLanguage,
            updateInterval: updateInterval,
            log: log
        )
    }

    // MARK: Lifecycle

    public func start() async {
        guard !running else { return }
        running = true

        let activeController = controller
        context.actions.register(actions(), owner: Self.info.id)
        registerShortcut(settings.value.shortcut)

        let panel = activeController.panel
        prewarming = Task { [weak panel] in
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
        shortcutToken?.cancel(); shortcutToken = nil
        registeredCombo = nil
        _controller?.tearDown()
        _controller = nil
        context.actions.removeAll(owner: Self.info.id)
    }

    public func settingsView() -> AnyView {
        AnyView(
            ExplainPage(
                feature: self,
                input: context.service((any InputService).self),
                languageModel: context.service((any LanguageModelService).self),
                modelManager: context.services.resolveIfPresent(ModelManager.self)
            )
        )
    }

    // MARK: Settings & Shortcuts

    func apply(_ value: ExplainSettings) {
        if value.shortcut != registeredCombo {
            registerShortcut(value.shortcut)
        }
    }

    private func registerShortcut(_ combo: KeyCombo?) {
        shortcutToken?.cancel(); shortcutToken = nil
        registeredCombo = combo
        _controller?.shortcutProblem = nil
        guard running, let combo else { return }
        let input = context.service((any InputService).self)
        do {
            shortcutToken = try input.register(combo, for: Self.selectionAction) { [weak self] in
                self?.controller.triggerExplain()
            }
        } catch {
            _controller?.shortcutProblem = error.description
            log.info("Explain shortcut not registered: \(error.description)")
        }
    }

    // MARK: Actions

    private func actions() -> [Action] {
        [
            Action(
                id: Self.selectionAction,
                title: "Explain selection",
                subtitle: "Ask about the selected text",
                keywords: ["explain", "answer", "selected", "define", "meaning", "summarize"],
                symbol: "questionmark.bubble"
            ) { [weak self] input in
                self?.controller.triggerExplain(question: input.text)
            },
            Action(
                id: Self.askAction,
                title: "Ask about selection",
                subtitle: "Ask a custom question about the selected text",
                keywords: ["ask", "question", "explain", "selected", "chat"],
                symbol: "bubble.left.and.text.bubble.right"
            ) { [weak self] input in
                self?.controller.triggerAsk(question: input.text)
            },
        ]
    }
}
