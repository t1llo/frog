public import Foundation
public import FrogCore
public import FrogInput
public import FrogIntelligence
public import FrogPasteboard
public import FrogStorage
public import Observation
import FrogKit

/// Rolling smoothed microphone loudness for the waveform meter (ported from `native/`, using `@Observable`).
@MainActor
@Observable
public final class MicrophoneMeter {
    public private(set) var levels: [Double] = Array(repeating: 0.0, count: 40)
    @ObservationIgnored private var envelope = 0.0

    public init() {}

    /// Appends a raw 0…1 audio level sample with fast attack and gentle decay.
    public func append(_ level: Double) {
        let target = level.isFinite ? min(1, max(0, level)) : 0
        let timeConstant = target > envelope ? 0.045 : 0.24
        envelope += (target - envelope) * (1 - exp(-0.1 / timeConstant))
        if envelope < 0.005 { envelope = 0 }
        levels = Array(levels.dropFirst()) + [envelope]
    }

    public func reset() {
        envelope = 0
        levels = Array(repeating: 0.0, count: 40)
    }
}

/// How the active recording stops, shown in the full popup's footer.
public struct DictationStopHint: Equatable, Sendable {
    public var title: String
    public var keys: String?

    public init(title: String = "Stop", keys: String? = nil) {
        self.title = title
        self.keys = keys
    }
}

/// All live state and session orchestration for Dictation: trigger handling, recording updates, double-Escape cancel,
/// transcription with retry, optional LLM cleanup, paste/copy delivery, and `RunHistoryStore` persistence.
@MainActor
@Observable
public final class DictationModel {
    public private(set) var phase: DictationPhase = .idle
    public private(set) var liveText = ""
    public private(set) var elapsed = 0
    public private(set) var microphoneDelivering = false
    public private(set) var noMicrophoneInput = false
    public private(set) var modelLoading = false
    public private(set) var escapeArmed = false
    public private(set) var pressedWhileFinishing = false
    public private(set) var preparationMessage = "Preparing…"
    public private(set) var stopHint = DictationStopHint()
    public private(set) var shortcutProblem: String?
    public private(set) var cancelShortcutProblem: String?
    public private(set) var microphones: [Microphone] = []
    public private(set) var recentRuns: [RunRecord] = []
    public private(set) var historyLoaded = false
    public private(set) var lastTranscript: String?
    public let meter = MicrophoneMeter()

    public let settings: SettingsBox<DictationSettings>

    @ObservationIgnored private let input: any InputService
    @ObservationIgnored private let pasteboard: any PasteboardService
    @ObservationIgnored private let speech: any SpeechService
    @ObservationIgnored private let languageModel: (any LanguageModelService)?
    @ObservationIgnored private let storageProvider: StorageProvider
    @ObservationIgnored private let log: Log

    @ObservationIgnored var panel: (any DictationPanelHosting)?

    // Tunable timings (overridden in unit tests for fast deterministic runs).
    @ObservationIgnored var escapeConfirmation: Duration = .seconds(2)
    @ObservationIgnored var minimumHoldDuration: Duration = .milliseconds(200)
    @ObservationIgnored var noticeDuration: Duration = .seconds(2.2)
    @ObservationIgnored var maxRecordingSeconds = 600
    @ObservationIgnored var noInputTimeoutSeconds = 2
    @ObservationIgnored var now: @MainActor () -> ContinuousClock.Instant = { .now }

    // Active session tracking.
    @ObservationIgnored private var sessionToken: UUID?
    @ObservationIgnored private var activeSession: (any RecordingSession)?
    @ObservationIgnored private var capturedTarget: PasteTarget?
    @ObservationIgnored private var resolvedSpeech: ResolvedSpeechModel?
    @ObservationIgnored private var recordedDuration: Double = 0
    @ObservationIgnored private var recordingStartedAt: ContinuousClock.Instant?
    @ObservationIgnored private var holdStartedAt: ContinuousClock.Instant?
    @ObservationIgnored private var lastAudioLevelAt: ContinuousClock.Instant?
    @ObservationIgnored private var sessionLanguage = "auto"
    @ObservationIgnored private var sessionOutput: DictationSettings.TranscriptOutput = .paste

