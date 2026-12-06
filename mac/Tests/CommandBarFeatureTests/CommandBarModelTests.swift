import AppKit
import Foundation
import FrogApps
import FrogCore
import Testing
@testable import CommandBarFeature

@MainActor
@Suite struct CommandBarModelTests {
    @Test func openingListsSuggestionsThenTheCatalogueByKind() async {
        let bar = Harness()
        bar.addAction("explain.selection", "Explain selection", subtitle: "Explain the selected text")
        await bar.open()
        #expect(bar.model.isOpen)
        #expect(bar.model.selection == 0)
        // A command and the first apps are suggested before anything is typed.
        #expect(bar.ids.prefix(2) == ["action:explain.selection", "app:/Applications/Safari.app"])
        #expect(bar.model.headers[bar.ids[0]] == "Suggestions")
        // After the suggestions, the catalogue follows by kind.
        #expect(bar.model.headers.values.contains("Mac"))
        #expect(bar.model.headers.values.contains("System Settings"))
        #expect(bar.model.results.count == CommandSearch.defaultLimit)
    }

    @Test func typingRanksAppsFirstAndBoldsNothingButWordStarts() async {
        let bar = Harness()
        await bar.open()
        await bar.type("saf")
        #expect(bar.ids.first == "app:/Applications/Safari.app")
        #expect(bar.model.headers[bar.ids[0]] == "Results")
        await bar.type("code")
        #expect(bar.titles.first == "Visual Studio Code")
        await bar.type("open terminal")
        #expect(bar.titles.first == "Terminal")
        await bar.type("dark mode")
        #expect(bar.titles.first == "Appearance")
        await bar.type("zzzzqqq")
        #expect(bar.model.results.isEmpty)
        #expect(CommandMatch.ranges(in: "Visual Studio Code", query: "stu").count == 1)
        #expect(CommandMatch.ranges(in: "Visual Studio Code", query: "isu").isEmpty)
    }

    @Test func registryActionsAreListedWithTheirSubtitlesAndRunFromTheCommandBar() async throws {
        let bar = Harness()
        var inputs: [ActionInput] = []
        bar.addAction("explain.selection", "Explain selection", subtitle: "Explain the selected text", keywords: ["describe"]) { inputs.append($0) }
        bar.addAction("dictation.toggle", "Start dictation", surfaces: [.shortcut])
        bar.addAction(CommandBarFeature.openAction, "Open the command bar", owner: CommandBarFeature.info.id)
        await bar.open()
        await bar.type("describe")
        let first = try #require(bar.model.results.first)
        #expect(first.id == "action:explain.selection")
        #expect(first.record.shownSubtitle == "Explain the selected text")
        #expect(first.kind.label == "Command")
        // Shortcut-only actions and the bar's own are not listed.
        await bar.type("dictation")
        #expect(!bar.ids.contains("action:dictation.toggle"))
        await bar.type("open the command bar")
        #expect(!bar.ids.contains("action:\(CommandBarFeature.openAction)"))
        await bar.type("explain")
        await bar.choose()
        #expect(inputs.count == 1)
        #expect(inputs.first?.source == .commandBar)
        #expect(inputs.first?.text == nil)
        #expect(bar.hides == 1)
        #expect(!bar.model.isOpen)
    }

    @Test func textAfterAnActionsNameIsPassedToIt() async throws {
        let bar = Harness()
        var inputs: [ActionInput] = []
        bar.addAction("writing.translate", "Translate", keywords: ["tr"]) { inputs.append($0) }
        await bar.open()
        await bar.type("translate  Hello Wörld ")
        let first = try #require(bar.model.results.first)
        #expect(first.id == "action-text:writing.translate")
        #expect(first.record.shownSubtitle == "“Hello Wörld”")
        await bar.choose()
        #expect(inputs.map(\.text) == ["Hello Wörld"])
        // Learned as a pick of the action for its name, not of the whole text.
        #expect(bar.settings.value.choices.pairs.map(\.text) == ["translate"])
        #expect(bar.settings.value.choices.items.map(\.id) == ["action:writing.translate"])
        // The name alone runs it without text; the shortest keyword works too.
        await bar.open()
        await bar.type("tr bonjour")
        #expect(bar.ids.first == "action-text:writing.translate")
        #expect(ActionText.split("translate", names: ["Translate"]) == nil)
        #expect(ActionText.split("translator x", names: ["Translate"]) == nil)
        #expect(ActionText.split("  TRANSLATE  x ", names: ["Translate", "tr"])?.text == "x")
        #expect(ActionText.split("ask ai what now", names: ["Ask", "Ask AI"])?.text == "what now")
    }

