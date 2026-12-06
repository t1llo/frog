import CoreGraphics
import Synchronization
import Testing
@testable import FrogWindows

@Suite struct WindowMoverTests {
    let display = DisplayInfo(id: "d", name: "D", frame: CGRect(x: 0, y: 0, width: 1000, height: 800),
                              visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 800))
    let id = WindowID(rawValue: 7)
    let start = CGRect(x: 100, y: 100, width: 300, height: 200)

    @Test func appliesALayoutAndRestoresIt() async throws {
        let access = FakeFrameAccess(frames: ["w": start])
        let mover = WindowMover(access: access)
        try await mover.apply(.leftHalf, to: "w", id: id, displays: [display])
        #expect(await access.frames["w"] == CGRect(x: 0, y: 0, width: 500, height: 800))
        try await mover.apply(.rightHalf, to: "w", id: id, displays: [display])
        try await mover.apply(.restore, to: "w", id: id, displays: [display])
        #expect(await access.frames["w"] == start)
    }

    @Test func remembersWhereTheAppReallyPutTheWindow() async throws {
        let access = FakeFrameAccess(frames: ["w": start])
        await access.setGrid(7)
        let mover = WindowMover(access: access)
        let applied = try await mover.apply(.leftThird, to: "w", id: id, displays: [display])
        #expect(applied?.width == 329)  // 333.3 rounded down to the grid
        let entry = await mover.lastMove(of: id)
        #expect(entry?.move.applied.width == 329)
        #expect(entry?.move.target.width ?? 0 > 333)
        // Pressed again: the same move, nothing written.
        let writes = await access.writes
        try await mover.apply(.leftThird, to: "w", id: id, displays: [display])
        #expect(await access.writes == writes + 1, "A grid app may still be nudged, but history keeps the first frame")
        #expect(await mover.lastMove(of: id)?.frame == start)
    }

    @Test func refusesWhatTheWindowDoesNotAllow() async {
        let access = FakeFrameAccess(frames: ["w": start])
        let mover = WindowMover(access: access)
        await access.setState(WindowState(fullScreen: true), for: "w")
        await #expect(throws: WindowError.fullScreen) { try await mover.apply(.maximize, to: "w", id: id, displays: [display]) }
        await access.setState(WindowState(movable: false), for: "w")
        await #expect(throws: WindowError.notMovable) { try await mover.apply(.maximize, to: "w", id: id, displays: [display]) }
        await access.setState(WindowState(resizable: false), for: "w")
        await #expect(throws: WindowError.notResizable) { try await mover.apply(.maximize, to: "w", id: id, displays: [display]) }
        await #expect(throws: WindowError.noPreviousFrame) { try await mover.apply(.restore, to: "w", id: id, displays: [display]) }
        await #expect(throws: WindowError.windowGone) { try await mover.apply(.maximize, to: "gone", id: id, displays: [display]) }
    }

    @Test func minimizesAndTogglesFullScreen() async throws {
        let access = FakeFrameAccess(frames: ["w": start])
        let mover = WindowMover(access: access)
        try await mover.apply(.minimize, to: "w", id: id, displays: [display])
        #expect(await access.minimized == ["w"])
        try await mover.apply(.toggleFullScreen, to: "w", id: id, displays: [display])
        #expect(await access.states["w"]?.fullScreen == true)
    }

    @Test func placeKeepsHistoryAndPreviewWritesNothing() async throws {
        let access = FakeFrameAccess(frames: ["w": start])
        let mover = WindowMover(access: access)
        let preview = await mover.preview(.maximize, of: "w", id: id, displays: [display])
        #expect(preview == display.visibleFrame)
        #expect(await access.writes == 0)
        try await mover.place("w", id: id) { $0.offsetBy(dx: 50, dy: 0) }
        #expect(await access.frames["w"]?.minX == 150)
        try await mover.apply(.restore, to: "w", id: id, displays: [display])
        #expect(await access.frames["w"] == start)
    }

    @Test func applyFromStartRestoresToDragOrigin() async throws {
        let dragOrigin = CGRect(x: 120, y: 80, width: 320, height: 240)
        let droppedAt = CGRect(x: 5, y: 200, width: 320, height: 240)
        let access = FakeFrameAccess(frames: ["w": droppedAt])
        let mover = WindowMover(access: access)
        try await mover.apply(.leftHalf, to: "w", id: id, displays: [display], from: dragOrigin)
        #expect(await access.frames["w"] == CGRect(x: 0, y: 0, width: 500, height: 800))
        #expect(await mover.lastMove(of: id)?.frame == dragOrigin)
        try await mover.apply(.restore, to: "w", id: id, displays: [display])
        #expect(await access.frames["w"] == dragOrigin)
    }

    @Test func setFrameMovesWithoutRecordingHistoryAndForgetClearsHistory() async throws {
        let access = FakeFrameAccess(frames: ["w": start])
        let mover = WindowMover(access: access)
        let resized = CGRect(x: 200, y: 150, width: 400, height: 300)
        try await mover.setFrame(resized, of: "w")
        #expect(await access.frames["w"] == resized)
        #expect(await mover.lastMove(of: id) == nil, "setFrame must not create Restore history")

        try await mover.apply(.leftHalf, to: "w", id: id, displays: [display])
        #expect(await mover.lastMove(of: id)?.frame == resized)
        // setFrame after a layout leaves the existing history untouched.
        let dragged = CGRect(x: 250, y: 180, width: 400, height: 300)
        try await mover.setFrame(dragged, of: "w")
        #expect(await access.frames["w"] == dragged)
        #expect(await mover.lastMove(of: id)?.frame == resized)

        // forget clears Restore history completely.
        await mover.forget(id)
        #expect(await mover.lastMove(of: id) == nil)
        await #expect(throws: WindowError.noPreviousFrame) {
            try await mover.apply(.restore, to: "w", id: id, displays: [display])
        }
    }
}

