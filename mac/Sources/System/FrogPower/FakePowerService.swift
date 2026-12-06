public import Foundation
import Synchronization

/// Counts assertions instead of taking them. For tests: nothing here touches the Mac's sleep.
public final class FakeAssertionBackend: AssertionBackend {
    private struct State {
        var next: UInt32 = 1
        var live: [UInt32: AwakeAssertionKind] = [:]
        var created = 0
        var activity = 0
        var refuse = false
    }

    private let state = Mutex(State())

    public init() {}

    /// The assertions held now.
    public var held: [AwakeAssertionKind] { state.withLock { $0.live.values.sorted { $0.rawValue < $1.rawValue } } }
    public var createdCount: Int { state.withLock { $0.created } }
    public var activityCount: Int { state.withLock { $0.activity } }
    /// Makes macOS "refuse" every new assertion.
    public func refuse(_ refuse: Bool) { state.withLock { $0.refuse = refuse } }

    public func create(_ kind: AwakeAssertionKind, reason: String) -> UInt32? {
        state.withLock { state in
            guard !state.refuse else { return nil }
            let id = state.next
            state.next += 1
            state.live[id] = kind
            state.created += 1
            return id
        }
    }

    public func release(_ id: UInt32) {
        state.withLock { state in
            precondition(state.live.removeValue(forKey: id) != nil, "Assertion \(id) released twice")
        }
    }

    public func declareUserActivity(reason: String) { state.withLock { $0.activity += 1 } }
}

/// The sleep setting and battery in memory.
public actor FakeSleepSettingSystem: SleepSettingSystem {
    public private(set) var allowed: Bool
    public private(set) var disabled: Bool
    public private(set) var batteryState: PowerBattery
    public private(set) var writes: [Bool] = []
    public private(set) var reads = 0
    public private(set) var accessChecks = 0
    private var failReads = false
    private var denyWrites = false

    public init(allowed: Bool = true, disabled: Bool = false, battery: PowerBattery = PowerBattery(onBattery: false, percent: 80)) {
        self.allowed = allowed
        self.disabled = disabled
        batteryState = battery
    }

    public func setAllowed(_ allowed: Bool) { self.allowed = allowed }
    public func setDisabled(_ disabled: Bool) { self.disabled = disabled }
    public func setBattery(_ battery: PowerBattery) { batteryState = battery }
    public func setFailReads(_ fail: Bool) { failReads = fail }
    public func setDenyWrites(_ deny: Bool) { denyWrites = deny }

    public func hasAccess() async throws -> Bool {
        accessChecks += 1
        return allowed
    }

    public func sleepDisabled() async throws -> Bool {
        reads += 1
        if failReads { throw SleepSettingError.unreadable }
        return disabled
    }

    public func battery() async throws -> PowerBattery { batteryState }

    public func setSleepDisabled(_ value: Bool) async throws {
        guard allowed, !denyWrites else { throw SleepSettingError.permission }
        writes.append(value)
        disabled = value
    }
}

/// A power service for feature tests: assertions are counted, power sources and sleep are sent by the test.
@MainActor
public final class FakePowerService: PowerService {
    public let backend: FakeAssertionBackend
    public let lidClosedSleep: LidClosedSleep
    public var sources: PowerSources?
    public private(set) var quitPrepared = 0
    private let sourceObservers = Observers<PowerSources?>()
    private let sleepObservers = Observers<SleepWakeEvent>()

    public init(backend: FakeAssertionBackend = FakeAssertionBackend(), system: any SleepSettingSystem = FakeSleepSettingSystem(),
                directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("frog-power-\(UUID().uuidString)"),
                sources: PowerSources? = PowerSources(source: .adapter, batteryPercent: 80)) {
        self.backend = backend
        self.sources = sources
        lidClosedSleep = LidClosedSleep(system: system, directory: directory, monitorInterval: .seconds(3600),
                                        openGuide: { _ in throw SleepSettingError.message("No guide in tests") })
    }

    /// The assertions held now.
    public var held: [AwakeAssertionKind] { backend.held }
    public var observesPowerSources: Bool { !sourceObservers.isEmpty }
    public var observesSleepWake: Bool { !sleepObservers.isEmpty }

    public func holdAwake(screen: Bool, reason: String) -> AwakeHold {
        AwakeHold(screen: screen, reason: reason, backend: backend)
    }

    public func powerSources() async -> PowerSources? { sources }

    public func observePowerSources(_ handler: @escaping @MainActor (PowerSources?) -> Void) -> PowerObservation {
        sourceObservers.add(handler) {}
    }

    public func observeSleepWake(_ handler: @escaping @MainActor (SleepWakeEvent) -> Void) -> PowerObservation {
        sleepObservers.add(handler) {}
    }

    public func prepareToQuit() async -> Bool {
        quitPrepared += 1
        return await lidClosedSleep.prepareToQuit()
    }

    /// Sends a power source change to every observer.
    public func send(_ sources: PowerSources?) {
        self.sources = sources
        sourceObservers.send(sources)
    }

    public func send(_ event: SleepWakeEvent) { sleepObservers.send(event) }
}
