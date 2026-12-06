import Foundation
import FrogCore
import FrogInput
import FrogPower
@testable import StayAwakeFeature

/// A clock the test moves. `advance` wakes every wait whose time has come; `jump` moves the time without waking
/// anyone, as a Mac that slept through a deadline does.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private var waiters: [Int: (target: Date, continuation: CheckedContinuation<Void, any Error>)] = [:]
    private var nextID = 0

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = start }

    var now: Date { lock.withLock { current } }
    var pending: Int { lock.withLock { waiters.count } }

    var clock: StayAwakeClock {
        StayAwakeClock(now: { [self] in now }, sleep: { [self] duration in try await sleep(duration) })
    }

    func sleep(_ duration: Duration) async throws {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        let id = lock.withLock { () -> Int in nextID += 1; return nextID }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let ready = lock.withLock { () -> Bool in
                    let target = current.addingTimeInterval(seconds)
                    if target <= current { return true }
                    waiters[id] = (target, continuation)
                    return false
                }
                if ready { continuation.resume() }
            }
        } onCancel: {
            let waiter = lock.withLock { waiters.removeValue(forKey: id) }
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by seconds: TimeInterval) {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, any Error>] in
            current = current.addingTimeInterval(seconds)
            let due = waiters.filter { $0.value.target <= current }
            due.keys.forEach { waiters.removeValue(forKey: $0) }
            return due.values.map(\.continuation)
        }
        ready.forEach { $0.resume() }
    }

    func jump(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

/// Counts the menu bar item instead of putting one in the menu bar.
@MainActor
final class FakeMenuBarItem: StayAwakeMenuBarPresence {
    var isVisible = false { didSet { changes += 1 } }
    var changes = 0
}

/// Lets queued main-actor work run until `condition` holds.
@MainActor
func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<500 {
        if await condition() { return true }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(2))
    }
    return await condition()
}

@MainActor
struct Harness {
    let clock = ManualClock()
    let power: FakePowerService
    let system: FakeSleepSettingSystem
    let input = FakeInputService()
    let actions = ActionRegistry()
    let settings = SettingsStore(persistence: MemorySettingsPersistence(), debounce: .seconds(3600))
    let store: MemorySessionRecordStore
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("frog-stay-awake-\(UUID().uuidString)")
    var items: [FakeMenuBarItem] = []

    init(system: FakeSleepSettingSystem = FakeSleepSettingSystem(), record: SessionRecord? = nil) {
        self.system = system
        power = FakePowerService(system: system, directory: directory)
        store = MemorySessionRecordStore(record)
    }

    func context() -> FeatureContext {
        let services = Services()
        services.register((any PowerService).self, power)
        services.register((any InputService).self, input)
        return FeatureContext(id: StayAwakeFeature.info.id, services: services, actions: actions, settingsStore: settings)
    }

    func feature(menuBar: @escaping @MainActor () -> FakeMenuBarItem = { FakeMenuBarItem() }) -> StayAwakeFeature {
        StayAwakeFeature(context: context(), clock: clock.clock, store: store, menuBarItem: { _ in menuBar() })
    }

    func model() -> StayAwakeModel {
        StayAwakeModel(power: power, clock: clock.clock, store: store)
    }

    func cleanup() { try? FileManager.default.removeItem(at: directory) }
}