    @Test func calculationsLeadAndCopyTheirAnswerWithoutBeingLearned() async throws {
        let bar = Harness()
        await bar.open()
        await bar.type("12 miles to km")
        let first = try #require(bar.model.results.first)
        #expect(first.kind == .calculation)
        #expect(first.record.title == "19.312128 km")
        #expect(bar.model.headers[first.id] == "Calculator")
        #expect(bar.model.primaryTitle == "Copy result")
        await bar.choose()
        #expect(bar.copied == ["19.312128 km"])
        #expect(bar.settings.value.choices.count == 0)
    }

    @Test func arrowsClampQuickPicksAndEscapeCloses() async {
        let bar = Harness()
        await bar.open()
        await bar.type("ca")
        #expect(bar.model.results.count >= 3)
        bar.model.move(by: -1)
        #expect(bar.model.selection == 0)
        bar.model.move(by: 1)
        #expect(bar.model.selection == 1)
        bar.model.move(by: 10_000)
        #expect(bar.model.selection == bar.model.results.count - 1)
        // ⌘1 runs the first row; a number past the list does nothing.
        await bar.type("safari")
        #expect(bar.model.results.count < 9)
        bar.model.quickPick(9)
        #expect(bar.model.isOpen)
        bar.model.quickPick(1)
        await bar.model.delivery?.value
        #expect(bar.opened == ["/Applications/Safari.app"])
        #expect(!bar.model.isOpen)
        // Escape hides; with the actions list open it closes the list first.
        await bar.open()
        await bar.type("safari")
        bar.model.toggleActions()
        #expect(bar.model.actionsShown)
        #expect(bar.model.selectedActions.map(\.title) == ["Open", "Show in Finder"])
        bar.model.cancel()
        #expect(!bar.model.actionsShown)
        #expect(bar.model.isOpen)
        bar.model.cancel()
        #expect(!bar.model.isOpen)
    }

    @Test func commandReturnAndTheActionsListRunTheSecondAction() async {
        let bar = Harness()
        await bar.open()
        await bar.type("safari")
        await bar.choose(secondary: true)
        #expect(bar.revealed.map(\.path) == ["/Applications/Safari.app"])
        #expect(bar.opened.isEmpty)
        await bar.open()
        await bar.type("safari")
        bar.model.toggleActions()
        bar.model.move(by: 1)
        bar.model.submit()
        await bar.model.delivery?.value
        #expect(bar.revealed.count == 2)
    }

    @Test func restartAsksForASecondReturnAndMovingAwayDisarmsIt() async throws {
        let bar = Harness()
        await bar.open()
        await bar.type("restart")
        let index = try #require(bar.model.results.firstIndex { $0.id == "system:restart" })
        bar.model.choose(index, secondary: false)
        #expect(bar.model.isOpen)
        #expect(bar.model.results[index].record.shownSubtitle == "Press Return again to restart")
        #expect(bar.system.performed.isEmpty)
        // Typing disarms it.
        await bar.type("restar")
        let moved = try #require(bar.model.results.firstIndex { $0.id == "system:restart" })
        #expect(bar.model.results[moved].record.shownSubtitle == "Mac")
        bar.model.choose(moved, secondary: false)
        #expect(bar.system.performed.isEmpty)
        await bar.choose(moved)
        #expect(bar.system.performed == [.restart])
        // Commands without a confirmation run at once.
        await bar.open()
        await bar.type("lock screen")
        await bar.choose()
        #expect(bar.system.performed == [.restart, .lockScreen])
    }

