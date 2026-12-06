import AppKit
import Foundation
import Synchronization
import Testing
@testable import FrogSensors

/// A reader of recorded values: the first read after a reset is a CPU baseline, later ones read 25%.
final class FakeReader: SensorReader, @unchecked Sendable {
    struct Call: Equatable { let kinds: SensorKinds; let reset: Bool }
    private let lock = NSLock()
    private var _calls: [Call] = []
    var calls: [Call] { lock.withLock { _calls } }

    func read(_ kinds: SensorKinds, reset: Bool) -> SensorSnapshot {
        lock.withLock { _calls.append(Call(kinds: kinds, reset: reset)) }
        var snapshot = SensorSnapshot(kinds: kinds, time: Date())
        if kinds.contains(.cpu) { snapshot.cpu = reset ? .measuring : .value(0.25) }
        if kinds.contains(.gpu) { snapshot.gpu = .value(0.5) }
        if kinds.contains(.memory) { snapshot.memory = MemoryReading(used: 4, total: 16) }
        if kinds.contains(.power) { snapshot.power = PowerReading(batteryPercent: 80) }
        return snapshot
    }
}

/// A sleep/wake source the test drives.
final class FakeSleep: Sendable {
    let stream: AsyncStream<Bool>
    let continuation: AsyncStream<Bool>.Continuation
    init() { (stream, continuation) = AsyncStream.makeStream(of: Bool.self) }
}

func waitUntil(_ timeout: Duration = .seconds(15), _ condition: () async -> Bool) async throws {
    let clock = ContinuousClock(), end = clock.now + timeout
    while clock.now < end {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(2))
    }
    Issue.record("Timed out")
}

/// Collects a subscription's readings in a task the test can cancel.
final class Listener: Sendable {
    private let received = Mutex<[SensorSnapshot]>([])
    private let task = Mutex<Task<Void, Never>?>(nil)
    var readings: [SensorSnapshot] { received.withLock { $0 } }

    init(_ service: any SensorService, _ request: SensorRequest) {
        let stream = service.readings(request)
        let handle = Task { [weak self] in
            for await snapshot in stream { self?.received.withLock { $0.append(snapshot) } }
        }
        task.withLock { $0 = handle }
    }

    func cancel() { task.withLock { $0?.cancel() } }
}

struct SensorServiceTests {
    private func service(_ reader: FakeReader, sleep: FakeSleep = FakeSleep()) -> LiveSensorService {
        LiveSensorService(reader: { reader }, sleepEvents: { sleep.stream })
    }

    @Test func nothingIsReadWithoutASubscriber() async throws {
        let reader = FakeReader()
        let sensors = service(reader)
        try await Task.sleep(for: .milliseconds(50))
        #expect(reader.calls.isEmpty)
        #expect(await sensors.isSampling() == false)
    }

    @Test func aSubscriberGetsABaselineThenValuesAndStopsTheSamplerWhenItLeaves() async throws {
        let reader = FakeReader()
        let sensors = service(reader)
        let listener = Listener(sensors, SensorRequest(kinds: .load, interval: .milliseconds(500)))
        try await waitUntil { listener.readings.count >= 2 }
        #expect(reader.calls.first == .init(kinds: .load, reset: true), "The first reading starts a new baseline")
        #expect(listener.readings[0].cpu == .measuring)
        #expect(listener.readings[1].cpu == .value(0.25))
        #expect(reader.calls.dropFirst().allSatisfy { !$0.reset })
        #expect(await sensors.isSampling())

        listener.cancel()
        try await waitUntil { await sensors.isSampling() == false }
        let count = reader.calls.count
        try await Task.sleep(for: .milliseconds(700))
        #expect(reader.calls.count == count, "Nothing is read once nobody listens")
    }

