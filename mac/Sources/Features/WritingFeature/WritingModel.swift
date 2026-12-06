public import Foundation
public import FrogCore
public import FrogInput
public import FrogIntelligence
public import FrogPasteboard
public import FrogSelection
public import FrogStorage
public import Observation

/// How a Writing rule run ended.
public enum WritingOutcome: Equatable, Sendable {
    case done(rule: String, summary: String?)
    case cancelled(rule: String)
    case failed(rule: String?, message: String)

    public var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }

    public var failureMessage: String? {
        if case .failed(_, let message) = self { return message }
        return nil
    }
}

/// Observable state, rule CRUD, execution pipeline, and run history for WritingFeature.
@MainActor
@Observable
public final class WritingModel {
    public static let historyCategory = "text"
    public static let historyLimit = 50

    public let settings: SettingsBox<WritingSettings>
    public private(set) var isProcessing = false
    public private(set) var activeRuleID: UUID?
    public private(set) var statusMessage: String?
    public private(set) var lastOutcome: WritingOutcome?
    public private(set) var lastResult: String?
    public private(set) var shortcutIssues: [UUID: String] = [:]
    public private(set) var history: [RunRecord] = []
    public private(set) var historyUnavailable = false
    public internal(set) var currentBubbleSelection: Selection?
    public var dismissedFingerprint: SelectionFingerprint?

    @ObservationIgnored public let input: any InputService
    @ObservationIgnored public let modelManager: ModelManager?
    @ObservationIgnored private let selection: any SelectionService
    @ObservationIgnored private let languageModel: any LanguageModelService
    @ObservationIgnored private let pasteboard: any PasteboardService
    @ObservationIgnored private let storage: StorageProvider
    @ObservationIgnored private let log: Log

    @ObservationIgnored var bubble: (any WritingBubblePresenting)?
    @ObservationIgnored var indicator: (any WritingIndicatorPresenting)?
    @ObservationIgnored var onDismissBubble: (() -> Void)?

    @ObservationIgnored private var activeTask: Task<WritingOutcome, Never>?
    @ObservationIgnored private var inFlightTask: Task<String, any Error>?
    @ObservationIgnored private var pendingInterruption: String?
    @ObservationIgnored private var historyTask: Task<Void, Never>?

    public init(
        settings: SettingsBox<WritingSettings>,
        selection: any SelectionService,
        languageModel: any LanguageModelService,
        pasteboard: any PasteboardService,
        input: any InputService,
        storage: StorageProvider,
        modelManager: ModelManager? = nil,
        log: Log = Log(category: "writing")
    ) {
        self.settings = settings
        self.selection = selection
        self.languageModel = languageModel
        self.pasteboard = pasteboard
        self.input = input
        self.storage = storage
        self.modelManager = modelManager
        self.log = log
    }

    // MARK: Rule lookup & display

    public var rules: [WritingRule] { settings.value.rules }

    public func rule(id: UUID) -> WritingRule? {
        settings.value.rules.first { $0.id == id }
    }

    public func resolvedModel(for rule: WritingRule) -> ResolvedModel {
        languageModel.resolve(rule.model, use: .writing)
    }

    public func modelLabel(for ref: LanguageModelRef?) -> String {
        let resolved = languageModel.resolve(ref, use: .writing)
        if ref == nil {
            return "Default (\(resolved.name))"
        }
        return resolved.source == resolved.name ? resolved.name : "\(resolved.source) · \(resolved.name)"
    }

    public func caption(for rule: WritingRule) -> String {
        let resolved = languageModel.resolve(rule.model, use: .writing)
        let modelPart = rule.model == nil ? resolved.name : (resolved.source == resolved.name ? resolved.name : "\(resolved.source) · \(resolved.name)")
        switch rule.output {
        case .replace:
            return modelPart
        case .copy:
            return "\(modelPart) · \(rule.output.caption)"
        }
    }

    func actionSubtitle(for rule: WritingRule) -> String {
        let resolved = languageModel.resolve(rule.model, use: .writing)
        return rule.output == .copy ? "\(resolved.name) · Copies result" : resolved.name
    }

    // MARK: Rule CRUD

    public func saveRule(_ rule: WritingRule) {
        var updated = settings.value
        if let index = updated.rules.firstIndex(where: { $0.id == rule.id }) {
            updated.rules[index] = rule
        } else {
            updated.rules.append(rule)
        }
        settings.value = updated
    }

    public func deleteRule(id: UUID) {
        var updated = settings.value
        updated.rules.removeAll { $0.id == id }
        settings.value = updated
        shortcutIssues[id] = nil
    }

