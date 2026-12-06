public import Foundation

/// What a subscriber asks for: which readings, and how often.
public struct SensorRequest: Equatable, Sendable {
    /// No sampling runs faster than this, whatever is asked.
    public static let minimumInterval: Duration = .milliseconds(500)

    public var kinds: SensorKinds
    public var interval: Duration

    public init(kinds: SensorKinds, interval: Duration) {
        self.kinds = kinds
        self.interval = max(interval, Self.minimumInterval)
    }
}

/// CPU, GPU, memory, storage, network and power readings, sampled off the main actor only while someone listens.
///
///     let sensors: any SensorService = context.service()
///     task = Task {
///         for await snapshot in sensors.readings(SensorRequest(kinds: .load, interval: .seconds(2))) { … }
///     }
///     task.cancel()   // the last subscriber leaving stops the sampling
///
/// Several subscribers share one sampler: it runs at the shortest interval asked for and reads the union of the
/// kinds; each subscriber hears at about its own interval. Sampling pauses while the Mac sleeps, its displays are dark,
/// the screen is locked or another user's session is active, and starts again, with fresh baselines, on wake.
public protocol SensorService: AnyObject, Sendable {
    /// A stream of readings for as long as it is iterated. A subscriber that arrives while a recent reading exists
    /// gets it at once. Ending the iteration (or cancelling its task) ends the subscription.
    func readings(_ request: SensorRequest) -> AsyncStream<SensorSnapshot>
}

/// The one sensor service of the app.
public final class LiveSensorService: SensorService {
    let engine: SensorEngine

    /// - Parameter storageLog: where the startup disk's free space of the last two days is kept, so the change since
    ///   yesterday survives a restart (`AppDirectories.support/system-monitor-storage.json`); nil keeps none.
    public convenience init(storageLog: URL? = nil) {
        self.init(reader: { LiveSensorReader(storageLog: storageLog) }, sleepEvents: SleepWake.events)
    }

    /// For tests: a reader of recorded values and a sleep/wake source the test drives.
    public init(reader: @escaping @Sendable () -> any SensorReader,
                sleepEvents: @escaping @Sendable () -> AsyncStream<Bool>) {
        engine = SensorEngine(makeReader: reader, sleepEvents: sleepEvents)
    }

    public func readings(_ request: SensorRequest) -> AsyncStream<SensorSnapshot> {
        let id = UUID()
        // Only the newest reading matters to a subscriber that is behind.
        let (stream, continuation) = AsyncStream.makeStream(of: SensorSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        let engine = engine
        continuation.onTermination = { [weak engine] _ in Task { await engine?.remove(id) } }
        Task { await engine.add(id, request: request, continuation: continuation) }
        return stream
    }

    /// How many samples have been read since launch; for tests and diagnostics.
    public func sampleCount() async -> Int { await engine.samples }

    /// Whether the sampler is running now; for tests and diagnostics.
    public func isSampling() async -> Bool { await engine.isSampling }
}
