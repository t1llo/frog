import Foundation
import FrogCore
import FrogInput
import FrogIntelligence
import Testing
@testable import DictationFeature

@MainActor
@Suite(.serialized)
struct TriggerAndCancelTests {
    // MARK: Pure trigger logic

    @Test func toggleAndHoldShortcutStateMachine() {
        // Toggle mode:
        #expect(DictationTriggerLogic.shortcutAction(mode: .toggle, pressed: true, phase: .idle) == .start)
        #expect(DictationTriggerLogic.shortcutAction(mode: .toggle, pressed: false, phase: .recording) == nil)
        #expect(DictationTriggerLogic.shortcutAction(mode: .toggle, pressed: true, phase: .recording) == .stop)
        #expect(DictationTriggerLogic.shortcutAction(mode: .toggle, pressed: true, phase: .preparing) == .discard)
        #expect(DictationTriggerLogic.shortcutAction(mode: .toggle, pressed: true, phase: .transcribing) == .busy)
        #expect(DictationTriggerLogic.shortcutAction(mode: .toggle, pressed: true, phase: .cleaningUp) == .busy)
        #expect(DictationTriggerLogic.shortcutAction(mode: .toggle, pressed: true, phase: .notice(message: "Copied", isError: false)) == .start)
        #expect(DictationTriggerLogic.shortcutAction(mode: .toggle, pressed: true, phase: .failed(message: "Err", canRetry: true)) == nil)

        // Hold mode:
        #expect(DictationTriggerLogic.shortcutAction(mode: .hold, pressed: true, phase: .idle) == .start)
        #expect(DictationTriggerLogic.shortcutAction(mode: .hold, pressed: true, phase: .recording) == nil)
        #expect(DictationTriggerLogic.shortcutAction(mode: .hold, pressed: false, phase: .preparing) == .discard)
        #expect(DictationTriggerLogic.shortcutAction(mode: .hold, pressed: false, phase: .recording, holdDuration: .milliseconds(80)) == .discard)
        #expect(DictationTriggerLogic.shortcutAction(mode: .hold, pressed: false, phase: .recording, holdDuration: .milliseconds(250)) == .stop)
        #expect(DictationTriggerLogic.shortcutAction(mode: .hold, pressed: true, phase: .transcribing) == .busy)
    }

    @Test func holdModifierGestureStateMachine() {
        #expect(DictationTriggerLogic.holdGestureAction(phase: .idle, event: .began) == .start)
        #expect(DictationTriggerLogic.holdGestureAction(phase: .preparing, event: .ended(.milliseconds(40))) == .discard)
        #expect(DictationTriggerLogic.holdGestureAction(phase: .recording, event: .ended(.milliseconds(120))) == .discard)
        #expect(DictationTriggerLogic.holdGestureAction(phase: .recording, event: .ended(.milliseconds(400))) == .stop)
        #expect(DictationTriggerLogic.holdGestureAction(phase: .recording, event: .cancelled) == .discard)
        #expect(DictationTriggerLogic.holdGestureAction(phase: .transcribing, event: .began) == .busy)
    }

    // MARK: Prewarm & microphone closed invariant

    @Test func prewarmsSpeechModelOnKeyDownAndKeepsMicClosedUntilRecordingStarts() async throws {
        let harness = DictationHarness()
        harness.feature.settings.value.language = "de"
        harness.speech.configure { $0.holdStart = true }
        await harness.start()

        // Starting feature never opens mic or prepares model.
        #expect(harness.speech.prepareCalls.isEmpty)
        #expect(harness.speech.sessions.isEmpty)

        // Key down prewarms immediately before mic finishes opening.
        #expect(harness.input.press(DictationSettings.defaultShortcut, release: false))
        #expect(harness.speech.prepareCalls.count == 1)
        #expect(harness.speech.prepareCalls.first?.language == "de")
        #expect(harness.model.phase == .preparing)
        #expect(harness.speech.sessions.isEmpty)

        // Release the start gate -> mic opens.
        harness.speech.releaseStart()
        try await eventually { harness.model.phase == .recording }
        let session = try #require(harness.speech.lastSession)
        #expect(session.isMicOpen == true)

        // Toggle again -> mic closes immediately on stop.
        #expect(harness.input.press(DictationSettings.defaultShortcut, release: true))
        try await eventually { harness.model.phase == .idle }
        #expect(session.isMicOpen == false)
        #expect(session.stopCount >= 1)

        await harness.feature.stop()
    }

