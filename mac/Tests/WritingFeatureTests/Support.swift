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
@testable import WritingFeature

// MARK: Fake LanguageModelService

final class FakeLanguageModelService: LanguageModelService, Sendable {
    struct Call: Equatable, Sendable {
        var prompt: String
        var instructions: String
        var model: LanguageModelRef?
        var use: ModelUse
        var options: GenerationOptions
    }

    private struct State {
        var prewarmed: [(model: LanguageModelRef?, use: ModelUse)] = []
        var calls: [Call] = []
        var handler: (@Sendable (Call) async throws -> String)?
        var nextResult: Result<String, any Error> = .success("Revised text.")
        var resolvedSource = "Apple Intelligence"
        var resolvedName = "Apple Intelligence"
    }

    private let state = Mutex(State())

    var prewarmed: [(model: LanguageModelRef?, use: ModelUse)] { state.withLock { $0.prewarmed } }
    var calls: [Call] { state.withLock { $0.calls } }

    func setResult(_ result: Result<String, any Error>) {
        state.withLock { $0.nextResult = result; $0.handler = nil }
    }

    func setHandler(_ handler: @escaping @Sendable (Call) async throws -> String) {
        state.withLock { $0.handler = handler }
    }

    func setResolved(source: String, name: String) {
        state.withLock { $0.resolvedSource = source; $0.resolvedName = name }
    }

    func complete(
        _ prompt: String,
        instructions: String,
        model: LanguageModelRef?,
        use: ModelUse,
        options: GenerationOptions
    ) async throws -> String {
        let call = Call(prompt: prompt, instructions: instructions, model: model, use: use, options: options)
        let (handler, nextResult) = state.withLock { s in
            s.calls.append(call)
            return (s.handler, s.nextResult)
        }
        if let handler {
            return try await handler(call)
        }
        return try nextResult.get()
    }

    func stream(
        _ messages: [ChatMessage],
        instructions: String,
        model: LanguageModelRef?,
        use: ModelUse,
        options: GenerationOptions
    ) -> AsyncThrowingStream<LanguageModelEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func availability(of model: LanguageModelRef?, use: ModelUse) async -> ModelAvailability {
        .available
    }

    func prewarm(_ model: LanguageModelRef?, use: ModelUse) {
        state.withLock { $0.prewarmed.append((model, use)) }
    }

    func resolve(_ model: LanguageModelRef?, use: ModelUse) -> ResolvedModel {
        let (source, name) = state.withLock { ($0.resolvedSource, $0.resolvedName) }
        switch model {
        case .none:
            return ResolvedModel(ref: .system, source: source, name: name)
        case .system:
            return ResolvedModel(ref: .system, source: "Apple Intelligence", name: "Apple Intelligence")
        case .local(let id):
            return ResolvedModel(ref: .local(id: id), source: "On this Mac", name: id)
        case .provider(let id, let modelID):
            return ResolvedModel(ref: .provider(id: id, model: modelID), source: "Provider", name: modelID)
        }
    }
}

// MARK: Headless fake panels (never create or show windows)

@MainActor
final class FakeBubblePanel: WritingBubblePresenting {
    struct ShowCall: Equatable {
        var visible: [BubbleItem]
        var more: [BubbleItem]
        var anchor: CGRect?
    }

    var isVisible = false
    var onSelect: ((UUID) -> Void)?
    var onDismiss: (() -> Void)?
    var onEditRules: (() -> Void)?

    private(set) var shows: [ShowCall] = []
    private(set) var hideCount = 0
    private(set) var prewarmCount = 0
    private(set) var tearDownCount = 0

    func show(visible: [BubbleItem], more: [BubbleItem], anchor: CGRect?) {
        isVisible = true
        shows.append(ShowCall(visible: visible, more: more, anchor: anchor))
    }

    func hide() {
        isVisible = false
        hideCount += 1
    }

    func prewarm() { prewarmCount += 1 }

    func tearDown() {
        isVisible = false
        tearDownCount += 1
        onSelect = nil
        onDismiss = nil
        onEditRules = nil
    }

