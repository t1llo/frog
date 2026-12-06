import AppKit
import Foundation
import FrogCore
import FrogInput
import FrogIntelligence
import FrogPasteboard
import FrogStorage
import Synchronization
import Testing
@testable import DictationFeature

// MARK: Fake SpeechService & RecordingSession

/// Controlled in-memory recording session: never opens a microphone, lets tests stream audio levels and partial
/// transcripts, suspend or fail `transcribe()`, and assert exact stop/cancel counts.
final class FakeRecordingSession: RecordingSession, @unchecked Sendable {
    struct State {
        var stopCount = 0
        var cancelCount = 0
        var transcribeCalls = 0
        var isMicOpen = true
        var durationSeconds: Double = 3.5
        var transcribeResults: [Result<String, any Error>] = [.success("Hello world")]
        var holdTranscribe = false
        var cancelDelay: Duration = .zero
        var cancelCompleted = 0
        var isModelLoading = false
    }

    let updates: AsyncStream<RecordingUpdate>
    let modelLoadingUpdates: AsyncStream<Bool>
    private let continuation: AsyncStream<RecordingUpdate>.Continuation
    private let modelLoadingContinuation: AsyncStream<Bool>.Continuation
    private let state: Mutex<State>
    private let transcribeGate: Mutex<CheckedContinuation<Void, any Error>?> = Mutex(nil)

    init(
        durationSeconds: Double = 3.5,
        results: [Result<String, any Error>] = [.success("Hello world")],
        holdTranscribe: Bool = false,
        isModelLoading: Bool = false
    ) {
        (updates, continuation) = AsyncStream.makeStream(of: RecordingUpdate.self)
        (modelLoadingUpdates, modelLoadingContinuation) = AsyncStream.makeStream(of: Bool.self)
        state = Mutex(State(durationSeconds: durationSeconds, transcribeResults: results, holdTranscribe: holdTranscribe, isModelLoading: isModelLoading))
        if isModelLoading {
            modelLoadingContinuation.yield(true)
        }
    }

    var stopCount: Int { state.withLock { $0.stopCount } }
    var cancelCount: Int { state.withLock { $0.cancelCount } }
    var cancelCompleted: Int { state.withLock { $0.cancelCompleted } }
    var transcribeCalls: Int { state.withLock { $0.transcribeCalls } }
    var isMicOpen: Bool { state.withLock { $0.isMicOpen } }
    var isModelLoading: Bool { state.withLock { $0.isModelLoading } }

    func setModelLoading(_ loading: Bool) {
        state.withLock { $0.isModelLoading = loading }
        modelLoadingContinuation.yield(loading)
    }

    func setCancelDelay(_ delay: Duration) {
        state.withLock { $0.cancelDelay = delay }
    }

    func emit(_ update: RecordingUpdate) {
        continuation.yield(update)
    }

    func releaseTranscribe() {
        let waiter = transcribeGate.withLock { gate -> CheckedContinuation<Void, any Error>? in
            defer { gate = nil }
            return gate
        }
        state.withLock { $0.holdTranscribe = false }
        waiter?.resume()
    }

    @discardableResult
    func stop() async -> Double {
        let duration = state.withLock { state -> Double in
            state.stopCount += 1
            state.isMicOpen = false
            return state.durationSeconds
        }
        continuation.finish()
        return duration
    }

    func transcribe() async throws -> String {
        await stop()
        let shouldHold = state.withLock { state -> Bool in
            state.transcribeCalls += 1
            return state.holdTranscribe
        }
        if shouldHold {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                    let stillHeld = state.withLock { $0.holdTranscribe }
                    if !stillHeld {
                        cont.resume()
                    } else {
                        transcribeGate.withLock { $0 = cont }
                    }
                }
            } onCancel: {
                let waiter = transcribeGate.withLock { gate -> CheckedContinuation<Void, any Error>? in
                    defer { gate = nil }
                    return gate
                }
                waiter?.resume(throwing: CancellationError())
            }
        }
        try Task.checkCancellation()
        let outcome = state.withLock { state -> Result<String, any Error> in
            if state.transcribeResults.count > 1 {
                return state.transcribeResults.removeFirst()
            }
            return state.transcribeResults.first ?? .success("")
        }
        return try outcome.get()
    }

    func cancel() async {
        let delay = state.withLock { state -> Duration in
            state.cancelCount += 1
            state.isMicOpen = false
            return state.cancelDelay
        }
        continuation.finish()
        modelLoadingContinuation.finish()
        let waiter = transcribeGate.withLock { gate -> CheckedContinuation<Void, any Error>? in
            defer { gate = nil }
            return gate
        }
        waiter?.resume(throwing: CancellationError())
        if delay > .zero {
            try? await Task.sleep(for: delay)
        }
        state.withLock { $0.cancelCompleted += 1 }
    }
}