    @Test func releasingHoldWhilePreparingCancelsSessionWithoutLeakingMic() async throws {
        let harness = DictationHarness()
        harness.feature.settings.value.recordingMode = .hold
        harness.speech.configure { $0.holdStart = true }
        await harness.start()

        #expect(harness.input.press(DictationSettings.defaultShortcut, release: false))
        #expect(harness.model.phase == .preparing)

        // Release while microphone is still opening.
        harness.model.handleShortcut(pressed: false)
        #expect(harness.model.phase == .idle)
        #expect(!harness.input.isSubscribed(to: .nextEscape))

        // Even if startRecording finishes afterwards, no recording starts and no mic stays open.
        harness.speech.releaseStart()
        try await Task.sleep(for: .milliseconds(30))
        #expect(harness.model.phase == .idle)
        #expect(harness.speech.sessions.allSatisfy { !$0.isMicOpen })
        #expect(try await harness.historyRecords().isEmpty)

        await harness.feature.stop()
    }

    // MARK: Hold-to-talk (shortcut and modifier)

    @Test func shortcutHoldModeDiscardsShortAccidentalPressAndCommitsLongHold() async throws {
        let harness = DictationHarness()
        harness.feature.settings.value.recordingMode = .hold
        var fakeNow = ContinuousClock.now
        harness.model.now = { fakeNow }
        await harness.start()

        // Short accidental press (50 ms) -> discarded cleanly, no transcription, no history entry.
        #expect(harness.input.press(DictationSettings.defaultShortcut, release: false))
        try await eventually { harness.model.phase == .recording }
        let discardedSession = try #require(harness.speech.lastSession)
        fakeNow = fakeNow.advanced(by: .milliseconds(50))
        harness.model.handleShortcut(pressed: false)
        try await eventually { harness.model.phase == .idle }
        try await eventually { discardedSession.cancelCount == 1 }
        #expect(discardedSession.transcribeCalls == 0)
        #expect(try await harness.historyRecords().isEmpty)

        // Long hold (450 ms) -> transcribed and pasted.
        #expect(harness.input.press(DictationSettings.defaultShortcut, release: false))
        try await eventually { harness.model.phase == .recording }
        let goodSession = try #require(harness.speech.lastSession)
        fakeNow = fakeNow.advanced(by: .milliseconds(450))
        harness.model.handleShortcut(pressed: false)
        try await eventually { harness.model.phase == .idle }
        #expect(goodSession.transcribeCalls == 1)
        #expect(harness.model.lastTranscript == "Hello world")
        #expect(try await harness.historyRecords().count == 1)

        await harness.feature.stop()
    }

    @Test func holdModifierTriggerHandlesShortTapCancellationAndLongHold() async throws {
        let harness = DictationHarness()
        harness.feature.settings.value.trigger = .holdModifier
        harness.feature.settings.value.modifierKey = .rightOption
        await harness.start()

        let gesture = Gesture.hold(.rightOption)
        #expect(harness.input.isSubscribed(to: gesture))

        // Another key joined (e.g. Option+E) -> holdCancelled discards silently.
        harness.input.send(.holdBegan, to: gesture)
        try await eventually { harness.model.phase == .recording }
        let cancelledSession = try #require(harness.speech.lastSession)
        harness.input.send(.holdCancelled, to: gesture)
        try await eventually { cancelledSession.cancelCount == 1 && harness.model.phase == .idle }
        #expect(try await harness.historyRecords().isEmpty)

        // Short accidental tap (100 ms) -> discarded.
        harness.input.send(.holdBegan, to: gesture)
        try await eventually { harness.model.phase == .recording }
        let shortSession = try #require(harness.speech.lastSession)
        harness.input.send(.holdEnded(.milliseconds(100)), to: gesture)
        try await eventually { shortSession.cancelCount == 1 && harness.model.phase == .idle }
        #expect(try await harness.historyRecords().isEmpty)

        // Real hold (600 ms) -> finishes and delivers.
        harness.input.send(.holdBegan, to: gesture)
        try await eventually { harness.model.phase == .recording }
        harness.input.send(.holdEnded(.milliseconds(600)), to: gesture)
        try await eventually { harness.model.phase == .idle }
        #expect(harness.model.lastTranscript == "Hello world")

        await harness.feature.stop()
    }

    @Test func doubleTapModifierTogglesRecording() async throws {
        let harness = DictationHarness()
        harness.feature.settings.value.trigger = .doubleTapModifier
        harness.feature.settings.value.modifierKey = .rightCommand
        await harness.start()

        let gesture = Gesture.doubleTap(.rightCommand)
        #expect(harness.input.isSubscribed(to: gesture))

        harness.input.send(.doubleTapped, to: gesture)
        try await eventually { harness.model.phase == .recording }
        harness.input.send(.doubleTapped, to: gesture)
        try await eventually { harness.model.phase == .idle }
        #expect(harness.model.lastTranscript == "Hello world")

        await harness.feature.stop()
    }

