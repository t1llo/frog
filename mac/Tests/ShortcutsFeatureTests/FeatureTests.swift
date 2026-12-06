import AppKit
import Foundation
import FrogCore
import FrogInput
import Synchronization
import Testing
@testable import ShortcutsFeature

@MainActor
@Suite struct FeatureTests {
    private func bound(_ target: ShortcutBinding.Target, _ key: KeyCombo?) -> ShortcutBinding {
        ShortcutBinding(key: key, target: target)
    }

    @Test func startRegistersBindingsAndAPressRunsTheAction() async {
        let recorder = Recorder()
        let binding = bound(.action("clipboard.open"), Keys.optionS)
        let harness = Harness(settings: ShortcutsSettings(bindings: [binding]))
        harness.actions.register([recorder.action("clipboard.open")], owner: "clipboard")
        await harness.feature.start()
        #expect(harness.combo(of: binding.id) == Keys.optionS)
        #expect(harness.input.press(Keys.optionS))
        await harness.settle()
        #expect(recorder.runs == [.shortcut])
    }

    @Test func aMissingActionStaysSavedAndComesBackWithItsFeature() async {
        let recorder = Recorder()
        let binding = bound(.action("clipboard.open"), Keys.optionS)
        let harness = Harness(settings: ShortcutsSettings(bindings: [binding]))
        await harness.feature.start()
        #expect(harness.combo(of: binding.id) == nil)
        #expect(harness.feature.state(of: binding) == .unavailable)
        #expect(harness.feature.caption(of: binding)?.text.contains("Clipboard is off") == true)

        // The feature that offers it starts.
        harness.actions.register([recorder.action("clipboard.open")], owner: "clipboard")
        await harness.settle()
        #expect(harness.combo(of: binding.id) == Keys.optionS)
        #expect(harness.feature.state(of: binding) == .ready)

        // It stops: the key goes, the binding stays.
        harness.actions.removeAll(owner: "clipboard")
        await harness.settle()
        #expect(harness.combo(of: binding.id) == nil)
        #expect(harness.settings.bindings == [binding])
        #expect(!harness.input.press(Keys.optionS))

        // And comes back again.
        harness.actions.register([recorder.action("clipboard.open")], owner: "clipboard")
        await harness.settle()
        #expect(harness.input.press(Keys.optionS))
        await harness.settle()
        #expect(recorder.runs == [.shortcut])
    }

    @Test func anActionNotOfferedForShortcutsIsNotRegistered() async {
        let binding = bound(.action("x.only-bar"), Keys.optionS)
        let harness = Harness(settings: ShortcutsSettings(bindings: [binding]))
        harness.actions.register([Recorder().action("x.only-bar", surfaces: [.commandBar])], owner: "x")
        await harness.feature.start()
        #expect(harness.combo(of: binding.id) == nil)
        #expect(harness.feature.state(of: binding) == .notForShortcuts)
    }

    @Test func settingsChangesReRegister() async {
        let harness = Harness()
        harness.actions.register([Recorder().action("clipboard.open")], owner: "clipboard")
        await harness.feature.start()
        let id = harness.settings.add(.action("clipboard.open"))
        await harness.settle()
        #expect(harness.combo(of: id) == nil)

        harness.settings.setKey(Keys.optionS, for: id)
        await harness.settle()
        #expect(harness.combo(of: id) == Keys.optionS)

        harness.settings.setKey(Keys.optionT, for: id)
        await harness.settle()
        #expect(harness.combo(of: id) == Keys.optionT)
        #expect(harness.input.registrations.count == 1)

        harness.settings.remove(id)
        await harness.settle()
        #expect(harness.input.registrations.isEmpty)
    }

    @Test func aKeyMovedBetweenBindingsIsRegisteredForTheNewOne() async {
        let harness = Harness()
        harness.actions.register([Recorder().action("a.one"), Recorder().action("a.two", title: "Two")], owner: "a")
        await harness.feature.start()
        let first = harness.settings.add(.action("a.one"))
        let second = harness.settings.add(.action("a.two"))
        harness.settings.setKey(Keys.optionS, for: first)
        await harness.settle()
        harness.settings.setKey(Keys.optionS, for: second)
        await harness.settle()
        #expect(harness.combo(of: first) == nil)
        #expect(harness.combo(of: second) == Keys.optionS)
        #expect(harness.feature.model.problems.isEmpty)
    }