    @discardableResult
    public func duplicateRule(id: UUID) -> WritingRule? {
        guard let original = rule(id: id) else { return nil }
        let duplicate = original.copy()
        var updated = settings.value
        if let index = updated.rules.firstIndex(where: { $0.id == id }) {
            updated.rules.insert(duplicate, at: index + 1)
        } else {
            updated.rules.append(duplicate)
        }
        settings.value = updated
        return duplicate
    }

    public func setRuleEnabled(_ enabled: Bool, id: UUID) {
        var updated = settings.value
        guard let index = updated.rules.firstIndex(where: { $0.id == id }) else { return }
        updated.rules[index].enabled = enabled
        settings.value = updated
    }

    public func setRuleShortcut(_ combo: KeyCombo?, id: UUID) {
        var updated = settings.value
        guard let index = updated.rules.firstIndex(where: { $0.id == id }) else { return }
        updated.rules[index].shortcut = combo
        settings.value = updated
    }

    public func resetDefaultRules() {
        var updated = settings.value
        updated.rules = WritingRule.defaults
        settings.value = updated
    }

    public func addExcludedApp(_ bundleID: String) {
        let cleaned = BubbleSettings.sanitize(settings.value.bubble.excludedApps + [bundleID])
        guard cleaned != settings.value.bubble.excludedApps else { return }
        var updated = settings.value
        updated.bubble.excludedApps = cleaned
        settings.value = updated
    }

    public func removeExcludedApp(_ bundleID: String) {
        var updated = settings.value
        updated.bubble.excludedApps.removeAll { $0 == bundleID }
        settings.value = updated
    }

    func updateShortcutIssues(_ issues: [UUID: String]) {
        if shortcutIssues != issues {
            shortcutIssues = issues
        }
    }

    public func dismissOutcome() {
        lastOutcome = nil
        lastResult = nil
    }

    // MARK: Execution pipeline

    /// Starts a rule asynchronously (from a global shortcut or bubble click) so `stop()` can cancel it.
    @discardableResult
    public func startRule(_ id: UUID, preCaptured: Selection? = nil) -> Task<WritingOutcome, Never> {
        beginRule(id, preCaptured: preCaptured)
    }