    @ObservationIgnored private var workTask: Task<Void, Never>?
    @ObservationIgnored private var targetTask: Task<PasteTarget?, Never>?
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var modelLoadingTask: Task<Void, Never>?
    @ObservationIgnored private var tickerTask: Task<Void, Never>?
    @ObservationIgnored private var escapeDisarmTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var historyLoadTask: Task<Void, Never>?
    @ObservationIgnored private var historyWriteTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingSessionCancels: [UUID: Task<Void, Never>] = [:]

    @ObservationIgnored private var escapeSubscription: InputSubscription?
    @ObservationIgnored private var cancelShortcutSubscription: InputSubscription?
    @ObservationIgnored private var historyStore: RunHistoryStore?

    public init(
        settings: SettingsBox<DictationSettings>,
        input: any InputService,
        pasteboard: any PasteboardService,
        speech: any SpeechService,
        languageModel: (any LanguageModelService)? = nil,
        storageProvider: StorageProvider,
        log: Log = Log(category: "dictation")
    ) {
        self.settings = settings
        self.input = input
        self.pasteboard = pasteboard
        self.speech = speech
        self.languageModel = languageModel
        self.storageProvider = storageProvider
        self.log = log
    }

    // MARK: Derived presentation text

    public var statusText: String {
        switch phase {
        case .idle:
            "Dictation"
        case .preparing:
            preparationMessage
        case .recording:
            microphoneDelivering ? "Listening…" : "Starting microphone…"
        case .transcribing:
            if modelLoading {
                "Loading model…"
            } else {
                pressedWhileFinishing ? "Still transcribing…" : "Transcribing…"
            }
        case .cleaningUp:
            pressedWhileFinishing ? "Still cleaning up…" : "Cleaning up…"
        case .failed:
            "Transcription failed"
        case .notice(let message, _):
            message
        }
    }

    public var overlayStyle: DictationSettings.OverlayStyle {
        settings.value.overlayStyle
    }

    public var canStartNew: Bool { phase.canStartNew }
    public var isActive: Bool { phase.isActive }
    public var hasRetryableSession: Bool {
        if case .failed(_, let canRetry) = phase, canRetry, activeSession != nil { return true }
        return false
    }

    // MARK: Trigger handling

    func setShortcutProblem(_ problem: String?) {
        shortcutProblem = problem
    }

    /// Handles a press or release of the configured global shortcut.
    public func handleShortcut(pressed: Bool) {
        let mode = settings.value.recordingMode
        let holdDuration: Duration? = if !pressed, mode == .hold, let started = holdStartedAt {
            started.duration(to: now())
        } else {
            nil
        }
        switch DictationTriggerLogic.shortcutAction(
            mode: mode,
            pressed: pressed,
            phase: phase,
            holdDuration: holdDuration,
            minimumHold: minimumHoldDuration
        ) {
        case .start:
            startSession(held: mode == .hold)
        case .stop:
            stopRecording()
        case .discard:
            discardSession()
        case .busy:
            markPressedWhileFinishing()
        case nil:
            break
        }
    }

    /// Handles a modifier-hold gesture event (`.holdBegan`, `.holdEnded`, `.holdCancelled`).
    public func handleHoldGesture(_ event: GestureEvent) {
        let mapped: DictationTriggerLogic.HoldGestureInput
        switch event {
        case .holdBegan: mapped = .began
        case .holdEnded(let duration): mapped = .ended(duration)
        case .holdCancelled: mapped = .cancelled
        default: return
        }
        switch DictationTriggerLogic.holdGestureAction(phase: phase, event: mapped, minimumHold: minimumHoldDuration) {
        case .start:
            startSession(held: true)
        case .stop:
            stopRecording()
        case .discard:
            discardSession()
        case .busy:
            markPressedWhileFinishing()
        case nil:
            break
        }
    }

