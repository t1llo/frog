import CoreGraphics
import Foundation
import FrogCore
import FrogInput
import FrogIntelligence
import FrogPasteboard
import FrogSelection
import FrogStorage
import Synchronization
import Testing
@testable import ExplainFeature

/// Fake `LanguageModelService` for Explain tests: records every `prewarm` and `stream` call,
/// lets tests script immediate responses or manually step chunks/errors/truncation, and tracks cancellations.
final class FakeLanguageModelService: LanguageModelService, Sendable {
    struct StreamCall: Sendable {
        let messages: [ChatMessage]
        let instructions: String
        let model: LanguageModelRef?
        let use: ModelUse
        let options: GenerationOptions
    }

    enum ScriptedResult: Sendable {
        case events([LanguageModelEvent])
        case fail(any Error)
        case controlled
    }

    struct State: Sendable {
        var resolved = ResolvedModel(ref: .system, source: "Apple Intelligence", name: "Apple Intelligence")
        var availability: ModelAvailability = .available
        var prewarmCalls: [(model: LanguageModelRef?, use: ModelUse)] = []
        var streamCalls: [StreamCall] = []
        var queue: [ScriptedResult] = []
        var defaultEvents: [LanguageModelEvent] = [.text("A concise explanation.")]
        var activeContinuations: [AsyncThrowingStream<LanguageModelEvent, any Error>.Continuation] = []
        var cancellationCount = 0
    }

    private let state = Mutex(State())

    func setResolved(_ resolved: ResolvedModel) { state.withLock { $0.resolved = resolved } }
    func setAvailability(_ availability: ModelAvailability) { state.withLock { $0.availability = availability } }
    func setDefaultEvents(_ events: [LanguageModelEvent]) { state.withLock { $0.defaultEvents = events } }
    func enqueue(_ result: ScriptedResult) { state.withLock { $0.queue.append(result) } }

    var prewarmCalls: [(model: LanguageModelRef?, use: ModelUse)] { state.withLock { $0.prewarmCalls } }
    var streamCalls: [StreamCall] { state.withLock { $0.streamCalls } }
    var cancellationCount: Int { state.withLock { $0.cancellationCount } }
    var activeStreamCount: Int { state.withLock { $0.activeContinuations.count } }

    func yieldToLatest(_ event: LanguageModelEvent) {
        state.withLock { $0.activeContinuations.last }?.yield(event)
    }

    func finishLatest() {
        let cont = state.withLock { state -> AsyncThrowingStream<LanguageModelEvent, any Error>.Continuation? in
            guard !state.activeContinuations.isEmpty else { return nil }
            return state.activeContinuations.removeLast()
        }
        cont?.finish()
    }

    func failLatest(_ error: any Error) {
        let cont = state.withLock { state -> AsyncThrowingStream<LanguageModelEvent, any Error>.Continuation? in
            guard !state.activeContinuations.isEmpty else { return nil }
            return state.activeContinuations.removeLast()
        }
        cont?.finish(throwing: error)
    }

    func complete(_ prompt: String, instructions: String, model: LanguageModelRef?, use: ModelUse,
                  options: GenerationOptions) async throws -> String {
        "completed"
    }

    func stream(_ messages: [ChatMessage], instructions: String, model: LanguageModelRef?, use: ModelUse,
                options: GenerationOptions) -> AsyncThrowingStream<LanguageModelEvent, any Error> {
        let call = StreamCall(messages: messages, instructions: instructions, model: model, use: use, options: options)
        let scripted: ScriptedResult = state.withLock { state in
            state.streamCalls.append(call)
            if !state.queue.isEmpty { return state.queue.removeFirst() }
            return .events(state.defaultEvents)
        }
        return AsyncThrowingStream { continuation in
            switch scripted {
            case .events(let events):
                for event in events { continuation.yield(event) }
                continuation.finish()
            case .fail(let error):
                continuation.finish(throwing: error)
            case .controlled:
                state.withLock { $0.activeContinuations.append(continuation) }
                continuation.onTermination = { [weak self] termination in
                    self?.state.withLock { state in
                        if case .cancelled = termination { state.cancellationCount += 1 }
                    }
                }
            }
        }
    }

    func availability(of model: LanguageModelRef?, use: ModelUse) async -> ModelAvailability {
        state.withLock { $0.availability }
    }

    func prewarm(_ model: LanguageModelRef?, use: ModelUse) {
        state.withLock { $0.prewarmCalls.append((model, use)) }
    }

    func resolve(_ model: LanguageModelRef?, use: ModelUse) -> ResolvedModel {
        state.withLock { $0.resolved }
    }
}

/// Fake panel host: records every show/update/hide/prewarm/tearDown without creating any NSWindow.
@MainActor
final class FakeExplainPanel: ExplainPanelHosting {
    struct ShowCall {
        let session: AnswerSession
        let anchor: CGRect?
        let pointer: CGPoint
        let sourcePID: pid_t?
        let pinByDefault: Bool
        let recovery: ExplainRecovery?
        let captureCountAtShow: Int
    }

    let model = ExplainPanelModel()
    var onEscapeInPanel: (() -> Void)?
    var onDismissEvent: ((PanelEvent) -> Void)?

