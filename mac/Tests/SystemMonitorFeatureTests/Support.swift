import Foundation
import FrogSensors
import Testing

/// A sensor service whose readings the test sends, recording what is subscribed.
final class FakeSensors: SensorService, @unchecked Sendable {
    private let lock = NSLock()
    private var active: [UUID: (request: SensorRequest, continuation: AsyncStream<SensorSnapshot>.Continuation)] = [:]
    private var _subscribed: [SensorRequest] = []

    /// What is subscribed now.
    var requests: [SensorRequest] { lock.withLock { active.values.map(\.request) } }
    /// Every subscription ever made, in order.
    var subscribed: [SensorRequest] { lock.withLock { _subscribed } }

    func readings(_ request: SensorRequest) -> AsyncStream<SensorSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: SensorSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        lock.withLock {
            active[id] = (request, continuation)
            _subscribed.append(request)
        }
        continuation.onTermination = { [weak self] _ in self?.lock.withLock { _ = self?.active.removeValue(forKey: id) } }
        return stream
    }

    func send(_ snapshot: SensorSnapshot) {
        let continuations = lock.withLock { active.values.map(\.continuation) }
        continuations.forEach { $0.yield(snapshot) }
    }
}

extension SensorSnapshot {
    static func load(cpu: Double = 0.25, gpu: SensorMetric = .value(0.5), memory: Double = 0.25) -> SensorSnapshot {
        SensorSnapshot(kinds: .load, time: Date(), cpu: .value(cpu), gpu: gpu,
                       memory: MemoryReading(used: Int64(memory * 16_000), total: 16_000))
    }

    static func full(cpu: Double = 0.25) -> SensorSnapshot {
        var snapshot = load(cpu: cpu)
        snapshot.kinds = [.cpu, .gpu, .memory, .storage, .network, .power]
        snapshot.storage = StorageReading(available: 250, total: 1000)
        snapshot.network = NetworkReading(received: 1000, sent: 10)
        snapshot.power = PowerReading(source: .battery, batteryPercent: 80)
        return snapshot
    }
}

@MainActor
func waitUntil(_ timeout: Duration = .seconds(15), _ condition: () -> Bool) async throws {
    let clock = ContinuousClock(), end = clock.now + timeout
    while clock.now < end {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(2))
    }
    Issue.record("Timed out")
}
