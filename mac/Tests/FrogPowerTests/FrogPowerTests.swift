import Foundation
import IOKit.ps
import Testing
@testable import FrogPower

@MainActor
@Suite struct AwakeHoldTests {
    @Test func aHoldWithTheScreenTakesBothAssertionsAndCountsAsActivity() {
        let backend = FakeAssertionBackend()
        let hold = AwakeHold(screen: true, reason: "test", backend: backend)
        #expect(backend.held == [.display, .system])
        #expect(backend.activityCount == 1)
        #expect(hold.isHolding)
        hold.release()
        #expect(backend.held.isEmpty)
        #expect(hold.isReleased)
        hold.release()  // A second release does nothing.
        #expect(backend.held.isEmpty)
    }

    @Test func aHoldWithoutTheScreenKeepsOnlyTheSystemAwake() {
        let backend = FakeAssertionBackend()
        let hold = AwakeHold(screen: false, reason: "test", backend: backend)
        #expect(backend.held == [.system])
        #expect(backend.activityCount == 0)
        hold.release()
    }

    @Test func aDroppedHoldReleasesItsAssertions() {
        let backend = FakeAssertionBackend()
        var hold: AwakeHold? = AwakeHold(screen: true, reason: "test", backend: backend)
        #expect(hold?.isHolding == true)
        hold = nil
        #expect(backend.held.isEmpty)
    }

    @Test func aRefusedAssertionIsReportedNotHidden() {
        let backend = FakeAssertionBackend()
        backend.refuse(true)
        let hold = AwakeHold(screen: false, reason: "test", backend: backend)
        #expect(!hold.isHolding)
        #expect(backend.held.isEmpty)
    }

    @Test func theFakeServiceHandsOutHoldsAndObservations() {
        let power = FakePowerService()
        let hold = power.holdAwake(screen: true, reason: "test")
        #expect(power.held.count == 2)
        var received: [SleepWakeEvent] = []
        var observation: PowerObservation? = power.observeSleepWake { received.append($0) }
        #expect(power.observesSleepWake)
        power.send(.didWake)
        #expect(received == [.didWake])
        observation?.cancel()
        observation = nil
        #expect(!power.observesSleepWake)
        power.send(.willSleep)
        #expect(received == [.didWake])
        hold.release()
        #expect(power.held.isEmpty)
    }

    @Test func droppingAnObservationEndsIt() {
        let power = FakePowerService()
        var sources: [PowerSources?] = []
        do {
            let observation = power.observePowerSources { sources.append($0) }
            power.send(PowerSources(source: .battery, batteryPercent: 50))
            _ = observation
        }
        #expect(!power.observesPowerSources)
        power.send(nil)
        #expect(sources.count == 1)
    }
}

@Suite struct PowerSourcesTests {
    @Test func readsTheInternalBatteryAndTheSourceInUse() {
        let sources = PowerSources(providing: kIOPSBatteryPowerValue, descriptions: [
            [kIOPSTypeKey: "UPS", kIOPSCurrentCapacityKey: 10, kIOPSMaxCapacityKey: 100],
            [kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSCurrentCapacityKey: 37, kIOPSMaxCapacityKey: 50, kIOPSIsChargingKey: true],
        ])
        #expect(sources.source == .battery)
        #expect(sources.batteryPercent == 74)
        #expect(sources.charging)
        #expect(sources.onBattery)
    }

    @Test func ignoresImpossibleCharges() {
        let sources = PowerSources(providing: kIOPSACPowerValue, descriptions: [
            [kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSCurrentCapacityKey: 120, kIOPSMaxCapacityKey: 100],
        ])
        #expect(sources.source == .adapter)
        #expect(sources.batteryPercent == nil)
        #expect(PowerSources(providing: nil, descriptions: []).source == nil)
    }

    @Test func aBatteryWhoseChargeCannotBeReadIsUnreadableNotHigh() throws {
        #expect(throws: SleepSettingError.unreadable) { try PowerBattery.from(nil) }
        #expect(throws: SleepSettingError.unreadable) { try PowerBattery.from(PowerSources(source: .battery, batteryPercent: nil)) }
        #expect(throws: SleepSettingError.unreadable) { try PowerBattery.from(PowerSources(source: nil, batteryPercent: 50)) }
        let desktop = try PowerBattery.from(PowerSources(source: .adapter, batteryPercent: nil))
        #expect(!desktop.onBattery && !desktop.isLow)
    }

    @Test func onlyAnUnpluggedBatteryUnderTwentyPercentIsLow() {
        #expect(PowerBattery(onBattery: true, percent: 19).isLow)
        #expect(!PowerBattery(onBattery: true, percent: 20).isLow)
        #expect(!PowerBattery(onBattery: false, percent: 5).isLow)
        #expect(!PowerBattery(onBattery: true, percent: nil).isLow)
    }
}

