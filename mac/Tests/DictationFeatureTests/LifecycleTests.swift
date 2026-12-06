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
}
