import Foundation
import Testing
@testable import FrogPower

/// The lid-closed setting against an in-memory pmset: nothing here changes the Mac.
@MainActor
@Suite struct LidClosedSleepTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("frog-lid-\(UUID().uuidString)")

    func make(_ system: FakeSleepSettingSystem, enabled: Bool = true, started: Bool = true) -> LidClosedSleep {
        let lid = LidClosedSleep(system: system, directory: directory, monitorInterval: .seconds(3600), enabled: enabled,
                                 openGuide: { _ in throw SleepSettingError.message("No guide in tests") })
        if started { lid.start() }
        return lid
    }

    func cleanup() { try? FileManager.default.removeItem(at: directory) }

    func marker(_ lid: LidClosedSleep) -> ProcessIdentity? {
        (try? Data(contentsOf: lid.sessionFile)).flatMap { try? JSONDecoder().decode(ProcessIdentity.self, from: $0) }
    }

    @Test func turningOnWritesTheMarkerFirstAndTurningOffRestoresSleep() async throws {
        defer { cleanup() }
        let system = FakeSleepSettingSystem()
        let lid = make(system)
        await lid.waitForOperation()
        #expect(lid.hasReadState && !lid.isEnabled)
        lid.setEnabled(true)
        await lid.waitForOperation()
        #expect(lid.isEnabled && lid.ownsSession)
        #expect(await system.disabled)
        #expect(marker(lid) == ProcessIdentity.current, "The marker names the process that owns the session")
        lid.setEnabled(false)
        await lid.waitForOperation()
        #expect(!lid.isEnabled && !lid.ownsSession)
        #expect(await system.writes == [true, false])
        #expect(marker(lid) == nil)
    }

    @Test func nothingIsReadUntilTheFeatureIsOn() async {
        defer { cleanup() }
        let system = FakeSleepSettingSystem()
        let lid = make(system, enabled: false)
        await lid.waitForOperation()
        await lid.refresh()
        #expect(await system.reads == 0)
        #expect(await system.accessChecks == 0)
        lid.configureFeature(enabled: true)
        await lid.waitForOperation()
        #expect(await system.reads == 1)
        #expect(lid.accessState == .ready)
    }

    @Test func withoutAccessNothingChangesAndSetupIsAskedFor() async {
        defer { cleanup() }
        let system = FakeSleepSettingSystem(allowed: false)
        let lid = make(system)
        await lid.waitForOperation()
        #expect(lid.accessState == .needsSetup)
        lid.setEnabled(true)
        await lid.waitForOperation()
        #expect(!lid.isEnabled && !lid.ownsSession)
        #expect(lid.error == SleepSettingError.permission.errorDescription)
        #expect(await system.writes.isEmpty)
        #expect(marker(lid) == nil)
    }

    @Test func refusesToStartOnALowBatteryAndEndsWhenTheBatteryRunsLow() async {
        defer { cleanup() }
        let system = FakeSleepSettingSystem(battery: PowerBattery(onBattery: true, percent: 15))
        let lid = make(system)
        await lid.waitForOperation()
        lid.setEnabled(true)
        await lid.waitForOperation()
        #expect(!lid.isEnabled)
        #expect(lid.error == SleepSettingError.lowBattery.errorDescription)

        await system.setBattery(PowerBattery(onBattery: false, percent: 15))
        lid.setEnabled(true)
        await lid.waitForOperation()
        #expect(lid.isEnabled, "Plugged in, a low charge does not matter")
        await system.setBattery(PowerBattery(onBattery: true, percent: 19))
        await lid.refresh()
        #expect(!lid.isEnabled && !lid.ownsSession)
        #expect(lid.notice == "Low battery · Sleep restored")
        #expect(await system.disabled == false)
    }

    @Test func aCommandThatSucceedsStillNeedsTheSettingToReadBack() async {
        defer { cleanup() }
        let system = FakeSleepSettingSystem()
        let lid = make(system)
        await lid.waitForOperation()
        await system.setFailReads(true)
        lid.setEnabled(true)
        await lid.waitForOperation()
        #expect(!lid.isEnabled)
        #expect(!lid.hasReadState)
        #expect(await system.writes.isEmpty)
    }

    @Test func aFailedReadbackKeepsOwnershipUntilTheSettingCanBeRestored() async {
        defer { cleanup() }
        let system = FakeSleepSettingSystem()
        let lid = make(system)
        await lid.waitForOperation()
        lid.setEnabled(true)
        await lid.waitForOperation()
        await system.setDenyWrites(true)
        await lid.restoreOwnSession()
        #expect(lid.ownsSession, "Sleep was not restored, so Frog still owns the setting")
        #expect(marker(lid) != nil)
        await system.setDenyWrites(false)
        await lid.restoreOwnSession()
        #expect(!lid.ownsSession)
        #expect(await system.disabled == false)
    }

    @Test func aSettingSwitchedOffOutsideFrogEndsFrogsSession() async {
        defer { cleanup() }
        let system = FakeSleepSettingSystem()
        let lid = make(system)
        await lid.waitForOperation()
        lid.setEnabled(true)
        await lid.waitForOperation()
        await system.setDisabled(false)
        await lid.refresh()
        #expect(!lid.ownsSession && !lid.isEnabled)
        #expect(marker(lid) == nil)
    }

    @Test func quittingRestoresSleepAndAFailureKeepsOwnership() async {
        defer { cleanup() }
        let system = FakeSleepSettingSystem()
        let lid = make(system)
        await lid.waitForOperation()
        lid.setEnabled(true)
        await lid.waitForOperation()
        await system.setDenyWrites(true)
        #expect(await lid.prepareToQuit() == false)
        #expect(lid.ownsSession && lid.needsQuitCleanup)
        await system.setDenyWrites(false)
        #expect(await lid.prepareToQuit())
        #expect(!lid.ownsSession)
        #expect(await system.disabled == false)
    }

    @Test func aLaunchAfterACrashRestoresSleepAndNeverResumes() async throws {
        defer { cleanup() }
        let system = FakeSleepSettingSystem(disabled: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // A run of Frog that is gone: no process has this id.
        let crashed = ProcessIdentity(pid: 99_999_999, started: 1)
        try JSONEncoder().encode(crashed).write(to: directory.appendingPathComponent("stay-awake-session.json"))
        let lid = make(system, enabled: false)
        await lid.waitForOperation()
        #expect(await system.writes == [false])
        #expect(!lid.ownsSession && !lid.isEnabled)
        #expect(marker(lid) == nil)
    }

    @Test func aMarkerThatCannotBeReadStillRestoresSleep() async throws {
        defer { cleanup() }
        let system = FakeSleepSettingSystem(disabled: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("stay-awake-session.json"))
        let lid = make(system, enabled: false)
        await lid.waitForOperation()
        #expect(await system.writes == [false])
        #expect(!lid.ownsSession)
    }

    @Test func aFrogStartedBesideARunningOneLeavesItsSessionAlone() async throws {
        defer { cleanup() }
        let system = FakeSleepSettingSystem(disabled: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let other = ProcessIdentity(pid: getppid(), started: ProcessIdentity.processStart(getppid()))
        try JSONEncoder().encode(other).write(to: directory.appendingPathComponent("stay-awake-session.json"))
        let lid = make(system, enabled: true)
        await lid.waitForOperation()
        #expect(await system.writes.isEmpty)
        #expect(lid.isEnabled && !lid.ownsSession)
        #expect(marker(lid) == other)
    }

    @Test func anotherAppsSettingIsShownButNeverChangedAtLaunch() async {
        defer { cleanup() }
        let system = FakeSleepSettingSystem(disabled: true)
        let lid = make(system, enabled: true)
        await lid.waitForOperation()
        #expect(lid.isEnabled && !lid.ownsSession)
        #expect(await system.writes.isEmpty)
    }

    @Test func switchingTheFeatureOffDropsAStateThatIsNoLongerRead() async {
        defer { cleanup() }
        let system = FakeSleepSettingSystem(disabled: true)
        let lid = make(system, enabled: true)
        await lid.waitForOperation()
        #expect(lid.hasReadState)
        lid.configureFeature(enabled: false)
        #expect(!lid.hasReadState && !lid.isEnabled)
    }
}
