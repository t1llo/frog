import Foundation

/// The shared sampler behind `LiveSensorService`. It runs only while it has subscribers and the Mac is awake, at the
/// shortest interval any subscriber asked for, reading the union of their kinds. Reads happen on this actor, off the
/// main thread.
actor SensorEngine {
    private struct Subscriber {
        let request: SensorRequest
        let continuation: AsyncStream<SensorSnapshot>.Continuation
        var lastDelivery: ContinuousClock.Instant?
        /// The last reading it heard was a baseline without a CPU figure; the next one goes out at once.
        var waiting = false
    }

    /// Samples further apart than this start new baselines rather than averaging across the gap.
    static let gap: Duration = .seconds(30)

    private let reader: any SensorReader
    private let sleepEvents: @Sendable () -> AsyncStream<Bool>
    private let clock = ContinuousClock()
    private var subscribers: [UUID: Subscriber] = [:]
    /// Subscriptions that ended before their `add` arrived (the two hops are separate tasks).
    private var ended: Set<UUID> = []
    private var loop: Task<Void, Never>?
    private var watcher: Task<Void, Never>?
    private var generation = 0
    private var asleep = false
    private var needsReset = true
    private var latest: SensorSnapshot?
    private var latestAt: ContinuousClock.Instant?
    private(set) var samples = 0

    init(makeReader: @Sendable () -> any SensorReader, sleepEvents: @escaping @Sendable () -> AsyncStream<Bool>) {
        reader = makeReader()
        self.sleepEvents = sleepEvents
    }

    deinit {
        loop?.cancel()
        watcher?.cancel()
    }

    var isSampling: Bool { loop != nil }

    func add(_ id: UUID, request: SensorRequest, continuation: AsyncStream<SensorSnapshot>.Continuation) {
        guard ended.remove(id) == nil else { return }
        var subscriber = Subscriber(request: request, continuation: continuation)
        // A recent reading with what it asks for opens a popup on real figures instead of placeholders.
        if !asleep, !needsReset, let latest, let latestAt, latest.kinds.isSuperset(of: request.kinds), clock.now - latestAt < request.interval {
            continuation.yield(latest)
            subscriber.lastDelivery = clock.now
            subscriber.waiting = latest.kinds.contains(.cpu) && latest.cpu == .measuring
        }
        subscribers[id] = subscriber
        watchSleep()
        reschedule()
    }

    func remove(_ id: UUID) {
        guard subscribers.removeValue(forKey: id) != nil else { ended.insert(id); return }
        if subscribers.isEmpty {
            watcher?.cancel()
            watcher = nil
            if asleep { needsReset = true }
            asleep = false
        }
        reschedule()
    }

    func setAsleep(_ sleeping: Bool) {
        guard asleep != sleeping else { return }
        asleep = sleeping
        // Counters across a sleep would average the sleep in; the first reading after wake is a new baseline.
        if !sleeping { needsReset = true }
        reschedule()
    }

    private var interval: Duration? { subscribers.values.map(\.request.interval).min() }
    private var kinds: SensorKinds { subscribers.values.reduce(into: []) { $0.formUnion($1.request.kinds) } }

    private func watchSleep() {
        guard watcher == nil else { return }
        let events = sleepEvents()
        watcher = Task { [weak self] in
            for await sleeping in events {
                guard !Task.isCancelled else { return }
                await self?.setAsleep(sleeping)
            }
        }
    }

    private func reschedule() {
        loop?.cancel()
        generation += 1
        guard !subscribers.isEmpty, !asleep, let interval else { loop = nil; return }
        let token = generation
        loop = Task { [weak self] in await self?.run(token, interval: interval) }
    }

    private func run(_ token: Int, interval: Duration) async {
        while !Task.isCancelled, token == generation {
            let kinds = kinds
            // Wait out the rest of the interval since the last reading, unless that reading lacks something now
            // asked for (a popup opened under a menu bar meter): then read at once.
            if let latestAt, let latest, latest.kinds.isSuperset(of: kinds), !needsReset {
                let due = latestAt + pause(after: latest, interval: interval)
                if due > clock.now {
                    do { try await Task.sleep(until: due, tolerance: interval / 10, clock: clock) } catch { return }
                    guard !Task.isCancelled, token == generation else { return }
                }
            }
            sample(self.kinds)
        }
    }

    /// After a new baseline, the CPU needs a second reading to show anything; it comes after a second at most.
    private func pause(after snapshot: SensorSnapshot, interval: Duration) -> Duration {
        snapshot.kinds.contains(.cpu) && snapshot.cpu == .measuring ? min(interval, .seconds(1)) : interval
    }

    private func sample(_ kinds: SensorKinds) {
        let now = clock.now
        let reset = needsReset || latestAt.map { now - $0 > Self.gap } ?? true
        needsReset = false
        let snapshot = reader.read(kinds, reset: reset)
        samples += 1
        latest = snapshot
        latestAt = clock.now
        for (id, subscriber) in subscribers {
            // Each hears at about its own pace; a little early is on time.
            if !subscriber.waiting, let last = subscriber.lastDelivery,
               clock.now - last < subscriber.request.interval * 0.75 { continue }
            subscribers[id]?.lastDelivery = clock.now
            subscribers[id]?.waiting = snapshot.kinds.contains(.cpu) && snapshot.cpu == .measuring
            subscriber.continuation.yield(snapshot)
        }
    }
}
