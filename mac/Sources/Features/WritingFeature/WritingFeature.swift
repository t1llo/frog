public import FrogCore
public import SwiftUI
import FrogInput
import FrogIntelligence
import FrogKit
import FrogPasteboard
import FrogSelection
import FrogStorage
import Observation

/// Rewrite selected text with your rules: global shortcuts, Command bar actions, floating selection bubble,
/// prebuilt status feedback, and persistent run history.
@MainActor
public final class WritingFeature: Feature {
    public static let info = FeatureInfo(
        id: "writing",
        name: "Writing",
        symbol: "text.cursor",
        group: .text,
        summary: "Rewrite selected text with your rules"
    )

    public static let toggleBubbleAction: ActionID = "writing.bubble.toggle"

    private let context: FeatureContext
    public let settings: SettingsBox<WritingSettings>
    public let model: WritingModel

    private let makeBubble: @MainActor () -> any WritingBubblePresenting
    private let makeIndicator: @MainActor () -> any WritingIndicatorPresenting

    private(set) var bubble: (any WritingBubblePresenting)?
    private(set) var indicator: (any WritingIndicatorPresenting)?
    private var shortcutSubscriptions: [UUID: InputSubscription] = [:]
    private var bubbleEscapeToken: InputSubscription?
    private var watchingSettings: Task<Void, Never>?
    private var watchingSelection: Task<Void, Never>?
    private var prewarming: Task<Void, Never>?
    private var appliedRules: [WritingRule]?
    private var appliedBubble: BubbleSettings?
    private var running = false

    public convenience init(context: FeatureContext) {
        self.init(
            context: context,
            makeBubble: { LiveWritingBubblePanel() },
            makeIndicator: { LiveWritingIndicatorPanel() }
        )
    }

    init(
        context: FeatureContext,
        makeBubble: @escaping @MainActor () -> any WritingBubblePresenting,
        makeIndicator: @escaping @MainActor () -> any WritingIndicatorPresenting
    ) {
        self.context = context
        self.makeBubble = makeBubble
        self.makeIndicator = makeIndicator
        let settings = context.settings(WritingSettings.self)
        self.settings = settings
        self.model = WritingModel(
            settings: settings,
            selection: context.service((any SelectionService).self),
            languageModel: context.service((any LanguageModelService).self),
            pasteboard: context.service((any PasteboardService).self),
            input: context.service((any InputService).self),
            storage: context.service(StorageProvider.self),
            modelManager: context.services.resolveIfPresent(ModelManager.self),
            log: context.log
        )
    }

    // MARK: Lifecycle

    public func start() async {
        guard !running else { return }
        running = true

        let indicatorPanel = makeIndicator()
        indicator = indicatorPanel
        model.indicator = indicatorPanel
        model.onDismissBubble = { [weak self] in self?.dismissBubble() }

        indicatorPanel.onShowDetails = { [context] in
            context.showOwnPage()
        }

        prewarming = Task { [weak self, weak indicatorPanel] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.bubble?.prewarm()
            indicatorPanel?.prewarm()
        }

        apply(settings.value)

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

        watchingSettings?.cancel()
        watchingSettings = nil
        stopSelectionWatcher()
        prewarming?.cancel()
        prewarming = nil

        cancelShortcuts()
        clearBubbleEscape()
        context.actions.removeAll(owner: Self.info.id)

        bubble?.tearDown()
        bubble = nil
        indicator?.tearDown()
        indicator = nil

        appliedRules = nil
        appliedBubble = nil
        await model.detach()
    }

    public func settingsView() -> AnyView {
        AnyView(WritingPage(model: model))
    }

    // MARK: Settings synchronization

    private func apply(_ value: WritingSettings) {
        guard running else { return }
        if !value.showIndicator {
            indicator?.hide()
        }
        let bubbleChanged = appliedBubble != value.bubble
        let rulesChanged = appliedRules != value.rules
        if rulesChanged || bubbleChanged {
            appliedRules = value.rules
            syncActionsAndShortcuts(value)
        }
        if bubbleChanged {
            appliedBubble = value.bubble
            if value.bubble.enabled {
                ensureBubblePanel()
            } else {
                tearDownBubblePanel()
            }
            syncBubbleWatcher(value.bubble)
        }
    }

    private func ensureBubblePanel() {
        guard bubble == nil else { return }
        let bubblePanel = makeBubble()
        bubble = bubblePanel
        model.bubble = bubblePanel
        bubblePanel.onSelect = { [weak self] ruleID in
            self?.runFromBubble(ruleID)
        }
        bubblePanel.onDismiss = { [weak self] in
            self?.clearBubbleEscape()
            self?.model.currentBubbleSelection = nil
        }
        bubblePanel.onEditRules = { [weak self, context] in
            self?.dismissBubble()
            context.showOwnPage()
        }
    }

    private func tearDownBubblePanel() {
        dismissBubble()
        bubble?.tearDown()
        bubble = nil
        model.bubble = nil
    }