/// Fake `SpeechService` recording every `prepare` / `startRecording` call without touching Core Audio or AVFoundation.
final class FakeSpeechService: SpeechService, @unchecked Sendable {
    struct State {
        var microphones: [Microphone] = [
            Microphone(uid: "mic-built-in", name: "MacBook Pro Microphone"),
            Microphone(uid: "mic-usb", name: "Studio USB Mic"),
        ]
        var availability: ModelAvailability = .available
        var resolved = ResolvedSpeechModel(ref: .system, source: "Apple", name: "Apple speech recognition")
        var prepareCalls: [(model: SpeechModelRef?, language: String?)] = []
        var startOptions: [RecordingOptions] = []
        var sessions: [FakeRecordingSession] = []
        var nextSession: FakeRecordingSession?
        var startError: (any Error)?
        var holdStart = false
        var uninterruptibleStartDelay: Duration = .zero
    }

    private let state = Mutex(State())
    private let startGate: Mutex<CheckedContinuation<Void, any Error>?> = Mutex(nil)

    var prepareCalls: [(model: SpeechModelRef?, language: String?)] { state.withLock { $0.prepareCalls } }
    var startOptions: [RecordingOptions] { state.withLock { $0.startOptions } }
    var sessions: [FakeRecordingSession] { state.withLock { $0.sessions } }
    var lastSession: FakeRecordingSession? { state.withLock { $0.sessions.last } }

    func configure(_ change: (inout State) -> Void) {
        state.withLock { change(&$0) }
    }

    func releaseStart() {
        let waiter = startGate.withLock { gate -> CheckedContinuation<Void, any Error>? in
            defer { gate = nil }
            return gate
        }
        state.withLock { $0.holdStart = false }
        waiter?.resume()
    }

    func microphones() -> [Microphone] { state.withLock { $0.microphones } }

    func microphoneChanges() -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }

    func requestMicrophoneAccess() async -> Bool { true }

    func availability(of model: SpeechModelRef?) async -> ModelAvailability {
        state.withLock { $0.availability }
    }

    func prepare(_ model: SpeechModelRef?, language: String?) {
        state.withLock { $0.prepareCalls.append((model, language)) }
    }

    func startRecording(_ options: RecordingOptions) async throws -> any RecordingSession {
        let (shouldHold, uninterruptibleDelay) = state.withLock { state -> (Bool, Duration) in
            state.startOptions.append(options)
            return (state.holdStart, state.uninterruptibleStartDelay)
        }
        if uninterruptibleDelay > .zero {
            try? await Task.sleep(for: uninterruptibleDelay)
        }
        if shouldHold {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                    let stillHeld = state.withLock { $0.holdStart }
                    if !stillHeld {
                        cont.resume()
                    } else {
                        startGate.withLock { $0 = cont }
                    }
                }
            } onCancel: {
                let waiter = startGate.withLock { gate -> CheckedContinuation<Void, any Error>? in
                    defer { gate = nil }
                    return gate
                }
                waiter?.resume(throwing: CancellationError())
            }
        }
        return try state.withLock { state in
            if let error = state.startError { throw error }
            let session = state.nextSession ?? FakeRecordingSession()
            state.nextSession = nil
            state.sessions.append(session)
            return session
        }
    }

    func resolve(_ model: SpeechModelRef?) -> ResolvedSpeechModel {
        state.withLock { $0.resolved }
    }
}

// MARK: Fake LanguageModelService

final class FakeLanguageModelService: LanguageModelService, @unchecked Sendable {
    struct State {
        var result: Result<String, any Error> = .success("Cleaned transcript.")
        var prewarmCalls = 0
        var completeCalls: [(prompt: String, instructions: String, model: LanguageModelRef?, use: ModelUse)] = []
    }