    @Test func settingsPanesOpenAndSourcesCanBeTurnedOff() async {
        let bar = Harness()
        await bar.open()
        await bar.type("wallpaper")
        #expect(bar.ids.first == "mac-setting:com.apple.Wallpaper-Settings.extension")
        await bar.choose()
        #expect(bar.opened == ["mac-setting:com.apple.Wallpaper-Settings.extension"])
        bar.settings.value.sources.systemSettings = false
        bar.settings.value.sources.applications = false
        await bar.open()
        await bar.type("wallpaper")
        #expect(bar.model.results.isEmpty)
        await bar.type("safari")
        #expect(!bar.ids.contains { $0.hasPrefix("app:") })
        bar.settings.value.sources.calculator = false
        await bar.type("1+1")
        #expect(!bar.ids.contains { $0.hasPrefix("calculation:") })
    }

    @Test func filesAreSearchedAfterTwoCharactersAndTrailEqualMatches() async {
        let bar = Harness()
        bar.files.answer("", [FileHit(path: "/Users/me/Recent.pdf", isFolder: false)])
        bar.files.answer("safari", [FileHit(path: "/Users/me/Safari notes.txt", isFolder: false)])
        await bar.open()
        #expect(bar.files.searches == [""])
        // The recent file is among the suggestions.
        #expect(bar.ids.contains("file:/Users/me/Recent.pdf"))
        await bar.type("s")
        #expect(bar.files.searches == [""])
        await bar.type("safari")
        #expect(bar.files.searches == ["", "safari"])
        #expect(bar.ids.first == "app:/Applications/Safari.app")
        #expect(bar.ids.contains("file:/Users/me/Safari notes.txt"))
        let file = bar.model.results.first { $0.kind == .file }
        #expect(file?.record.shownSubtitle == "/Users/me")
    }

