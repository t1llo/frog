import Foundation
import FrogCore
import FrogInput
import FrogIntelligence
import FrogPasteboard
import FrogStorage
import Testing
@testable import DictationFeature

@MainActor
@Suite(.serialized)
struct SessionAndDeliveryTests {
    // MARK: Transcript cleanup & CJK joining

    @Test func transcriptCleanAndJoinHandleWhitespaceAndCJK() {
        #expect(DictationTranscript.clean("  Hello   world \t \r\n\n  second   line  ") == "Hello world\n\nsecond line")
        #expect(DictationTranscript.join(["Hello", "world"]) == "Hello world")
        #expect(DictationTranscript.join(["  ", "First", "", "Second  "]) == "First Second")
        #expect(DictationTranscript.join(["你好", "世界"]) == "你好世界")
        #expect(DictationTranscript.join(["こんにちは", "世界"]) == "こんにちは世界")
        #expect(DictationTranscript.join(["Hello", "世界"]) == "Hello 世界")
        #expect(DictationTranscript.durationSummary(0) == "0:00")
        #expect(DictationTranscript.durationSummary(5.2) == "0:05")
        #expect(DictationTranscript.durationSummary(125) == "2:05")
    }

    // MARK: Live audio levels & partial transcripts driving bean state

    @Test func audioLevelsAndPartialTranscriptDriveMeterAndOverlay() async throws {
        let harness = DictationHarness()
        await harness.start()

        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        let session = try #require(harness.speech.lastSession)

        #expect(harness.model.microphoneDelivering == false)
        session.emit(.level(0.75))
        session.emit(.level(0.85))
        session.emit(.partial("Testing one two"))

        try await eventually {
            harness.model.microphoneDelivering &&
            harness.model.liveText == "Testing one two" &&
            (harness.model.meter.levels.last ?? 0) > 0.3
        }
        #expect(harness.panel?.isShown == true)
        #expect(harness.panel?.updates.last?.liveText == "Testing one two")
        #expect(harness.panel?.updates.last?.style == .minimal)

        // Verify layout uses bean for minimal recording and expands for escapeArmed.
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let bean = DictationOverlayLayout.frame(
            phase: .recording, style: .minimal, escapeArmed: false,
            pressedWhileFinishing: false, liveText: "", visibleFrame: screen
        )
        let armed = DictationOverlayLayout.frame(
            phase: .recording, style: .minimal, escapeArmed: true,
            pressedWhileFinishing: false, liveText: "", visibleFrame: screen
        )
        #expect(bean.height == 36)
        #expect(bean.width == 120)
        #expect(bean.minY == 24)
        #expect(armed.width == 220)
        #expect(armed.minY == 24)

        harness.model.discardSession()
        try await eventually { harness.model.phase == .idle }
        await harness.feature.stop()
    }

    // MARK: Paste delivery into captured target with clipboard restore

    @Test func pasteDeliveryCapturesTargetBeforeRecordingAndRestoresClipboard() async throws {
        let harness = DictationHarness(frontmost: .chrome)
        harness.pasteboard.access.copy(text: "Original user clipboard")
        let session = FakeRecordingSession(durationSeconds: 4.2, results: [.success("  Ship   the feature  ")])
        harness.speech.configure { $0.nextSession = session }
        await harness.start()

        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }

        // Even if focus drifts away later (e.g. another app), delivery uses the target captured at start (Chrome).
        harness.pasteboard.system.update { $0.frontmost = .chrome }

        harness.model.stopRecording()
        try await eventually { harness.model.phase == .idle }

        // Chrome strategy uses menu paste first, activating Chrome (pid 42) and pasting there.
        #expect(harness.pasteboard.system.menuPastes == [PasteTarget.chrome.pid])
        #expect(harness.pasteboard.system.state.withLock { $0.activations }.contains(PasteTarget.chrome.pid))
        // Original clipboard was restored afterwards.
        #expect(harness.pasteboard.currentString == "Original user clipboard")
        #expect(harness.model.lastTranscript == "Ship the feature")