    @Test func pressWhileTranscribingSetsBusyWithoutStartingSecondRecording() async throws {
        let harness = DictationHarness()
        let heldSession = FakeRecordingSession(results: [.success("Done")], holdTranscribe: true)
        harness.speech.configure { $0.nextSession = heldSession }
        await harness.start()

        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        harness.model.stopRecording()
        try await eventually { harness.model.phase == .transcribing }

        // Pressing shortcut while transcribing marks busy and does not open a second recording.
        harness.model.handleShortcut(pressed: true)
        #expect(harness.model.pressedWhileFinishing == true)
        #expect(harness.speech.sessions.count == 1)

        heldSession.releaseTranscribe()
        try await eventually { harness.model.phase == .idle }
        #expect(harness.model.pressedWhileFinishing == false)

        await harness.feature.stop()
    }

    // MARK: Escape twice to cancel & custom cancel shortcut

    @Test func doubleEscapeCancelsRecordingWithinWindowAndDisarmsAfterTimeout() async throws {
        let harness = DictationHarness()
        harness.model.escapeConfirmation = .milliseconds(80)
        await harness.start()

        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        let session = try #require(harness.speech.lastSession)
        session.emit(.partial("Half a sentence"))
        try await eventually { harness.model.liveText == "Half a sentence" }

        #expect(harness.input.isSubscribed(to: .nextEscape))

        // First Escape arms cancel without cancelling yet, and re-arms `.nextEscape` for the second press.
        harness.input.send(.escape, to: .nextEscape)
        #expect(harness.model.escapeArmed == true)
        #expect(harness.model.phase == .recording)
        #expect(harness.input.isSubscribed(to: .nextEscape))
        #expect(harness.panel?.updates.last?.escapeArmed == true)

        // Wait past the 80 ms confirmation window -> disarms cleanly while still recording.
        try await eventually { harness.model.escapeArmed == false }
        #expect(harness.model.phase == .recording)
        #expect(harness.input.isSubscribed(to: .nextEscape))

        // Now press Escape twice quickly -> cancels with reason "escape".
        harness.input.send(.escape, to: .nextEscape)
        #expect(harness.model.escapeArmed == true)
        harness.input.send(.escape, to: .nextEscape)
        try await eventually { harness.model.phase == .idle && session.cancelCount == 1 }
        #expect(!harness.input.isSubscribed(to: .nextEscape))
        #expect(harness.panel?.isShown == false)

        let records = try await harness.historyRecords()
        #expect(records.count == 1)
        #expect(records[0].interruption == "escape")
        #expect(records[0].transcriptState == "partial")
        #expect(records[0].output == "Half a sentence")

        await harness.feature.stop()
    }

    @Test func doubleEscapeCancelsDuringTranscription() async throws {
        let harness = DictationHarness()
        let heldSession = FakeRecordingSession(results: [.success("Never delivered")], holdTranscribe: true)
        harness.speech.configure { $0.nextSession = heldSession }
        await harness.start()

        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        harness.model.stopRecording()
        try await eventually { harness.model.phase == .transcribing }

        harness.input.send(.escape, to: .nextEscape)
        #expect(harness.model.escapeArmed == true)
        harness.input.send(.escape, to: .nextEscape)
        try await eventually { harness.model.phase == .idle && heldSession.cancelCount == 1 }

        let records = try await harness.historyRecords()
        #expect(records.count == 1)
        #expect(records[0].interruption == "escape")
        #expect(records[0].transcriptState == "partial")
        // Never pasted into Notes:
        #expect(harness.pasteboard.system.menuPastes.isEmpty)

        await harness.feature.stop()
    }

    @Test func customCancelShortcutCancelsImmediatelyAndOnlyExistsWhileActive() async throws {
        let harness = DictationHarness()
        let cancelCombo = KeyCombo(keyCode: 7, modifiers: [.control, .option]) // ⌃⌥X
        harness.feature.settings.value.cancelShortcut = cancelCombo
        await harness.start()

        // Not registered while idle:
        #expect(harness.input.owner(of: cancelCombo) == nil)

        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        #expect(harness.input.owner(of: cancelCombo) == DictationFeature.cancelShortcutAction)

        // Single press cancels immediately with reason "cancelled":
        #expect(harness.input.press(cancelCombo))
        try await eventually { harness.model.phase == .idle }
        #expect(harness.input.owner(of: cancelCombo) == nil)

        let records = try await harness.historyRecords()
        #expect(records.count == 1)
        #expect(records[0].interruption == "cancelled")
        #expect(records[0].transcriptState == "partial")

        await harness.feature.stop()
    }
}