    private(set) var isShown = false
    var isKeyWindow = false
    private(set) var shows: [ShowCall] = []
    private(set) var updates: [AnswerSession] = []
    private(set) var hideCount = 0
    private(set) var prewarmCount = 0
    private(set) var tearDownCount = 0

    var captureCountProvider: () -> Int = { 0 }

    var isPinned: Bool {
        get { model.pinned }
        set { model.pinned = newValue }
    }

    func show(_ session: AnswerSession, anchor: CGRect?, pointer: CGPoint, sourcePID: pid_t?,
              pinByDefault: Bool, recovery: ExplainRecovery?) {
        if !isShown { model.pinned = pinByDefault }
        isShown = true
        model.session = session
        model.recovery = recovery
        model.followUpMessage = nil
        shows.append(ShowCall(
            session: session,
            anchor: anchor,
            pointer: pointer,
            sourcePID: sourcePID,
            pinByDefault: pinByDefault,
            recovery: recovery,
            captureCountAtShow: captureCountProvider()
        ))
    }

    func update(_ session: AnswerSession, recovery: ExplainRecovery?, followUpMessage: String?) {
        model.session = session
        model.recovery = recovery
        model.followUpMessage = followUpMessage
        updates.append(session)
    }

    func hide() {
        isShown = false
        model.session = nil
        model.recovery = nil
        model.followUpMessage = nil
        model.pinned = false
        hideCount += 1
    }

    func prewarm() { prewarmCount += 1 }

    func tearDown() {
        hide()
        tearDownCount += 1
    }
}

@MainActor
final class FakeAppNavigation: AppNavigation {
    private(set) var shownFeatures: [FeatureID?] = []
    func showSettings(_ feature: FeatureID?) { shownFeatures.append(feature) }
}

/// Complete test harness wiring all fakes and an in-memory database. Never touches real UI, pasteboard or events.
@MainActor
final class ExplainHarness {
    let input = FakeInputService()
    let selection: FakeSelectionService
    let memoryPasteboard = InMemoryPasteboard()
    let pasteboard: LivePasteboardService
    let languageModel = FakeLanguageModelService()
    let storage = StorageProvider.inMemory()
    let navigation = FakeAppNavigation()
    let actions = ActionRegistry()
    let settingsStore: SettingsStore
    let services = Services()
    let feature: ExplainFeature
    private(set) var panels: [FakeExplainPanel] = []
    var currentPanel: FakeExplainPanel? { panels.last }
    var pointerLocation = CGPoint(x: 400, y: 500)
    var replyLanguage = "English"

    init(selection sample: Selection? = nil, settingsJSON: String? = nil) {
        selection = FakeSelectionService(selection: sample)
        pasteboard = LivePasteboardService(access: memoryPasteboard, observeSystem: false)
        let data = settingsJSON.map { Data($0.utf8) }
        settingsStore = SettingsStore(persistence: MemorySettingsPersistence(data), debounce: .milliseconds(10))

        services.register((any InputService).self, input)
        services.register((any SelectionService).self, selection)
        services.register((any PasteboardService).self, pasteboard)
        services.register((any LanguageModelService).self, languageModel)
        services.register(StorageProvider.self, storage)
        services.register((any AppNavigation).self, navigation)

        let context = FeatureContext(id: ExplainFeature.info.id, services: services, actions: actions, settingsStore: settingsStore)
        let selectionRef = selection

        // Capture box to read mutable harness properties cleanly after init.
        let box = HarnessBox()
        feature = ExplainFeature(
            context: context,
            makePanel: {
                let panel = FakeExplainPanel()
                panel.captureCountProvider = { selectionRef.captures.count }
                box.onPanelCreated?(panel)
                return panel
            },
            pointer: { box.pointer() },
            replyLanguage: { box.replyLanguage() },
            updateInterval: .zero
        )
        box.pointer = { [weak self] in self?.pointerLocation ?? CGPoint(x: 400, y: 500) }
        box.replyLanguage = { [weak self] in self?.replyLanguage ?? "English" }
        box.onPanelCreated = { [weak self] panel in self?.panels.append(panel) }
    }

    func start() async {
        await feature.start()
    }

    func stop() async {
        await feature.stop()
    }

    var controller: ExplainController { feature.controller }
}

private final class HarnessBox: @unchecked Sendable {
    var pointer: @MainActor () -> CGPoint = { CGPoint(x: 400, y: 500) }
    var replyLanguage: () -> String = { "English" }
    var onPanelCreated: (@MainActor (FakeExplainPanel) -> Void)?
}

@MainActor
func eventually(timeout: Duration = .seconds(3), _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline {
            Issue.record("Timed out waiting for condition")
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

func sampleSelection(
    text: String = "idempotent",
    context: String? = "An idempotent operation produces the same result if applied multiple times.",
    appName: String? = "Safari",
    address: String? = "https://example.com/docs/http",
    bounds: CGRect? = CGRect(x: 200, y: 600, width: 90, height: 18),
    pid: pid_t = 777
) -> Selection {
    Selection(
        text: text,
        app: SelectionApp(pid: pid, bundleID: "com.apple.Safari", name: appName),
        method: .accessibility,
        bounds: bounds,
        editable: .readOnly,
        context: context,
        address: address
    )
}
