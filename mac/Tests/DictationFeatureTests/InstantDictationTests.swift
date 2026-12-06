import Foundation
import FrogCore
import FrogInput
import FrogIntelligence
import FrogPasteboard
import FrogStorage
import Synchronization
import Testing
@testable import DictationFeature

/// Pasteboard wrapper whose `captureTarget()` blocks on a gate to simulate slow Accessibility lookups.
private final class GatedTargetPasteboard: PasteboardService, @unchecked Sendable {
    private struct GateState {
        var entered = false
        var released = false
        var result: PasteTarget?
        var waiter: CheckedContinuation<PasteTarget?, Never>?
    }

    private let underlying: any PasteboardService
    private let gate = Mutex(GateState())

    init(underlying: any PasteboardService) {
        self.underlying = underlying
    }

    var captureEntered: Bool { gate.withLock { $0.entered } }

    func releaseTarget(_ target: PasteTarget?) {
        let waiter = gate.withLock { state -> CheckedContinuation<PasteTarget?, Never>? in
            state.released = true
            state.result = target
            let current = state.waiter
            state.waiter = nil
            return current
        }
        waiter?.resume(returning: target)
    }

    func changes() -> AsyncStream<PasteboardSnapshot> { underlying.changes() }
    func read() async -> PasteboardSnapshot? { await underlying.read() }
    func readContents() async -> PasteboardContents { await underlying.readContents() }

    @discardableResult
    func write(_ content: PasteboardContent, options: WriteOptions) async throws -> Int {
        try await underlying.write(content, options: options)
    }

    func captureTarget() async -> PasteTarget? {
        await withCheckedContinuation { (continuation: CheckedContinuation<PasteTarget?, Never>) in
            let immediate: (Bool, PasteTarget?) = gate.withLock { state in
                state.entered = true
                if state.released { return (true, state.result) }
                state.waiter = continuation
                return (false, nil)
            }
            if immediate.0 {
                continuation.resume(returning: immediate.1)
            }
        }
    }

    @discardableResult
    func paste(_ content: PasteboardContent, into target: PasteTarget?, options: PasteOptions) async throws -> PasteReport {
        try await underlying.paste(content, into: target, options: options)
    }

    @discardableResult
    func sendCommand(_ letter: Character, to target: PasteTarget?) async throws -> PasteReport {
        try await underlying.sendCommand(letter, to: target)
    }
}

@MainActor
@Suite(.serialized)
struct InstantDictationFeatureTests {
    @Test func startSessionRunsCaptureTargetAndStartRecordingInParallelAndAwaitsTargetForDelivery() async throws {
        let testPasteboard = TestPasteboard(frontmost: .chrome)
        let gatedPasteboard = GatedTargetPasteboard(underlying: testPasteboard.service)
        let speech = FakeSpeechService()
        let session = FakeRecordingSession(durationSeconds: 2.0, results: [.success("Parallel dictation")])
        speech.configure { $0.nextSession = session }

        let settingsStore = SettingsStore(persistence: MemorySettingsPersistence(), debounce: .milliseconds(1))
        let settings = settingsStore.box(for: DictationFeature.info.id, DictationSettings.self)
        let model = DictationModel(
            settings: settings,
            input: FakeInputService(),
            pasteboard: gatedPasteboard,
            speech: speech,
            languageModel: nil,
            storageProvider: StorageProvider.inMemory()
        )
        model.noticeDuration = .milliseconds(60)

        // Start dictation while Accessibility (`captureTarget`) is gated/slow.
        let clock = ContinuousClock()
        let start = clock.now
        model.startSession()
        try await eventually { model.phase == .recording }
        let elapsed = clock.now - start

        // Microphone MUST open immediately without waiting for `captureTarget()`!
        #expect(elapsed < .milliseconds(150))
        #expect(gatedPasteboard.captureEntered == true)
        #expect(session.isMicOpen == true)

        // Stop recording and let transcription finish while `captureTarget()` is STILL gated.
        model.stopRecording()
        try await eventually { model.lastTranscript == "Parallel dictation" }
        // Delivery waits for `captureTarget()` before pasting, so no paste happened yet.
        #expect(testPasteboard.system.menuPastes.isEmpty)

        // Release `captureTarget()` with Chrome -> delivery completes and pastes into Chrome!
        gatedPasteboard.releaseTarget(.chrome)
        try await eventually { model.phase == .idle }
        #expect(testPasteboard.system.menuPastes == [PasteTarget.chrome.pid])

        await model.shutdown()
    }

    @Test func coldLocalModelShowsLoadingModelStatusUntilReadyThenTransitionsToTranscribing() async throws {
        let harness = DictationHarness(frontmost: .notes)
        harness.feature.settings.value.overlayStyle = .full
        let session = FakeRecordingSession(
            durationSeconds: 3.0,
            results: [.success("Ready after load")],
            holdTranscribe: true,
            isModelLoading: true
        )
        harness.speech.configure { $0.nextSession = session }
        await harness.start()

        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }

        // While recording, audio capture is live and status stays recording-focused ("Listening…").
        #expect(harness.model.modelLoading == true)
        session.emit(.level(0.6))
        try await eventually { harness.model.microphoneDelivering }
        #expect(harness.model.statusText == "Listening…")

        // User stops speaking while local model is still loading -> clear "Loading model…" feedback!
        harness.model.stopRecording()
        try await eventually { harness.model.phase == .transcribing }
        #expect(harness.model.modelLoading == true)
        #expect(harness.model.statusText == "Loading model…")

        // Minimal mode bean stays compact (56 pt) while loading, expanding if user presses shortcut again.
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let compactBean = DictationOverlayLayout.frame(
            phase: .transcribing, style: .minimal, escapeArmed: false,
            pressedWhileFinishing: false, liveText: "", visibleFrame: screen
        )
        #expect(compactBean.width == 56)
        #expect(compactBean.height == 36)

        // Once model enters memory, modelLoading clears and status transitions to "Transcribing…".
        session.setModelLoading(false)
        try await eventually { harness.model.modelLoading == false }
        #expect(harness.model.statusText == "Transcribing…")

        // Transcription completes and delivers cleanly.
        session.releaseTranscribe()
        try await eventually { harness.model.phase == .idle }
        #expect(harness.model.lastTranscript == "Ready after load")
        #expect(harness.model.modelLoading == false)

        await harness.feature.stop()
    }
}
