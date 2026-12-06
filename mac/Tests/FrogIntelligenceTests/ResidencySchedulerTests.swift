import Foundation
import Synchronization
import Testing
@testable import FrogIntelligence

/// A controllable clock for deterministic timer tests.
private final class ManualClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private struct Waiter {
        let id: UUID
        let deadline: Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now = Instant(offset: .zero)
        var waiters: [Waiter] = []
    }

    private let state = Mutex(State())

    var now: Instant { state.withLock { $0.now } }
    var minimumResolution: Duration { .milliseconds(1) }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let ready = state.withLock { state -> Bool in
                    if state.now >= deadline { return true }
                    state.waiters.append(Waiter(id: id, deadline: deadline, continuation: continuation))
                    return false
                }
                if ready { continuation.resume() }
            }
        } onCancel: {
            let cancelled = self.state.withLock { state -> Waiter? in
                guard let idx = state.waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return state.waiters.remove(at: idx)
            }
            cancelled?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Duration) {
        let due = state.withLock { state -> [Waiter] in
            state.now = state.now.advanced(by: duration)
            let due = state.waiters.filter { $0.deadline <= state.now }
            state.waiters.removeAll { $0.deadline <= state.now }
            return due
        }
        for waiter in due { waiter.continuation.resume() }
    }

    var waiterCount: Int { state.withLock { $0.waiters.count } }
}

private func waitUntil(_ predicate: @escaping @Sendable () async -> Bool) async {
    for _ in 0..<200 {
        if await predicate() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

struct ResidencySchedulerTests {
    @Test func unloadsEachKindAfterItsOwnDelay() async {
        let clock = ManualClock()
        let unloaded = Mutex<[[ModelSpec.Kind]]>([])
        let scheduler = ResidencyScheduler(clock: clock, languageDelay: 120, speechDelay: 300) { kinds in
            unloaded.withLock { $0.append(kinds) }
        }

        await scheduler.begin(.language)
        await scheduler.begin(.speech)
        await scheduler.end(.language)
        await scheduler.end(.speech)

        await waitUntil { clock.waiterCount == 2 }
        #expect(await scheduler.pendingTimers == [.language, .speech])

        clock.advance(by: .seconds(119))
        try? await Task.sleep(for: .milliseconds(15))
        #expect(unloaded.withLock { $0 }.isEmpty)

        clock.advance(by: .seconds(1))
        await waitUntil { unloaded.withLock { $0.count == 1 } }
        #expect(unloaded.withLock { $0 } == [[.language]])
        #expect(await scheduler.residentKinds == [.speech])

        clock.advance(by: .seconds(180))
        await waitUntil { unloaded.withLock { $0.count == 2 } }
        #expect(unloaded.withLock { $0 } == [[.language], [.speech]])
        #expect(await scheduler.residentKinds.isEmpty)
    }

    @Test func nestedHoldsAndReUseCancelPendingTimer() async {
        let clock = ManualClock()
        let unloaded = Mutex<[[ModelSpec.Kind]]>([])
        let scheduler = ResidencyScheduler(clock: clock, languageDelay: 60, speechDelay: 60) { kinds in
            unloaded.withLock { $0.append(kinds) }
        }

        await scheduler.begin(.language)
        await scheduler.begin(.language)
        await scheduler.end(.language)
        #expect(await scheduler.pendingTimers.isEmpty)

        await scheduler.end(.language)
        await waitUntil { clock.waiterCount == 1 }

        clock.advance(by: .seconds(50))
        // New work cancels the pending timer.
        await scheduler.begin(.language)
        #expect(await scheduler.pendingTimers.isEmpty)
        clock.advance(by: .seconds(100))
        try? await Task.sleep(for: .milliseconds(15))
        #expect(unloaded.withLock { $0 }.isEmpty)

        await scheduler.end(.language)
        await waitUntil { clock.waiterCount == 1 }
        clock.advance(by: .seconds(60))
        await waitUntil { unloaded.withLock { $0.count == 1 } }
        #expect(unloaded.withLock { $0 } == [[.language]])
    }

    @Test func holdingReleasesOnThrownError() async {
        let clock = ManualClock()
        let unloaded = Mutex<[[ModelSpec.Kind]]>([])
        let scheduler = ResidencyScheduler(clock: clock, languageDelay: 10, speechDelay: 10) { kinds in
            unloaded.withLock { $0.append(kinds) }
        }

        struct Boom: Error {}
        await #expect(throws: Boom.self) {
            try await scheduler.holding(.language) {
                throw Boom()
            }
        }
        await waitUntil { clock.waiterCount == 1 }
        clock.advance(by: .seconds(10))
        await waitUntil { unloaded.withLock { $0.count == 1 } }
        #expect(unloaded.withLock { $0 } == [[.language]])
    }

    @Test func keepLoadedSchedulesNoTimerUntilChanged() async {
        let clock = ManualClock()
        let unloaded = Mutex<[[ModelSpec.Kind]]>([])
        let scheduler = ResidencyScheduler(clock: clock, languageDelay: ModelsSettings.keepLoaded, speechDelay: ModelsSettings.keepLoaded) { kinds in
            unloaded.withLock { $0.append(kinds) }
        }

        await scheduler.begin(.language)
        await scheduler.end(.language)
        #expect(await scheduler.pendingTimers.isEmpty)
        #expect(await scheduler.residentKinds == [.language])

        await scheduler.setDelays(language: 30, speech: ModelsSettings.keepLoaded)
        await waitUntil { clock.waiterCount == 1 }
        clock.advance(by: .seconds(30))
        await waitUntil { unloaded.withLock { $0.count == 1 } }
        #expect(unloaded.withLock { $0 } == [[.language]])
    }

    @Test func unloadNowUnloadsIdleKindsAndSkipsHeldKinds() async {
        let clock = ManualClock()
        let unloaded = Mutex<[[ModelSpec.Kind]]>([])
        let scheduler = ResidencyScheduler(clock: clock, languageDelay: 120, speechDelay: 120) { kinds in
            unloaded.withLock { $0.append(kinds) }
        }

        await scheduler.begin(.language)
        await scheduler.begin(.speech)
        await scheduler.end(.speech)
        await waitUntil { clock.waiterCount == 1 }

        await scheduler.unloadNow()
        #expect(unloaded.withLock { $0 } == [[.speech]])
        #expect(await scheduler.residentKinds == [.language])
        #expect(await scheduler.pendingTimers.isEmpty)

        await scheduler.end(.language)
        await scheduler.unloadNow([.language])
        #expect(unloaded.withLock { $0 } == [[.speech], [.language]])
        #expect(await scheduler.residentKinds.isEmpty)
    }

    @Test func zeroDelayUnloadsAtOnce() async {
        let clock = ManualClock()
        let unloaded = Mutex<[[ModelSpec.Kind]]>([])
        let scheduler = ResidencyScheduler(clock: clock, languageDelay: 0, speechDelay: 0) { kinds in
            unloaded.withLock { $0.append(kinds) }
        }

        await scheduler.begin(.speech)
        await scheduler.end(.speech)
        await waitUntil { unloaded.withLock { $0.count == 1 } }
        #expect(unloaded.withLock { $0 } == [[.speech]])
    }
}