/// Minimal `WindowService` backed by a real `WindowServiceLifecycle` for lease & idle tests.
private final class LifecycleWindowService: WindowService, @unchecked Sendable {
    private final class Counts: Sendable {
        let value = Mutex<(starts: Int, stops: Int)>((0, 0))
    }

    private let counts = Counts()
    let lifecycle: WindowServiceLifecycle

    init(startDelay: Duration = .zero, stopDelay: Duration = .zero,
         onStopCheck: (@Sendable () async -> Void)? = nil) {
        let counts = counts
        lifecycle = WindowServiceLifecycle(
            onStart: {
                if startDelay > .zero { try? await Task.sleep(for: startDelay) }
                counts.value.withLock { $0.starts += 1 }
            },
            onStop: {
                await onStopCheck?()
                if stopDelay > .zero { try? await Task.sleep(for: stopDelay) }
                counts.value.withLock { $0.stops += 1 }
            })
    }

    var starts: Int { counts.value.withLock { $0.starts } }
    var stops: Int { counts.value.withLock { $0.stops } }

    var snapshot: WindowListSnapshot { .empty }
    func updates() -> AsyncStream<WindowListSnapshot> { AsyncStream { $0.finish() } }
    func start() async { await lifecycle.acquire() }
    func stop() async { await lifecycle.release() }
    func lease() async -> WindowLease {
        await lifecycle.acquire()
        return WindowLease { [lifecycle] in await lifecycle.release() }
    }
    func refresh(ifOlderThan maxAge: Duration) async {}
    func focus(_ id: WindowID, isCurrent: @escaping @Sendable () -> Bool) async -> Bool { false }
    func targetWindow() async -> WindowInfo? { nil }
    func perform(_ action: WindowAction, on id: WindowID?, displays: [DisplayInfo]?, options: WindowLayoutOptions,
                 from start: CGRect?) async throws(WindowError) {}
    func place(_ id: WindowID?, frame change: @escaping @Sendable (CGRect) -> CGRect) async throws(WindowError) -> CGRect { .zero }
    func setFrame(_ frame: CGRect, on id: WindowID?) async throws(WindowError) {}
    func forget(_ id: WindowID) async {}
    func preview(_ action: WindowAction, on id: WindowID?, options: WindowLayoutOptions) async -> CGRect? { nil }
    func lastMove(of id: WindowID) async -> WindowFrameHistory.Entry? { nil }
    func displays() async -> [DisplayInfo] { [] }
}