    /// Captures selection (or uses `preCaptured`), runs the language model, delivers the result, and records history.
    @discardableResult
    public func runRule(_ id: UUID, preCaptured: Selection? = nil) async -> WritingOutcome {
        if isProcessing || activeTask != nil {
            return .failed(rule: rule(id: id)?.name, message: WritingError.busy.localizedDescription)
        }
        let task = beginRule(id, preCaptured: preCaptured)
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelActiveRun(interruption: "cancelled")
            }
            task.cancel()
        }
    }

    private func beginRule(_ id: UUID, preCaptured: Selection?) -> Task<WritingOutcome, Never> {
        if isProcessing || activeTask != nil {
            let outcome = WritingOutcome.failed(rule: rule(id: id)?.name, message: WritingError.busy.localizedDescription)
            return Task { outcome }
        }

        lastResult = nil

        guard let rule = rule(id: id) else {
            let outcome = WritingOutcome.failed(rule: nil, message: WritingError.ruleNotFound.localizedDescription)
            finish(outcome)
            return Task { outcome }
        }
        guard rule.enabled else {
            let outcome = WritingOutcome.failed(rule: rule.name, message: WritingError.ruleDisabled(rule.name).localizedDescription)
            finish(outcome)
            return Task { outcome }
        }

        let instructions: String
        do {
            instructions = try rule.expandedInstructions()
        } catch {
            let outcome = WritingOutcome.failed(rule: rule.name, message: error.localizedDescription)
            finish(outcome)
            return Task { outcome }
        }

        onDismissBubble?()
        bubble?.hide()
        currentBubbleSelection = nil

        isProcessing = true
        activeRuleID = rule.id
        statusMessage = WritingIndicatorText.workingText(rule: rule.name)
        lastOutcome = nil
        pendingInterruption = nil

        if settings.value.showIndicator {
            indicator?.showWorking(rule: rule.name)
        }

        let escapeToken = input.subscribe(.nextEscape) { [weak self] _ in
            self?.cancelActiveRun(interruption: "escape")
        }

        let task = Task { [weak self] () -> WritingOutcome in
            guard let self else {
                escapeToken.cancel()
                return .cancelled(rule: rule.name)
            }
            defer {
                escapeToken.cancel()
                self.inFlightTask = nil
                self.activeTask = nil
                self.isProcessing = false
                self.activeRuleID = nil
                self.statusMessage = nil
                self.pendingInterruption = nil
            }
            return await self.executeRule(rule, instructions: instructions, preCaptured: preCaptured)
        }
        activeTask = task
        return task
    }

    private func executeRule(
        _ rule: WritingRule,
        instructions: String,
        preCaptured: Selection?
    ) async -> WritingOutcome {
        // Prewarm the model immediately while selection is being captured.
        languageModel.prewarm(rule.model, use: .writing)
        let resolved = languageModel.resolve(rule.model, use: .writing)

        var capturedText = preCaptured?.text

        do {
            let captured: Selection
            if let preCaptured {
                captured = preCaptured
            } else {
                captured = try await selection.capture(.standard)
            }
            capturedText = captured.text

            guard !captured.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw WritingError.emptySelection
            }
            try Task.checkCancellation()
            if pendingInterruption != nil { throw CancellationError() }

            let modelService = languageModel
            let ref = rule.model
            let inputText = captured.text
            let completionTask = Task<String, any Error> {
                try await modelService.complete(
                    inputText,
                    instructions: instructions,
                    model: ref,
                    use: .writing,
                    options: .writing
                )
            }
            inFlightTask = completionTask

            let result = try await withTaskCancellationHandler {
                try await completionTask.value
            } onCancel: {
                completionTask.cancel()
            }
            inFlightTask = nil

            try Task.checkCancellation()
            if pendingInterruption != nil { throw CancellationError() }

            guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw WritingError.emptyResult
            }

            lastResult = result

            let summary: String?
            switch rule.output {
            case .copy:
                try Task.checkCancellation()
                if pendingInterruption != nil { throw CancellationError() }
                try await pasteboard.write(.text(result), options: WriteOptions(history: .record))
                try Task.checkCancellation()
                if pendingInterruption != nil { throw CancellationError() }
                summary = "Copied"
            case .replace:
                try Task.checkCancellation()
                if pendingInterruption != nil { throw CancellationError() }
                let method: ReplaceMethod
                do {
                    method = try await selection.replace(captured, with: result)
                } catch {
                    if Task.isCancelled || pendingInterruption != nil {
                        throw CancellationError()
                    }
                    switch error {
                    case .notEditable, .selectionChanged, .replaceUnverified, .pasteFailed:
                        await ensureOnClipboard(result)
                    default:
                        break
                    }
                    await recordRun(
                        rule: rule,
                        input: captured.text,
                        output: result,
                        resolved: resolved,
                        interruption: nil
                    )
                    let outcome = WritingOutcome.failed(rule: rule.name, message: error.localizedDescription)
                    finish(outcome)
                    return outcome
                }
                if Task.isCancelled || pendingInterruption != nil {
                    throw CancellationError()
                }
                summary = method == .unchanged
                    ? "No changes"
                    : WritingIndicatorText.changeSummary(from: captured.text, to: result)
            }

            await recordRun(
                rule: rule,
                input: captured.text,
                output: result,
                resolved: resolved,
                interruption: nil
            )
            let outcome = WritingOutcome.done(rule: rule.name, summary: summary)
            finish(outcome)
            return outcome
        } catch is CancellationError {
            let reason = pendingInterruption ?? "cancelled"
            if let text = capturedText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await recordRun(
                    rule: rule,
                    input: text,
                    output: "",
                    resolved: resolved,
                    interruption: reason
                )
            }
            let outcome = WritingOutcome.cancelled(rule: rule.name)
            finish(outcome)
            return outcome
        } catch {
            if let urlError = error as? URLError, urlError.code == .cancelled {
                let reason = pendingInterruption ?? "cancelled"
                if let text = capturedText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await recordRun(
                        rule: rule,
                        input: text,
                        output: "",
                        resolved: resolved,
                        interruption: reason
                    )
                }
                let outcome = WritingOutcome.cancelled(rule: rule.name)
                finish(outcome)
                return outcome
            }
            log.error("Writing rule \(rule.name) failed: \(error.localizedDescription)")
            let outcome = WritingOutcome.failed(rule: rule.name, message: error.localizedDescription)
            finish(outcome)
            return outcome
        }
    }

    /// Runs a rule directly on supplied text (used by the "Try rule" sheet without touching selection or clipboard).
    public func tryRule(_ rule: WritingRule, text: String) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WritingError.emptySelection }
        let instructions = try rule.expandedInstructions()
        languageModel.prewarm(rule.model, use: .writing)
        let resolved = languageModel.resolve(rule.model, use: .writing)
        let result = try await languageModel.complete(
            text,
            instructions: instructions,
            model: rule.model,
            use: .writing,
            options: .writing
        )
        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WritingError.emptyResult
        }
        await recordRun(rule: rule, input: text, output: result, resolved: resolved, interruption: nil)
        return result
    }

    /// Cancels the active Writing run, if any.
    public func cancelActiveRun(interruption: String = "cancelled") {
        guard isProcessing || inFlightTask != nil || activeTask != nil else { return }
        if pendingInterruption == nil {
            pendingInterruption = interruption
        }
        inFlightTask?.cancel()
        activeTask?.cancel()
    }

    func detach() async {
        bubble = nil
        indicator = nil
        onDismissBubble = nil
        currentBubbleSelection = nil
        dismissedFingerprint = nil
        shortcutIssues = [:]
        cancelActiveRun(interruption: "cancelled")
        let running = activeTask
        _ = await running?.value
        activeTask = nil
        lastResult = nil
        historyTask?.cancel()
        historyTask = nil
    }

    // MARK: Clipboard safety

    /// Ensures `text` is on the pasteboard so the user never loses a rewrite when replacing fails.
    private func ensureOnClipboard(_ text: String) async {
        let current = await pasteboard.readContents()
        let existing = current.items.first?.data[PasteboardType.string].flatMap { String(data: $0, encoding: .utf8) }
        if existing == text { return }
        _ = try? await pasteboard.write(.text(text), options: WriteOptions(history: .record))
    }

    public func copyLastResult() {
        guard let lastResult, !lastResult.isEmpty else { return }
        copyText(lastResult)
    }

    public func copyText(_ text: String) {
        guard !text.isEmpty else { return }
        let pasteboard = pasteboard
        Task {
            _ = try? await pasteboard.write(.text(text), options: WriteOptions(history: .record))
        }
    }

    // MARK: Run history

    public func refreshHistory() async {
        do {
            let store = try await storage.runHistory()
            history = try await store.latest(category: Self.historyCategory, limit: Self.historyLimit)
            historyUnavailable = false
        } catch {
            log.error("Writing history failed to load: \(error.localizedDescription)")
            historyUnavailable = true
        }
    }

    public func copyHistoryOutput(_ record: RunRecord) {
        let text = record.output.isEmpty ? record.input : record.output
        guard !text.isEmpty else { return }
        let pasteboard = pasteboard
        Task {
            _ = try? await pasteboard.write(.text(text), options: WriteOptions(history: .record))
        }
    }

    public func deleteHistory(id: UUID) async {
        history.removeAll { $0.id == id }
        do {
            let store = try await storage.runHistory()
            try await store.delete(id: id)
        } catch {
            log.error("Writing history entry could not be deleted: \(error.localizedDescription)")
        }
    }

    public func clearHistory() async {
        history = []
        do {
            let store = try await storage.runHistory()
            try await store.clear(category: Self.historyCategory)
        } catch {
            log.error("Writing history could not be cleared: \(error.localizedDescription)")
        }
    }

    private func recordRun(
        rule: WritingRule,
        input: String,
        output: String,
        resolved: ResolvedModel,
        interruption: String?
    ) async {
        guard settings.value.recordHistory else { return }
        let record = RunRecord(
            category: Self.historyCategory,
            action: rule.name,
            input: input,
            output: output,
            provider: resolved.source,
            model: resolved.name,
            targetLanguage: rule.targetLanguage,
            interruption: interruption
        )
        // Run outside the caller's cancellation scope so cancelled runs still record their interruption.
        let storage = storage
        let saved: Bool = await Task.detached(priority: .utility) {
            do {
                let store = try await storage.runHistory()
                try await store.save(record)
                return true
            } catch {
                return false
            }
        }.value
        if saved {
            history.insert(record, at: 0)
            if history.count > Self.historyLimit {
                history.removeLast(history.count - Self.historyLimit)
            }
        } else {
            log.error("Writing history entry could not be saved.")
        }
    }

    private func finish(_ outcome: WritingOutcome) {
        lastOutcome = outcome
        guard settings.value.showIndicator else {
            indicator?.hide()
            return
        }
        switch outcome {
        case .done(let rule, let summary):
            indicator?.showDone(rule: rule, summary: summary)
        case .cancelled(let rule):
            indicator?.showCancelled(rule: rule)
        case .failed(let rule, let message):
            indicator?.showFailed(rule: rule, message: message)
        }
    }
}