    @Test func refusedKeysShowFrogInputsSentence() async {
        let harness = Harness()
        harness.input.refusals[Keys.optionS] = .reservedBySystem
        harness.actions.register([Recorder().action("a.one")], owner: "a")
        await harness.feature.start()
        let id = harness.settings.add(.action("a.one"))
        harness.settings.setKey(Keys.optionS, for: id)
        await harness.settle()
        #expect(harness.feature.model.problems[id] == ShortcutError.reservedBySystem.description)
        #expect(harness.feature.caption(of: harness.settings.binding(id)!)?.warning == true)
    }

    @Test func aKeyAnotherFeatureHoldsNamesThatAction() async throws {
        let harness = Harness()
        harness.actions.register([Recorder().action("clipboard.open", title: "Clipboard history"), Recorder().action("a.one")],
                                 owner: "clipboard")
        let held = try harness.input.register(Keys.commandShiftV, for: "clipboard.open") {}
        await harness.feature.start()
        let id = harness.settings.add(.action("a.one"))
        harness.settings.setKey(Keys.commandShiftV, for: id)
        await harness.settle()
        #expect(harness.feature.model.problems[id] == "Frog already uses this shortcut for Clipboard history.")

        // When the other feature lets go and its actions change, the binding gets its key.
        held.cancel()
        harness.actions.removeAll(owner: "clipboard")
        harness.actions.register([Recorder().action("a.one")], owner: "clipboard")
        await harness.settle()
        #expect(harness.combo(of: id) == Keys.commandShiftV)
        #expect(harness.feature.model.problems.isEmpty)
    }

    @Test func aFailingActionSaysWhy() async {
        let binding = bound(.action("a.one"), Keys.optionS)
        let harness = Harness(settings: ShortcutsSettings(bindings: [binding]))
        harness.actions.register([Recorder().action("a.one", fails: true)], owner: "a")
        await harness.feature.start()
        harness.input.press(Keys.optionS)
        await harness.settle()
        #expect(harness.feature.model.runFailures[binding.id] == "It broke.")
    }

    // MARK: Start and stop

    @Test func stopLeavesNothingBehindAndStartsAgain() async {
        let recorder = Recorder()
        let binding = bound(.action("clipboard.open"), Keys.optionS)
        var settings = ShortcutsSettings(bindings: [binding])
        settings.referenceShortcut = Keys.controlOptionSlash
        let harness = Harness(settings: settings)
        harness.actions.register([recorder.action("clipboard.open")], owner: "clipboard")

        for round in 1...3 {
            await harness.feature.start()
            #expect(harness.registeredActions() == [binding.inputID, ShortcutsFeature.referenceActionID])
            #expect(harness.actions.owner(of: MacCommand.lockScreen.actionID) == "shortcuts")
            #expect(harness.actions.action(ShortcutsFeature.referenceActionID) != nil)
            harness.feature.showReference(held: false)
            #expect(harness.input.isSubscribed(to: .nextEscape))

            await harness.feature.stop()
            #expect(harness.input.registrations.isEmpty)
            #expect(harness.input.gestures.isEmpty)
            #expect(harness.actions.actions.map(\.id) == ["clipboard.open"])
            #expect(!harness.panel.isShown)
            #expect(harness.panelsMade == round)

            // Nothing reacts while stopped.
            harness.actions.removeAll(owner: "clipboard")
            harness.actions.register([recorder.action("clipboard.open")], owner: "clipboard")
            harness.settings.whenAppIsFrontmost = round % 2 == 0 ? .hide : .stay
            await harness.settle()
            #expect(harness.input.registrations.isEmpty)
        }
    }

    @Test func aNewFeatureAfterStopStartsClean() async {
        let binding = bound(.action("a.one"), Keys.optionS)
        let harness = Harness(settings: ShortcutsSettings(bindings: [binding]))
        harness.actions.register([Recorder().action("a.one")], owner: "a")
        await harness.feature.start()
        await harness.feature.stop()
        // As FeatureHost does: switched off, dropped, built again when switched on.
        harness.feature = harness.makeFeature()
        await harness.feature.start()
        #expect(harness.combo(of: binding.id) == Keys.optionS)
        await harness.feature.stop()
        #expect(harness.input.registrations.isEmpty)
    }

