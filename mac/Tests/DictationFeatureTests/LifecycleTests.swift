import Foundation
import FrogCore
import FrogInput
import FrogIntelligence
import Testing
@testable import DictationFeature

@MainActor
@Suite(.serialized)
struct LifecycleTests {
    @Test func featureInfoMatchesContract() {
        #expect(DictationFeature.info.id == "dictation")
        #expect(DictationFeature.info.name == "Dictation")
        #expect(DictationFeature.info.symbol == "waveform")
        #expect(DictationFeature.info.group == .text)
        #expect(DictationFeature.info.summary == "Speak instead of typing")
    }

    @Test func startStopStartCancelsActiveRecordingAndReleasesEverything() async throws {
        let harness = DictationHarness()
        await harness.start()

        // Actions and default shortcut registered, panel prebuilt.
        #expect(harness.actions.action(DictationFeature.toggleAction) != nil)
        #expect(harness.actions.action(DictationFeature.startAction) != nil)
        #expect(harness.actions.action(DictationFeature.stopAction) != nil)
        #expect(harness.actions.action(DictationFeature.cancelAction) != nil)
        #expect(harness.input.owner(of: DictationSettings.defaultShortcut) == DictationFeature.toggleAction)
        let firstPanel = try #require(harness.panel)

        // Start a recording and leave it open.
        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        let activeSession = try #require(harness.speech.lastSession)
        #expect(activeSession.isMicOpen == true)
        #expect(harness.input.isSubscribed(to: .nextEscape))

        // Stop the feature: active recording is cancelled, mic closed, panel torn down, inputs & actions gone.
        await harness.feature.stop()
        #expect(activeSession.isMicOpen == false)
        #expect(activeSession.cancelCount == 1)
        #expect(harness.model.phase == .idle)
        #expect(harness.input.registrations.isEmpty)
        #expect(harness.input.gestures.isEmpty)
        #expect(harness.actions.actions.isEmpty)
        #expect(firstPanel.tearDownCount == 1)
        #expect(firstPanel.isShown == false)

        // Start again: everything comes back cleanly and works end-to-end.
        await harness.start()
        #expect(harness.actions.action(DictationFeature.toggleAction) != nil)
        #expect(harness.input.owner(of: DictationSettings.defaultShortcut) == DictationFeature.toggleAction)
        #expect(harness.panels.count == 2)

        try await harness.actions.run(DictationFeature.startAction, ActionInput(source: .commandBar))
        try await eventually { harness.model.phase == .recording }
        try await harness.actions.run(DictationFeature.stopAction, ActionInput(source: .commandBar))
        try await eventually { harness.model.phase == .idle }
        #expect(harness.model.lastTranscript == "Hello world")

        await harness.feature.stop()
    }

    @Test func changingTriggerSettingsReRegistersLive() async throws {
        let harness = DictationHarness()
        await harness.start()
        #expect(harness.input.owner(of: DictationSettings.defaultShortcut) == DictationFeature.toggleAction)

        // Switch from shortcut to Fn hold modifier.
        harness.feature.settings.value.trigger = .holdModifier
        harness.feature.settings.value.modifierKey = .function
        try await eventually {
            harness.input.owner(of: DictationSettings.defaultShortcut) == nil &&
            harness.input.isSubscribed(to: .hold(.function))
        }

        // Switch to double-tap Right Option.
        harness.feature.settings.value.trigger = .doubleTapModifier
        harness.feature.settings.value.modifierKey = .rightOption
        try await eventually {
            !harness.input.isSubscribed(to: .hold(.function)) &&
            harness.input.isSubscribed(to: .doubleTap(.rightOption))
        }

        // Switch back to shortcut with a conflicting combo -> surfaces shortcutProblem.
        let conflict = KeyCombo(keyCode: 12, modifiers: [.command, .option])
        harness.input.refusals[conflict] = .takenByAnotherApp
        harness.feature.settings.value.shortcut = conflict
        harness.feature.settings.value.trigger = .shortcut
        try await eventually { harness.model.shortcutProblem != nil }
        #expect(!harness.input.isSubscribed(to: .doubleTap(.rightOption)))

        await harness.feature.stop()
    }

    @Test func shutdownAwaitsInFlightStartRecordingAndAllPendingSessionCancels() async throws {
        let harness = DictationHarness()
        await harness.start()

        // Create two cancelled sessions with delayed cancel() so both remain in flight concurrently.
        let session1 = FakeRecordingSession()
        session1.setCancelDelay(.milliseconds(60))
        let session2 = FakeRecordingSession()
        session2.setCancelDelay(.milliseconds(60))

        harness.speech.configure { $0.nextSession = session1 }
        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        harness.model.discardSession()

        harness.speech.configure { $0.nextSession = session2 }
        harness.model.startSession()
        try await eventually { harness.model.phase == .recording }
        harness.model.discardSession()

        // Now start a third session whose startRecording() cannot be interrupted until its delay finishes,
        // then call stop()/shutdown() while it is still in flight.
        let session3 = FakeRecordingSession()
        harness.speech.configure {
            $0.uninterruptibleStartDelay = .milliseconds(80)
            $0.nextSession = session3
        }
        harness.model.startSession()
        try await eventually { harness.model.phase == .preparing && harness.speech.startOptions.count == 3 }

        await harness.feature.stop()

        // By the time stop() returns, ALL three sessions must have completed cancellation and closed their mics.
        #expect(session1.cancelCompleted == 1)
        #expect(session2.cancelCompleted == 1)
        #expect(session3.cancelCompleted == 1)
        #expect(session3.isMicOpen == false)
    }
}
