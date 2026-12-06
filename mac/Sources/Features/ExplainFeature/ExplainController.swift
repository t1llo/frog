import AppKit
import Foundation
import FrogCore
import FrogInput
import FrogIntelligence
import FrogKit
import FrogPasteboard
import FrogSelection
import FrogStorage
import Observation

/// Coordinates Explain runs: model prewarm, selection capture with context, streaming tokens with reasoning
/// filtering, follow-up turns, cancellation, copying, Escape dismissal, and persisting history in `RunHistoryStore`.
@MainActor
@Observable
final class ExplainController {
    static let emptySelection = "Select some text first."
    static let noText = "The model returned no text."

    private(set) var session: AnswerSession?
    private(set) var recovery: ExplainRecovery?
    private(set) var followUpMessage: String?
    var shortcutProblem: String?

    /// Recent Explain runs loaded from `RunHistoryStore` for `ExplainPage`.
    private(set) var history: [ExplainHistoryItem] = []
    private(set) var historyLoaded = false
    private(set) var historyError: String?

    @ObservationIgnored private let selection: any SelectionService
    @ObservationIgnored private let languageModel: any LanguageModelService
    @ObservationIgnored private let pasteboard: any PasteboardService
    @ObservationIgnored private let input: any InputService
    @ObservationIgnored private let storage: StorageProvider
    @ObservationIgnored private let settings: SettingsBox<ExplainSettings>
    @ObservationIgnored private let modelManager: ModelManager?
    @ObservationIgnored private let navigation: (any AppNavigation)?
    @ObservationIgnored private(set) var panel: (any ExplainPanelHosting)?
    @ObservationIgnored private let pointer: @MainActor () -> CGPoint
    @ObservationIgnored private let replyLanguage: () -> String
    @ObservationIgnored private let openAccessibilitySettings: @MainActor () -> Void
    @ObservationIgnored private let updateInterval: Duration
    @ObservationIgnored private let log: Log

    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var pendingUpdate: Task<Void, Never>?
    @ObservationIgnored private var copyTask: Task<Void, Never>?
    @ObservationIgnored private var copiedResetTask: Task<Void, Never>?
    @ObservationIgnored private var historyWriteTask: Task<Void, Never>?
    @ObservationIgnored private var historyLoadTask: Task<Void, Never>?
    @ObservationIgnored private var escapeSubscription: InputSubscription?

    @ObservationIgnored private var turnID = UUID()
    @ObservationIgnored private var filter = ReasoningFilter()
    @ObservationIgnored private var lastUpdate: ContinuousClock.Instant?
    @ObservationIgnored private var lastSelection: Selection?
    @ObservationIgnored private var lastAskMode = false