@Suite struct WindowLeaseTests {
    @Test func refCountedLeasesStartOnceAndStopOnlyWhenLastReleases() async {
        let service = LifecycleWindowService()
        let first = await service.lease()
        let second = await service.lease()
        #expect(service.starts == 1)
        #expect(service.stops == 0)
        #expect(await service.lifecycle.leaseCount == 2)
        #expect(await service.lifecycle.isRunning)

        // Releasing one lease keeps the service running; releasing it twice is idempotent.
        await first.release()
        await first.release()
        #expect(service.stops == 0)
        #expect(await service.lifecycle.leaseCount == 1)
        #expect(await service.lifecycle.isRunning)

        // Releasing the last lease stops it cleanly.
        await second.release()
        #expect(service.stops == 1)
        #expect(await service.lifecycle.leaseCount == 0)
        #expect(!(await service.lifecycle.isRunning))

        // Extra stop is harmless, and acquiring again restarts cleanly.
        await service.stop()
        #expect(service.stops == 1)
        let third = await service.lease()
        #expect(service.starts == 2)
        #expect(await service.lifecycle.isRunning)
        await third.release()
        #expect(service.stops == 2)
    }

    @Test func concurrentStartAndEarlyReleaseStopsCleanly() async {
        let service = LifecycleWindowService(startDelay: .milliseconds(30))
        async let firstStart: Void = service.start()
        try? await Task.sleep(for: .milliseconds(5))
        async let earlyStop: Void = service.stop()
        _ = await (firstStart, earlyStop)
        #expect(service.starts == 1)
        #expect(service.stops == 1)
        #expect(await service.lifecycle.leaseCount == 0)
        #expect(!(await service.lifecycle.isRunning))
    }

