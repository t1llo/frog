import Foundation
import FrogCore
import FrogInput
import Testing
@testable import ExplainFeature

@MainActor
@Suite(.serialized)
struct FeatureLifecycleTests {
    @Test func infoMatchesContract() {
        #expect(ExplainFeature.info.id == "explain")
        #expect(ExplainFeature.info.name == "Explain")
        #expect(ExplainFeature.info.symbol == "questionmark.bubble")
        #expect(ExplainFeature.info.group == .text)
        #expect(ExplainFeature.info.summary == "Ask about selected text")
    }

    @Test func initIsCheapAndRegistersNothingUntilStart() {
        let harness = ExplainHarness()
        #expect(harness.panels.isEmpty)
        #expect(harness.actions.actions.isEmpty)
        #expect(harness.input.registrations.isEmpty)
        #expect(harness.input.gestures.isEmpty)
    }

    @Test func registersActionsAndShortcutAndHandlesConflict() async throws {
        let combo = KeyCombo(keyCode: 14, modifiers: [.command, .option]) // ⌥⌘E
        let harness = ExplainHarness(selection: sampleSelection())
        harness.feature.settings.value.shortcut = combo

        await harness.start()

        #expect(harness.actions.action(ExplainFeature.selectionAction) != nil)
        #expect(harness.actions.action(ExplainFeature.askAction) != nil)
        #expect(harness.input.owner(of: combo) == ExplainFeature.selectionAction)
        #expect(harness.controller.shortcutProblem == nil)

        // Pressing the registered shortcut runs Explain
        #expect(harness.input.press(combo) == true)
        try await eventually { harness.controller.session?.phase == .done(truncated: false) }

        // Changing to a conflicting combo surfaces shortcutProblem
        let takenCombo = KeyCombo(keyCode: 15, modifiers: [.command, .option])
        harness.input.refusals[takenCombo] = .takenByAnotherApp
        harness.feature.settings.value.shortcut = takenCombo
        try await eventually { harness.controller.shortcutProblem != nil }
        #expect(harness.input.owner(of: combo) == nil)
        #expect(harness.controller.shortcutProblem == ShortcutError.takenByAnotherApp.description)

        // Clearing shortcut clears problem
        harness.feature.settings.value.shortcut = nil
        try await eventually { harness.controller.shortcutProblem == nil }

        await harness.stop()
    }

    @Test func stopCleansUpEverythingAndRestartWorksCleanly() async throws {
        let combo = KeyCombo(keyCode: 14, modifiers: [.command, .option])
        let harness = ExplainHarness(selection: sampleSelection())
        harness.feature.settings.value.shortcut = combo
        harness.languageModel.enqueue(.controlled)

        await harness.start()
        #expect(harness.panels.count == 1)
        let firstPanel = try #require(harness.currentPanel)

        // Start a streaming turn, then stop the feature mid-stream
        harness.controller.triggerExplain()
        try await eventually { harness.languageModel.activeStreamCount == 1 && harness.input.isSubscribed(to: .nextEscape) }

        await harness.stop()

        #expect(harness.languageModel.cancellationCount == 1)
        #expect(harness.actions.actions.isEmpty)
        #expect(harness.input.registrations.isEmpty)
        #expect(harness.input.gestures.isEmpty)
        #expect(firstPanel.tearDownCount == 1)
        #expect(!firstPanel.isShown)

        // Restart cleanly
        harness.languageModel.enqueue(.events([.text("Second lifecycle answer.")]))
        await harness.start()
        #expect(harness.panels.count == 2)
        #expect(harness.actions.actions.count == 2)
        #expect(harness.input.owner(of: combo) == ExplainFeature.selectionAction)

        #expect(harness.input.press(combo) == true)
        try await eventually { harness.controller.session?.turns.first?.answer == "Second lifecycle answer." }

        await harness.stop()
        #expect(harness.actions.actions.isEmpty)
        #expect(harness.input.registrations.isEmpty)
        #expect(harness.input.gestures.isEmpty)
    }

    @Test func accessingSettingsAndControllerWhileStoppedDoesNotCreatePanel() async throws {
        let harness = ExplainHarness(selection: sampleSelection())

        // Accessing settingsView() and controller before start() must not allocate any LiveExplainPanel.
        _ = harness.feature.settingsView()
        harness.controller.loadHistory()
        await harness.controller.waitForPendingWork()
        #expect(harness.panels.isEmpty)
        #expect(harness.controller.panel == nil)
        #expect(harness.controller.historyLoaded == true)

        await harness.start()
        #expect(harness.panels.count == 1)
        let firstPanel = try #require(harness.currentPanel)

        await harness.stop()
        #expect(firstPanel.tearDownCount == 1)
        #expect(harness.controller.panel == nil)

        // Accessing settingsView() and controller after stop() still must not allocate a panel.
        _ = harness.feature.settingsView()
        harness.controller.loadHistory()
        await harness.controller.waitForPendingWork()
        #expect(harness.panels.count == 1)
        #expect(harness.controller.panel == nil)
    }
}
