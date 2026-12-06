public import Foundation

/// Watches one pasteboard's change count on a background timer and hands each new copy to every subscriber.
///
/// The timer runs only while at least one stream is open and the Mac is awake, unlocked and in this user's session
/// (`WatchGate`). A tick costs one change-count read; the content is read, on this actor and never on the main one,
/// only when the count moved (`ChangeTracker`). Frog's own writes go through `write(_:)`, which settles their count in
/// the same step, so a restore is never mistaken for a copy.
public actor PasteboardWatcher {
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    private let access: any PasteboardAccess
    private let interval: Duration
    private let limits: ReadLimits
    private let sleep: Sleep
    private let frontmost: @Sendable () -> SourceApp?
    private let now: @Sendable () -> Date

    private var tracker: ChangeTracker
    private var gate = WatchGate()
    private var subscribers: [UUID: AsyncStream<PasteboardSnapshot>.Continuation] = [:]
    /// Streams that ended before their subscription reached the actor.
    private var endedEarly: Set<UUID> = []
    private var loop: Task<Void, Never>?
    /// Bumped whenever the loop is replaced, so a stale loop's last tick changes nothing.
    private var generation = 0
    /// While above zero, changes are Frog's own (a ⌘C of the selection) and are never reported.
    private var ownChanges = 0

    /// - Parameters:
    ///   - interval: Between two looks at the change count; 0.5 s by default.
    ///   - sleep: Waits between ticks. Tests pass one they drive by hand.
    ///   - frontmost: The app in front, recorded as the source of a copy that names none.
    public init(access: any PasteboardAccess, interval: Duration = .milliseconds(500), limits: ReadLimits = ReadLimits(),
                sleep: @escaping Sleep = { try await Task.sleep(for: $0, tolerance: .milliseconds(100)) },
                frontmost: @escaping @Sendable () -> SourceApp? = { nil },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.access = access
        self.interval = interval
        self.limits = limits
        self.sleep = sleep
        self.frontmost = frontmost
        self.now = now
        tracker = ChangeTracker(current: access.changeCount)
    }

    /// New copies from now on. What is on the pasteboard already is not reported. Ending the stream (or cancelling
    /// the task that iterates it) unsubscribes; the last one out stops the timer.
    public nonisolated func changes() -> AsyncStream<PasteboardSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(of: PasteboardSnapshot.self, bufferingPolicy: .bufferingNewest(16))
        let id = UUID()
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        Task { await self.subscribe(id, continuation) }
        return stream
    }

    public var isRunning: Bool { loop != nil }

    /// Frog is about to change the pasteboard itself (copying the selection, then putting the person's clipboard
    /// back): nothing that happens until `endOwnChanges()` is reported as a copy. Nests.
    public func beginOwnChanges() { ownChanges += 1 }

    /// Ends `beginOwnChanges()`; when `settleCurrent` is true (the default), whatever the pasteboard holds now counts
    /// as already seen. Pass `false` when ending after observing a change that belongs to the person, not Frog.
    public func endOwnChanges(settleCurrent: Bool = true) {
        guard ownChanges > 0 else { return }
        ownChanges -= 1
        if ownChanges == 0, settleCurrent { tracker.reset(to: access.changeCount) }
    }
    public var subscriberCount: Int { subscribers.count }

    // MARK: Pausing

    public func setAsleep(_ asleep: Bool) { gate.asleep = asleep; update() }
    public func setScreenLocked(_ locked: Bool) { gate.screenLocked = locked; update() }
    public func setSessionActive(_ active: Bool) { gate.sessionActive = active; update() }

    // MARK: Frog's own writes

    /// Writes for Frog and settles the resulting count, so the watcher does not report it. Use for every write that
    /// is not a copy: paste helpers, restores. With `ifChangeCount`, writes only while the pasteboard still has that
    /// count, so a copy made meanwhile is never overwritten.
    public func write(_ contents: PasteboardContents, localOnly: Bool, reported: Bool, ifChangeCount: Int? = nil) -> Int? {
        let count = access.write(contents, localOnly: localOnly, ifChangeCount: ifChangeCount)
        if let count, !reported { tracker.ignore(count) }
        return count
    }

    // MARK: Ticks

    /// One look at the pasteboard. The timer calls it; tests call it directly.
    @discardableResult
    public func tick() -> PasteboardSnapshot? {
        guard ownChanges == 0 else { return nil }
        let count = access.changeCount
        guard tracker.needsRead(count) else { return nil }
        let outcome = SnapshotReader.read(access, limits: limits, frontmost: frontmost(), now: now())
        let settledCount: Int
        if case .snapshot(let snapshot) = outcome {
            settledCount = snapshot.changeCount
        } else {
            settledCount = count
        }
        guard tracker.finish(count: settledCount, outcome: outcome) == .emit, case .snapshot(let snapshot) = outcome else { return nil }
        for continuation in subscribers.values { continuation.yield(snapshot) }
        return snapshot
    }

    private func subscribe(_ id: UUID, _ continuation: AsyncStream<PasteboardSnapshot>.Continuation) {
        guard endedEarly.remove(id) == nil else { return }
        if subscribers.isEmpty { tracker.reset(to: access.changeCount) }
        subscribers[id] = continuation
        gate.subscribers = subscribers.count
        update()
    }

    private func unsubscribe(_ id: UUID) {
        guard subscribers.removeValue(forKey: id) != nil else { endedEarly.insert(id); return }
        gate.subscribers = subscribers.count
        update()
    }

    private func update() {
        if gate.shouldRun {
            guard loop == nil else { return }
            generation += 1
            let generation = generation, interval = interval, sleep = sleep
            loop = Task.detached(priority: .utility) { [weak self] in
                while !Task.isCancelled {
                    do { try await sleep(interval) } catch { return }
                    guard let self, await self.tickIfCurrent(generation) else { return }
                }
            }
        } else {
            loop?.cancel()
            loop = nil
        }
    }

    private func tickIfCurrent(_ generation: Int) -> Bool {
        guard generation == self.generation, loop != nil else { return false }
        tick()
        return true
    }

    isolated deinit {
        loop?.cancel()
        for continuation in subscribers.values { continuation.finish() }
    }
}