    private func syncActionsAndShortcuts(_ value: WritingSettings) {
        context.actions.removeAll(owner: Self.info.id)
        context.actions.register(buildActions(value), owner: Self.info.id)

        cancelShortcuts()
        let input = context.service((any InputService).self)
        var issues: [UUID: String] = [:]
        for rule in value.rules where rule.enabled {
            guard let combo = rule.shortcut else { continue }
            do {
                let id = rule.id
                let subscription = try input.register(combo, for: rule.actionID) { [weak self] in
                    self?.model.startRule(id)
                }
                shortcutSubscriptions[id] = subscription
            } catch {
                issues[rule.id] = error.description
            }
        }
        model.updateShortcutIssues(issues)
    }

    private func buildActions(_ value: WritingSettings) -> [Action] {
        var actions: [Action] = value.rules.compactMap { rule in
            guard rule.enabled else { return nil }
            let surfaces: Set<ActionSurface> = rule.showsInCommandBar ? [.commandBar, .shortcut] : [.shortcut]
            var keywords = ["writing", "rewrite", "text"]
            if !rule.targetLanguage.isEmpty { keywords.append(rule.targetLanguage) }
            let id = rule.id
            return Action(
                id: rule.actionID,
                title: rule.name,
                subtitle: model.actionSubtitle(for: rule),
                keywords: keywords,
                symbol: rule.resolvedSymbol,
                surfaces: surfaces,
                defaultShortcut: rule.shortcut
            ) { [weak self] _ in
                guard let self else { return }
                let outcome = await self.model.runRule(id)
                if case .failed(_, let message) = outcome {
                    throw ActionFailure(message)
                }
            }
        }

        actions.append(
            Action(
                id: Self.toggleBubbleAction,
                title: value.bubble.enabled ? "Turn off selection bubble" : "Turn on selection bubble",
                subtitle: "Writing",
                keywords: ["selection", "bubble", "popup", "writing"],
                symbol: "text.bubble",
                surfaces: [.commandBar, .shortcut]
            ) { [weak self] _ in
                guard let self else { return }
                var updated = self.settings.value
                updated.bubble.enabled.toggle()
                self.settings.value = updated
            }
        )
        return actions
    }

    private func cancelShortcuts() {
        for subscription in shortcutSubscriptions.values {
            subscription.cancel()
        }
        shortcutSubscriptions.removeAll()
    }

    // MARK: Selection bubble watcher

    private func syncBubbleWatcher(_ bubbleSettings: BubbleSettings) {
        stopSelectionWatcher()
        guard bubbleSettings.enabled else { return }
        let selectionService = context.service((any SelectionService).self)
        let options = bubbleSettings.watcherOptions
        let stream = selectionService.changes(options)
        watchingSelection = Task.detached(priority: .utility) { [weak self] in
            for await change in stream {
                if Task.isCancelled { break }
                await self?.handleSelectionChange(change)
            }
        }
    }

    private func stopSelectionWatcher() {
        watchingSelection?.cancel()
        watchingSelection = nil
        dismissBubble()
    }

    private func handleSelectionChange(_ change: SelectionChange) {
        guard running, settings.value.bubble.enabled else {
            dismissBubble()
            return
        }
        switch change {
        case .cleared:
            model.dismissedFingerprint = nil
            dismissBubble()
        case .selected(let selection):
            guard !model.isProcessing else {
                dismissBubble()
                return
            }
            let excluded = Set(settings.value.bubble.excludedApps)
            guard BubblePolicy.shouldShow(
                selection: selection,
                excludedApps: excluded,
                dismissed: model.dismissedFingerprint,
                rules: settings.value.rules
            ) else {
                dismissBubble()
                return
            }
            let editable = selection.editable != .readOnly
            let (visible, more) = BubblePolicy.items(rules: settings.value.rules, editable: editable)
            guard !visible.isEmpty else {
                dismissBubble()
                return
            }
            model.currentBubbleSelection = selection
            bubble?.show(visible: visible, more: more, anchor: selection.bubbleAnchor ?? selection.bounds)
            installBubbleEscape(for: selection.fingerprint)
        }
    }

    private func runFromBubble(_ ruleID: UUID) {
        let captured = model.currentBubbleSelection
        dismissBubble()
        model.startRule(ruleID, preCaptured: captured)
    }

    private func installBubbleEscape(for fingerprint: SelectionFingerprint) {
        clearBubbleEscape()
        let input = context.service((any InputService).self)
        bubbleEscapeToken = input.subscribe(.nextEscape) { [weak self] _ in
            guard let self else { return }
            self.model.dismissedFingerprint = fingerprint
            self.dismissBubble()
        }
    }

    private func clearBubbleEscape() {
        bubbleEscapeToken?.cancel()
        bubbleEscapeToken = nil
    }

    private func dismissBubble() {
        clearBubbleEscape()
        model.currentBubbleSelection = nil
        bubble?.hide()
    }
}

private struct ActionFailure: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
