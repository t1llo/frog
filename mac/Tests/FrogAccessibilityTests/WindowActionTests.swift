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