    private let state = Mutex(State())

    func configure(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
    var prewarmCalls: Int { state.withLock { $0.prewarmCalls } }
    var completeCalls: [(prompt: String, instructions: String, model: LanguageModelRef?, use: ModelUse)] {
        state.withLock { $0.completeCalls }
    }

    func complete(_ prompt: String, instructions: String, model: LanguageModelRef?, use: ModelUse,
                  options: GenerationOptions) async throws -> String {
        let result = state.withLock { state -> Result<String, any Error> in
            state.completeCalls.append((prompt, instructions, model, use))
            return state.result
        }
        return try result.get()
    }

    func stream(_ messages: [ChatMessage], instructions: String, model: LanguageModelRef?, use: ModelUse,
                options: GenerationOptions) -> AsyncThrowingStream<LanguageModelEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func availability(of model: LanguageModelRef?, use: ModelUse) async -> ModelAvailability { .available }

    func prewarm(_ model: LanguageModelRef?, use: ModelUse) {
        state.withLock { $0.prewarmCalls += 1 }
    }

    func resolve(_ model: LanguageModelRef?, use: ModelUse) -> ResolvedModel {
        ResolvedModel(ref: model ?? .system, source: "Apple Intelligence", name: "Apple Intelligence")
    }
}

// MARK: Fake Pasteboard (InMemoryPasteboard + LivePasteboardService)

final class FakePasteSystem: PasteSystem, Sendable {
    struct State {
        var trusted = true
        var frontmost: PasteTarget?
        var menuPaste = true
        var menuPresses: [(Character, pid_t)] = []
        var activations: [pid_t] = []
        var frontmostQueries = 0
        var secureInput = false
        var passwordField = false
    }

    let state: Mutex<State>
    let ownPID: pid_t = 1

    init(frontmost: PasteTarget?) {
        state = Mutex(State(frontmost: frontmost))
    }

    func update(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
    func isTrusted() -> Bool { state.withLock { $0.trusted } }
    func frontmostApp() async -> PasteTarget? {
        state.withLock { $0.frontmostQueries += 1; return $0.frontmost }
    }
    func frontmostPID() async -> pid_t? { state.withLock { $0.frontmost?.pid } }
    func frontWindowID(pid: pid_t) -> UInt32? { state.withLock { $0.frontmost?.windowID } }
    func activate(pid: pid_t) async {
        state.withLock { state in
            state.activations.append(pid)
            if state.frontmost?.pid != pid {
                state.frontmost = PasteTarget(pid: pid, bundleID: "activated", windowID: nil)
            }
        }
    }
    func isSecureInputEnabled() -> Bool { state.withLock { $0.secureInput } }
    func focusedFieldIsSecure(pid: pid_t) -> Bool? { state.withLock { $0.passwordField ? true : nil } }
    func pressMenuCommand(_ character: Character, pid: pid_t) -> Bool {
        state.withLock { state in
            guard state.menuPaste else { return false }
            state.menuPresses.append((character, pid))
            return true
        }
    }
    func modifiersHeld() -> Bool { false }
    func keyCode(for letter: Character, fallback: UInt16) async -> UInt16 { fallback }
    func traits(of target: PasteTarget) -> AppTraits { AppTraits() }

    var menuPastes: [pid_t] { state.withLock { $0.menuPresses.filter { $0.0 == "v" }.map(\.1) } }
}

final class RecordingPoster: KeyEventPoster {
    private let posted = Mutex<[KeyStroke]>([])
    func post(_ stroke: KeyStroke, route: KeyRoute, pid: pid_t) throws {
        posted.withLock { $0.append(stroke) }
    }
    var strokes: [KeyStroke] { posted.withLock { $0 } }
}

extension PasteTarget {
    static let notes = PasteTarget(pid: 43, bundleID: "com.apple.Notes", name: "Notes", windowID: 8)
    static let chrome = PasteTarget(pid: 42, bundleID: "com.google.Chrome", name: "Chrome", windowID: 7)
}

final class TestPasteboard: Sendable {
    let access = InMemoryPasteboard()
    let watcher: PasteboardWatcher
    let system: FakePasteSystem
    let poster = RecordingPoster()
    let service: LivePasteboardService
    let restorer: ClipboardRestorer
    private let writtenOnPaste = Mutex<[String]>([])