    @Test func eachKeystrokeCancelsTheFileSearchBeforeIt() async {
        let bar = Harness()
        bar.files.hangs = true
        bar.model.warm()
        await bar.model.settled()
        bar.model.open()
        var expectedStarted = 1
        let waitStarted: (Int) async -> Void = { target in
            let deadline = ContinuousClock.now + .seconds(2)
            while bar.files.searches.count < target && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        await waitStarted(expectedStarted)
        for text in ["sa", "saf", "safa"] {
            bar.model.query = text
            expectedStarted += 1
            await waitStarted(expectedStarted)
        }
        let waitCancelled: (Int) async -> Void = { target in
            let deadline = ContinuousClock.now + .seconds(2)
            while bar.files.cancelled < target && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        // The opening search and the first two typed ones were dropped for the next.
        await waitCancelled(3)
        #expect(bar.files.cancelled == 3)
        bar.model.close()
        await waitCancelled(4)
        #expect(bar.files.cancelled == 4)
    }

    @Test func picksAreLearnedAndLatchAboveABetterTitleMatch() async {
        let bar = Harness()
        await bar.open()
        await bar.type("ca")
        // Calendar and Calculator both begin with the text; whichever ranks second is the one picked.
        let leader = bar.titles.first
        #expect(leader == "Calendar" || leader == "Calculator")
        let picked = leader == "Calendar" ? "Calculator" : "Calendar"
        let first = bar.model.results.firstIndex { $0.record.title == picked }!
        await bar.choose(first)
        await bar.open()
        await bar.type("ca")
        let again = bar.model.results.firstIndex { $0.record.title == picked }!
        await bar.choose(again)
        // Two picks for the same text latch it above everything.
        await bar.open()
        await bar.type("ca")
        #expect(bar.titles.first == picked)
        // The most picked lead the opening list.
        await bar.open()
        #expect(bar.titles.first == picked)
        // Reset forgets.
        bar.model.resetRanking()
        await bar.open()
        await bar.type("ca")
        #expect(bar.titles.first == leader)
    }

    @Test func turningLearningOffForgetsAndOnlyThisSessionsPicksBreakTies() async {
        let bar = Harness()
        await bar.open()
        await bar.type("ca")
        await bar.choose(1)
        #expect(bar.settings.value.choices.count == 1)
        bar.model.setLearning(false)
        #expect(bar.settings.value.choices.count == 0)
        #expect(!bar.settings.value.learnChoices)
        await bar.open()
        await bar.type("ca")
        await bar.choose(1)
        #expect(bar.settings.value.choices.count == 0)
    }

    @Test func theOldAppsLearnedChoicesAreImportedOnce() async {
        var legacy = CommandChoices()
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
        legacy.record(typed: "ca", id: "app:/System/Applications/Calendar.app", now: date)
        legacy.record(typed: "ca", id: "app:/System/Applications/Calendar.app", now: date)
        let bar = Harness(legacy: legacy)
        await bar.open()
        #expect(bar.settings.value.importedLegacyChoices)
        #expect(bar.settings.value.choices.count == 1)
        await bar.type("ca")
        #expect(bar.titles.first == "Calendar")
        // Not again, even after a reset.
        bar.model.resetRanking()
        let next = CommandBarModel(settings: bar.settings, dependencies: bar.model.dependencies)
        next.warm()
        await next.settled()
        #expect(bar.settings.value.choices.count == 0)
    }

    @Test func aFileThatIsGoneIsForgotten() async throws {
        let bar = Harness()
        let missing = "/nonexistent-\(UUID().uuidString)/Report.pdf"
        bar.missingFiles.insert(missing)
        bar.files.answer("report", [FileHit(path: missing, isFolder: false)])
        await bar.open()
        await bar.type("report")
        let index = try #require(bar.model.results.firstIndex { $0.kind == .file })
        await bar.choose(index)
        #expect(bar.reports.count == 1)
        #expect(bar.settings.value.choices.count == 0)
    }

    @Test func openingAFileRemembersItAndKeepsChosenFileAcrossLaterSpotlightBatches() async throws {
        let bar = Harness()
        let picked = FileHit(path: "/Users/me/Budget.xlsx", isFolder: false)
        let others = (0..<4).map { FileHit(path: "/Users/me/Quarterly \($0).txt", isFolder: false) }
        bar.files.answer("budget", [picked])
        await bar.open()
        await bar.type("budget")
        let index = try #require(bar.model.results.firstIndex { $0.id == "file:\(picked.path)" })
        await bar.choose(index)
        #expect(bar.opened == [picked.path])
        #expect(bar.settings.value.choices.count == 1)
        // Reopening lists the picked file before Spotlight even answers.
        await bar.open()
        #expect(bar.ids.contains("file:\(picked.path)"))
        // Moving the selection to a Spotlight file keeps it selected even when a later batch omits it.
        await bar.type("quarterly")
        bar.model.listFiles(Array(others[0...2]), recent: false)
        let chosenIndex = try #require(bar.model.results.firstIndex { $0.id == "file:\(others[2].path)" })
        bar.model.select(chosenIndex)
        bar.model.listFiles([others[3], others[0]], recent: false)
        #expect(bar.model.results[bar.model.selection].id == "file:\(others[2].path)")
    }

    @Test func reopeningWhileWaitingForReleaseCancelsThePendingLaunch() async {
        let bar = Harness()
        var resumeRelease: CheckedContinuation<Void, Never>?
        bar.waitForReleaseHook = {
            await withCheckedContinuation { resumeRelease = $0 }
        }
        await bar.open()
        await bar.type("safari")
        bar.model.choose(0, secondary: false)
        let delivery = bar.model.delivery
        for _ in 0..<50 where resumeRelease == nil { await Task.yield() }
        // User reopens the bar before the modifier keys came up.
        bar.model.open()
        resumeRelease?.resume()
        await delivery?.value
        #expect(bar.opened.isEmpty)
        bar.model.close()
    }

    @Test func emojiUUIDAndClipboardTextToolsWorkAndRespectSensitiveClipboard() async throws {
        let bar = Harness()
        await bar.open()
        await bar.type("frog")
        #expect(bar.model.results.first?.icon == .emoji("🐸"))
        await bar.choose()
        #expect(bar.copied == ["🐸"])
        await bar.open()
        await bar.type("uuid")
        await bar.choose()
        #expect(bar.copied.last.flatMap(UUID.init(uuidString:)) != nil)

        // Clean clipboard URL strips tracking parameters.
        bar.clipboardText = "https://example.com/post?utm_source=x&id=42&fbclid=abc"
        await bar.open()
        await bar.type("clean clipboard url")
        #expect(bar.ids.first == "quick:url")
        await bar.choose()
        #expect(bar.copied.last == "https://example.com/post?id=42")

        // Base64 encode and decode round-trip.
        bar.clipboardText = "Frog"
        await bar.open()
        await bar.type("base64 encode")
        #expect(bar.ids.first == "quick:base64-encode")
        await bar.choose()
        #expect(bar.copied.last == "RnJvZw==")
        bar.clipboardText = "RnJv\nZw=="
        await bar.open()
        await bar.type("base64 decode")
        #expect(bar.ids.first == "quick:base64-decode")
        await bar.choose()
        #expect(bar.copied.last == "Frog")

        // Sensitive clipboard text is refused rather than re-copied without its secret mark.
        bar.clipboardText = "super-secret"
        bar.clipboardSecret = true
        let copiedBefore = bar.copied.count
        await bar.open()
        await bar.type("base64 encode")
        await bar.choose()
        #expect(bar.copied.count == copiedBefore)
        #expect(bar.reports.last?.contains("sensitive") == true)
    }

    @Test func keyEquivalentsHandleCommandNumbersReturnAndKIncludingWithCapsLockAndNumpad() async throws {
        let bar = Harness()
        await bar.open()
        await bar.type("safari")
        let coordinator = CommandSearchField.Coordinator(model: bar.model)
        func key(_ chars: String, code: UInt16, flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                          windowNumber: 0, context: nil, characters: chars,
                                          charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
        }
        // Composing IME suppresses all command bar key equivalents.
        #expect(!coordinator.handleKeyEquivalent(try key("k", code: 40, flags: .command), composing: true))
        #expect(!bar.model.actionsShown)
        // ⌘K works with Caps Lock on and on alternate layouts (e.g. Dvorak keyCode 9).
        #expect(coordinator.handleKeyEquivalent(try key("k", code: 9, flags: [.command, .capsLock]), composing: false))
        #expect(bar.model.actionsShown)
        // Extra modifiers like ⌘⇧K are ignored.
        #expect(!coordinator.handleKeyEquivalent(try key("k", code: 40, flags: [.command, .shift]), composing: false))
        // Toggle off, then numpad ⌘Enter runs secondary action (Show in Finder).
        #expect(coordinator.handleKeyEquivalent(try key("k", code: 40, flags: .command), composing: false))
        #expect(!bar.model.actionsShown)
        #expect(coordinator.handleKeyEquivalent(try key("\r", code: 76, flags: [.command, .numericPad]), composing: false))
        await bar.model.delivery?.value
        #expect(bar.revealed.map(\.path) == ["/Applications/Safari.app"])
        // ⌘1 (including numpad 1 with .numericPad) picks the first row.
        await bar.open()
        await bar.type("safari")
        #expect(coordinator.handleKeyEquivalent(try key("1", code: 83, flags: [.command, .numericPad]), composing: false))
        await bar.model.delivery?.value
        #expect(bar.opened == ["/Applications/Safari.app"])
        // Top-row and numpad digit mapping covers 1...9.
        #expect((1...9).allSatisfy { d in [18, 19, 20, 21, 23, 22, 26, 28, 25].compactMap(CommandSearchField.Coordinator.digit).contains(d) })
        #expect((1...9).allSatisfy { d in [83, 84, 85, 86, 87, 88, 89, 91, 92].compactMap(CommandSearchField.Coordinator.digit).contains(d) })
    }

    @Test func confirmationWindowExpiresWhenClockAdvances() async throws {
        let bar = Harness()
        await bar.open()
        await bar.type("shut down")
        let index = try #require(bar.model.results.firstIndex { $0.id == "system:shutDown" })
        bar.model.choose(index, secondary: false)
        #expect(bar.system.performed.isEmpty)
        // Past the 3-second confirmation window, a second press only re-arms.
        bar.clock.advance(by: CommandConfirmation.window + 1)
        bar.model.choose(index, secondary: false)
        #expect(bar.system.performed.isEmpty)
        // Pressing within the window runs it.
        bar.clock.advance(by: 1)
        await bar.choose(index)
        #expect(bar.system.performed == [.shutDown])
    }

    @Test func closingDropsThePresentationAndReopeningStartsEmpty() async {
        let bar = Harness()
        await bar.open()
        await bar.type("saf")
        bar.model.move(by: 1)
        bar.model.close()
        #expect(bar.model.results.isEmpty)
        #expect(!bar.model.isOpen)
        // Typing while closed does not populate results or start file searches.
        let searchesBefore = bar.files.searches.count
        bar.model.query = "cal"
        #expect(bar.model.results.isEmpty)
        #expect(bar.files.searches.count == searchesBefore)
        bar.model.open()
        #expect(bar.model.query.isEmpty)
        #expect(bar.model.selection == 0)
        #expect(!bar.model.results.isEmpty)
        // Nothing runs while closed.
        bar.model.close()
        bar.model.choose(0, secondary: false)
        #expect(bar.model.delivery == nil)
    }

    @Test func chooseByIDRunsClickedItemAfterAsyncResultsShiftIndices() async throws {
        let bar = Harness()
        await bar.open()
        await bar.type("safari")
        let safariID = "app:/Applications/Safari.app"
        let indexBefore = try #require(bar.model.results.firstIndex { $0.id == safariID })
        #expect(indexBefore == 0)
        // Simulate a calculation or async hit arriving at the top and shifting Safari down.
        bar.model.listFiles([FileHit(path: "/Users/me/Safari.txt", isFolder: false)], recent: false)
        let targetID = "file:/Users/me/Safari.txt"
        let fileIndexBefore = try #require(bar.model.results.firstIndex { $0.id == targetID })
        #expect(fileIndexBefore > 0)
        // Insert another higher-ranked file so `targetID` shifts index.
        bar.model.listFiles([
            FileHit(path: "/Users/me/Safari Guide.txt", isFolder: false),
            FileHit(path: "/Users/me/Safari.txt", isFolder: false),
        ], recent: false)
        let fileIndexAfter = try #require(bar.model.results.firstIndex { $0.id == targetID })
        #expect(fileIndexAfter != fileIndexBefore)

        bar.model.choose(id: targetID, secondary: false)
        await bar.model.delivery?.value
        #expect(bar.opened == ["/Users/me/Safari.txt"])
    }

    @Test func stopCancelsAllInFlightDeliveryTasks() async {
        let bar = Harness()
        var continuations: [CheckedContinuation<Void, Never>] = []
        bar.waitForReleaseHook = {
            await withCheckedContinuation { continuations.append($0) }
        }
        await bar.open()
        await bar.type("safari")
        bar.model.choose(0, secondary: false)
        for _ in 0..<50 where continuations.count < 1 { await Task.yield() }

        bar.model.open()
        await bar.type("notes")
        bar.model.choose(0, secondary: false)
        for _ in 0..<50 where continuations.count < 2 { await Task.yield() }
        #expect(bar.model.activeDeliveryCount == 2)

        bar.model.stop()
        #expect(bar.model.activeDeliveryCount == 0)
        #expect(bar.model.delivery == nil)
        for continuation in continuations { continuation.resume() }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bar.opened.isEmpty)
    }

    @Test func backspacingToOneCharacterClearsStaleSpotlightFiles() async {
        let bar = Harness()
        bar.files.answer("", [FileHit(path: "/Users/me/Recent.pdf", isFolder: false)])
        bar.files.answer("sa", [FileHit(path: "/Users/me/Safari notes.txt", isFolder: false)])
        await bar.open()
        await bar.type("sa")
        #expect(bar.ids.contains("file:/Users/me/Safari notes.txt"))

        await bar.type("s")
        #expect(!bar.ids.contains("file:/Users/me/Safari notes.txt"))
        // Recent/picked files remain available; no new Spotlight search runs at 1 char.
        #expect(bar.files.searches == ["", "sa"])
    }
}