        // Persisted in RunHistoryStore as complete audio run.
        let records = try await harness.historyRecords()
        #expect(records.count == 1)
        let record = records[0]
        #expect(record.category == "audio")
        #expect(record.action == "Dictation")
        #expect(record.input == "0:04")
        #expect(record.output == "Ship the feature")
        #expect(record.provider == "Apple")
        #expect(record.model == "Apple speech recognition")
        #expect(record.targetLanguage == "auto")
        #expect(record.interruption == nil)
        #expect(record.transcriptState == "complete")

        await harness.feature.stop()
    }

    @Test func pasteFallsBackToKeyEventsWhenMenuUnavailableAndRespectsRestoreClipboardOff() async throws {
        let harness = DictationHarness(frontmost: .chrome)
        harness.pasteboard.system.update { $0.menuPaste = false }
        harness.pasteboard.access.copy(text: "Before dictation")
        harness.feature.settings.value.restoreClipboard = false
        let session = FakeRecordingSession(results: [.success("Pasted via keystrokes")])
        harness.speech.configure { $0.nextSession = session }
        await harness.start()

        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        harness.model.stopRecording()
        try await eventually { harness.model.phase == .idle }

        #expect(harness.pasteboard.poster.strokes.count == 2)
        // With restoreClipboard == false, pasted transcript stays on clipboard.
        #expect(harness.pasteboard.currentString == "Pasted via keystrokes")

        await harness.feature.stop()
    }

    @Test func pasteFailureFallsBackToClipboardWithNotice() async throws {
        let harness = DictationHarness(frontmost: nil)
        harness.model.noticeDuration = .milliseconds(80)
        let session = FakeRecordingSession(results: [.success("Fallback transcript")])
        harness.speech.configure { $0.nextSession = session }
        await harness.start()

        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        harness.model.stopRecording()

        // Shows notice and leaves transcript on the clipboard so user can paste manually.
        try await eventually {
            if case .notice(let message, let isError) = harness.model.phase {
                return !isError && message.localizedStandardContains("copied")
            }
            return false
        }
        #expect(harness.pasteboard.currentString == "Fallback transcript")

        // Notice auto-dismisses back to idle.
        try await eventually { harness.model.phase == .idle }
        await harness.feature.stop()
    }

    @Test func copyOutputModeWritesToClipboardWithoutPasting() async throws {
        let harness = DictationHarness(frontmost: .notes)
        harness.feature.settings.value.output = .copy
        let session = FakeRecordingSession(results: [.success("Just copy this")])
        harness.speech.configure { $0.nextSession = session }
        await harness.start()

        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        harness.model.stopRecording()

        try await eventually { harness.model.lastTranscript == "Just copy this" }
        #expect(harness.pasteboard.currentString == "Just copy this")
        #expect(harness.pasteboard.system.menuPastes.isEmpty)
        #expect(harness.pasteboard.poster.strokes.isEmpty)

        try await eventually { harness.model.phase == .idle }
        await harness.feature.stop()
    }

    // MARK: Optional LLM cleanup

    @Test func optionalLLMCleanupTransformsTranscriptAndFallsBackOnError() async throws {
        let harness = DictationHarness(frontmost: .notes, withLanguageModel: true)
        harness.feature.settings.value.cleanupEnabled = true
        harness.feature.settings.value.output = .copy
        harness.languageModel?.configure { $0.result = .success("Polished, punctuated sentence.") }
        harness.speech.configure { $0.nextSession = FakeRecordingSession(results: [.success("polished punctuated sentence")]) }
        await harness.start()

        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        #expect(harness.languageModel?.prewarmCalls == 1)
        harness.model.stopRecording()
        try await eventually { harness.model.lastTranscript == "Polished, punctuated sentence." }
        #expect(harness.pasteboard.currentString == "Polished, punctuated sentence.")
        #expect(harness.languageModel?.completeCalls.count == 1)
        #expect(harness.languageModel?.completeCalls.first?.use == .writing)

        try await eventually { harness.model.phase == .idle }

        // If cleanup fails, falls back gracefully to original transcript.
        harness.languageModel?.configure { $0.result = .failure(IntelligenceError("Model busy", transient: true)) }
        harness.speech.configure { $0.nextSession = FakeRecordingSession(results: [.success("raw fallback words")]) }
        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        harness.model.stopRecording()
        try await eventually { harness.model.lastTranscript == "raw fallback words" }
        #expect(harness.pasteboard.currentString == "raw fallback words")

        await harness.feature.stop()
    }

    // MARK: Transient failure retry preserving audio & updating RunHistoryStore

    @Test func transientTranscriptionFailureKeepsSessionForRetryAndUpdatesHistoryOnSuccess() async throws {
        let harness = DictationHarness(frontmost: .notes)
        let session = FakeRecordingSession(
            durationSeconds: 6.0,
            results: [
                .failure(IntelligenceError("The transcription service is busy.", transient: true)),
                .success("Recovered transcript"),
            ]
        )
        harness.speech.configure { $0.nextSession = session }
        await harness.start()

        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        session.emit(.partial("Recovered"))
        try await eventually { harness.model.liveText == "Recovered" }

        harness.model.stopRecording()
        try await eventually { harness.model.phase.isFailed }

        #expect(harness.model.hasRetryableSession == true)
        // Escape is disarmed while failed so stray Esc in another app doesn't lose the recording.
        #expect(!harness.input.isSubscribed(to: .nextEscape))
        // Panel expands to show failure & Retry even if style is minimal.
        #expect(harness.panel?.isShown == true)
        #expect(DictationOverlayLayout.usesBean(phase: harness.model.phase, style: .minimal) == false)

        // Failed run persisted in RunHistoryStore.
        let failedRecords = try await harness.historyRecords()
        #expect(failedRecords.count == 1)
        let runID = failedRecords[0].id
        #expect(failedRecords[0].transcriptState == "failed")
        #expect(failedRecords[0].output == "Recovered")

        // Partial text can be copied without discarding the recording.
        harness.model.copyPartialTranscript()
        try await eventually { harness.pasteboard.currentString == "Recovered" }
        #expect(harness.model.hasRetryableSession == true)

        // Retry uses the SAME RecordingSession (preserving audio) and updates the SAME RunRecord to complete!
        harness.model.retryTranscription()
        try await eventually { harness.model.phase == .idle }
        #expect(session.transcribeCalls == 2)
        #expect(harness.model.lastTranscript == "Recovered transcript")

        let finalRecords = try await harness.historyRecords()
        #expect(finalRecords.count == 1)
        #expect(finalRecords[0].id == runID)
        #expect(finalRecords[0].transcriptState == "complete")
        #expect(finalRecords[0].output == "Recovered transcript")

        await harness.feature.stop()
    }

    @Test func nonTransientTranscriptionErrorShowsNoticeWithoutRetry() async throws {
        let harness = DictationHarness(frontmost: .notes)
        harness.model.noticeDuration = .milliseconds(60)
        let session = FakeRecordingSession(
            results: [.failure(IntelligenceError("No speech detected.", transient: false))]
        )
        harness.speech.configure { $0.nextSession = session }
        await harness.start()

        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        harness.model.stopRecording()

        try await eventually {
            if case .notice(let message, let isError) = harness.model.phase {
                return isError && message == "No speech detected."
            }
            return false
        }
        #expect(harness.model.hasRetryableSession == false)
        try await eventually { harness.model.phase == .idle }

        let records = try await harness.historyRecords()
        #expect(records.count == 1)
        #expect(records[0].transcriptState == "failed")

        await harness.feature.stop()
    }

    // MARK: History copy / delete / clear isolation

    @Test func historyDeleteAndClearOnlyAffectAudioRecords() async throws {
        let harness = DictationHarness(frontmost: .notes)
        let store = try await harness.storage.runHistory()
        let writingRun = RunRecord(category: "text", action: "Fix grammar", input: "helLo", output: "Hello")
        let audioRun1 = RunRecord(category: "audio", action: "Dictation", input: "0:03", output: "First note", transcriptState: "complete")
        let audioRun2 = RunRecord(category: "audio", action: "Dictation", input: "0:05", output: "Second note", transcriptState: "complete")
        try await store.save(writingRun)
        try await store.save(audioRun1)
        try await store.save(audioRun2)

        await harness.start()
        harness.model.loadHistory()
        try await eventually { harness.model.historyLoaded && harness.model.recentRuns.count == 2 }

        harness.model.copyRun(audioRun1)
        try await eventually { harness.pasteboard.currentString == "First note" }

        harness.model.deleteRun(id: audioRun1.id)
        await harness.model.flushHistoryWrites()
        #expect(harness.model.recentRuns.map(\.id) == [audioRun2.id])

        harness.model.clearHistory()
        await harness.model.flushHistoryWrites()
        #expect(harness.model.recentRuns.isEmpty)

        // Writing record is untouched!
        let remaining = try await store.latest(limit: 20)
        #expect(remaining.map(\.id) == [writingRun.id])

        await harness.feature.stop()
    }

    @Test func deliveryFailurePreservesCompleteHistoryAndShowsNonRetryableNotice() async throws {
        final class WriteFailingPasteboard: PasteboardService {
            func changes() -> AsyncStream<PasteboardSnapshot> { AsyncStream { $0.finish() } }
            func read() async -> PasteboardSnapshot? { nil }
            func readContents() async -> PasteboardContents { PasteboardContents(items: []) }
            @discardableResult
            func write(_ content: PasteboardContent, options: WriteOptions) async throws -> Int {
                throw PasteError.writeFailed
            }
            func captureTarget() async -> PasteTarget? { .notes }
            @discardableResult
            func paste(_ content: PasteboardContent, into target: PasteTarget?, options: PasteOptions) async throws -> PasteReport {
                throw PasteError.writeFailed
            }
            @discardableResult
            func sendCommand(_ letter: Character, to target: PasteTarget?) async throws -> PasteReport {
                throw PasteError.writeFailed
            }
        }

        let settingsStore = SettingsStore(persistence: MemorySettingsPersistence(), debounce: .milliseconds(1))
        let settings = settingsStore.box(for: DictationFeature.info.id, DictationSettings.self)
        let speech = FakeSpeechService()
        let session = FakeRecordingSession(durationSeconds: 3.0, results: [.success("Important dictated note")])
        speech.configure { $0.nextSession = session }
        let storage = StorageProvider.inMemory()
        let model = DictationModel(
            settings: settings,
            input: FakeInputService(),
            pasteboard: WriteFailingPasteboard(),
            speech: speech,
            languageModel: nil,
            storageProvider: storage
        )
        model.noticeDuration = .seconds(5)

        model.startSession()
        try await eventually { model.phase == .recording }
        model.stopRecording()

        try await eventually {
            if case .notice(_, let isError) = model.phase { return isError }
            return false
        }
        // Must NOT enter retryable .failed state (activeSession is already nil), must keep lastTranscript copyable.
        #expect(model.hasRetryableSession == false)
        #expect(model.lastTranscript == "Important dictated note")

        // History must stay "complete", NOT overwritten with "failed".
        await model.flushHistoryWrites()
        let records = try await storage.runHistory().latest(category: "audio", limit: 10)
        #expect(records.count == 1)
        #expect(records[0].transcriptState == "complete")
        #expect(records[0].output == "Important dictated note")

        await model.shutdown()
    }

    @Test func historyCategoryQueriesSurviveNoiseAndClearOnlyAudio() async throws {
        let harness = DictationHarness(frontmost: .notes)
        let store = try await harness.storage.runHistory()

        let audioA = RunRecord(category: "audio", action: "Dictation", input: "0:02", output: "Voice A", transcriptState: "complete")
        let audioB = RunRecord(category: "audio", action: "Dictation", input: "0:04", output: "Voice B", transcriptState: "complete")
        try await store.save(audioA)
        try await store.save(audioB)
        for i in 0..<120 {
            try await store.save(RunRecord(category: "text", action: "Rewrite", input: "in \(i)", output: "out \(i)"))
        }

        await harness.start()
        harness.model.loadHistory(limit: 50)
        try await eventually { harness.model.historyLoaded }
        #expect(Set(harness.model.recentRuns.map(\.id)) == Set([audioA.id, audioB.id]))

        harness.model.clearHistory()
        await harness.model.flushHistoryWrites()
        #expect(try await store.latest(category: "audio", limit: 10).isEmpty)
        #expect(try await store.latest(category: "text", limit: 200).count == 120)

        await harness.feature.stop()
    }
}
