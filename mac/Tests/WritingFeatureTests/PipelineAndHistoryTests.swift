import Foundation
import FrogCore
import FrogInput
import FrogIntelligence
import FrogPasteboard
import FrogSelection
import FrogStorage
import Testing
@testable import WritingFeature

@MainActor
@Suite("Writing pipeline and history", .serialized)
struct PipelineAndHistoryTests {
    @Test func happyPathPrewarmsCapturesCompletesReplacesAndRecordsHistory() async throws {
        let harness = WritingHarness()
        await harness.start()

        let sample = FakeSelectionService.sample("Teh quick brown fox.")
        harness.selection.setCapture(.success(sample))
        harness.languageModel.setResolved(source: "Apple Intelligence", name: "Apple Intelligence")
        harness.languageModel.setResult(.success("The quick brown fox."))

        let outcome = await harness.feature.model.runRule(WritingRule.proofreadID)
        #expect(outcome == .done(rule: "Proofread", summary: "1 word changed"))

        // Prewarmed for .writing with rule's model ref.
        #expect(harness.languageModel.prewarmed.count == 1)
        #expect(harness.languageModel.prewarmed[0].use == .writing)

        // Captured with .standard options.
        #expect(harness.selection.captures == [.standard])

        // Model called with exact prompt, instructions, use, options.
        #expect(harness.languageModel.calls.count == 1)
        let call = try #require(harness.languageModel.calls.first)
        #expect(call.prompt == "Teh quick brown fox.")
        #expect(call.instructions.contains("Fix grammar"))
        #expect(call.use == .writing)
        #expect(call.options == .writing)

        // Selection replaced with model result.
        #expect(harness.selection.replacements.count == 1)
        #expect(harness.selection.replacements[0].text == "The quick brown fox.")

        // Indicator received working then done.
        #expect(harness.currentIndicator?.events == [
            .working("Proofread"),
            .done(rule: "Proofread", summary: "1 word changed"),
        ])

        // History persisted in RunHistoryStore.
        let store = try await harness.storage.runHistory()
        let saved = try await store.latest(limit: 10)
        #expect(saved.count == 1)
        let record = try #require(saved.first)
        #expect(record.category == "text")
        #expect(record.action == "Proofread")
        #expect(record.input == "Teh quick brown fox.")
        #expect(record.output == "The quick brown fox.")
        #expect(record.provider == "Apple Intelligence")
        #expect(record.model == "Apple Intelligence")
        #expect(record.interruption == nil)
        #expect(harness.feature.model.history.first?.id == record.id)

        await harness.stop()
    }

    @Test func copyOutputRuleCopiesWithoutReplacing() async throws {
        let harness = WritingHarness()
        let copyRule = WritingRule(
            name: "Summarize",
            instructions: "Summarize concisely.",
            output: .copy,
            model: .local(id: "qwen-2b")
        )
        harness.feature.model.saveRule(copyRule)
        await harness.start()

        harness.selection.setCapture(.success(FakeSelectionService.sample("Long paragraph here.")))
        harness.languageModel.setResult(.success("Short summary."))

        let outcome = await harness.feature.model.runRule(copyRule.id)
        #expect(outcome == .done(rule: "Summarize", summary: "Copied"))
        #expect(harness.selection.replacements.isEmpty)
        #expect(harness.pasteboardText() == "Short summary.")
        #expect(harness.languageModel.calls.first?.model == .local(id: "qwen-2b"))

        let store = try await harness.storage.runHistory()
        let record = try #require(try await store.latest().first)
        #expect(record.model == "qwen-2b")
        #expect(record.provider == "On this Mac")

        await harness.stop()
    }

    @Test func escapeCancelsRunningCompletionAndRecordsInterruption() async throws {
        let harness = WritingHarness()
        await harness.start()

        harness.selection.setCapture(.success(FakeSelectionService.sample("Cancel me please.")))
        harness.languageModel.setHandler { _ in
            try await Task.sleep(for: .seconds(10))
            return "Should never finish"
        }

        let task = harness.feature.model.startRule(WritingRule.proofreadID)
        try await eventually {
            harness.feature.model.isProcessing && harness.input.isSubscribed(to: .nextEscape)
        }

        harness.input.send(.escape, to: .nextEscape)
        let outcome = await task.value

        #expect(outcome == .cancelled(rule: "Proofread"))
        #expect(!harness.feature.model.isProcessing)
        #expect(harness.selection.replacements.isEmpty)
        #expect(harness.currentIndicator?.events.contains(.cancelled("Proofread")) == true)

        let store = try await harness.storage.runHistory()
        let record = try #require(try await store.latest().first)
        #expect(record.category == "text")
        #expect(record.action == "Proofread")
        #expect(record.input == "Cancel me please.")
        #expect(record.output == "")
        #expect(record.interruption == "escape")

        await harness.stop()
    }

    @Test func replaceFailuresPreserveRewriteOnClipboardAndHistory() async throws {
        let failures: [SelectionError] = [.notEditable, .selectionChanged, .replaceUnverified]
        for error in failures {
            let harness = WritingHarness()
            await harness.start()

            harness.selection.setCapture(.success(FakeSelectionService.sample("Read only text.", editable: .readOnly)))
            harness.selection.setReplace(.failure(error))
            harness.languageModel.setResult(.success("Rewritten safely for \(error)."))

            let outcome = await harness.feature.model.runRule(WritingRule.proofreadID)
            #expect(outcome == .failed(rule: "Proofread", message: error.localizedDescription))
            #expect(harness.feature.model.lastResult == "Rewritten safely for \(error).")
            #expect(harness.pasteboardText() == "Rewritten safely for \(error).")

            let store = try await harness.storage.runHistory()
            let record = try #require(try await store.latest().first)
            #expect(record.output == "Rewritten safely for \(error).")

            await harness.stop()
        }
    }

    @Test func captureFailureAndEmptyResultReportCleanErrors() async throws {
        let harness = WritingHarness()
        await harness.start()

        harness.selection.setCapture(.failure(.secureField))
        let secureOutcome = await harness.feature.model.runRule(WritingRule.proofreadID)
        #expect(secureOutcome == .failed(rule: "Proofread", message: SelectionError.secureField.localizedDescription))
        #expect(harness.languageModel.calls.isEmpty)

        harness.selection.setCapture(.success(FakeSelectionService.sample("Some text.")))
        harness.languageModel.setResult(.success("   \n  "))
        let emptyOutcome = await harness.feature.model.runRule(WritingRule.proofreadID)
        #expect(emptyOutcome == .failed(rule: "Proofread", message: WritingError.emptyResult.localizedDescription))
        #expect(harness.selection.replacements.isEmpty)

        await harness.stop()
    }

    @Test func disabledOrMissingRulesFailFast() async {
        let harness = WritingHarness()
        harness.feature.model.setRuleEnabled(false, id: WritingRule.proofreadID)
        await harness.start()

        let disabled = await harness.feature.model.runRule(WritingRule.proofreadID)
        #expect(disabled == .failed(rule: "Proofread", message: WritingError.ruleDisabled("Proofread").localizedDescription))

        let missing = await harness.feature.model.runRule(UUID())
        #expect(missing == .failed(rule: nil, message: WritingError.ruleNotFound.localizedDescription))

        await harness.stop()
    }

    @Test func tryRuleDoesNotTouchSelectionOrClipboard() async throws {
        let harness = WritingHarness()
        await harness.start()

        harness.languageModel.setResult(.success("Polished text."))
        let rule = try #require(harness.feature.model.rule(id: WritingRule.polishEmailID))
        let result = try await harness.feature.model.tryRule(rule, text: "Draft email.")
        #expect(result == "Polished text.")
        #expect(harness.selection.captures.isEmpty)
        #expect(harness.selection.replacements.isEmpty)
        #expect(harness.pasteboardText() == nil)

        await harness.stop()
    }

    @Test func historyRefreshDeleteAndClearOnlyAffectTextCategory() async throws {
        let harness = WritingHarness()
        let store = try await harness.storage.runHistory()

        let writingOne = RunRecord(category: "text", action: "Proofread", input: "in1", output: "out1")
        let writingTwo = RunRecord(category: "text", action: "Translate", input: "in2", output: "out2")
        let audioRun = RunRecord(category: "audio", action: "Dictation", input: "", output: "spoken words")
        try await store.save(writingOne)
        try await store.save(writingTwo)
        try await store.save(audioRun)

        await harness.feature.model.refreshHistory()
        #expect(Set(harness.feature.model.history.map(\.id)) == Set([writingOne.id, writingTwo.id]))

        harness.feature.model.copyHistoryOutput(writingOne)
        try await eventually { harness.pasteboardText() == "out1" }

        await harness.feature.model.deleteHistory(id: writingOne.id)
        #expect(harness.feature.model.history.map(\.id) == [writingTwo.id])
        #expect(try await store.record(id: writingOne.id) == nil)

        await harness.feature.model.clearHistory()
        #expect(harness.feature.model.history.isEmpty)
        // Dictation history is untouched.
        #expect(try await store.record(id: audioRun.id) != nil)
        #expect(try await store.count() == 1)
    }

    @Test func concurrentRunReturnsBusyWithoutDisruptingActiveRun() async throws {
        let harness = WritingHarness()
        await harness.start()

        harness.selection.setCapture(.success(FakeSelectionService.sample("First text.")))
        harness.languageModel.setHandler { _ in
            try await Task.sleep(for: .milliseconds(120))
            return "First revised."
        }

        let first = harness.feature.model.startRule(WritingRule.proofreadID)
        try await eventually { harness.feature.model.isProcessing }

        let second = await harness.feature.model.runRule(WritingRule.spellingID)
        #expect(second == .failed(rule: "Spelling only", message: WritingError.busy.localizedDescription))

        let firstOutcome = await first.value
        #expect(firstOutcome == .done(rule: "Proofread", summary: "1 word changed"))
        #expect(harness.selection.replacements.count == 1)
        #expect(harness.selection.replacements[0].text == "First revised.")

        await harness.stop()
    }

    @Test func disablingHistoryAndIndicatorSkipsBoth() async throws {
        let harness = WritingHarness()
        harness.feature.settings.value.recordHistory = false
        harness.feature.settings.value.showIndicator = false
        await harness.start()

        harness.selection.setCapture(.success(FakeSelectionService.sample("Original text.")))
        harness.languageModel.setResult(.success("Updated text."))

        let outcome = await harness.feature.model.runRule(WritingRule.proofreadID)
        #expect(outcome == .done(rule: "Proofread", summary: "1 word changed"))
        #expect(harness.feature.model.history.isEmpty)
        let store = try await harness.storage.runHistory()
        #expect(try await store.count() == 0)
        // Indicator never showed working or done.
        #expect(harness.currentIndicator?.events.allSatisfy { $0 == .hide } == true)

        await harness.stop()
    }

    @Test func startRuleWhileBusyPreservesActiveTaskAndWorkingIndicator() async throws {
        let harness = WritingHarness()
        await harness.start()

        harness.selection.setCapture(.success(FakeSelectionService.sample("First text.")))
        harness.languageModel.setHandler { _ in
            try await Task.sleep(for: .seconds(10))
            return "Never returned"
        }

        let first = harness.feature.model.startRule(WritingRule.proofreadID)
        try await eventually { harness.feature.model.isProcessing && harness.input.isSubscribed(to: .nextEscape) }

        // Triggering a second startRule while busy must NOT overwrite activeTask or clobber the working indicator.
        let busyTask = harness.feature.model.startRule(WritingRule.spellingID)
        let busyOutcome = await busyTask.value
        #expect(busyOutcome == .failed(rule: "Spelling only", message: WritingError.busy.localizedDescription))
        #expect(harness.currentIndicator?.events == [.working("Proofread")])

        // Escape must still cancel the original active run cleanly.
        harness.input.send(.escape, to: .nextEscape)
        let firstOutcome = await first.value
        #expect(firstOutcome == .cancelled(rule: "Proofread"))
        #expect(!harness.feature.model.isProcessing)

        await harness.stop()
    }

    @Test func subsequentFailureClearsStaleLastResultAndHistoryUsesCategorySQL() async throws {
        let harness = WritingHarness()
        await harness.start()

        // 1. Run 1 succeeds -> sets lastResult.
        harness.selection.setCapture(.success(FakeSelectionService.sample("Original.")))
        harness.languageModel.setResult(.success("Rewritten once."))
        let first = await harness.feature.model.runRule(WritingRule.proofreadID)
        #expect(first == .done(rule: "Proofread", summary: "2 words changed"))
        #expect(harness.feature.model.lastResult == "Rewritten once.")

        // 2. Run 2 fails at capture -> must clear stale lastResult so failure banner doesn't offer old text.
        harness.selection.setCapture(.failure(.secureField))
        let second = await harness.feature.model.runRule(WritingRule.proofreadID)
        #expect(second.isFailure)
        #expect(harness.feature.model.lastResult == nil)

        // 3. Category SQL queries find "text" runs even behind >100 "audio" runs and clear only "text".
        let store = try await harness.storage.runHistory()
        for i in 0..<120 {
            try await store.save(RunRecord(category: "audio", action: "Dictation", input: "0:01", output: "spoken \(i)"))
        }
        await harness.feature.model.refreshHistory()
        #expect(harness.feature.model.history.count == 1)
        #expect(harness.feature.model.history[0].output == "Rewritten once.")

        await harness.feature.model.clearHistory()
        #expect(try await store.latest(category: "text", limit: 10).isEmpty)
        #expect(try await store.latest(category: "audio", limit: 200).count == 120)

        await harness.stop()
    }
}