    // MARK: Apps

    private func appHarness(_ behavior: FrontmostBehavior) async -> (Harness, ShortcutBinding, URL) {
        let url = URL(fileURLWithPath: "/Applications/Safari.app")
        let binding = bound(.app(AppTarget(bundleID: "com.apple.Safari", path: url.path, name: "Safari")), Keys.optionS)
        let harness = Harness(settings: ShortcutsSettings(bindings: [binding], whenAppIsFrontmost: behavior))
        harness.switcher.locations["Safari"] = url
        await harness.feature.start()
        return (harness, binding, url)
    }

    @Test func anAppKeyOpensTheApp() async {
        let (harness, binding, url) = await appHarness(.nextWindow)
        #expect(harness.combo(of: binding.id) == Keys.optionS)
        harness.input.press(Keys.optionS)
        await harness.settle()
        #expect(harness.apps.opened.map(\.url) == [url])
        #expect(harness.apps.opened.first?.bundleID == "com.apple.Safari")
        #expect(harness.switcher.broughtForward == [url])
    }

    @Test func anAppInFrontHides() async {
        let (harness, _, url) = await appHarness(.hide)
        harness.switcher.frontmost = (url, 42)
        harness.input.press(Keys.optionS)
        await harness.settle()
        #expect(harness.switcher.hidden == [42])
        #expect(harness.apps.opened.isEmpty)
    }

    @Test func anAppInFrontShowsItsNextWindow() async {
        let (harness, _, url) = await appHarness(.nextWindow)
        let cycler = FakeCycler(answer: true)
        harness.services.register((any AppWindowCycling).self, cycler)
        harness.switcher.frontmost = (url, 42)
        harness.input.press(Keys.optionS)
        await harness.settle()
        #expect(cycler.asked == [42])
        #expect(harness.switcher.hidden.isEmpty)
        #expect(harness.apps.opened.isEmpty)

        // One window: there's no next one, so it hides.
        cycler.answer = false
        harness.input.press(Keys.optionS)
        await harness.settle()
        #expect(harness.switcher.hidden == [42])
    }

    @Test func withoutWindowCyclingAnAppInFrontHides() async {
        let (harness, _, url) = await appHarness(.nextWindow)
        harness.switcher.frontmost = (url, 7)
        harness.input.press(Keys.optionS)
        await harness.settle()
        #expect(harness.switcher.hidden == [7])
    }

    @Test func anAppKeptInFrontIsOpenedAgain() async {
        let (harness, _, url) = await appHarness(.stay)
        harness.switcher.frontmost = (url, 7)
        harness.input.press(Keys.optionS)
        await harness.settle()
        #expect(harness.switcher.hidden.isEmpty)
        #expect(harness.apps.opened.map(\.url) == [url])
    }

    @Test func anotherCopyInFrontDoesNotCount() async {
        let (harness, _, url) = await appHarness(.hide)
        harness.switcher.frontmost = (URL(fileURLWithPath: "/Applications/Safari Technology Preview.app"), 9)
        harness.input.press(Keys.optionS)
        await harness.settle()
        #expect(harness.switcher.hidden.isEmpty)
        #expect(harness.apps.opened.map(\.url) == [url])
    }

    @Test func aMissingAppSaysSo() async {
        let (harness, binding, _) = await appHarness(.hide)
        harness.switcher.locations = [:]
        harness.input.press(Keys.optionS)
        await harness.settle()
        #expect(harness.feature.model.runFailures[binding.id] == "Safari can't be found. Choose it again.")
        #expect(harness.apps.opened.isEmpty)
    }

    // MARK: Mac commands