    @Test func droppingALeaseReleasesItAutomatically() async {
        let service = LifecycleWindowService()
        do {
            _ = await service.lease()
            #expect(service.starts == 1)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while service.stops == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(service.stops == 1)
    }

    @Test func idleWindowLeaseAcquiresLazilyReusesAndReleasesAfterIdle() async {
        let service = LifecycleWindowService()
        let idle = IdleWindowLease(windows: service, idleTimeout: .milliseconds(60))
        #expect(service.starts == 0)
        #expect(!(await idle.isLeased))

        let first = await idle.withLease { 42 }
        #expect(first == 42)
        #expect(service.starts == 1)
        #expect(service.stops == 0)
        #expect(await idle.isLeased)

        // Another call before timeout reuses the lease and resets the timer.
        try? await Task.sleep(for: .milliseconds(30))
        _ = await idle.withLease { true }
        #expect(service.starts == 1)
        #expect(service.stops == 0)

        // Wait past the idle timeout: the lease releases automatically.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while service.stops == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(service.stops == 1)
        #expect(!(await idle.isLeased))

        // Next call lazily re-acquires a fresh lease.
        _ = await idle.withLease { true }
        #expect(service.starts == 2)
        await idle.releaseNow()
        #expect(service.stops == 2)
    }

    @Test func acquireWaitsForInFlightStopAndRunningStaysTrueDuringStop() async {
        let events = Mutex<[String]>([])
        let runningDuringStop = Mutex<Bool?>(nil)
        var lifecycleRef: WindowServiceLifecycle?
        let box = Mutex<WindowServiceLifecycle?>(nil)
        let lifecycle = WindowServiceLifecycle(
            onStart: {
                events.withLock { $0.append("start") }
            },
            onStop: {
                let lc = box.withLock { $0 }
                if let lc {
                    let isRunning = await lc.isRunning
                    runningDuringStop.withLock { $0 = isRunning }
                }
                events.withLock { $0.append("stop-begin") }
                try? await Task.sleep(for: .milliseconds(40))
                events.withLock { $0.append("stop-end") }
            })
        lifecycleRef = lifecycle
        box.withLock { $0 = lifecycleRef }

        await lifecycle.acquire()
        async let stopping: Void = lifecycle.release()
        try? await Task.sleep(for: .milliseconds(10))
        async let restarting: Void = lifecycle.acquire()
        _ = await (stopping, restarting)

        #expect(runningDuringStop.withLock { $0 } == true)
        #expect(events.withLock { $0 } == ["start", "stop-begin", "stop-end", "start"])
        #expect(await lifecycle.isRunning)
        #expect(await lifecycle.leaseCount == 1)
        await lifecycle.release()
        #expect(!(await lifecycle.isRunning))
    }

    @Test func idleWindowLeaseDefersReleaseNowUntilActiveCallFinishes() async {
        let service = LifecycleWindowService()
        let idle = IdleWindowLease(windows: service, idleTimeout: .seconds(60))
        let releaseAttempted = Mutex(false)
        let insideCall = AsyncStream<Void>.makeStream()
        let finishCall = AsyncStream<Void>.makeStream()

        let callTask = Task {
            await idle.withLease {
                insideCall.continuation.yield()
                for await _ in finishCall.stream { break }
                return service.stops
            }
        }
        for await _ in insideCall.stream { break }

        await idle.releaseNow()
        releaseAttempted.withLock { $0 = true }
        // Must NOT release while activeCalls > 0.
        #expect(service.stops == 0)
        #expect(await idle.isLeased)

        finishCall.continuation.yield()
        let stopsDuringCall = await callTask.value
        #expect(stopsDuringCall == 0)
        #expect(releaseAttempted.withLock { $0 })
        // Once the active call exits, the deferred release executes immediately.
        #expect(service.stops == 1)
        #expect(!(await idle.isLeased))
    }
}

/// Records the steps an activation takes.
final class Steps: Sendable {
    private let log = Mutex<[String]>([])
    func add(_ step: String) { log.withLock { $0.append(step) } }
    var all: [String] { log.withLock { $0 } }
}

@Suite struct WindowActivationTests {
    @Test func aWindowOfTheFrontAppIsRaisedWithoutARequest() async {
        let steps = Steps()
        let ok = await WindowActivation.perform(raise: { steps.add("raise"); return true },
                                                request: { steps.add("request"); return true },
                                                bringForward: { steps.add("forward"); return true },
                                                isFrontmost: { true })
        #expect(ok)
        #expect(steps.all == ["raise"])
    }

    @Test func anotherAppIsRequestedThenItsWindowRaisedTwice() async {
        let steps = Steps()
        let front = Mutex(false)
        let ok = await WindowActivation.perform(
            raise: { steps.add("raise"); return true },
            request: { steps.add("request"); front.withLock { $0 = true }; return true },
            bringForward: { steps.add("forward"); return true },
            isFrontmost: { front.withLock { $0 } },
            prepare: { steps.add("prepare"); return true },
            raiseAfterRequest: { steps.add("committed"); return true })
        #expect(ok)
        // In front once the committed raise is done: no second raise needed.
        #expect(steps.all == ["prepare", "request", "committed"])
    }

