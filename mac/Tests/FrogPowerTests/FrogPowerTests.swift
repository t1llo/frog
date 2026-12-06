import Foundation
import IOKit.ps
import Synchronization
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

    @Test func runProcessDrainsLargeOutputWithoutPipeDeadlock() async throws {
        // 128 KB exceeds macOS pipe buffer capacity (16–64 KB) and would deadlock if drained after exit.
        let result = try await NativeSleepSettingSystem.runProcess(
            "/usr/bin/python3", ["-c", "import sys; sys.stdout.write('x' * 131072)"], timeout: .seconds(5))
        #expect(result.status == 0)
        #expect(result.output.count == 131_072)
    }

    @Test func runProcessTerminatesSubprocessPromptlyOnTaskCancellation() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let task = Task {
            try await NativeSleepSettingSystem.runProcess("/bin/sleep", ["30"], timeout: .seconds(10))
        }
        try await Task.sleep(for: .milliseconds(80))
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // Expected.
        }
        let elapsed = clock.now - start
        #expect(elapsed < .seconds(2), "Cancelled subprocess must terminate promptly, took \(elapsed)")
    }
}

@MainActor
@Suite struct LivePowerServiceTests {
    @Test func rescansWhenTransitionArrivesDuringInFlightRead() async throws {
        let call = Mutex(0)
        let (firstEntered, enteredContinuation) = AsyncStream.makeStream(of: Void.self)
        let releaseFirst = DispatchSemaphore(value: 0)
        let service = LivePowerService(backend: FakeAssertionBackend()) {
            let n = call.withLock { c -> Int in c += 1; return c }
            if n == 1 {
                enteredContinuation.yield()
                enteredContinuation.finish()
                _ = releaseFirst.wait(timeout: .now() + 2)
                return PowerSources(source: .battery, batteryPercent: 80)
            }
            return PowerSources(source: .adapter, batteryPercent: 79)
        }
        var received: [PowerSources?] = []
        let obs = service.observePowerSources { received.append($0) }
        defer { obs.cancel() }

        // Trigger first read and wait until it is in flight.
        service.sourcesChanged()
        for await _ in firstEntered {}
        // Trigger a second transition while the first read is still in flight.
        service.sourcesChanged()
        releaseFirst.signal()

        for _ in 0..<200 where received.count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(received.count == 2)
        #expect(received[0]?.batteryPercent == 80)
        #expect(received[1]?.source == .adapter)
    }

    @Test func deinitCleansUpObserversWithoutRetainCycle() {
        weak var weakService: LivePowerService?
        do {
            let service = LivePowerService(backend: FakeAssertionBackend()) { nil }
            weakService = service
            let obs1 = service.observePowerSources { _ in }
            let obs2 = service.observeSleepWake { _ in }
            _ = (obs1, obs2)
        }
        #expect(weakService == nil)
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