@Suite struct SleepSettingParsingTests {
    @Test func readsTheExactSettingFromPmset() throws {
        #expect(try NativeSleepSettingSystem.parseSleepDisabled("System-wide power settings:\n SleepDisabled\t\t1\nCurrently in use:\n sleep 1") == true)
        #expect(try NativeSleepSettingSystem.parseSleepDisabled("System-wide power settings:\n SleepDisabled\t\t0\nCurrently in use:\n") == false)
        // macOS leaves the line out while the default is in use.
        #expect(try NativeSleepSettingSystem.parseSleepDisabled("System-wide power settings:\nCurrently in use:\n standby 1") == false)
        #expect(throws: SleepSettingError.unreadable) { try NativeSleepSettingSystem.parseSleepDisabled("SleepDisabled 2") }
        #expect(throws: SleepSettingError.unreadable) { try NativeSleepSettingSystem.parseSleepDisabled("garbage") }
        // A setting whose name only starts the same is not it.
        #expect(try NativeSleepSettingSystem.parseSleepDisabled("System-wide power settings:\n SleepDisabledX 1\nCurrently in use:") == false)
    }

    @Test func theEffectivePolicyMustExplicitlyDisableAuthentication() {
        #expect(NativeSleepSettingSystem.allowsWithoutPassword("Sudoers entry:\n    Options: !authenticate\n    Commands:\n\t/usr/bin/pmset -a disablesleep 0"))
        #expect(NativeSleepSettingSystem.allowsWithoutPassword("Options: setenv, !authenticate"))
        #expect(!NativeSleepSettingSystem.allowsWithoutPassword("Options: authenticate"))
        #expect(!NativeSleepSettingSystem.allowsWithoutPassword("Options: !authenticate_other"))
        #expect(!NativeSleepSettingSystem.allowsWithoutPassword("Options: !authenticate, authenticate"))
        #expect(!NativeSleepSettingSystem.allowsWithoutPassword("/usr/bin/pmset -a disablesleep 0"))
        #expect(!NativeSleepSettingSystem.allowsWithoutPassword("sudo: a password is required"))
        #expect(!NativeSleepSettingSystem.allowsWithoutPassword("Options: !authenticate\nOptions: authenticate"))
    }
}

@Suite struct ProcessIdentityTests {
    @Test func namesThisRunAndTellsWhetherAnotherStillRuns() throws {
        let me = ProcessIdentity.current
        #expect(me.started != nil)
        #expect(!me.runsElsewhere, "This process is not elsewhere")
        let parent = ProcessIdentity(pid: getppid(), started: ProcessIdentity.processStart(getppid()))
        #expect(parent.runsElsewhere)
        // The same id with another start time is another run: the id was reused.
        #expect(!ProcessIdentity(pid: parent.pid, started: (parent.started ?? 0) + 1).runsElsewhere)
        #expect(!ProcessIdentity(pid: parent.pid, started: nil).runsElsewhere)
        #expect(ProcessIdentity.bootTime != nil)
    }
}

@Suite struct SetupGuideTests {
    @Test func theTerminalSessionQuotesPathsAndReplacesItsShell() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("frog-guide-\(UUID().uuidString)/A user's folder")
        defer { try? FileManager.default.removeItem(at: parent.deletingLastPathComponent()) }
        let session = try SetupGuide.prepare(.reset, directory: parent)
        let data = try Data(contentsOf: session.launcher)
        let profile = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(profile["shellExitAction"] as? Int == 0)
        #expect(profile["RunCommandAsShell"] as? Bool == false)
        let command = try #require(profile["CommandString"] as? String)
        #expect(command.hasPrefix("exec "))
        #expect(command.contains("'reset'"))
        #expect(command.contains("user'\\''s folder"))
        #expect(!command.contains("sudo"), "Terminal opens the guide; privileged commands need its explanation and confirmation")
        let attributes = try FileManager.default.attributesOfItem(atPath: session.script.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o700)
        let folder = try FileManager.default.attributesOfItem(atPath: session.folder.path)
        #expect((folder[.posixPermissions] as? Int) == 0o700)
        #expect(try String(contentsOf: session.script, encoding: .utf8) == SetupGuide.script)
        session.remove()
        #expect(!FileManager.default.fileExists(atPath: session.folder.path))
    }

    @Test func theGuideAllowsOnlyTheTwoFixedCommands() {
        #expect(SetupGuide.script.contains("NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"))
        #expect(SetupGuide.script.contains("RULE_FILE=/etc/sudoers.d/frog-awake"))
        #expect(SetupGuide.script.hasPrefix("#!/usr/bin/env bash"))
    }

    @Test func waitingEndsWithTheResultTheGuideWrote() async throws {
        let session = try SetupGuide.prepare(.setup)
        defer { session.remove() }
        try "success\n".write(to: session.resultFile, atomically: true, encoding: .utf8)
        #expect(try await session.waitForResult(poll: .milliseconds(5)) == .success)
    }

    @Test func aGuideThatWasKilledBeforeItReportedEndsTheWait() async throws {
        let session = try SetupGuide.prepare(.setup)
        defer { session.remove() }
        // A process id that no process has.
        try "99999999\n".write(to: session.processFile, atomically: true, encoding: .utf8)
        #expect(try await session.waitForResult(poll: .milliseconds(5)) == .failed)
    }

    @Test func theGuideScriptParsesInBash() throws {
        let session = try SetupGuide.prepare(.setup)
        defer { session.remove() }
        let bash = Process()
        bash.executableURL = URL(fileURLWithPath: "/bin/bash")
        bash.arguments = ["-n", session.script.path]
        try bash.run()
        bash.waitUntilExit()
        #expect(bash.terminationStatus == 0)
    }
}