    init(frontmost: PasteTarget? = .notes, restoreImmediately: Bool = true) {
        watcher = PasteboardWatcher(access: access, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        system = FakePasteSystem(frontmost: frontmost)
        let paster = Paster(system: system, poster: poster, sleep: { _ in try Task.checkCancellation() })
        restorer = ClipboardRestorer(
            access: access,
            watcher: watcher,
            sleep: { duration in
                if !restoreImmediately { try await Task.sleep(for: duration) }
            }
        )
        service = LivePasteboardService(access: access, watcher: watcher, restorer: restorer, paster: paster)
    }

    var currentString: String? {
        access.string(item: 0, type: PasteboardType.string)
    }

    var pastedTexts: [String] { writtenOnPaste.withLock { $0 } }
}

// MARK: Fake Overlay Panel

@MainActor
final class FakeDictationPanel: DictationPanelHosting {
    struct Update: Equatable {
        let phase: DictationPhase
        let style: DictationSettings.OverlayStyle
        let escapeArmed: Bool
        let pressedWhileFinishing: Bool
        let liveText: String
    }

    private(set) var isShown = false
    private(set) var updates: [Update] = []
    private(set) var hideCount = 0
    private(set) var prewarmCount = 0
    private(set) var tearDownCount = 0

    func update(
        phase: DictationPhase,
        style: DictationSettings.OverlayStyle,
        escapeArmed: Bool,
        pressedWhileFinishing: Bool,
        liveText: String
    ) {
        isShown = phase != .idle
        updates.append(Update(
            phase: phase,
            style: style,
            escapeArmed: escapeArmed,
            pressedWhileFinishing: pressedWhileFinishing,
            liveText: liveText
        ))
    }

    func hide() {
        isShown = false
        hideCount += 1
    }

    func prewarm() { prewarmCount += 1 }

    func tearDown() {
        isShown = false
        tearDownCount += 1
    }
}

// MARK: Test Harness

@MainActor
final class DictationHarness {
    let input = FakeInputService()
    let pasteboard: TestPasteboard
    let speech = FakeSpeechService()
    let languageModel: FakeLanguageModelService?
    let storage = StorageProvider.inMemory()
    let settingsStore = SettingsStore(persistence: MemorySettingsPersistence(), debounce: .milliseconds(1))
    let actions = ActionRegistry()
    let services = Services()
    var panels: [FakeDictationPanel] = []
    private(set) var feature: DictationFeature!

    init(
        frontmost: PasteTarget? = .notes,
        withLanguageModel: Bool = true,
        restoreImmediately: Bool = true
    ) {
        pasteboard = TestPasteboard(frontmost: frontmost, restoreImmediately: restoreImmediately)
        languageModel = withLanguageModel ? FakeLanguageModelService() : nil
        services.register((any InputService).self, input)
        services.register((any PasteboardService).self, pasteboard.service)
        services.register((any SpeechService).self, speech)
        services.register(StorageProvider.self, storage)
        if let languageModel {
            services.register((any LanguageModelService).self, languageModel)
        }
        feature = makeFeature()
    }

    func makeFeature() -> DictationFeature {
        let context = FeatureContext(
            id: DictationFeature.info.id,
            services: services,
            actions: actions,
            settingsStore: settingsStore
        )
        let feature = DictationFeature(context: context) { [unowned self] _ in
            let panel = FakeDictationPanel()
            panels.append(panel)
            return panel
        }
        // Fast timings for unit tests.
        feature.model.escapeConfirmation = .milliseconds(80)
        feature.model.noticeDuration = .milliseconds(60)
        return feature
    }

    var model: DictationModel { feature.model }
    var panel: FakeDictationPanel? { panels.last }

    func start() async {
        await feature.start()
    }

    func historyRecords() async throws -> [RunRecord] {
        await model.flushHistoryWrites()
        let store = try await storage.runHistory()
        return try await store.latest(limit: 100)
    }
}

struct TimeoutError: Error, CustomStringConvertible {
    let description = "Condition was not met before timeout"
}

@MainActor
func eventually(_ seconds: Double = 3, _ condition: @MainActor () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw TimeoutError()
}
