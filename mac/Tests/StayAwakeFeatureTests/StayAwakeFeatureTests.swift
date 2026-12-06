import AppKit
import Foundation
import FrogCore
import FrogInput
import FrogPower
import Testing
@testable import StayAwakeFeature

@MainActor
@Suite struct StayAwakeFeatureTests {
    @Test func startRegistersActionsAndTheMenuBarItemAndStopTakesEverythingAway() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let item = FakeMenuBarItem()
        let feature = harness.feature { item }
        await feature.start()
        #expect(Set(harness.actions.actions.map(\.id)) == [StayAwakeFeature.toggleAction, StayAwakeFeature.onAction, StayAwakeFeature.offAction])
        #expect(item.isVisible, "The cup shows while the Mac can sleep, by default")
        feature.setEnabled(true)
        #expect(harness.power.held.count == 2)
        await feature.stop()
        #expect(harness.actions.actions.isEmpty)
        #expect(!item.isVisible)
        #expect(harness.power.held.isEmpty)
        #expect(harness.store.record == nil, "A session ended by Frog is not resumed")
        #expect(!feature.model.isEnabled)
        #expect(!harness.power.observesSleepWake && !harness.power.observesPowerSources)
        #expect(await eventually { harness.clock.pending == 0 })
    }

    @Test func startStopStartLeavesNothingBehind() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let made = Made()
        let feature = harness.feature { let item = FakeMenuBarItem(); made.items.append(item); return item }
        feature.update { $0.shortcut = KeyCombo(keyCode: 8, modifiers: [.command, .option]) }
        for _ in 0..<3 {
            await feature.start()
            #expect(harness.input.registrations.count == 1)
            feature.setEnabled(true)
            await feature.stop()
            #expect(harness.input.registrations.isEmpty)
            #expect(harness.actions.actions.isEmpty)
            #expect(harness.power.held.isEmpty)
        }
        #expect(made.items.count == 3, "Each start makes its item; stop drops it")
        #expect(made.items.allSatisfy { !$0.isVisible })
    }

    @Test func theMenuBarCupCanShowOnlyWhileAwake() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let item = FakeMenuBarItem()
        let feature = harness.feature { item }
        feature.update { $0.menuBarWhileOff = false }
        await feature.start()
        #expect(!item.isVisible)
        feature.setEnabled(true)
        #expect(item.isVisible)
        feature.setEnabled(false)
        #expect(!item.isVisible)
        feature.update { $0.menuBarWhileOff = true }
        #expect(item.isVisible)
        feature.update { $0.menuBarItem = false }
        #expect(!item.isVisible)
        await feature.stop()
    }

    @Test func aTimedSessionEndingHidesAWhileAwakeCup() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let item = FakeMenuBarItem()
        let feature = harness.feature { item }
        feature.update { $0.menuBarWhileOff = false; $0.duration = .hour }
        await feature.start()
        feature.setEnabled(true)
        #expect(item.isVisible)
        #expect(await eventually { harness.clock.pending == 1 })
        harness.clock.advance(by: 3600)
        #expect(await eventually { !item.isVisible })
        await feature.stop()
    }

    @Test func theToggleActionAndShortcutStartAndEndASession() async throws {
        let harness = Harness()
        defer { harness.cleanup() }
        let feature = harness.feature()
        let combo = KeyCombo(keyCode: 8, modifiers: [.command, .option])
        feature.update { $0.shortcut = combo }
        await feature.start()
        try await harness.actions.run(StayAwakeFeature.toggleAction, ActionInput(source: .commandBar))
        #expect(feature.model.isEnabled)
        #expect(harness.input.press(combo))
        #expect(!feature.model.isEnabled)
        await feature.stop()
    }

    @Test func aShortcutThatIsRefusedIsExplained() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let combo = KeyCombo(keyCode: 8, modifiers: [.command])
        harness.input.refusals[combo] = .reservedBySystem
        let feature = harness.feature()
        await feature.start()
        feature.update { $0.shortcut = combo }
        #expect(feature.shortcutProblem != nil)
        #expect(harness.input.registrations.isEmpty)
        feature.update { $0.shortcut = nil }
        #expect(feature.shortcutProblem == nil)
        await feature.stop()
    }

    @Test func stayAwakeTakesATypedLength() async throws {
        let harness = Harness()
        defer { harness.cleanup() }
        let feature = harness.feature()
        await feature.start()
        try await harness.actions.run(StayAwakeFeature.onAction, ActionInput(source: .commandBar, text: "1h30m"))
        #expect(feature.model.deadline == harness.clock.now.addingTimeInterval(5400))
        await #expect(throws: StayAwakeActionError.invalidLength("soon")) {
            try await harness.actions.run(StayAwakeFeature.onAction, ActionInput(source: .commandBar, text: "soon"))
        }
        #expect(feature.model.deadline == harness.clock.now.addingTimeInterval(5400), "A bad length changes nothing")
        try await harness.actions.run(StayAwakeFeature.offAction, ActionInput(source: .shortcut))
        #expect(!feature.model.isEnabled)
        // Without a length it uses the page's duration.
        feature.update { $0.duration = .threeHours }
        try await harness.actions.run(StayAwakeFeature.onAction, ActionInput(source: .shortcut))
        #expect(feature.model.deadline == harness.clock.now.addingTimeInterval(3 * 3600))
        await feature.stop()
    }

    @Test func aNewDurationCountsARunningSessionFromNow() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let feature = harness.feature()
        await feature.start()
        feature.setEnabled(true)
        #expect(feature.model.deadline == nil)
        harness.clock.jump(by: 600)
        feature.update { $0.duration = .hour }
        #expect(feature.model.deadline == harness.clock.now.addingTimeInterval(3600))
        harness.clock.jump(by: 600)
        feature.chooseCustom(45)
        #expect(feature.settings.value.duration == .custom)
        #expect(feature.settings.value.customMinutes == 45)
        #expect(feature.model.deadline == harness.clock.now.addingTimeInterval(45 * 60))
        harness.clock.jump(by: 600)
        // The same custom length again still counts from now.
        feature.chooseCustom(45)
        #expect(feature.model.deadline == harness.clock.now.addingTimeInterval(45 * 60))
        // A setting that is not a length leaves the session alone.
        let deadline = feature.model.deadline
        feature.update { $0.menuBarStyle = .time }
        #expect(feature.model.deadline == deadline)
        await feature.stop()
    }

    @Test func aNewDurationWhileOffStartsNothing() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let feature = harness.feature()
        await feature.start()
        feature.update { $0.duration = .threeHours }
        feature.chooseCustom(20)
        #expect(!feature.model.isEnabled)
        #expect(harness.power.held.isEmpty)
        await feature.stop()
    }

    @Test func settingsChangesAreSavedNormalized() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let feature = harness.feature()
        feature.update { $0.customMinutes = 10_000_000; $0.until = "nonsense" }
        #expect(feature.settings.value.customMinutes == StayAwakeLength.maxMinutes)
        #expect(feature.settings.value.until == "18:00")
    }

    @Test func aSessionFrogDidNotEndIsResumedWhenTheFeatureStarts() async {
        let probe = ManualClock()
        let saved = SessionRecord(startedAt: probe.now.addingTimeInterval(-60), deadline: probe.now.addingTimeInterval(600),
                                  owner: ProcessIdentity(pid: 99_999_999, started: 1), boot: ProcessIdentity.bootTime)
        let harness = Harness(record: saved)
        defer { harness.cleanup() }
        let item = FakeMenuBarItem()
        let feature = harness.feature { item }
        feature.update { $0.menuBarWhileOff = false }
        await feature.start()
        #expect(await eventually { feature.model.isEnabled })
        #expect(feature.model.deadline == saved.deadline)
        #expect(item.isVisible)
        #expect(harness.power.held.count == 2)
        await feature.stop()
        #expect(harness.store.record == nil)
    }

    @Test func turningTheScreenOptionOffKeepsOnlyTheMacAwake() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let feature = harness.feature()
        await feature.start()
        feature.setEnabled(true)
        feature.update { $0.keepScreenOn = false }
        #expect(harness.power.held == [.system])
        await feature.stop()
    }

    @Test func lidClosedModeIsUndoneWhenTheFeatureStops() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let feature = harness.feature()
        feature.update { $0.lidClosed = true }
        await feature.start()
        feature.setEnabled(true)
        await feature.model.waitForLid()
        #expect(await harness.system.disabled)
        await feature.stop()
        #expect(await harness.system.disabled == false)
        #expect(!feature.model.lid.ownsSession)
    }

    @Test func theSettingsPageCanBeBuilt() {
        let harness = Harness()
        defer { harness.cleanup() }
        let feature = harness.feature()
        _ = feature.settingsView()
    }

    @Test func liveMenuBarItemDoesNotRetainFeatureAndDeinitRemovesTerminateObserver() async {
        let harness = Harness()
        defer { harness.cleanup() }
        weak var weakFeature: StayAwakeFeature?
        let heldItem: any StayAwakeMenuBarPresence
        do {
            let feature = harness.feature()
            weakFeature = feature
            // Build the real live MenuBarItem and keep it alive outside this scope to prove its closures do not retain feature.
            heldItem = StayAwakeFeature.makeLiveMenuBarItem(feature)
            await feature.start()
            feature.setEnabled(true)
            #expect(harness.store.record != nil)
            // Drop feature without stop() to verify both deallocation (no retain cycle) and deinit observer removal.
        }
        #expect(!heldItem.isVisible)
        #expect(weakFeature == nil, "MenuBarItem closures must not retain StayAwakeFeature")
        // With feature deallocated, posting willTerminateNotification must not fire a dangling observer.
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(harness.store.record != nil, "deinit removed terminateObserver so late notification does nothing")
    }
}

@MainActor
final class Made {
    var items: [FakeMenuBarItem] = []
}
