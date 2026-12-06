import CoreGraphics
import Foundation
import FrogCore
import FrogInput
import FrogIntelligence
import FrogPasteboard
import FrogSelection
import FrogStorage
import Testing
@testable import ExplainFeature

@MainActor
@Suite(.serialized)
struct StreamingAndHistoryTests {
    @Test func prewarmsCapturesBeforeShowingStreamsAndPersistsHistoryWithoutSendingAddress() async throws {
        let sample = sampleSelection(
            text: "idempotent",
            context: "HTTP PUT is idempotent.",
            appName: "Safari",
            address: "https://secret.internal/private/doc?token=xyz",
            bounds: CGRect(x: 240, y: 520, width: 88, height: 18)
        )
        let harness = ExplainHarness(selection: sample)
        harness.languageModel.enqueue(.controlled)
        await harness.start()

        harness.controller.triggerExplain()
        try await eventually { harness.currentPanel?.isShown == true && harness.languageModel.activeStreamCount == 1 }

        // Model was prewarmed for .explain
        #expect(harness.languageModel.prewarmCalls.count == 1)
        #expect(harness.languageModel.prewarmCalls.first?.use == .explain)

        // Selection was captured with includeContext BEFORE showing the panel
        #expect(harness.selection.captures == [CaptureOptions(includeContext: true)])
        #expect(harness.currentPanel?.shows.first?.captureCountAtShow == 1)
        #expect(harness.currentPanel?.shows.first?.anchor == sample.bounds)

        // Verify prompt contents & strict privacy (address NEVER leaves Mac)
        let streamCall = try #require(harness.languageModel.streamCalls.first)
        #expect(streamCall.use == .explain)
        #expect(streamCall.options == .answer)
        #expect(streamCall.messages.count == 1)
        #expect(streamCall.messages[0].text.contains("idempotent"))
        #expect(streamCall.messages[0].text.contains("HTTP PUT is idempotent."))
        #expect(streamCall.messages[0].text.contains("App: Safari"))
        #expect(!streamCall.messages[0].text.contains("secret.internal"))
        #expect(!streamCall.messages[0].text.contains("token=xyz"))

        // Stream loading -> thinking -> raw think tags -> text deltas
        harness.languageModel.yieldToLatest(.loading("Qwen3.5 2B"))
        try await eventually { harness.controller.session?.phase == .loading("Qwen3.5 2B") }

        harness.languageModel.yieldToLatest(.text("<think>internal"))
        try await eventually { harness.controller.session?.phase == .thinking }

        harness.languageModel.yieldToLatest(.text("</think>Calling it repeatedly "))
        harness.languageModel.yieldToLatest(.text("gives the same result."))
        try await eventually { harness.controller.session?.partial == "Calling it repeatedly gives the same result." }
        #expect(harness.controller.session?.phase == .streaming)

        harness.languageModel.finishLatest()
        try await eventually { harness.controller.session?.phase == .done(truncated: false) }
        await harness.controller.waitForPendingWork()

        #expect(harness.controller.session?.turns == [
            AnswerTurn(question: "", answer: "Calling it repeatedly gives the same result.")
        ])

        // Saved to RunHistoryStore with category "explain" and local-only source in details JSON
        let store = try await harness.storage.runHistory()
        let records = try await store.latest(limit: 10)
        #expect(records.count == 1)
        let saved = try #require(records.first)
        #expect(saved.category == "explain")
        #expect(saved.input == "idempotent")
        #expect(saved.output == "Calling it repeatedly gives the same result.")
        let item = try #require(ExplainHistoryItem(record: saved))
        #expect(item.details.application == "Safari")
        #expect(item.details.context == "HTTP PUT is idempotent.")
        #expect(item.details.source == "https://secret.internal/private/doc?token=xyz")
        #expect(item.details.followUps.isEmpty)

        await harness.stop()
    }

    @Test func truncatedStreamKeepsTextNotesTruncationAndRecordsIt() async throws {
        let harness = ExplainHarness(selection: sampleSelection())
        harness.languageModel.enqueue(.events([
            .text("First part of the answer"),
            .truncated,
        ]))
        await harness.start()

        harness.controller.triggerExplain()
        try await eventually { harness.controller.session?.phase == .done(truncated: true) }
        await harness.controller.waitForPendingWork()

        #expect(harness.controller.session?.turns.first?.answer == "First part of the answer")
        #expect(harness.controller.session?.statusLine == AnswerSession.reachedLimit)

        let records = try await harness.storage.runHistory().latest(limit: 5)
        let saved = try #require(records.first)
        #expect(saved.interruption == "truncated")
        #expect(ExplainHistoryItem(record: saved)?.details.truncated == true)

        await harness.stop()
    }

    @Test func streamErrorOffersRetryAndSucceedsOnRetry() async throws {
        let harness = ExplainHarness(selection: sampleSelection())
        harness.languageModel.enqueue(.fail(IntelligenceError("Network timed out.", transient: true)))
        harness.languageModel.enqueue(.events([.text("Recovered answer.")]))
        await harness.start()

        harness.controller.triggerExplain()
        try await eventually { harness.controller.session?.phase == .failed("Network timed out.") }
        #expect(harness.controller.recovery == .retry)

        harness.controller.retry()
        try await eventually { harness.controller.session?.phase == .done(truncated: false) }
        #expect(harness.controller.session?.turns.first?.answer == "Recovered answer.")
        #expect(harness.controller.recovery == nil)
        #expect(harness.languageModel.streamCalls.count == 2)

        await harness.stop()
    }

    @Test func midStreamCancellationViaStopAndEscapeKeepsPartialText() async throws {
        let harness = ExplainHarness(selection: sampleSelection())
        harness.languageModel.enqueue(.controlled)
        await harness.start()

        harness.controller.triggerExplain()
        try await eventually { harness.languageModel.activeStreamCount == 1 }
        harness.languageModel.yieldToLatest(.text("Halfway through"))
        try await eventually { harness.controller.session?.partial == "Halfway through" }

        // First Escape while streaming stops the stream and keeps the panel open with partial text
        harness.input.send(.escape, to: .nextEscape)
        try await eventually { harness.controller.session?.phase == .stopped }
        #expect(harness.controller.session?.partial == "Halfway through")
        #expect(harness.controller.recovery == .retry)
        #expect(harness.currentPanel?.isShown == true)
        #expect(harness.languageModel.cancellationCount == 1)

        // Second Escape closes the unpinned panel
        harness.input.send(.escape, to: .nextEscape)
        #expect(harness.currentPanel?.isShown == false)
        #expect(harness.controller.session == nil)

        await harness.stop()
    }

    @Test func closingPanelMidStreamCancelsStream() async throws {
        let harness = ExplainHarness(selection: sampleSelection())
        harness.languageModel.enqueue(.controlled)
        await harness.start()

        harness.controller.triggerExplain()
        try await eventually { harness.languageModel.activeStreamCount == 1 }

        harness.controller.close()
        try await eventually { harness.languageModel.cancellationCount == 1 }
        #expect(harness.currentPanel?.isShown == false)

        await harness.stop()
    }

    @Test func followUpTurnsAppendMessagesAndUpdateSameRunHistoryRecord() async throws {
        let harness = ExplainHarness(selection: sampleSelection(text: "closure"))
        harness.languageModel.enqueue(.events([.text("A function that captures variables from its surrounding scope.")]))
        harness.languageModel.enqueue(.events([.text("For example, `{ x + offset }` captures `offset`.")]))
        await harness.start()

        harness.controller.triggerExplain()
        try await eventually { harness.controller.session?.phase == .done(truncated: false) }
        await harness.controller.waitForPendingWork()

        let firstEntryID = try #require(harness.controller.session?.historyEntryID)

        // Ask follow-up
        let problem = harness.controller.ask("Give an example")
        #expect(problem == nil)
        try await eventually { harness.controller.session?.turns.count == 2 && harness.controller.session?.phase == .done(truncated: false) }
        await harness.controller.waitForPendingWork()

        // Second stream received full multi-turn conversation
        #expect(harness.languageModel.streamCalls.count == 2)
        let secondCall = harness.languageModel.streamCalls[1]
        #expect(secondCall.messages.count == 3)
        #expect(secondCall.messages[0].role == .user)
        #expect(secondCall.messages[1] == .assistant("A function that captures variables from its surrounding scope."))
        #expect(secondCall.messages[2] == .user("Give an example"))

        // Same RunHistoryStore record updated in place with follow-up turn
        let store = try await harness.storage.runHistory()
        let records = try await store.latest(limit: 10)
        #expect(records.count == 1)
        #expect(records[0].id == firstEntryID)
        let item = try #require(ExplainHistoryItem(record: records[0]))
        #expect(item.details.followUps == [
            AnswerTurn(question: "Give an example", answer: "For example, `{ x + offset }` captures `offset`.")
        ])

        await harness.stop()
    }

    @Test func copyLatestWritesAnswerToInMemoryPasteboard() async throws {
        let harness = ExplainHarness(selection: sampleSelection())
        harness.languageModel.enqueue(.events([.text("Copied answer text.")]))
        await harness.start()

        harness.controller.triggerExplain()
        try await eventually { harness.controller.session?.phase == .done(truncated: false) }

        #expect(harness.controller.copyLatest() == true)
        await harness.controller.waitForPendingWork()
        #expect(harness.memoryPasteboard.string(item: 0, type: PasteboardType.string) == "Copied answer text.")

        await harness.stop()
    }

    @Test func newAnswerResetsConversationAndCreatesFreshHistoryEntry() async throws {
        let harness = ExplainHarness(selection: sampleSelection())
        harness.languageModel.enqueue(.events([.text("First explanation.")]))
        harness.languageModel.enqueue(.events([.text("Follow-up answer.")]))
        harness.languageModel.enqueue(.events([.text("Fresh explanation.")]))
        await harness.start()

        harness.controller.triggerExplain()
        try await eventually { harness.controller.session?.phase == .done(truncated: false) }
        harness.controller.ask("More?")
        try await eventually { harness.controller.session?.turns.count == 2 && harness.controller.session?.phase == .done(truncated: false) }
        await harness.controller.waitForPendingWork()

        let oldID = harness.controller.session?.historyEntryID
        harness.controller.newAnswer()
        try await eventually { harness.controller.session?.turns == [AnswerTurn(question: "", answer: "Fresh explanation.")] }
        await harness.controller.waitForPendingWork()

        #expect(harness.controller.session?.historyEntryID != oldID)
        #expect(try await harness.storage.runHistory().count() == 2)

        await harness.stop()
    }

    @Test func askActionOpensAwaitingQuestionThenStreamsOnSubmit() async throws {
        let harness = ExplainHarness(selection: sampleSelection(text: "async let"))
        harness.languageModel.enqueue(.events([.text("Starts child tasks concurrently.")]))
        await harness.start()

        try await harness.actions.run(ExplainFeature.askAction, ActionInput(source: .commandBar))
        try await eventually { harness.controller.session?.phase == .awaitingQuestion }
        #expect(harness.languageModel.streamCalls.isEmpty)

        harness.controller.ask("How does cancellation work?")
        try await eventually { harness.controller.session?.phase == .done(truncated: false) }
        await harness.controller.waitForPendingWork()

        let call = try #require(harness.languageModel.streamCalls.first)
        #expect(call.messages[0].text.contains("Question:\nHow does cancellation work?"))
        #expect(harness.controller.session?.turns == [
            AnswerTurn(question: "How does cancellation work?", answer: "Starts child tasks concurrently.")
        ])

        await harness.stop()
    }

    @Test func captureAndAvailabilityAndLengthFailuresShowRecovery() async throws {
        // 1. Not trusted -> allowAccessibility
        let harness = ExplainHarness()
        harness.selection.setCapture(.failure(.notTrusted))
        await harness.start()

        harness.controller.triggerExplain()
        try await eventually { harness.currentPanel?.isShown == true }
        #expect(harness.controller.recovery == .allowAccessibility)
        #expect(harness.languageModel.streamCalls.isEmpty)

        // 2. Model unavailable -> openSettings
        harness.selection.setCapture(.success(sampleSelection()))
        harness.languageModel.setAvailability(.unavailable("Turn on Apple Intelligence."))
        harness.controller.triggerExplain()
        try await eventually { harness.controller.session?.phase == .failed("Turn on Apple Intelligence.") }
        #expect(harness.controller.recovery == .openSettings)

        harness.controller.openSettingsPage()
        #expect(harness.navigation.shownFeatures == [ExplainFeature.info.id])

        // 3. Selection too long for local model -> openSettings
        harness.languageModel.setAvailability(.available)
        harness.selection.setCapture(.success(sampleSelection(text: String(repeating: "x", count: 13_000))))
        harness.controller.triggerExplain()
        try await eventually {
            if case .failed(let msg) = harness.controller.session?.phase { return msg.contains("12,000") }
            return false
        }
        #expect(harness.controller.recovery == .openSettings)

        await harness.stop()
    }

    @Test func historyFilteringDeleteAndClearPreserveOtherFeatures() async throws {
        let harness = ExplainHarness(selection: sampleSelection())
        await harness.start()

        let store = try await harness.storage.runHistory()
        let writingRecord = RunRecord(category: "text", action: "Fix grammar", input: "helo", output: "hello")
        let dictationRecord = RunRecord(category: "audio", action: "Dictation", input: "", output: "hi there")
        let explainA = RunRecord(category: "explain", action: "Explain", input: "alpha", output: "first letter")
        let explainB = RunRecord(category: "explain", action: "Explain", input: "beta", output: "second letter")
        try await store.save(writingRecord)
        try await store.save(dictationRecord)
        try await store.save(explainA)
        try await store.save(explainB)

        harness.controller.loadHistory()
        try await eventually { harness.controller.historyLoaded }
        #expect(harness.controller.history.count == 2)

        // Delete one Explain record
        harness.controller.deleteHistoryItem(explainA.id)
        await harness.controller.waitForPendingWork()
        #expect(harness.controller.history.map(\.id) == [explainB.id])
        #expect(try await store.record(id: explainA.id) == nil)

        // Clear Explain history only; Writing & Dictation remain untouched
        harness.controller.clearHistory()
        await harness.controller.waitForPendingWork()
        #expect(harness.controller.history.isEmpty)
        #expect(try await store.record(id: explainB.id) == nil)
        #expect(try await store.record(id: writingRecord.id) != nil)
        #expect(try await store.record(id: dictationRecord.id) != nil)

        await harness.stop()
    }

    @Test func emptyAndReasoningOnlyStreamsFailWithRetryRecovery() async throws {
        let harness = ExplainHarness(selection: sampleSelection())
        harness.languageModel.enqueue(.events([]))
        harness.languageModel.enqueue(.events([.text("<think>only thoughts</think>   ")]))
        await harness.start()

        harness.controller.triggerExplain()
        try await eventually { harness.controller.session?.phase == .failed(ExplainController.noText) }
        #expect(harness.controller.recovery == .retry)

        harness.controller.retry()
        try await eventually { harness.controller.session?.phase == .failed(ReasoningFilter.onlyReasoning) }
        #expect(harness.controller.recovery == .retry)

        await harness.stop()
    }

    @Test func settingsControlContextInstructionsModelOverrideAndHistorySaving() async throws {
        let harness = ExplainHarness(selection: sampleSelection(text: "closure", context: "Swift closures capture values."))
        harness.feature.settings.value.includeContext = false
        harness.feature.settings.value.style = .custom
        harness.feature.settings.value.customInstructions = "Reply in one bullet."
        harness.feature.settings.value.model = .local(id: "qwen3.5-2b")
        harness.feature.settings.value.saveHistory = false
        harness.languageModel.enqueue(.events([.text("- Captures surrounding values.")]))
        await harness.start()

        harness.controller.triggerExplain()
        try await eventually { harness.controller.session?.phase == .done(truncated: false) }
        await harness.controller.waitForPendingWork()

        #expect(harness.selection.captures == [CaptureOptions(includeContext: false)])
        #expect(harness.languageModel.prewarmCalls.first?.model == .local(id: "qwen3.5-2b"))
        let call = try #require(harness.languageModel.streamCalls.first)
        #expect(call.model == .local(id: "qwen3.5-2b"))
        #expect(call.instructions == "Reply in one bullet.")
        #expect(!call.messages[0].text.contains("Surrounding text:"))
        #expect(try await harness.storage.runHistory().count() == 0)

        await harness.stop()
    }

    @Test func panelDismissalRespectsPinSourceAppAndPreferences() async throws {
        let harness = ExplainHarness(selection: sampleSelection())
        harness.languageModel.enqueue(.events([.text("Done.")]))
        await harness.start()

        harness.controller.triggerExplain()
        try await eventually { harness.controller.session?.phase == .done(truncated: false) }

        // Returning to source app does NOT dismiss
        harness.currentPanel?.onDismissEvent?(.appActivated(isSource: true))
        #expect(harness.currentPanel?.isShown == true)

        // Pinning keeps panel open across clickOutside, app switch and does not hold a global Escape subscription when idle
        harness.controller.togglePin()
        #expect(harness.currentPanel?.isPinned == true)
        #expect(!harness.input.isSubscribed(to: .nextEscape))
        harness.currentPanel?.onDismissEvent?(.clickOutside)
        harness.currentPanel?.onDismissEvent?(.appActivated(isSource: false))
        #expect(harness.currentPanel?.isShown == true)
        #expect(!harness.input.isSubscribed(to: .nextEscape))

        // Escape inside panel still closes even when pinned
        harness.currentPanel?.onEscapeInPanel?()
        #expect(harness.currentPanel?.isShown == false)

        await harness.stop()
    }

    @Test func pinnedPanelDoesNotSwallowGlobalEscapeWhenIdleAndClosesWhenKeyWindow() async throws {
        let harness = ExplainHarness(selection: sampleSelection())
        harness.feature.settings.value.pinPanelByDefault = true
        harness.languageModel.enqueue(.controlled)
        harness.languageModel.enqueue(.controlled)
        await harness.start()

        // While streaming on a pinned panel, global Escape IS subscribed so Esc can stop the stream.
        harness.controller.triggerExplain()
        try await eventually { harness.languageModel.activeStreamCount == 1 }
        #expect(harness.currentPanel?.isPinned == true)
        #expect(harness.input.isSubscribed(to: .nextEscape))

        harness.languageModel.yieldToLatest(.text("Partial answer."))
        try await eventually { harness.controller.session?.partial == "Partial answer." }

        // Pressing Escape stops streaming and immediately releases the global Escape subscription while pinned.
        harness.input.send(.escape, to: .nextEscape)
        try await eventually { harness.controller.session?.phase == .stopped }
        #expect(harness.currentPanel?.isShown == true)
        #expect(!harness.input.isSubscribed(to: .nextEscape))

        // Unpinning re-subscribes global Escape; pinning again releases it.
        harness.controller.togglePin()
        #expect(harness.currentPanel?.isPinned == false)
        #expect(harness.input.isSubscribed(to: .nextEscape))
        harness.controller.togglePin()
        #expect(harness.currentPanel?.isPinned == true)
        #expect(!harness.input.isSubscribed(to: .nextEscape))

        // Starting a follow-up while pinned re-subscribes while running, then releases on completion.
        #expect(harness.controller.ask("More details?") == nil)
        try await eventually { harness.languageModel.streamCalls.count == 2 }
        #expect(harness.input.isSubscribed(to: .nextEscape))
        harness.languageModel.yieldToLatest(.text("Follow-up text."))
        harness.languageModel.finishLatest()
        try await eventually { harness.controller.session?.phase == .done(truncated: false) }
        #expect(!harness.input.isSubscribed(to: .nextEscape))

        // If the pinned panel is key window, Escape closes it even if routed through handleEscape / .nextEscape.
        harness.currentPanel?.isKeyWindow = true
        harness.controller.togglePin() // unpin -> subscribes .nextEscape
        harness.controller.togglePin() // re-pin -> unsubscribes
        // Simulate key-window Escape via AppKit cancelOperation (onEscapeInPanel)
        harness.currentPanel?.onEscapeInPanel?()
        #expect(harness.currentPanel?.isShown == false)

        // Also verify .nextEscape while isKeyWindow == true treats Escape as inPanel: true (closes pinned panel).
        harness.languageModel.enqueue(.events([.text("Quick answer.")]))
        harness.controller.triggerExplain()
        try await eventually { harness.controller.session?.phase == .done(truncated: false) }
        harness.currentPanel?.isKeyWindow = true
        harness.controller.handleEscape(inPanel: harness.currentPanel?.isKeyWindow == true)
        #expect(harness.currentPanel?.isShown == false)

        await harness.stop()
    }

    @Test func historyLoadErrorCompletesLoadingStateAndCategoryQuerySurvivesNoise() async throws {
        // 1. Failing storage must still flip historyLoaded = true and set historyError instead of spinning forever.
        let failingStorage = StorageProvider {
            throw CocoaError(.fileReadUnknown)
        }
        let settingsStore = SettingsStore(persistence: MemorySettingsPersistence(), debounce: .milliseconds(10))
        let settings = settingsStore.box(for: ExplainFeature.info.id, ExplainSettings.self)
        let failingController = ExplainController(
            selection: FakeSelectionService(selection: nil),
            languageModel: FakeLanguageModelService(),
            pasteboard: LivePasteboardService(access: InMemoryPasteboard(), observeSystem: false),
            input: FakeInputService(),
            storage: failingStorage,
            settings: settings,
            panel: nil,
            updateInterval: .zero
        )
        failingController.loadHistory()
        try await eventually { failingController.historyLoaded }
        #expect(failingController.history.isEmpty)
        #expect(failingController.historyError != nil)

        // 2. Category SQL query finds explain records even behind hundreds of other features' records.
        let harness = ExplainHarness(selection: sampleSelection())
        harness.feature.settings.value.historyLimit = 5
        await harness.start()

        let store = try await harness.storage.runHistory()
        let explainA = RunRecord(category: "explain", action: "Explain", input: "alpha", output: "first")
        let explainB = RunRecord(category: "explain", action: "Explain", input: "beta", output: "second")
        try await store.save(explainA)
        try await store.save(explainB)
        for i in 0..<80 {
            try await store.save(RunRecord(category: "text", action: "Proofread", input: "in \(i)", output: "out \(i)"))
        }

        harness.controller.loadHistory()
        try await eventually { harness.controller.historyLoaded }
        #expect(Set(harness.controller.history.map(\.id)) == Set([explainA.id, explainB.id]))

        harness.controller.clearHistory()
        await harness.controller.waitForPendingWork()
        #expect(try await store.latest(category: "explain", limit: 10).isEmpty)
        #expect(try await store.latest(category: "text", limit: 100).count == 80)

        await harness.stop()
    }

    @Test func stoppedPartialAnswerSupportsFollowUpAndSavesBothTurns() async throws {
        let harness = ExplainHarness(selection: sampleSelection(text: "monad"))
        harness.languageModel.enqueue(.controlled)
        harness.languageModel.enqueue(.events([.text("Optional in Swift is a familiar example.")]))
        await harness.start()

        harness.controller.triggerExplain()
        try await eventually { harness.languageModel.activeStreamCount == 1 }
        harness.languageModel.yieldToLatest(.text("A wrapper that chains computations"))
        try await eventually { harness.controller.session?.partial == "A wrapper that chains computations" }

        harness.controller.stopStreaming()
        #expect(harness.controller.session?.phase == .stopped)

        let error = harness.controller.ask("Give a Swift example")
        #expect(error == nil)
        try await eventually { harness.controller.session?.turns.count == 2 && harness.controller.session?.phase == .done(truncated: false) }
        await harness.controller.waitForPendingWork()

        let records = try await harness.storage.runHistory().latest(limit: 5)
        #expect(records.count == 1)
        #expect(records[0].output == "A wrapper that chains computations")
        let item = try #require(ExplainHistoryItem(record: records[0]))
        #expect(item.details.followUps == [
            AnswerTurn(question: "Give a Swift example", answer: "Optional in Swift is a familiar example.")
        ])

        await harness.stop()
    }
}
