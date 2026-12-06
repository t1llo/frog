import CoreGraphics
import Foundation
import FrogCore
import FrogInput
import FrogIntelligence
import FrogSelection
import Testing
@testable import WritingFeature

@MainActor
@Suite("Writing feature, selection bubble, actions, and lifecycle", .serialized)
struct FeatureAndBubbleTests {
    @Test func selectionBubbleStaysOffUntilEnabledAndRespondsToChanges() async throws {
        let harness = WritingHarness()
        await harness.start()

        // Off by default: zero watchers open.
        #expect(harness.selection.watcherCount == 0)

        // Enable selection bubble.
        harness.feature.settings.value.bubble.enabled = true
        try await eventually { harness.selection.watcherCount == 1 }
        #expect(harness.selection.watchOptions.last?.maxCharacters == 4_000)

        // Short / punctuation-only text does not show bubble.
        harness.selection.send(.selected(FakeSelectionService.sample("a")))
        harness.selection.send(.selected(FakeSelectionService.sample("...")))
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.currentBubble?.isVisible == false)

        // Excluded app does not show bubble.
        let excluded = FakeSelectionService.sample("Secret password text", bundleID: "com.1password.1password")
        harness.selection.send(.selected(excluded))
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.currentBubble?.isVisible == false)

        // Valid editable selection shows bubble at bubbleAnchor with overflow into `more`.
        let valid = FakeSelectionService.sample("This is a sentence to proofread.")
        harness.selection.send(.selected(valid))
        try await eventually { harness.currentBubble?.isVisible == true }
        let show = try #require(harness.currentBubble?.shows.last)
        #expect(show.anchor == valid.bubbleAnchor)
        // 5 default rules -> 3 visible + 2 more (visibleLimit = 4).
        #expect(show.visible.count == 3)
        #expect(show.more.count == 2)

        // Escape dismisses bubble and suppresses re-showing the same fingerprint.
        harness.input.send(.escape, to: .nextEscape)
        #expect(harness.currentBubble?.isVisible == false)
        #expect(harness.feature.model.dismissedFingerprint == valid.fingerprint)

        harness.selection.send(.selected(valid))
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.currentBubble?.isVisible == false)

        // `.cleared` resets dismissal and hides.
        harness.selection.send(.cleared)
        try await eventually { harness.feature.model.dismissedFingerprint == nil }

        // Clicking a rule in the bubble runs it against the selection directly.
        let fresh = FakeSelectionService.sample("Fix teh typo.")
        harness.languageModel.setResult(.success("Fix the typo."))
        harness.selection.send(.selected(fresh))
        try await eventually { harness.currentBubble?.isVisible == true }

        harness.currentBubble?.clickItem(WritingRule.proofreadID)
        try await eventually { harness.selection.replacements.count == 1 }
        #expect(harness.selection.replacements[0].text == "Fix the typo.")
        #expect(harness.currentBubble?.isVisible == false)

        // Disabling bubble cancels the selection watcher stream.
        harness.feature.settings.value.bubble.enabled = false
        try await eventually { harness.selection.watcherCount == 0 }

        await harness.stop()
    }

    @Test func readOnlySelectionShowsOnlyCopyRulesInBubble() async throws {
        let harness = WritingHarness()
        let copyRule = WritingRule(name: "Copy summary", instructions: "Summarize.", output: .copy)
        harness.feature.model.saveRule(copyRule)
        harness.feature.settings.value.bubble.enabled = true
        await harness.start()

        try await eventually { harness.selection.watcherCount == 1 }
        let readOnly = FakeSelectionService.sample("Read-only article paragraph.", editable: .readOnly)
        harness.selection.send(.selected(readOnly))
        try await eventually { harness.currentBubble?.isVisible == true }

        let show = try #require(harness.currentBubble?.shows.last)
        #expect(show.visible.map(\.id) == [copyRule.id])
        #expect(show.more.isEmpty)

        await harness.stop()
    }

    @Test func actionsAndShortcutsSyncWhenRulesChangeAndReportConflicts() async throws {
        let harness = WritingHarness()
        await harness.start()

        // 5 default rules + 1 toggleBubble action.
        #expect(harness.actions.actions.count == 6)
        #expect(harness.input.registrations.count == 5)
        #expect(harness.feature.model.shortcutIssues.isEmpty)

        // Running a rule via ActionRegistry works end-to-end.
        let proofreadID = WritingRule.defaults[0].actionID
        harness.selection.setCapture(.success(FakeSelectionService.sample("Hello wrld.")))
        harness.languageModel.setResult(.success("Hello world."))
        try await harness.actions.run(proofreadID, ActionInput(source: .commandBar))
        #expect(harness.selection.replacements.last?.text == "Hello world.")

        // Running toggleBubble action toggles bubble.enabled.
        #expect(harness.feature.settings.value.bubble.enabled == false)
        try await harness.actions.run(WritingFeature.toggleBubbleAction, ActionInput(source: .commandBar))
        #expect(harness.feature.settings.value.bubble.enabled == true)
        try await eventually { harness.selection.watcherCount == 1 }

        // Shortcut conflict between two rules reports an issue on the second rule.
        let sharedCombo = try #require(WritingRule.defaults[0].shortcut)
        let conflicting = WritingRule(
            name: "Duplicate shortcut",
            instructions: "Rewrite.",
            shortcut: sharedCombo,
            showsInCommandBar: false
        )
        harness.feature.model.saveRule(conflicting)
        try await eventually { harness.feature.model.shortcutIssues[conflicting.id] != nil }
        let action = try #require(harness.actions.action(conflicting.actionID))
        #expect(action.surfaces == [.shortcut])

        // Resolving the conflict clears the issue.
        let freeCombo = KeyCombo(keyCode: 0x09, modifiers: [.control, .shift]) // Ctrl+Shift+V
        harness.feature.model.setRuleShortcut(freeCombo, id: conflicting.id)
        try await eventually { harness.feature.model.shortcutIssues.isEmpty }
        #expect(harness.input.owner(of: freeCombo) == conflicting.actionID)

        // Disabling a rule removes its action and shortcut.
        harness.feature.model.setRuleEnabled(false, id: conflicting.id)
        try await eventually { harness.actions.action(conflicting.actionID) == nil }
        #expect(harness.input.owner(of: freeCombo) == nil)

        // Pressing a registered shortcut triggers the rule.
        harness.selection.setCapture(.success(FakeSelectionService.sample("Shortct text.")))
        harness.languageModel.setResult(.success("Shortcut text."))
        #expect(harness.input.press(sharedCombo))
        try await eventually { harness.selection.replacements.last?.text == "Shortcut text." }

        await harness.stop()
    }

    @Test func repeatedStartStopCyclesLeaveNothingRunning() async throws {
        let harness = WritingHarness()
        harness.feature.settings.value.bubble.enabled = true

        for _ in 0..<3 {
            await harness.start()
            try await eventually { harness.selection.watcherCount == 1 }
            #expect(harness.input.registrations.count == 5)
            #expect(harness.actions.actions.count == 6)

            await harness.stop()
            try await eventually { harness.selection.watcherCount == 0 }
            #expect(harness.input.registrations.isEmpty)
            #expect(harness.input.gestures.isEmpty)
            #expect(harness.actions.actions.isEmpty)
            #expect(harness.feature.bubble == nil)
            #expect(harness.feature.indicator == nil)
        }

        // Every created panel was torn down.
        #expect(harness.allBubbles.count == 3)
        #expect(harness.allBubbles.allSatisfy { $0.tearDownCount == 1 })
        #expect(harness.allIndicators.count == 3)
        #expect(harness.allIndicators.allSatisfy { $0.tearDownCount == 1 })
    }

    @Test func stopCancelsInFlightRunAndExternalShortcutRefusalsAreReported() async throws {
        let harness = WritingHarness()
        let takenCombo = try #require(WritingRule.defaults[0].shortcut)
        harness.input.refusals[takenCombo] = .takenByAnotherApp
        await harness.start()

        #expect(harness.feature.model.shortcutIssues[WritingRule.proofreadID] == ShortcutError.takenByAnotherApp.description)
        // Other 4 rules still registered cleanly.
        #expect(harness.input.registrations.count == 4)

        harness.selection.setCapture(.success(FakeSelectionService.sample("In flight text.")))
        harness.languageModel.setHandler { _ in
            try await Task.sleep(for: .seconds(10))
            return "Never returned"
        }

        let runTask = harness.feature.model.startRule(WritingRule.spellingID)
        try await eventually { harness.feature.model.isProcessing }

        await harness.stop()
        let outcome = await runTask.value
        #expect(outcome == .cancelled(rule: "Spelling only"))
        #expect(!harness.feature.model.isProcessing)
        #expect(harness.input.registrations.isEmpty)
        #expect(harness.input.gestures.isEmpty)
    }

    @Test func commandBarRunCancelsCleanlyOnEscapeAndStop() async throws {
        let harness = WritingHarness()
        await harness.start()

        let proofreadAction = WritingRule.defaults[0].actionID
        harness.selection.setCapture(.success(FakeSelectionService.sample("Slow command bar text.")))
        harness.languageModel.setHandler { _ in
            try await Task.sleep(for: .seconds(10))
            return "Should be cancelled"
        }

        // 1. Escape cancels a Command Bar run.
        let run1 = Task {
            try await harness.actions.run(proofreadAction, ActionInput(source: .commandBar))
        }
        try await eventually {
            harness.feature.model.isProcessing && harness.input.isSubscribed(to: .nextEscape)
        }
        harness.input.send(.escape, to: .nextEscape)
        try await run1.value
        #expect(harness.feature.model.lastOutcome == .cancelled(rule: "Proofread"))
        #expect(!harness.feature.model.isProcessing)

        // 2. stop() cancels and awaits a Command Bar run before returning, allowing a clean restart.
        let run2 = Task {
            try await harness.actions.run(proofreadAction, ActionInput(source: .commandBar))
        }
        try await eventually { harness.feature.model.isProcessing }
        await harness.stop()
        #expect(!harness.feature.model.isProcessing)
        #expect(harness.feature.model.lastResult == nil)
        try await run2.value

        await harness.start()
        harness.languageModel.setResult(.success("Clean after restart."))
        try await harness.actions.run(proofreadAction, ActionInput(source: .commandBar))
        #expect(harness.selection.replacements.last?.text == "Clean after restart.")

        await harness.stop()
    }

    @Test func editRulesFromBubbleClearsEscapeSubscriptionAndBubbleSelection() async throws {
        let harness = WritingHarness()
        harness.feature.settings.value.bubble.enabled = true
        await harness.start()

        try await eventually { harness.selection.watcherCount == 1 }
        let sample = FakeSelectionService.sample("Highlight this text.")
        harness.selection.send(.selected(sample))
        try await eventually { harness.currentBubble?.isVisible == true }

        #expect(harness.input.isSubscribed(to: .nextEscape))
        #expect(harness.feature.model.currentBubbleSelection != nil)

        // Clicking "Edit rules" in the bubble must clean up both .nextEscape and currentBubbleSelection.
        harness.currentBubble?.onEditRules?()
        #expect(harness.currentBubble?.isVisible == false)
        #expect(!harness.input.isSubscribed(to: .nextEscape))
        #expect(harness.feature.model.currentBubbleSelection == nil)

        await harness.stop()
    }
}