    func clickItem(_ id: UUID) {
        isVisible = false
        onSelect?(id)
    }
}

@MainActor
final class FakeIndicatorPanel: WritingIndicatorPresenting {
    enum Event: Equatable {
        case working(String)
        case done(rule: String, summary: String?)
        case cancelled(String)
        case failed(rule: String?, message: String)
        case hide
    }

    var onShowDetails: (() -> Void)?
    private(set) var events: [Event] = []
    private(set) var tearDownCount = 0

    func showWorking(rule: String) { events.append(.working(rule)) }
    func showDone(rule: String, summary: String?) { events.append(.done(rule: rule, summary: summary)) }
    func showCancelled(rule: String) { events.append(.cancelled(rule)) }
    func showFailed(rule: String?, message: String) { events.append(.failed(rule: rule, message: message)) }
    func hide() { events.append(.hide) }
    func prewarm() {}
    func tearDown() { tearDownCount += 1; onShowDetails = nil }
}

// MARK: Test harness

@MainActor
final class WritingHarness {
    let services = Services()
    let actions = ActionRegistry()
    let settingsStore: SettingsStore
    let input = FakeInputService()
    let selection = FakeSelectionService()
    let pasteboardAccess = InMemoryPasteboard()
    let pasteboard: LivePasteboardService
    let languageModel = FakeLanguageModelService()
    let storage = StorageProvider.inMemory()
    let feature: WritingFeature

    private(set) var bubbles: [FakeBubblePanel] = []
    private(set) var indicators: [FakeIndicatorPanel] = []

    var bubble: FakeBubblePanel? { bubbles.last }
    var indicator: FakeIndicatorPanel? { indicators.last }

    init(rawSettingsJSON: Data? = nil) {
        let persistence = MemorySettingsPersistence(rawSettingsJSON)
        settingsStore = SettingsStore(persistence: persistence, debounce: .milliseconds(5))
        pasteboard = LivePasteboardService(access: pasteboardAccess, observeSystem: false)

        services.register((any InputService).self, input)
        services.register((any SelectionService).self, selection)
        services.register((any PasteboardService).self, pasteboard)
        services.register((any LanguageModelService).self, languageModel)
        services.register(StorageProvider.self, storage)

        let context = FeatureContext(
            id: WritingFeature.info.id,
            services: services,
            actions: actions,
            settingsStore: settingsStore
        )

        var createdBubbles: [FakeBubblePanel] = []
        var createdIndicators: [FakeIndicatorPanel] = []
        let box = PanelCaptureBox()

        feature = WritingFeature(
            context: context,
            makeBubble: {
                let panel = FakeBubblePanel()
                box.bubbles.append(panel)
                return panel
            },
            makeIndicator: {
                let panel = FakeIndicatorPanel()
                box.indicators.append(panel)
                return panel
            }
        )
        self.panelBox = box
        createdBubbles = box.bubbles
        createdIndicators = box.indicators
        _ = (createdBubbles, createdIndicators)
    }

    private let panelBox: PanelCaptureBox

    var currentBubble: FakeBubblePanel? { panelBox.bubbles.last }
    var currentIndicator: FakeIndicatorPanel? { panelBox.indicators.last }
    var allBubbles: [FakeBubblePanel] { panelBox.bubbles }
    var allIndicators: [FakeIndicatorPanel] { panelBox.indicators }

    func start() async {
        await feature.start()
    }

    func stop() async {
        await feature.stop()
    }

    func pasteboardText() -> String? {
        pasteboardAccess.string(item: 0, type: PasteboardType.string)
    }
}

@MainActor
private final class PanelCaptureBox {
    var bubbles: [FakeBubblePanel] = []
    var indicators: [FakeIndicatorPanel] = []
}

@MainActor
func eventually(
    timeout: Duration = .seconds(2),
    poll: Duration = .milliseconds(10),
    _ condition: () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: poll)
    }
    #expect(await condition(), "Condition was not met within \(timeout)")
}