    /// Handles a double-tap modifier gesture (toggle start/stop).
    public func handleDoubleTapGesture() {
        switch DictationTriggerLogic.shortcutAction(mode: .toggle, pressed: true, phase: phase) {
        case .start:
            startSession(held: false)
        case .stop:
            stopRecording()
        case .discard:
            discardSession()
        case .busy:
            markPressedWhileFinishing()
        case nil:
            break
        }
    }

    /// Toggle dictation from an action or button.
    public func toggle() {
        switch phase {
        case .idle, .notice:
            startSession(held: false)
        case .preparing:
            discardSession()
        case .recording:
            stopRecording()
        case .transcribing, .cleaningUp:
            markPressedWhileFinishing()
        case .failed:
            break
        }
    }

    // MARK: Recording lifecycle

    /// Starts a new dictation session: prewarms the speech model immediately, captures the frontmost paste target,
    /// and opens the microphone off the main actor.
    public func startSession(held: Bool = false) {
        guard phase.canStartNew else {
            if phase.isFinishing { markPressedWhileFinishing() }
            return
        }
        noticeTask?.cancel()
        noticeTask = nil

        let current = settings.value
        let token = UUID()
        sessionToken = token
        activeSession = nil
        capturedTarget = nil
        recordedDuration = 0
        recordingStartedAt = nil
        holdStartedAt = held ? now() : nil
        lastAudioLevelAt = nil
        sessionLanguage = current.language
        sessionOutput = current.output
        resolvedSpeech = speech.resolve(current.model)

        // Prewarm the speech model (and cleanup model if enabled) immediately on key down.
        speech.prepare(current.model, language: current.effectiveLanguage)
        if current.cleanupEnabled {
            languageModel?.prewarm(current.cleanupModel, use: .writing)
        }

        liveText = ""
        elapsed = 0
        microphoneDelivering = false
        noMicrophoneInput = false
        modelLoading = false
        escapeArmed = false
        pressedWhileFinishing = false
        cancelShortcutProblem = nil
        preparationMessage = "Starting microphone…"
        stopHint = Self.makeStopHint(settings: current, held: held)
        meter.reset()
        phase = .preparing

        armCancelInputs(token: token)
        syncPanel()

        // Run paste-target capture (Accessibility) and microphone startup concurrently so opening the mic never
        // waits on AX queries; delivery awaits `targetTask` if it is still running when transcription finishes.
        let pasteboard = self.pasteboard
        targetTask?.cancel()
        targetTask = Task { [weak self] in
            let target = await pasteboard.captureTarget()
            guard !Task.isCancelled, let self, self.sessionToken == token else { return nil }
            self.capturedTarget = target
            return target
        }

        workTask?.cancel()
        workTask = Task { [weak self] in
            guard let self else { return }
            let options = RecordingOptions(
                microphoneUID: current.microphoneUID,
                muteOutput: current.muteOutput,
                language: current.effectiveLanguage,
                model: current.model
            )
            do {
                let session = try await self.speech.startRecording(options)
                // If cancelled or stopped while opening the microphone, close it immediately.
                guard !Task.isCancelled, self.sessionToken == token else {
                    await session.cancel()
                    return
                }
                self.beginActiveRecording(session, token: token)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.sessionToken == token else { return }
                self.log.error("Dictation failed to start: \(error.localizedDescription)")
                self.showNotice(error.localizedDescription, isError: true)
            }
        }
    }