    @Test func subscribersShareOneSamplerAtTheShortestIntervalAndTheUnionOfKinds() async throws {
        let reader = FakeReader()
        let sensors = service(reader)
        let meter = Listener(sensors, SensorRequest(kinds: .load, interval: .milliseconds(500)))
        try await waitUntil { meter.readings.count >= 2 }
        // A popup opens: power is read at once, without a new baseline.
        let before = reader.calls.count
        let popup = Listener(sensors, SensorRequest(kinds: [.cpu, .power], interval: .seconds(2)))
        try await waitUntil { popup.readings.contains { $0.power != nil } }
        #expect(reader.calls[before].kinds == [.cpu, .gpu, .memory, .power])
        #expect(reader.calls[before].reset == false, "A recent sample keeps the CPU baseline")
        // The popup hears at its own pace, the meter at its.
        try await Task.sleep(for: .milliseconds(1600))
        #expect(popup.readings.count <= 3)
        #expect(meter.readings.count > popup.readings.count)

        popup.cancel()
        try await waitUntil { reader.calls.last?.kinds == .load }
        meter.cancel()
        try await waitUntil { await sensors.isSampling() == false }
    }

    @Test func aNewSubscriberGetsARecentReadingAtOnce() async throws {
        let reader = FakeReader()
        let sensors = service(reader)
        let first = Listener(sensors, SensorRequest(kinds: .load, interval: .seconds(1)))
        try await waitUntil { first.readings.count >= 2 }
        let calls = reader.calls.count
        let second = Listener(sensors, SensorRequest(kinds: [.cpu], interval: .seconds(1)))
        try await waitUntil { !second.readings.isEmpty }
        #expect(second.readings[0].cpu == .value(0.25))
        #expect(reader.calls.count <= calls + 1)
        first.cancel(); second.cancel()
        try await waitUntil { await sensors.isSampling() == false }
    }

    @Test func sleepPausesAndWakeResumesWithANewBaseline() async throws {
        let reader = FakeReader()
        let sleep = FakeSleep()
        let sensors = service(reader, sleep: sleep)
        let listener = Listener(sensors, SensorRequest(kinds: .load, interval: .milliseconds(500)))
        try await waitUntil { listener.readings.count >= 2 }
        sleep.continuation.yield(true)
        try await waitUntil { await sensors.isSampling() == false }
        let asleep = reader.calls.count
        try await Task.sleep(for: .milliseconds(700))
        #expect(reader.calls.count == asleep, "Nothing is read while the Mac sleeps")

        sleep.continuation.yield(false)
        try await waitUntil { reader.calls.count > asleep }
        #expect(reader.calls[asleep].reset, "Counters across a sleep would average the sleep in")
        listener.cancel()
        try await waitUntil { await sensors.isSampling() == false }
    }