    init(selection: any SelectionService,
         languageModel: any LanguageModelService,
         pasteboard: any PasteboardService,
         input: any InputService,
         storage: StorageProvider,
         settings: SettingsBox<ExplainSettings>,
         modelManager: ModelManager? = nil,
         navigation: (any AppNavigation)? = nil,
         panel: (any ExplainPanelHosting)? = nil,
         pointer: @escaping @MainActor () -> CGPoint = { NSEvent.mouseLocation },
         replyLanguage: @escaping () -> String = { AnswerPrompt.replyLanguage(preferred: Locale.preferredLanguages) },
         openAccessibilitySettings: @escaping @MainActor () -> Void = {
             if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                 NSWorkspace.shared.open(url)
             }
         },
         updateInterval: Duration = .milliseconds(50),
         log: Log = Log(category: "explain")) {
        self.selection = selection
        self.languageModel = languageModel
        self.pasteboard = pasteboard
        self.input = input
        self.storage = storage
        self.settings = settings
        self.modelManager = modelManager
        self.navigation = navigation
        self.panel = panel
        self.pointer = pointer
        self.replyLanguage = replyLanguage
        self.openAccessibilitySettings = openAccessibilitySettings
        self.updateInterval = updateInterval
        self.log = log
        wirePanel()
    }

    func attachPanel(_ panel: any ExplainPanelHosting) {
        self.panel?.tearDown()
        self.panel = panel
        wirePanel()
    }

    private func wirePanel() {
        guard let panel else { return }
        let model = panel.model
        model.ask = { [weak self] question in
            guard let self else { return }
            if self.ask(question) == nil {
                self.panel?.model.question = ""
            }
        }
        model.stop = { [weak self] in self?.stopStreaming() }
        model.retry = { [weak self] in self?.retry() }
        model.copy = { [weak self] in _ = self?.copyLatest() }
        model.newAnswer = { [weak self] in self?.newAnswer() }
        model.openSettings = { [weak self] in self?.openSettingsPage() }
        model.allowAccessibility = { [weak self] in self?.requestAccessibility() }
        model.close = { [weak self] in self?.close() }
        model.togglePin = { [weak self] in self?.togglePin() }
        panel.onEscapeInPanel = { [weak self] in self?.handleEscape(inPanel: true) }
        panel.onDismissEvent = { [weak self] event in self?.handleDismiss(event) }
    }

    // MARK: Triggers

    /// Prewarms the model, captures the current selection (with optional context) BEFORE showing the panel,
    /// then opens the panel beside the selection and streams the answer.
    func triggerExplain(question: String? = nil) {
        triggerCapture(question: question, askMode: false)
    }

    /// Captures the current selection and opens the panel to ask a custom question (or answers `question` directly).
    func triggerAsk(question: String? = nil) {
        triggerCapture(question: question, askMode: true)
    }

    private func triggerCapture(question: String?, askMode: Bool) {
        guard panel != nil else { return }
        captureTask?.cancel()
        cancelStream()
        let currentSettings = settings.value
        languageModel.prewarm(currentSettings.model, use: .explain)
        let options = CaptureOptions(includeContext: currentSettings.includeContext)
        captureTask = Task { [weak self] in
            guard let self else { return }
            do {
                let captured = try await self.selection.capture(options)
                guard !Task.isCancelled else { return }
                await self.startAnswer(selection: captured, question: question, askMode: askMode)
            } catch {
                guard !Task.isCancelled else { return }
                self.handleCaptureFailure(error, askMode: askMode)
            }
        }
    }

    /// Starts an Explain or Ask session from an already-captured `Selection`.
    func startAnswer(selection captured: Selection, question: String? = nil, askMode: Bool = false) async {
        resetSessionState()
        lastSelection = captured
        lastAskMode = askMode

        let currentSettings = settings.value
        let title = askMode ? "Ask" : "Explain"
        let trimmedQuestion = question?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasInitialQuestion = trimmedQuestion?.isEmpty == false
        let instructions = (askMode || hasInitialQuestion) ? ExplainStyle.askInstructions : currentSettings.effectiveInstructions
        let language = replyLanguage()
        let contextText = currentSettings.includeContext ? captured.context : nil

        let trimmedSelection = captured.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSelection.isEmpty else {
            showFailure(title: title, message: Self.emptySelection, selection: captured, instructions: instructions,
                        language: language, recovery: nil)
            return
        }

        let resolved = languageModel.resolve(currentSettings.model, use: .explain)
        let label = AnswerPrompt.modelLabel(name: resolved.name, source: resolved.source)

        let availability = await languageModel.availability(of: currentSettings.model, use: .explain)
        guard !Task.isCancelled else { return }
        if case .unavailable(let reason) = availability {
            showFailure(title: title, message: reason, selection: captured, instructions: instructions,
                        language: language, resolved: resolved, label: label, recovery: .openSettings)
            return
        }

        let limit = AnswerPrompt.selectionLimit(for: resolved.ref, providerKind: providerKind(for: resolved.ref))
        guard captured.text.count <= limit else {
            showFailure(title: title, message: AnswerPrompt.selectionTooLong(limit: limit), selection: captured,
                        instructions: instructions, language: language, resolved: resolved, label: label,
                        recovery: .openSettings)
            return
        }

        let initialPhase: AnswerSession.Phase = (askMode && !hasInitialQuestion) ? .awaitingQuestion : .waiting
        let newSession = AnswerSession(
            title: title,
            modelName: resolved.name,
            modelSource: resolved.source,
            modelLabel: label,
            selection: captured.text,
            context: contextText,
            application: captured.app.name,
            source: captured.address,
            replyLanguage: language,
            instructions: instructions,
            initialQuestion: hasInitialQuestion ? trimmedQuestion : nil,
            phase: initialPhase
        )
        session = newSession
        showPanel(for: newSession, anchor: captured.bounds, sourcePID: captured.app.pid)
        if initialPhase != .awaitingQuestion {
            send()
        }
    }

    private func handleCaptureFailure(_ error: any Error, askMode: Bool) {
        resetSessionState()
        let title = askMode ? "Ask" : "Explain"
        let recovery: ExplainRecovery?
        if let selectionError = error as? SelectionError {
            switch selectionError {
            case .notTrusted, .copyFailed(.notTrusted):
                recovery = .allowAccessibility
            default:
                recovery = nil
            }
        } else {
            recovery = nil
        }
        var failedSession = AnswerSession(
            title: title,
            modelName: "",
            modelSource: "",
            modelLabel: "",
            selection: "",
            context: nil,
            application: nil,
            source: nil,
            replyLanguage: replyLanguage(),
            instructions: settings.value.effectiveInstructions
        )
        failedSession.fail(error.localizedDescription)
        session = failedSession
        self.recovery = recovery
        log.info("Explain capture failed: \(error.localizedDescription)")
        showPanel(for: failedSession, anchor: nil, sourcePID: nil)
    }

    private func showFailure(title: String, message: String, selection captured: Selection, instructions: String,
                             language: String, resolved: ResolvedModel? = nil, label: String = "",
                             recovery: ExplainRecovery?) {
        var failedSession = AnswerSession(
            title: title,
            modelName: resolved?.name ?? "",
            modelSource: resolved?.source ?? "",
            modelLabel: label,
            selection: captured.text,
            context: settings.value.includeContext ? captured.context : nil,
            application: captured.app.name,
            source: captured.address,
            replyLanguage: language,
            instructions: instructions
        )
        failedSession.fail(message)
        session = failedSession
        self.recovery = recovery
        showPanel(for: failedSession, anchor: captured.bounds, sourcePID: captured.app.pid)
    }

    private func showPanel(for session: AnswerSession, anchor: CGRect?, sourcePID: pid_t?) {
        guard let panel else { return }
        panel.show(
            session,
            anchor: anchor,
            pointer: pointer(),
            sourcePID: sourcePID,
            pinByDefault: settings.value.pinPanelByDefault,
            recovery: recovery
        )
        syncEscapeSubscription()
    }

    // MARK: Conversation controls

    /// Asks a follow-up question (or the initial question when in `.awaitingQuestion`).
    /// Returns the validation message when rejected, or nil when accepted.
    @discardableResult
    func ask(_ question: String) -> String? {
        guard var current = session else { return nil }
        do {
            if current.phase == .awaitingQuestion {
                try current.submitInitialQuestion(question, instructions: ExplainStyle.askInstructions)
            } else {
                try current.beginFollowUp(question, instructions: current.instructions)
            }
        } catch {
            followUpMessage = error.localizedDescription
            publish(immediately: true)
            return followUpMessage
        }
        followUpMessage = nil
        recovery = nil
        session = current
        publish(immediately: true)
        send()
        return nil
    }

    /// Cancels an in-flight stream while keeping whatever text arrived so far.
    func stopStreaming() {
        guard let current = session, streamTask != nil, current.phase.isRunning else { return }
        cancelStream()
        endStopped()
    }

    /// Retries a failed or stopped turn with the same messages.
    func retry() {
        guard var current = session else { return }
        switch current.phase {
        case .failed, .stopped:
            guard !current.selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        case .awaitingQuestion, .loading, .waiting, .thinking, .streaming, .done:
            return
        }
        cancelStream()
        current.resetForRetry()
        recovery = nil
        followUpMessage = nil
        session = current
        publish(immediately: true)
        send()
    }

    /// Starts a fresh answer for the current selection, clearing earlier turns.
    func newAnswer() {
        guard let captured = lastSelection else { return }
        captureTask?.cancel()
        captureTask = Task { [weak self] in
            guard let self else { return }
            await self.startAnswer(selection: captured, question: nil, askMode: self.lastAskMode)
        }
    }

    /// Copies the latest answer (including partial text while streaming/stopped) via `PasteboardService`.
    @discardableResult
    func copyLatest() -> Bool {
        guard let text = session?.latestCopyableAnswer else { return false }
        copyTextToPasteboard(text)
        panel?.model.copied = true
        copiedResetTask?.cancel()
        copiedResetTask = Task { [weak self] in
            try? await Task.sleep(for: FrogMotion.confirmation)
            guard !Task.isCancelled else { return }
            self?.panel?.model.copied = false
        }
        return true
    }

    func togglePin() {
        guard let panel else { return }
        panel.isPinned.toggle()
        syncEscapeSubscription()
    }

    func openSettingsPage() {
        navigation?.showSettings(ExplainFeature.info.id)
    }

    func requestAccessibility() {
        input.requestPermission()
        openAccessibilitySettings()
    }

    /// Escape cancels an active stream first (keeping partial text); when idle it closes the panel per dismissal rules.
    func handleEscape(inPanel: Bool) {
        guard let panel, panel.isShown else { return }
        if session?.phase.isRunning == true {
            stopStreaming()
            syncEscapeSubscription()
            return
        }
        handleDismiss(inPanel ? .escapeInPanel : .escapeElsewhere)
    }

    func handleDismiss(_ event: PanelEvent) {
        guard let panel, panel.isShown else { return }
        if AnswerPanelDismissal.shouldClose(event, pinned: panel.isPinned, policy: settings.value.dismissalPolicy) {
            close()
        } else if event == .escapeElsewhere {
            syncEscapeSubscription()
        }
    }

    func close() {
        captureTask?.cancel(); captureTask = nil
        resetSessionState()
        escapeSubscription?.cancel(); escapeSubscription = nil
        copiedResetTask?.cancel(); copiedResetTask = nil
        lastSelection = nil
        lastAskMode = false
        panel?.hide()
    }

    /// Stops every task, cancels subscriptions and tears down the panel. Safe to call repeatedly.
    func tearDown() {
        close()
        copyTask?.cancel(); copyTask = nil
        historyWriteTask?.cancel(); historyWriteTask = nil
        historyLoadTask?.cancel(); historyLoadTask = nil
        shortcutProblem = nil
        panel?.tearDown()
        panel = nil
    }

    // MARK: Streaming

    private func send() {
        guard let current = session else { return }
        cancelStream()
        filter = ReasoningFilter()
        let activeTurn = UUID()
        turnID = activeTurn
        let modelRef = settings.value.model
        let messages = current.messages
        let instructions = current.instructions
        let events = languageModel.stream(messages, instructions: instructions, model: modelRef, use: .explain, options: .answer)
        syncEscapeSubscription()
        streamTask = Task { [weak self] in
            do {
                for try await event in events {
                    guard let self, self.turnID == activeTurn else { return }
                    self.receive(event)
                }
                guard let self, self.turnID == activeTurn else { return }
                self.finishTurn()
            } catch {
                guard let self, self.turnID == activeTurn else { return }
                if Self.isCancellation(error) {
                    self.endStopped()
                } else {
                    self.failTurn(error)
                }
            }
        }
    }

    private func receive(_ event: LanguageModelEvent) {
        guard var current = session else { return }
        let before = current.phase
        if case .text(let chunk) = event {
            let (visible, thinking) = filter.feed(chunk)
            if !visible.isEmpty {
                current.apply(.text(visible))
            } else if thinking {
                current.apply(.thinking)
            }
        } else {
            current.apply(event)
        }
        session = current
        publish(immediately: current.phase != before)
    }

    private func finishTurn() {
        streamTask = nil
        clearWaitMessage()
        guard var current = session else { return }
        let held = filter.finish()
        if !held.isEmpty { current.apply(.text(held)) }
        guard !current.partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let message = filter.hidReasoning ? ReasoningFilter.onlyReasoning : Self.noText
            failTurn(ExplainValidationError(message))
            return
        }
        current.complete()
        if settings.value.saveHistory {
            let recordID = current.historyEntryID ?? UUID()
            current.historyEntryID = recordID
            let record = ExplainHistoryItem.makeRecord(from: current, id: recordID)
            persistHistory(record)
        }
        session = current
        publish(immediately: true)
        syncEscapeSubscription()
    }

    private func failTurn(_ error: any Error) {
        streamTask = nil
        clearWaitMessage()
        guard var current = session else { return }
        current.fail(error.localizedDescription)
        session = current
        recovery = .retry
        log.info("Explain stream failed: \(error.localizedDescription)")
        publish(immediately: true)
        syncEscapeSubscription()
    }

    private func endStopped() {
        streamTask = nil
        clearWaitMessage()
        guard var current = session else { return }
        current.stop()
        session = current
        recovery = .retry
        publish(immediately: true)
        syncEscapeSubscription()
    }

    private func clearWaitMessage() {
        if followUpMessage == AnswerSession.waitForAnswer {
            followUpMessage = nil
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private func cancelStream() {
        turnID = UUID()
        streamTask?.cancel()
        streamTask = nil
    }

    private func resetSessionState() {
        cancelStream()
        pendingUpdate?.cancel(); pendingUpdate = nil
        lastUpdate = nil
        session = nil
        recovery = nil
        followUpMessage = nil
    }

    private func syncEscapeSubscription() {
        let shouldSubscribe = (panel?.isShown == true) && (panel?.isPinned != true || session?.phase.isRunning == true)
        if shouldSubscribe {
            if escapeSubscription == nil {
                subscribeEscape()
            }
        } else {
            escapeSubscription?.cancel()
            escapeSubscription = nil
        }
    }

    private func subscribeEscape() {
        escapeSubscription?.cancel()
        escapeSubscription = input.subscribe(.nextEscape) { [weak self] _ in
            guard let self else { return }
            self.escapeSubscription = nil
            self.handleEscape(inPanel: self.panel?.isKeyWindow == true)
        }
    }

    // MARK: Throttled UI updates

    private func publish(immediately: Bool) {
        guard let current = session else { return }
        let now = ContinuousClock.now
        if immediately || updateInterval == .zero || lastUpdate.map({ now - $0 >= updateInterval }) ?? true {
            pendingUpdate?.cancel(); pendingUpdate = nil
            lastUpdate = now
            panel?.update(current, recovery: recovery, followUpMessage: followUpMessage)
            return
        }
        guard pendingUpdate == nil, let lastUpdate else { return }
        let wait = updateInterval - (now - lastUpdate)
        pendingUpdate = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            self.pendingUpdate = nil
            self.publish(immediately: true)
        }
    }

    // MARK: History

    func loadHistory() {
        historyLoadTask?.cancel()
        let limit = settings.value.historyLimit
        historyLoadTask = Task { [weak self, storage] in
            do {
                let store = try await storage.runHistory()
                let records = try await store.latest(category: ExplainHistoryItem.category, limit: limit)
                guard !Task.isCancelled else { return }
                let items = records.compactMap(ExplainHistoryItem.init(record:))
                self?.history = items
                self?.historyError = nil
                self?.historyLoaded = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self?.log.error("Could not load explain history: \(error.localizedDescription)")
                self?.historyError = "Run history is temporarily unavailable."
                self?.historyLoaded = true
            }
        }
    }

    func deleteHistoryItem(_ id: UUID) {
        history.removeAll { $0.id == id }
        let previous = historyWriteTask
        historyWriteTask = Task { [weak self, storage] in
            await previous?.value
            do {
                let store = try await storage.runHistory()
                try await store.delete(id: id)
            } catch {
                self?.log.error("Could not delete explain history entry: \(error.localizedDescription)")
            }
        }
    }

    /// Deletes only `"explain"` records from `RunHistoryStore`, leaving Writing and Dictation history untouched.
    func clearHistory() {
        history = []
        let previous = historyWriteTask
        historyWriteTask = Task { [weak self, storage] in
            await previous?.value
            do {
                let store = try await storage.runHistory()
                try await store.clear(category: ExplainHistoryItem.category)
            } catch {
                self?.log.error("Could not clear explain history: \(error.localizedDescription)")
            }
        }
    }

    func copyTextToPasteboard(_ text: String) {
        copyTask?.cancel()
        copyTask = Task { [pasteboard, log] in
            do {
                try await pasteboard.write(.text(text), options: WriteOptions(history: .record))
            } catch {
                log.error("Could not copy explanation: \(error.localizedDescription)")
            }
        }
    }

    private func persistHistory(_ record: RunRecord) {
        let previous = historyWriteTask
        historyWriteTask = Task { [weak self, storage] in
            await previous?.value
            do {
                let store = try await storage.runHistory()
                try await store.save(record)
                if let item = ExplainHistoryItem(record: record) {
                    self?.upsertHistoryItem(item)
                }
            } catch {
                self?.log.error("Could not save explain history: \(error.localizedDescription)")
            }
        }
    }

    private func upsertHistoryItem(_ item: ExplainHistoryItem) {
        if let index = history.firstIndex(where: { $0.id == item.id }) {
            history[index] = item
        } else {
            history.insert(item, at: 0)
            let limit = settings.value.historyLimit
            if history.count > limit {
                history = Array(history.prefix(limit))
            }
        }
    }

    /// Awaits any in-flight history writes (used by tests for deterministic assertions).
    func waitForPendingWork() async {
        await captureTask?.value
        await streamTask?.value
        await copyTask?.value
        await historyWriteTask?.value
        await historyLoadTask?.value
    }

    // MARK: Model helpers

    private func providerKind(for ref: LanguageModelRef) -> ProviderKind? {
        guard case .provider(let id, _) = ref else { return nil }
        return modelManager?.settings.value.provider(id)?.kind
    }
}