    private func beginActiveRecording(_ session: any RecordingSession, token: UUID) {
        activeSession = session
        let started = now()
        recordingStartedAt = started
        lastAudioLevelAt = nil
        modelLoading = session.isModelLoading
        phase = .recording
        syncPanel()

        updatesTask?.cancel()
        updatesTask = Task { [weak self] in
            for await update in session.updates {
                guard !Task.isCancelled, let self, self.sessionToken == token else { return }
                self.handleRecordingUpdate(update)
            }
        }

        // Keep observing model-loading updates through `.transcribing` so "Loading model…" clears the moment the
        // cold local model enters memory.
        modelLoadingTask?.cancel()
        modelLoadingTask = Task { [weak self] in
            for await loading in session.modelLoadingUpdates {
                guard !Task.isCancelled, let self, self.sessionToken == token else { return }
                if self.modelLoading != loading {
                    self.modelLoading = loading
                    self.syncPanel()
                }
            }
        }

        tickerTask?.cancel()
        tickerTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard !Task.isCancelled, let self, self.sessionToken == token, self.phase == .recording else { return }
                self.tickRecording(started: started)
            }
        }
    }

    private func handleRecordingUpdate(_ update: RecordingUpdate) {
        guard phase == .recording else { return }
        switch update {
        case .level(let level):
            lastAudioLevelAt = now()
            if !microphoneDelivering { microphoneDelivering = true }
            if noMicrophoneInput { noMicrophoneInput = false }
            meter.append(Double(level))
        case .partial(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != liveText else { return }
            liveText = trimmed
            syncPanel()
        case .modelLoading(let loading):
            if modelLoading != loading {
                modelLoading = loading
                syncPanel()
            }
        }
    }

    private func tickRecording(started: ContinuousClock.Instant) {
        let currentNow = now()
        let seconds = max(0, Int(Self.seconds(from: started.duration(to: currentNow))))
        if elapsed != seconds { elapsed = seconds }
        if microphoneDelivering, let last = lastAudioLevelAt {
            let quietSeconds = Self.seconds(from: last.duration(to: currentNow))
            let missing = quietSeconds >= Double(noInputTimeoutSeconds)
            if noMicrophoneInput != missing { noMicrophoneInput = missing }
        }
        if seconds >= maxRecordingSeconds {
            stopRecording()
        }
    }

    /// Stops recording, transcribes, optionally cleans up, and delivers the transcript.
    public func stopRecording() {
        if phase == .preparing {
            discardSession()
            return
        }
        guard phase == .recording, let token = sessionToken, let session = activeSession else { return }

        updatesTask?.cancel()
        updatesTask = nil
        tickerTask?.cancel()
        tickerTask = nil
        holdStartedAt = nil

        disarmEscapeTimer()
        if escapeArmed { escapeArmed = false }
        if session.isModelLoading { modelLoading = true }
        phase = .transcribing
        pressedWhileFinishing = false
        syncPanel()

        beginTranscription(token: token, session: session, stopFirst: true)
    }

    /// Retries transcription on a recording kept after a transient failure.
    public func retryTranscription() {
        guard case .failed(_, let canRetry) = phase, canRetry,
              let token = sessionToken, let session = activeSession else { return }
        modelLoading = session.isModelLoading
        phase = .transcribing
        pressedWhileFinishing = false
        armCancelInputs(token: token)
        syncPanel()
        beginTranscription(token: token, session: session, stopFirst: false)
    }

    /// Copies the partial transcript recognized so far without discarding a failed recording kept for retry.
    public func copyPartialTranscript() {
        guard !liveText.isEmpty else { return }
        let text = liveText
        Task { [pasteboard] in
            _ = try? await pasteboard.write(.text(text), options: WriteOptions(history: .record))
        }
    }

    private func beginTranscription(token: UUID, session: any RecordingSession, stopFirst: Bool) {
        let current = settings.value
        let speechMeta = resolvedSpeech ?? speech.resolve(current.model)
        let pendingTargetTask = targetTask

        workTask?.cancel()
        workTask = Task { [weak self] in
            guard let self else { return }
            do {
                let raw: String = try await Perf.measure("dictation.stop_to_paste") {
                    if stopFirst {
                        let sessionSeconds = await session.stop()
                        let wallSeconds = self.recordingStartedAt.map { Self.seconds(from: $0.duration(to: self.now())) } ?? 0
                        self.recordedDuration = sessionSeconds > 0 ? sessionSeconds : wallSeconds
                        self.recordingStartedAt = nil
                    }
                    try Task.checkCancellation()
                    guard self.sessionToken == token else { throw CancellationError() }
                    return try await session.transcribe()
                }
                try Task.checkCancellation()
                guard self.sessionToken == token else { return }
                if self.modelLoading {
                    self.modelLoading = false
                    self.syncPanel()
                }

                let cleaned = DictationTranscript.clean(raw)
                guard !cleaned.isEmpty else {
                    throw IntelligenceError("No speech detected.")
                }
                self.liveText = cleaned

                var finalText = cleaned
                var cleanedUp = false
                var cleanupWarning: String?
                if current.cleanupEnabled, let llm = self.languageModel {
                    self.phase = .cleaningUp
                    self.syncPanel()
                    do {
                        let rewritten = try await llm.complete(
                            cleaned,
                            instructions: current.cleanupInstructions,
                            model: current.cleanupModel,
                            use: .writing
                        )
                        try Task.checkCancellation()
                        guard self.sessionToken == token else { return }
                        let normalized = DictationTranscript.clean(rewritten)
                        if !normalized.isEmpty {
                            finalText = normalized
                            cleanedUp = true
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        guard self.sessionToken == token else { return }
                        self.log.info("Dictation cleanup failed; using raw transcript: \(error.localizedDescription)")
                        cleanupWarning = "Cleanup failed; delivered original transcript"
                    }
                }

                try Task.checkCancellation()
                guard self.sessionToken == token else { return }

                self.lastTranscript = finalText
                self.activeSession = nil
                self.persistRun(
                    id: token,
                    duration: self.recordedDuration,
                    rawTranscript: cleanedUp ? cleaned : nil,
                    outputText: finalText,
                    outputMode: current.output,
                    cleanedUp: cleanedUp,
                    speech: speechMeta,
                    language: self.sessionLanguage,
                    interruption: nil,
                    transcriptState: "complete"
                )

                let target: PasteTarget?
                if let captured = self.capturedTarget {
                    target = captured
                } else if let pendingTargetTask {
                    target = await pendingTargetTask.value
                } else {
                    target = nil
                }
                try Task.checkCancellation()
                guard self.sessionToken == token else { return }

                let outcome: DictationDeliveryOutcome
                do {
                    outcome = try await DictationDelivery.deliver(
                        finalText,
                        output: current.output,
                        target: target,
                        restoreClipboard: current.restoreClipboard,
                        pasteboard: self.pasteboard,
                        isCurrent: { self.sessionToken == token }
                    )
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled, self.sessionToken == token else { return }
                    self.log.error("Dictation delivery failed: \(error.localizedDescription)")
                    self.showNotice(error.localizedDescription, isError: true)
                    return
                }
                guard !Task.isCancelled, self.sessionToken == token else { return }

                switch outcome {
                case .pasted:
                    if let cleanupWarning {
                        self.showNotice(cleanupWarning, isError: false)
                    } else {
                        self.finishToIdle()
                    }
                case .copied:
                    self.showNotice(cleanupWarning ?? "Copied to clipboard", isError: false)
                case .copiedFallback(let reason):
                    self.showNotice(reason, isError: false)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.sessionToken == token else { return }
                self.handleTranscriptionFailure(error, token: token, session: session, speech: speechMeta)
            }
        }
    }

    private func handleTranscriptionFailure(
        _ error: any Error,
        token: UUID,
        session: any RecordingSession,
        speech: ResolvedSpeechModel
    ) {
        let retryable = Self.isRetryable(error)
        modelLoading = false
        persistRun(
            id: token,
            duration: recordedDuration,
            rawTranscript: nil,
            outputText: liveText,
            outputMode: sessionOutput,
            cleanedUp: false,
            speech: speech,
            language: sessionLanguage,
            interruption: nil,
            transcriptState: "failed"
        )
        if retryable, activeSession != nil {
            // Keep the session (with its recorded audio) so Retry can call `session.transcribe()` again.
            disarmCancelInputs()
            phase = .failed(message: error.localizedDescription, canRetry: true)
            syncPanel(forceShow: true)
        } else {
            activeSession = nil
            trackSessionCancel(session)
            showNotice(error.localizedDescription, isError: true)
        }
    }

    /// Cancels an active dictation session (double-Escape, cancel shortcut, Cancel button, or action).
    /// Persists a `partial` record when cancellation happens after recording began.
    public func cancelSession(reason: String = "cancelled") {
        let wasRecordable = phase == .recording || phase == .transcribing || phase == .cleaningUp
        let token = sessionToken
        let partial = liveText
        let duration: Double
        if let started = recordingStartedAt {
            duration = Self.seconds(from: started.duration(to: now()))
        } else {
            duration = recordedDuration
        }
        let speechMeta = resolvedSpeech ?? speech.resolve(settings.value.model)
        let language = sessionLanguage
        let outputMode = sessionOutput

        let session = tearDownActiveSession()
        if let session {
            trackSessionCancel(session)
        }
        if wasRecordable, let token {
            persistRun(
                id: token,
                duration: duration,
                rawTranscript: nil,
                outputText: partial,
                outputMode: outputMode,
                cleanedUp: false,
                speech: speechMeta,
                language: language,
                interruption: reason,
                transcriptState: "partial"
            )
        }
    }

    /// Discards an accidental short press, cancelled hold gesture, or failed recording without logging history.
    public func discardSession() {
        let session = tearDownActiveSession()
        if let session {
            trackSessionCancel(session)
        }
    }

    /// Stops everything cleanly and awaits microphone closure and pending tasks (called from `DictationFeature.stop()`).
    public func shutdown() async {
        noticeTask?.cancel()
        noticeTask = nil
        historyLoadTask?.cancel()
        historyLoadTask = nil

        let inFlightWork = workTask
        let session = tearDownActiveSession()
        await inFlightWork?.value
        if let session {
            await session.cancel()
        }
        while !pendingSessionCancels.isEmpty {
            let tasks = Array(pendingSessionCancels.values)
            for task in tasks {
                await task.value
            }
        }
        for task in historyWriteTasks.values {
            task.cancel()
        }
        historyWriteTasks = [:]
        shortcutProblem = nil
        cancelShortcutProblem = nil
    }

    private func trackSessionCancel(_ session: any RecordingSession) {
        let cancelID = UUID()
        pendingSessionCancels[cancelID] = Task { [weak self] in
            defer { self?.pendingSessionCancels[cancelID] = nil }
            await session.cancel()
        }
    }

    private func finishToIdle() {
        let session = tearDownActiveSession()
        if let session {
            trackSessionCancel(session)
        }
    }

    private func showNotice(_ message: String, isError: Bool) {
        _ = tearDownActiveSession(hidePanel: false)
        phase = .notice(message: message, isError: isError)
        syncPanel(forceShow: true)
        let duration = noticeDuration
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self else { return }
            if case .notice = self.phase {
                self.phase = .idle
                self.panel?.hide()
            }
        }
    }

    @discardableResult
    private func tearDownActiveSession(hidePanel: Bool = true) -> (any RecordingSession)? {
        sessionToken = nil
        workTask?.cancel(); workTask = nil
        targetTask?.cancel(); targetTask = nil
        updatesTask?.cancel(); updatesTask = nil
        modelLoadingTask?.cancel(); modelLoadingTask = nil
        tickerTask?.cancel(); tickerTask = nil
        disarmCancelInputs()
        let session = activeSession
        activeSession = nil
        capturedTarget = nil
        recordingStartedAt = nil
        holdStartedAt = nil
        lastAudioLevelAt = nil
        recordedDuration = 0
        liveText = ""
        elapsed = 0
        microphoneDelivering = false
        noMicrophoneInput = false
        modelLoading = false
        escapeArmed = false
        pressedWhileFinishing = false
        meter.reset()
        phase = .idle
        if hidePanel { panel?.hide() }
        return session
    }

    private func markPressedWhileFinishing() {
        guard phase.isFinishing else { return }
        pressedWhileFinishing = true
        syncPanel()
    }

    // MARK: Double-Escape & cancel shortcut

    /// Handles an Escape press: first press arms cancellation for `escapeConfirmation`, second press cancels.
    public func handleEscapePress() {
        guard phase.acceptsEscapeCancel, let token = sessionToken else { return }
        if escapeArmed {
            disarmEscapeTimer()
            escapeArmed = false
            cancelSession(reason: "escape")
            return
        }
        escapeArmed = true
        // `.nextEscape` is one-shot, so re-arm immediately to catch the confirming second press.
        subscribeNextEscape(token: token)
        syncPanel()

        let window = escapeConfirmation
        escapeDisarmTask?.cancel()
        escapeDisarmTask = Task { [weak self] in
            try? await Task.sleep(for: window)
            guard !Task.isCancelled, let self, self.sessionToken == token else { return }
            self.escapeArmed = false
            self.syncPanel()
        }
    }

    private func armCancelInputs(token: UUID) {
        disarmCancelInputs()
        subscribeNextEscape(token: token)
        if let combo = settings.value.cancelShortcut {
            do {
                cancelShortcutSubscription = try input.register(combo, for: DictationFeature.cancelShortcutAction) { [weak self] in
                    guard let self, self.sessionToken == token else { return }
                    self.cancelSession(reason: "cancelled")
                }
                cancelShortcutProblem = nil
            } catch {
                cancelShortcutProblem = error.description
                log.info("Dictation cancel shortcut not registered: \(error.description)")
            }
        }
    }

    private func subscribeNextEscape(token: UUID) {
        escapeSubscription?.cancel()
        escapeSubscription = input.subscribe(.nextEscape) { [weak self] event in
            guard event == .escape, let self, self.sessionToken == token else { return }
            self.handleEscapePress()
        }
    }

    private func disarmEscapeTimer() {
        escapeDisarmTask?.cancel()
        escapeDisarmTask = nil
    }

    private func disarmCancelInputs() {
        disarmEscapeTimer()
        escapeSubscription?.cancel()
        escapeSubscription = nil
        cancelShortcutSubscription?.cancel()
        cancelShortcutSubscription = nil
        escapeArmed = false
    }

    // MARK: Microphones

    public func refreshMicrophones() {
        let list = speech.microphones()
        if microphones != list { microphones = list }
    }

    public func selectMicrophone(_ uid: String?) {
        settings.value.microphoneUID = uid
    }

    // MARK: RunHistoryStore

    /// Loads recent dictation runs (`category == "audio"`) off the main actor.
    public func loadHistory(limit: Int = 50) {
        historyLoadTask?.cancel()
        historyLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let store = try await self.resolveHistoryStore()
                let records = try await store.latest(category: "audio", limit: limit)
                guard !Task.isCancelled else { return }
                self.recentRuns = records
                self.historyLoaded = true
            } catch is CancellationError {
                return
            } catch {
                self.log.error("Could not load dictation history: \(error.localizedDescription)")
                self.historyLoaded = true
            }
        }
    }

    public func copyRun(_ record: RunRecord) {
        guard !record.output.isEmpty else { return }
        let text = record.output
        Task { [pasteboard] in
            _ = try? await pasteboard.write(.text(text), options: WriteOptions(history: .record))
        }
    }

    public func deleteRun(id: UUID) {
        recentRuns.removeAll { $0.id == id }
        let taskID = UUID()
        historyWriteTasks[taskID] = Task { [weak self] in
            defer { self?.historyWriteTasks[taskID] = nil }
            guard let self else { return }
            do {
                let store = try await self.resolveHistoryStore()
                try await store.delete(id: id)
            } catch {
                self.log.error("Could not delete dictation history entry: \(error.localizedDescription)")
            }
        }
    }

    /// Removes only dictation (`category == "audio"`) entries from `RunHistoryStore`, leaving Writing/Explain intact.
    public func clearHistory() {
        recentRuns = []
        let taskID = UUID()
        historyWriteTasks[taskID] = Task { [weak self] in
            defer { self?.historyWriteTasks[taskID] = nil }
            guard let self else { return }
            do {
                let store = try await self.resolveHistoryStore()
                try await store.clear(category: "audio")
            } catch {
                self.log.error("Could not clear dictation history: \(error.localizedDescription)")
            }
        }
    }

    /// Waits for any in-flight history writes (used in unit tests).
    func flushHistoryWrites() async {
        for task in Array(historyWriteTasks.values) {
            await task.value
        }
    }

    /// Waits for the active start/transcribe task to complete (used in unit tests).
    func waitForWork() async {
        await workTask?.value
    }

    private func resolveHistoryStore() async throws -> RunHistoryStore {
        if let historyStore { return historyStore }
        let store = try await storageProvider.runHistory()
        historyStore = store
        return store
    }

    private func persistRun(
        id: UUID,
        duration: Double,
        rawTranscript: String?,
        outputText: String,
        outputMode: DictationSettings.TranscriptOutput,
        cleanedUp: Bool,
        speech: ResolvedSpeechModel,
        language: String,
        interruption: String?,
        transcriptState: String
    ) {
        let details = try? JSONEncoder().encode(
            DictationRunDetails(
                durationSeconds: duration,
                rawTranscript: rawTranscript,
                output: outputMode,
                cleanedUp: cleanedUp
            )
        )
        let record = RunRecord(
            id: id,
            date: Date(),
            category: "audio",
            action: "Dictation",
            input: DictationTranscript.durationSummary(duration),
            output: outputText,
            provider: speech.source,
            model: speech.name,
            targetLanguage: language,
            interruption: interruption,
            transcriptState: transcriptState,
            details: details
        )
        if let index = recentRuns.firstIndex(where: { $0.id == id }) {
            recentRuns[index] = record
        } else {
            recentRuns.insert(record, at: 0)
            if recentRuns.count > 50 { recentRuns.removeLast(recentRuns.count - 50) }
        }
        let writeID = UUID()
        historyWriteTasks[writeID] = Task { [weak self] in
            defer { self?.historyWriteTasks[writeID] = nil }
            guard let self else { return }
            do {
                let store = try await self.resolveHistoryStore()
                try await store.save(record)
            } catch {
                self.log.error("Could not save dictation run: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Overlay synchronization

    private func syncPanel(forceShow: Bool = false) {
        guard let panel else { return }
        if phase == .idle {
            panel.hide()
            return
        }
        let shouldShow = forceShow || phase.isFailed || settings.value.overlayStyle != .off
        guard shouldShow else {
            panel.hide()
            return
        }
        panel.update(phase: phase, style: settings.value.overlayStyle, escapeArmed: escapeArmed,
                     pressedWhileFinishing: pressedWhileFinishing, liveText: liveText)
    }

    // MARK: Helpers

    static func isRetryable(_ error: any Error) -> Bool {
        if error is CancellationError { return false }
        if let intelligence = error as? IntelligenceError {
            return intelligence.isTransient
        }
        return true
    }

    static func makeStopHint(settings: DictationSettings, held: Bool) -> DictationStopHint {
        let keys: String?
        switch settings.trigger {
        case .shortcut:
            keys = settings.shortcut.map(KeyNames.text)
        case .holdModifier, .doubleTapModifier:
            keys = settings.modifierKey.shortCap
        }
        return DictationStopHint(title: held ? "Release to stop" : "Stop", keys: keys)
    }

    private static func seconds(from duration: Duration) -> Double {
        let components = duration.components
        return max(0, Double(components.seconds) + Double(components.attoseconds) / 1e18)
    }
}