    @Test func startStopCyclesLeaveNothingRunning() async throws {
        let reader = FakeReader()
        let sensors = service(reader)
        for _ in 0..<20 {
            let listener = Listener(sensors, SensorRequest(kinds: .load, interval: .milliseconds(500)))
            listener.cancel()
        }
        // Even a subscription that ended before it was registered leaves nothing behind.
        try await waitUntil { await sensors.isSampling() == false }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await sensors.isSampling() == false)
    }

    @Test func intervalsHaveAFloor() {
        #expect(SensorRequest(kinds: .cpu, interval: .milliseconds(10)).interval == SensorRequest.minimumInterval)
        #expect(SensorRequest(kinds: .cpu, interval: .seconds(2)).interval == .seconds(2))
    }

    @Test func sleepFlagsCombine() {
        var state = SleepWake.State()
        func apply(_ change: SleepWake.Change) -> Bool { state.apply(change) }
        #expect(!state.isAsleep)
        #expect(apply(.screens(true)))
        #expect(apply(.system(true)))
        #expect(apply(.system(false)), "Displays still asleep")
        #expect(!apply(.screens(false)))

        #expect(apply(.locked(true)), "Screen lock pauses sampling")
        #expect(apply(.screens(true)))
        #expect(apply(.screens(false)), "Display waking on lock screen stays paused")
        #expect(!apply(.locked(false)), "Unlock resumes sampling")

        #expect(apply(.sessionInactive(true)), "Fast user switching pauses sampling")
        #expect(!apply(.sessionInactive(false)))
    }

    @Test func leavingWhileAsleepResetsBaselineForNextSubscriber() async throws {
        let reader = FakeReader()
        let sleep = FakeSleep()
        let sensors = service(reader, sleep: sleep)
        let first = Listener(sensors, SensorRequest(kinds: .load, interval: .milliseconds(500)))
        try await waitUntil { first.readings.count >= 2 }
        sleep.continuation.yield(true)
        try await waitUntil { await sensors.isSampling() == false }
        let beforeLeave = reader.calls.count
        first.cancel()
        try await Task.sleep(for: .milliseconds(40))

        // Next subscriber arrives after wake: must not receive a stale pre-sleep reading and must reset baselines.
        let second = Listener(sensors, SensorRequest(kinds: .load, interval: .milliseconds(500)))
        try await waitUntil { second.readings.count >= 2 }
        #expect(reader.calls[beforeLeave].reset, "Fresh baseline after a sleep")
        #expect(second.readings[0].cpu == .measuring)
        #expect(second.readings[1].cpu == .value(0.25))
        second.cancel()
        try await waitUntil { await sensors.isSampling() == false }
    }

    @Test func newSubscriberWhileAsleepWaitsForWakeAndGetsFreshBaseline() async throws {
        let reader = FakeReader()
        let sleep = FakeSleep()
        let sensors = service(reader, sleep: sleep)
        let first = Listener(sensors, SensorRequest(kinds: .load, interval: .milliseconds(500)))
        try await waitUntil { first.readings.count >= 2 }
        sleep.continuation.yield(true)
        try await waitUntil { await sensors.isSampling() == false }
        let asleepCount = reader.calls.count

        let second = Listener(sensors, SensorRequest(kinds: .load, interval: .milliseconds(500)))
        try await Task.sleep(for: .milliseconds(100))
        #expect(second.readings.isEmpty, "No stale reading delivered while asleep")
        #expect(reader.calls.count == asleepCount)

        sleep.continuation.yield(false)
        try await waitUntil { second.readings.count >= 2 }
        #expect(reader.calls[asleepCount].reset)
        #expect(await sensors.sampleCount() == reader.calls.count)
        first.cancel(); second.cancel()
        try await waitUntil { await sensors.isSampling() == false }
    }

    @Test func sleepWakeReportsInitialLockedStateAndSerializesTransitions() async throws {
        #expect(SleepWake.isScreenLocked(in: ["CGSSessionScreenIsLocked": 1]))
        #expect(!SleepWake.isScreenLocked(in: ["CGSSessionScreenIsLocked": 0]))
        #expect(!SleepWake.isScreenLocked(in: [:]))

        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        let stream = SleepWake.events(workspace: workspace, distributed: distributed, initialLocked: { true })
        var iterator = stream.makeAsyncIterator()

        // First value reflects that the screen was already locked at subscription time.
        #expect(await iterator.next() == true)

        // Unlocking resumes sampling; subsequent sleep/wake notifications arrive in exact order.
        distributed.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        #expect(await iterator.next() == false)

        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(await iterator.next() == true)
        #expect(await iterator.next() == false)
    }

    @Test func sensorServiceDoesNotRetainEngineAcrossStreamTermination() async throws {
        weak var weakEngine: SensorEngine?
        do {
            let reader = FakeReader()
            let sleep = FakeSleep()
            let sensors = service(reader, sleep: sleep)
            weakEngine = sensors.engine
            let listener = Listener(sensors, SensorRequest(kinds: .load, interval: .milliseconds(500)))
            try await waitUntil { !listener.readings.isEmpty }
            listener.cancel()
            try await waitUntil { await sensors.isSampling() == false }
            sleep.continuation.finish()
        }
        try await waitUntil { weakEngine == nil }
        #expect(weakEngine == nil, "LiveSensorService.readings onTermination must capture engine weakly")
    }
}