    @Test func macCommandsAreActionsThatCanBeBound() async throws {
        let harness = Harness()
        await harness.feature.start()
        let downloads = try #require(harness.actions.action(MacCommand.openDownloads.actionID))
        #expect(downloads.surfaces == [.shortcut])
        try await harness.actions.run(MacCommand.openDownloads.actionID, ActionInput(source: .commandBar))
        #expect(harness.apps.openedURLs == [MacCommand.openDownloads.destination])
        try await harness.actions.run(MacCommand.lockScreen.actionID, ActionInput(source: .shortcut))
        #expect(harness.locks == 1)
        try await harness.actions.run(MacCommand.hideApplication.actionID, ActionInput(source: .shortcut))
        #expect(harness.switcher.hideFrontmostCalls == 1)
        harness.switcher.frontmostHides = false
        await #expect(throws: MacCommandError.self) {
            try await harness.actions.run(MacCommand.hideApplication.actionID, ActionInput(source: .shortcut))
        }

        // Bound to a key, a Mac command runs from it.
        let id = harness.settings.add(.action(MacCommand.lockScreen.actionID))
        harness.settings.setKey(Keys.controlOptionL, for: id)
        await harness.settle()
        harness.input.press(Keys.controlOptionL)
        await harness.settle()
        #expect(harness.locks == 2)
    }

    @Test func everyMacCommandHasAPlaceOrIsACommand() {
        for command in MacCommand.allCases {
            #expect(MacCommand(actionID: command.actionID) == command)
            #expect((command.destination == nil) == [.lockScreen, .hideApplication].contains(command))
        }
        #expect(MacCommand(actionID: "clipboard.open") == nil)
    }

    // MARK: Recorder

    @Test func theRecorderMayTakeAKeyFromAnotherBindingButNotFromAnotherFeature() async throws {
        let harness = Harness()
        harness.actions.register([Recorder().action("a.one"), Recorder().action("a.two", title: "Two")], owner: "a")
        await harness.feature.start()
        let first = harness.settings.add(.action("a.one"))
        let second = harness.settings.add(.action("a.two"))
        harness.settings.setKey(Keys.optionS, for: first)
        await harness.settle()
        let recorder = try #require(harness.feature.recorderInput)
        let secondID = try #require(harness.settings.binding(second)?.inputID)
        #expect(harness.input.validate(Keys.optionS, for: secondID) != nil)
        #expect(recorder.validate(Keys.optionS, for: secondID) == nil)

        let other = try harness.input.register(Keys.optionT, for: "clipboard.open") {}
        #expect(recorder.validate(Keys.optionT, for: secondID) == .takenByFrog("clipboard.open"))
        harness.input.refusals[Keys.controlOptionL] = .reservedBySystem
        #expect(recorder.validate(Keys.controlOptionL, for: secondID) == .reservedBySystem)
        other.cancel()
    }

    @Test func stopTearsDownPanelCancelsAppsTaskAndPrunesCompletedRuns() async {
        let recorder = Recorder()
        let binding = bound(.action("clipboard.open"), Keys.optionS)
        let harness = Harness(settings: ShortcutsSettings(bindings: [binding]))
        harness.actions.register([recorder.action("clipboard.open")], owner: "clipboard")
        await harness.feature.start()

        // Completed binding runs are pruned from the active runs map.
        harness.input.press(Keys.optionS)
        await harness.settle()
        #expect(recorder.runs == [.shortcut])
        #expect(harness.feature.activeRunCount == 0)

        // stop() tears down the panel and cancels any in-flight appsTask.
        harness.feature.model.appsTask = Task { try? await Task.sleep(for: .seconds(60)) }
        await harness.feature.stop()
        #expect(harness.panel.tearDowns == 1)
        #expect(harness.feature.model.appsTask == nil)
    }

    @Test func shortcutIconCacheLoadsAsynchronouslyAndCachesResults() async {
        let loads = Mutex(0)
        let cache = ShortcutIconCache { path in
            loads.withLock { $0 += 1 }
            return path == "/Applications/Safari.app" ? NSImage(size: NSSize(width: 20, height: 20)) : nil
        }
        cache.request("/Applications/Safari.app")
        cache.request("/Applications/Safari.app")
        let deadline = ContinuousClock.now + .seconds(2)
        while cache.image(for: "/Applications/Safari.app") == nil && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(cache.image(for: "/Applications/Safari.app") != nil)
        #expect(loads.withLock { $0 } == 1)
        cache.clear()
        #expect(cache.image(for: "/Applications/Safari.app") == nil)
    }
}
