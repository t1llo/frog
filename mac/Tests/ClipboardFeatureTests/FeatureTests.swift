import Foundation
import FrogCore
import FrogInput
import FrogPasteboard
import FrogStorage
import Synchronization
import Testing
@testable import ClipboardFeature

@MainActor
@Suite(.serialized)
struct RecordingTests {
    @Test func recordsCopiesWithTheirSourceApp() async throws {
        let harness = Harness()
        try await harness.start()
        await harness.pasteboard.copy("First note", source: "com.apple.Notes")
        await harness.pasteboard.copy("Second note", source: "com.apple.TextEdit")
        try await eventually { harness.model.latest.count == 2 }
        #expect(harness.model.latest.map(\.row.preview) == ["Second note", "First note"])
        #expect(harness.model.latest.first?.row.source?.bundleID == "com.apple.TextEdit")
        await harness.feature.stop()
    }

    @Test func secretsAreNeverStored() async throws {
        let harness = Harness()
        try await harness.start()
        await harness.pasteboard.copy("hunter2-password", extra: [(SecretMarkers.concealed, Data())])
        await harness.pasteboard.copy("ghp_" + String(repeating: "aB3dE6", count: 6))
        await harness.pasteboard.copy("from a password manager", source: "com.bitwarden.desktop")
        await harness.pasteboard.copy("Plain words")
        try await eventually { harness.model.latest.count == 1 }
        // A moment more, in case anything was still on its way.
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await harness.latestTexts() == ["Plain words"])
        await harness.feature.stop()
    }

    @Test func ignoredAppsAndKindsThatAreOffAreSkipped() async throws {
        let harness = Harness()
        harness.feature.settings.value.ignoredApps = [.init(bundleID: "com.ignored", name: "Ignored")]
        harness.feature.settings.value.keepLinks = false
        try await harness.start()
        await harness.pasteboard.copy("From the ignored app", source: "com.ignored")
        await harness.pasteboard.copy("https://example.com")
        await harness.pasteboard.copy("Kept")
        try await eventually { harness.model.latest.count == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await harness.latestTexts() == ["Kept"])

        // Changed while running, the policy applies to the next copy.
        harness.feature.settings.value.ignoredApps = []
        try await eventually { harness.feature.recorder?.policy.ignoredBundleIDs.isEmpty == true }
        await harness.pasteboard.copy("Now kept", source: "com.ignored")
        try await eventually { harness.model.latest.count == 2 }
        await harness.feature.stop()
    }

    @Test func imagesGetAThumbnailAndTheirSize() async throws {
        let harness = Harness()
        try await harness.start()
        let png = makePNG(width: 800, height: 600)
        await harness.pasteboard.copy(PasteboardContents(items: [PasteboardItem([(PasteboardType.png, png)])]))
        try await eventually { harness.model.latest.count == 1 }
        let row = try #require(harness.model.latest.first?.row)
        #expect(row.kind == .image)
        #expect(row.preview == "Image 800 × 600")
        #expect(row.hasThumbnail)
        let thumbnail = try await harness.store().payload(entryID: row.id, type: ClipboardPayload.thumbnail)
        #expect(thumbnail != nil)
        await harness.feature.stop()
    }

    @Test func retentionSettingsAreApplied() async throws {
        let harness = Harness()
        try await harness.start()
        for word in ["one", "two", "three", "four"] { await harness.pasteboard.copy(word) }
        try await eventually { harness.model.latest.count == 4 }
        let store = try await harness.store()
        try await store.setPinned(true, id: try #require(harness.model.latest.last?.id))

        harness.feature.settings.value.maxItems = 2
        try await eventually { (try? await store.count()) == 3 }
        #expect(store.retention.maxCount == 2)
        // The pinned one stays whatever the limit.
        #expect(try await store.count(pinnedOnly: true) == 1)

        harness.feature.settings.value.keepFor = .day
        try await eventually { store.retention.maxAge == TimeInterval(86_400) }
        await harness.feature.stop()
    }

    @Test func startStopCyclesLeaveNothingRunning() async throws {
        let harness = Harness()
        for _ in 0..<3 {
            try await harness.start()
            #expect(harness.input.registrations.map(\.action) == [ClipboardFeature.openAction])
            #expect(harness.actions.action(ClipboardFeature.openAction) != nil)
            #expect(harness.actions.action(ClipboardFeature.clearAction) != nil)
            #expect(await harness.pasteboard.watcher.isRunning)

            await harness.feature.stop()
            try await harness.pasteboard.waitForSubscriber(count: 0)
            #expect(!(await harness.pasteboard.watcher.isRunning))
            #expect(harness.input.registrations.isEmpty)
            #expect(harness.actions.actions.isEmpty)
            #expect(harness.panel?.tornDown == true)
            #expect(harness.model.store == nil)
            #expect(harness.model.visible.isEmpty)
        }
        // Copies made while off are not recorded, and history is still there when it comes back.
        await harness.pasteboard.copy("While off")
        try await harness.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!harness.model.latest.contains { $0.row.preview == "While off" })
        await harness.feature.stop()
    }

    @Test func stoppingBeforeTheDatabaseOpensEndsTheWatch() async throws {
        let harness = Harness()
        await harness.feature.start()
        await harness.feature.stop()
        try await harness.pasteboard.waitForSubscriber(count: 0)
        #expect(harness.model.store == nil)
    }
}