    @Test func anAppThatDoesNotComeForwardIsBroughtForwardThroughAccessibility() async {
        let steps = Steps()
        let front = Mutex(false)
        let ok = await WindowActivation.perform(
            raise: { steps.add("raise"); return true },
            request: { steps.add("request"); return true },
            bringForward: { steps.add("forward"); front.withLock { $0 = true }; return true },
            isFrontmost: { front.withLock { $0 } },
            pause: {})
        #expect(ok)
        #expect(steps.all == ["request", "raise", "forward", "raise"])
    }

    @Test func stopsWhenTheChoiceIsNoLongerCurrent() async {
        let steps = Steps()
        let ok = await WindowActivation.perform(raise: { steps.add("raise"); return true },
                                                request: { steps.add("request"); return true },
                                                bringForward: { true }, isFrontmost: { false },
                                                prepare: { steps.add("prepare"); return true },
                                                isCurrent: { steps.all.isEmpty })
        #expect(!ok)
        #expect(steps.all == ["prepare"])
    }

    func raise(outcomes: [RaiseOutcome], isWindow: Bool? = true, minimized: Bool = false, steps: Steps,
               resolve: String? = nil) -> WindowRaise<String> {
        let queue = Mutex(outcomes)
        return WindowRaise<String>(
            isWindow: { handle in steps.add("check \(handle)"); return handle == resolve ? true : isWindow },
            isMinimized: { _ in minimized },
            unminimize: { _ in steps.add("unminimize"); return true },
            raise: { handle in
                steps.add("raise \(handle)")
                return queue.withLock { $0.isEmpty ? .raised : $0.removeFirst() }
            },
            makeMain: { _ in steps.add("main") },
            resolve: { steps.add("resolve"); return resolve },
            pause: {})
    }

    @Test func retriesARaiseTheAppDidNotAnswer() async {
        let steps = Steps()
        let raised = await raise(outcomes: [.noAnswer, .noAnswer], steps: steps).run("w", isCurrent: { true })
        #expect(raised == "w")
        #expect(steps.all == ["check w", "raise w", "raise w", "raise w", "main"])
    }

    @Test func doesNotRetryARefusal() async {
        let steps = Steps()
        let raised = await raise(outcomes: [.refused], steps: steps).run("w", isCurrent: { true })
        #expect(raised == nil)
    }

    @Test func unminimizesFirst() async {
        let steps = Steps()
        let raised = await raise(outcomes: [], minimized: true, steps: steps).run("w", isCurrent: { true })
        #expect(raised == "w")
        #expect(steps.all == ["check w", "unminimize", "raise w", "main"])
    }

    @Test func findsAReplacedElementByNumberNeverAnotherWindow() async {
        let steps = Steps()
        let raised = await raise(outcomes: [], isWindow: false, steps: steps, resolve: "w2").run("w", isCurrent: { true })
        #expect(raised == "w2")
        let none = await raise(outcomes: [], isWindow: false, steps: Steps(), resolve: nil).run("w", isCurrent: { true })
        #expect(none == nil)
    }

    @Test func aCommittedRaiseGoesThroughOnceTheAppWasAsked() async {
        let steps = Steps()
        let raised = await raise(outcomes: [], steps: steps).run("w", committed: true, isCurrent: { false })
        #expect(raised == "w")
        let stopped = await raise(outcomes: [], steps: Steps()).run("w", committed: false, isCurrent: { false })
        #expect(stopped == nil)
    }

    @Test func frontRequestsAreAnsweredInOrder() {
        var requests = FrontRequests()
        let now = ContinuousClock.now
        requests.requested(1, at: now)
        requests.requested(2, at: now)
        #expect(requests.front(9, at: now) == 2)
        let first = requests.activated(1, at: now)
        #expect(first)
        #expect(requests.front(9, at: now) == 2)
        let other = requests.activated(5, at: now)
        #expect(!other, "Another app ends the wait")
        #expect(requests.front(9, at: now) == 9)
        requests.requested(3, at: now)
        #expect(requests.front(9, at: now.advanced(by: .seconds(2))) == 9, "Stale after a second")
    }
}
