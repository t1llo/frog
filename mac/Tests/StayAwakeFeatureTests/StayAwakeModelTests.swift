import Foundation
import FrogPower
import Testing
@testable import StayAwakeFeature

@MainActor
@Suite struct StayAwakeModelTests {
    @Test func startsOffAndHoldsNothing() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        await model.refresh()
        #expect(!model.isEnabled)
        #expect(harness.power.held.isEmpty)
        #expect(model.title == "Sleeps as usual")
        #expect(!harness.power.observesSleepWake)
    }

    @Test func aSessionNeedsNoSetupAndKeepsTheScreenOn() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        model.turnOn(.untilOff)
        #expect(model.isEnabled)
        #expect(model.deadline == nil)
        #expect(harness.power.held == [.display, .system])
        #expect(model.title == "Awake until turned off")
        #expect(harness.store.record?.deadline == nil)
        #expect(harness.store.record?.owner == .current)
        #expect(harness.power.observesSleepWake, "Waking is watched while a session runs")
        model.turnOff()
        #expect(!model.isEnabled)
        #expect(harness.power.held.isEmpty)
        #expect(harness.store.record == nil)
        #expect(!harness.power.observesSleepWake)
        await model.waitForLid()
        #expect(await harness.system.reads == 0, "A plain session never touches the sleep setting")
    }

    @Test func aTimedSessionEndsAtItsDeadlineByItself() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        model.turnOn(.minutes(60))
        #expect(model.deadline == harness.clock.now.addingTimeInterval(3600))
        #expect(await eventually { harness.clock.pending == 1 })
        harness.clock.advance(by: 59 * 60)
        await Task.yield()
        #expect(model.isEnabled)
        harness.clock.advance(by: 60)
        #expect(await eventually { !model.isEnabled })
        #expect(harness.power.held.isEmpty)
        #expect(harness.store.record == nil)
        // And it can be started again.
        model.turnOn(.minutes(30))
        #expect(model.isEnabled && harness.power.held.count == 2)
        model.turnOff()
    }

    @Test func turningOffCancelsTheTimerSoAnOldDeadlineCannotEndANewSession() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        model.turnOn(.minutes(10))
        #expect(await eventually { harness.clock.pending == 1 })
        model.turnOff()
        #expect(await eventually { harness.clock.pending == 0 })
        model.turnOn(.untilOff)
        harness.clock.advance(by: 3600)
        await Task.yield()
        #expect(model.isEnabled)
        model.turnOff()
    }

    @Test func wakingAfterTheDeadlineEndsTheSession() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        model.turnOn(.minutes(5))
        // The Mac slept through the deadline; the timer has not fired yet.
        harness.clock.jump(by: 600)
        #expect(model.isEnabled)
        harness.power.send(.didWake)
        #expect(!model.isEnabled)
        #expect(harness.power.held.isEmpty)
    }

    @Test func expireIfDueEndsOnlyASessionWhoseTimeIsUp() {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        model.turnOn(.minutes(5))
        model.expireIfDue()
        #expect(model.isEnabled)
        harness.clock.jump(by: 300)
        model.expireIfDue()
        #expect(!model.isEnabled)
    }

    @Test func changingTheScreenSettingSwapsTheHoldWithoutAGap() {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        model.turnOn(.untilOff)
        #expect(harness.power.held == [.display, .system])
        model.configure(keepScreenOn: false, lidClosed: false)
        #expect(harness.power.held == [.system])
        #expect(harness.power.backend.createdCount == 3, "The new hold was taken before the old one went")
        model.configure(keepScreenOn: true, lidClosed: false)
        #expect(harness.power.held == [.display, .system])
        model.turnOff()
        #expect(harness.power.held.isEmpty)
        // While off, the setting changes nothing.
        model.configure(keepScreenOn: false, lidClosed: false)
        #expect(harness.power.held.isEmpty)
    }

    @Test func turningOnTwiceKeepsOneHold() {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        model.turnOn(.untilOff)
        model.turnOn(.minutes(30))
        #expect(harness.power.held.count == 2)
        #expect(harness.power.backend.createdCount == 2)
        model.turnOff()
        #expect(harness.power.held.isEmpty)
    }

    @Test func aRefusedAssertionIsSaid() {
        let harness = Harness()
        defer { harness.cleanup() }
        harness.power.backend.refuse(true)
        let model = harness.model()
        model.turnOn(.untilOff)
        #expect(model.notice == StayAwakeModel.assertionRefused)
        model.turnOff()
        #expect(model.notice == nil)
    }

    @Test func droppingTheModelReleasesItsHold() {
        let harness = Harness()
        defer { harness.cleanup() }
        var model: StayAwakeModel? = harness.model()
        model?.turnOn(.untilOff)
        #expect(harness.power.held.count == 2)
        model = nil
        #expect(harness.power.held.isEmpty)
    }

    @Test func captionsSayHowLongIsLeft() {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        #expect(model.caption(at: harness.clock.now) == "Your Mac sleeps when idle. Turn this on to keep it awake.")
        model.turnOn(.minutes(90))
        #expect(model.caption(at: harness.clock.now).hasSuffix("left. The screen stays on."))
        #expect(model.description(at: harness.clock.now).hasSuffix(" · 1h 30m left"))
        model.configure(keepScreenOn: false, lidClosed: false)
        #expect(model.caption(at: harness.clock.now).hasSuffix("The screen can sleep."))
        model.turnOff()
    }

    // MARK: Lid closed

    @Test func lidClosedModeSwitchesTheSleepSettingWithTheSession() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        model.configure(keepScreenOn: true, lidClosed: true)
        model.lid.start()
        model.turnOn(.untilOff)
        await model.waitForLid()
        #expect(model.lid.isEnabled && model.lid.ownsSession && model.lidCovered)
        #expect(harness.power.observesPowerSources, "A lid-closed session watches the battery")
        model.turnOff()
        await model.waitForLid()
        #expect(!model.lid.isEnabled && !model.lid.ownsSession)
        #expect(await harness.system.writes == [true, false])
        #expect(!harness.power.observesPowerSources)
    }

    @Test func lidClosedModeWithoutSetupStillKeepsTheMacAwake() async {
        let harness = Harness(system: FakeSleepSettingSystem(allowed: false))
        defer { harness.cleanup() }
        let model = harness.model()
        model.configure(keepScreenOn: true, lidClosed: true)
        model.turnOn(.untilOff)
        await model.waitForLid()
        #expect(model.isEnabled)
        #expect(harness.power.held.count == 2)
        #expect(model.notice == StayAwakeModel.lidNeedsSetup)
        #expect(await harness.system.writes.isEmpty)
        // Setup finished in Terminal: the running session now covers a closed lid.
        await harness.system.setAllowed(true)
        await model.lid.refreshAccess(force: true)
        model.accessMayHaveChanged()
        await model.waitForLid()
        #expect(model.lid.ownsSession)
        #expect(model.notice == nil)
        model.turnOff()
        await model.waitForLid()
        #expect(model.notice == nil)
        #expect(await harness.system.disabled == false)
    }

    @Test func aLowBatteryEndsTheLidClosedPartAndKeepsTheSession() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        model.configure(keepScreenOn: true, lidClosed: true)
        model.turnOn(.untilOff)
        await model.waitForLid()
        #expect(model.lid.ownsSession)
        await harness.system.setBattery(PowerBattery(onBattery: true, percent: 12))
        harness.power.send(PowerSources(source: .battery, batteryPercent: 12))
        #expect(await eventually { !model.lid.ownsSession })
        #expect(model.lid.notice == "Low battery · Sleep restored")
        #expect(model.isEnabled && harness.power.held.count == 2)

        // Opening the popup or page triggers refresh() and accessMayHaveChanged(): neither may undo the low-battery
        // restore or wipe the notice, even if the Mac is plugged back in.
        await model.refresh()
        await model.lid.refreshAccess()
        model.accessMayHaveChanged()
        await model.waitForLid()
        #expect(!model.lid.ownsSession)
        #expect(!model.lid.isEnabled)
        #expect(model.lid.notice == "Low battery · Sleep restored")

        await harness.system.setBattery(PowerBattery(onBattery: false, percent: 80))
        await model.refresh()
        model.accessMayHaveChanged()
        await model.waitForLid()
        #expect(!model.lid.ownsSession, "Plugging back in and opening the popup must not silently re-enable lid-closed sleep")
        #expect(!model.lid.isEnabled)
        #expect(model.lid.notice == "Low battery · Sleep restored")
        #expect(await harness.system.writes == [true, false])

        model.turnOff()
        await model.waitForLid()
    }

    @Test func switchingLidClosedOffDuringASessionRestoresSleep() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        model.configure(keepScreenOn: true, lidClosed: true)
        model.turnOn(.untilOff)
        await model.waitForLid()
        model.configure(keepScreenOn: true, lidClosed: false)
        await model.waitForLid()
        #expect(!model.lid.ownsSession)
        #expect(await harness.system.disabled == false)
        #expect(model.isEnabled)
        await model.shutdown()
    }

    @Test func shutdownEndsEverything() async {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        model.configure(keepScreenOn: true, lidClosed: true)
        model.turnOn(.minutes(30))
        await model.waitForLid()
        await model.shutdown()
        #expect(!model.isEnabled)
        #expect(harness.power.held.isEmpty)
        #expect(!model.lid.ownsSession && !model.lid.featureEnabled)
        #expect(await harness.system.disabled == false)
        #expect(harness.store.record == nil)
        #expect(await eventually { harness.clock.pending == 0 })
        #expect(!harness.power.observesSleepWake && !harness.power.observesPowerSources)
    }

    // MARK: Crash recovery

    @Test func quittingInOrderLeavesNoSessionToResume() {
        let harness = Harness()
        defer { harness.cleanup() }
        let model = harness.model()
        model.turnOn(.untilOff)
        #expect(harness.store.record != nil)
        model.applicationWillTerminate()
        #expect(harness.store.record == nil)
    }

    @Test func theFileStoreKeepsWritesInOrderAndRemovesAtOnceOnQuit() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("frog-record-\(UUID().uuidString)/state.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = FileSessionRecordStore(url: url)
        #expect(await store.load() == nil)
        let first = SessionRecord(startedAt: Date(timeIntervalSince1970: 1), deadline: nil, owner: .current, boot: 7)
        let second = SessionRecord(startedAt: Date(timeIntervalSince1970: 2), deadline: Date(timeIntervalSince1970: 9),
                                   owner: .current, boot: 7)
        store.save(first)
        store.save(second)
        #expect(await store.load() == second)
        store.save(nil)
        #expect(await store.load() == nil)
        store.save(first)
        store.removeNow()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try Data("garbage".utf8).write(to: url)
        #expect(await store.load() == nil, "A record that cannot be read is not resumed")
    }

    func record(started: TimeInterval, deadline: TimeInterval?, clock: ManualClock, boot: Int64? = 42,
                owner: ProcessIdentity = ProcessIdentity(pid: 99_999_999, started: 1)) -> SessionRecord {
        SessionRecord(startedAt: clock.now.addingTimeInterval(started), deadline: deadline.map { clock.now.addingTimeInterval($0) },
                      owner: owner, boot: boot)
    }

    @Test func aSessionFrogDidNotEndIsResumedForTheTimeLeft() async {
        let saved = record(started: -600, deadline: 600, clock: ManualClock())
        let harness = Harness(record: saved)
        defer { harness.cleanup() }
        let model = harness.model()
        model.configure(keepScreenOn: true, lidClosed: true)
        await model.resumeInterruptedSession(boot: 42)
        #expect(model.isEnabled && model.resumed)
        #expect(model.startedAt == saved.startedAt && model.deadline == saved.deadline)
        #expect(harness.power.held.count == 2)
        #expect(harness.store.record?.owner == .current, "The record now names this run")
        await model.waitForLid()
        #expect(await harness.system.writes.isEmpty, "A resumed session never turns the lid-closed setting on by itself")
        model.turnOff()
        await model.waitForLid()
    }

    @Test func recordsThatCannotBeResumedAreRemoved() async {
        for (deadline, boot) in [(-1.0, Int64(42)), (600, 41)] as [(TimeInterval, Int64)] {
            let probe = ManualClock()
            let harness = Harness(record: record(started: -600, deadline: deadline, clock: probe, boot: 42))
            defer { harness.cleanup() }
            let model = harness.model()
            await model.resumeInterruptedSession(boot: boot)
            #expect(!model.isEnabled)
            #expect(harness.store.record == nil)
            #expect(harness.power.held.isEmpty)
        }
        let probe = ManualClock()
        let harness = Harness(record: record(started: -600, deadline: nil, clock: probe, boot: nil))
        let model = harness.model()
        await model.resumeInterruptedSession(boot: nil)
        #expect(!model.isEnabled, "Without the boot time a restart cannot be ruled out")
    }

    @Test func aSessionOfAnotherRunningFrogIsLeftAlone() async {
        let probe = ManualClock()
        let other = ProcessIdentity(pid: getppid(), started: ProcessIdentity.processStart(getppid()))
        let saved = record(started: -60, deadline: nil, clock: probe, boot: 42, owner: other)
        let harness = Harness(record: saved)
        defer { harness.cleanup() }
        let model = harness.model()
        await model.resumeInterruptedSession(boot: 42)
        #expect(!model.isEnabled)
        #expect(harness.store.record == saved)
    }

    @Test func aSessionStartedWhileTheRecordIsReadWins() async {
        let probe = ManualClock()
        let harness = Harness(record: record(started: -60, deadline: 3600, clock: probe))
        defer { harness.cleanup() }
        let model = harness.model()
        let resume = Task { await model.resumeInterruptedSession(boot: 42) }
        model.turnOn(.minutes(5))
        await resume.value
        #expect(model.deadline == harness.clock.now.addingTimeInterval(300))
        #expect(!model.resumed)
        model.turnOff()
    }
}