@MainActor
@Suite(.serialized)
struct ShortcutTests {
    @Test func theShortcutOpensAndClosesThePanel() async throws {
        let harness = Harness()
        try await harness.start()
        #expect(harness.input.press(ClipboardSettings.defaultShortcut))
        try await eventually { harness.panel?.isShown == true }
        #expect(harness.input.press(ClipboardSettings.defaultShortcut))
        #expect(harness.panel?.isShown == false)
        await harness.feature.stop()
    }

    @Test func aNewShortcutReplacesTheOld() async throws {
        let harness = Harness()
        try await harness.start()
        let combo = KeyCombo(keyCode: 11, modifiers: [.control, .option])
        harness.feature.settings.value.shortcut = combo
        try await eventually { harness.input.registrations.map(\.combo) == [combo] }
        harness.feature.settings.value.shortcut = nil
        try await eventually { harness.input.registrations.isEmpty }
        await harness.feature.stop()
    }

    @Test func aRefusedShortcutSaysWhy() async throws {
        let harness = Harness()
        harness.input.refusals[ClipboardSettings.defaultShortcut] = .takenByFrog("command.bar")
        try await harness.start()
        #expect(harness.input.registrations.isEmpty)
        #expect(harness.model.shortcutProblem != nil)
        await harness.feature.stop()
    }

    @Test func theCommandBarActionsOpenAndClear() async throws {
        let harness = Harness()
        try await harness.start()
        await harness.pasteboard.copy("Something")
        try await eventually { harness.model.latest.count == 1 }
        try await harness.actions.run(ClipboardFeature.openAction, ActionInput(source: .commandBar))
        try await eventually { harness.panel?.isShown == true }
        try await harness.actions.run(ClipboardFeature.clearAction, ActionInput(source: .commandBar))
        try await eventually { harness.model.latest.isEmpty }
        await harness.feature.stop()
    }

    @Test func stopAndRestartDuringOpenPanelDoesNotClearNewOpeningTask() async throws {
        let harness = Harness()
        try await harness.start()

        let firstEntered = AsyncStream.makeStream(of: Void.self)
        let releaseFirst = AsyncStream.makeStream(of: Void.self)
        let secondEntered = AsyncStream.makeStream(of: Void.self)
        let releaseSecond = AsyncStream.makeStream(of: Void.self)
        let call = Synchronization.Mutex(0)

        harness.pasteboard.system.update { state in
            state.frontmostHook = {
                let n = call.withLock { $0 += 1; return $0 }
                if n == 1 {
                    firstEntered.continuation.yield()
                    for await _ in releaseFirst.stream { break }
                } else if n == 2 {
                    secondEntered.continuation.yield()
                    for await _ in releaseSecond.stream { break }
                }
            }
        }

        // First openPanel suspends inside prepareToOpen().
        harness.feature.openPanel()
        for await _ in firstEntered.stream { break }

        // Stop and restart, then start a second openPanel() while the first is still suspended.
        await harness.feature.stop()
        try await harness.start()
        harness.feature.openPanel()
        for await _ in secondEntered.stream { break }

        // Now let the first (stale) openPanel task finish: it must NOT show the old panel or clear the new opening task.
        releaseFirst.continuation.yield()
        releaseFirst.continuation.finish()
        try await Task.sleep(for: .milliseconds(30))
        #expect(harness.panel?.isShown == false)
        // A duplicate openPanel() while the second opening is still in flight is still ignored (opening wasn't cleared!).
        harness.feature.openPanel()
        #expect(call.withLock { $0 } == 2)

        // Let the second openPanel complete cleanly.
        releaseSecond.continuation.yield()
        releaseSecond.continuation.finish()
        try await eventually { harness.panel?.isShown == true }

        await harness.feature.stop()
    }
}
