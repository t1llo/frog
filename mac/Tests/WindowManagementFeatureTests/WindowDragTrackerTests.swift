import CoreGraphics
import Foundation
import FrogWindows
import XCTest
@testable import WindowManagementFeature

/// Drag to snap from mouse events to window writes, through fixture windows moved by FrogWindows' own `WindowMover`:
/// no monitor, no panel and no real window.
@MainActor final class WindowDragTrackerTests: XCTestCase {
    private let laptop = Displays.laptop
    private let dragged = DragWindow(pid: 42, number: 1)
    private let focused = DragWindow(pid: 42, number: 2)
    private let original = CGRect(x: 300, y: 200, width: 800, height: 600)
    /// On the title bar, 100 pt from the window's left edge.
    private let grab = CGPoint(x: 400, y: 210)
    private let leftHalf = CGRect(x: 0, y: 25, width: 720, height: 875)

    /// Counts what the tracker asks for and records what it shows.
    @MainActor private final class Probe {
        var probes: [CGPoint] = []
        var reads = 0
        var running = 0
        var mostAtOnce = 0
        var previews: [CGRect?] = []
        var edgeTiling = false
        var topEdgeTiling = false
        var probed: DragWindow?
        var slowReads = false
        var probeDelay: Duration = .zero
        var time: TimeInterval = 0
        var shift = false
        var zones: [SnapZoneLayout?] = []
        /// Points above this are in the menu bar, where no window is found.
        var menuBar: CGFloat = 0
    }

    private func makeTracker(_ access: FixtureAccess, _ mover: WindowMover<FixtureAccess>, _ probe: Probe) -> WindowDragTracker {
        let laptop = laptop, dragged = dragged
        return WindowDragTracker(environment: WindowDragEnvironment(
            probe: { point in
                probe.probes.append(point)
                if probe.probeDelay > .zero { try? await Task.sleep(for: probe.probeDelay) }
                guard point.y >= probe.menuBar else { return nil }
                let window = probe.probed ?? dragged
                return access[window].map { (window, $0) }
            },
            frame: { window in
                probe.reads += 1
                probe.running += 1
                probe.mostAtOnce = max(probe.mostAtOnce, probe.running)
                if probe.slowReads { try? await Task.sleep(for: .milliseconds(20)) }
                probe.running -= 1
                return access[window]
            },
            apply: { action, window, display, start in
                _ = try? await mover.apply(action, to: window, id: window.id, displays: [display], options: .plain, from: start)
            },
            setFrame: { frame, window in try? await access.setFrame(frame, of: window, resize: true) },
            forget: { await mover.forget($0.id) },
            preview: { probe.previews.append($0) },
            displays: { [laptop] },
            options: { .plain },
            macOS: { MacWindowManagerSettings(edgeTiling: probe.edgeTiling, topEdgeTiling: probe.topEdgeTiling) },
            lastMove: { WindowManagementFeature.dragPlacement(await mover.lastMove(of: $0.id)) },
            shouldIgnore: { $0.pid == ProcessInfo.processInfo.processIdentifier },
            zoneGrid: { .thirds },
            modifiers: { (probe.shift, false) },
            showZones: { probe.zones.append($0) },
            now: { probe.time }))
    }

    private func fixture() -> FixtureAccess {
        let access = FixtureAccess()
        access[dragged] = original
        // Another window of the same app has the focus: a snap must not move it.
        access[focused] = CGRect(x: 50, y: 50, width: 500, height: 400)
        return access
    }

    /// Moves the pointer, and the window with it the way macOS drags a window by its title bar.
    private func drag(_ tracker: WindowDragTracker, _ access: FixtureAccess, to point: CGPoint, time: TimeInterval,
                      from start: CGRect? = nil, moving: Bool = true) async {
        if moving {
            access[dragged] = (start ?? original).offsetBy(dx: point.x - grab.x, dy: point.y - grab.y)
        }
        tracker.dragged(to: point, time: time)
        await tracker.settle()
    }

    func testDragToTheLeftEdgeSnapsTheDraggedWindowNotTheFocusedOne() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        await drag(tracker, access, to: CGPoint(x: 410, y: 210), time: 0.01)
        await drag(tracker, access, to: CGPoint(x: 420, y: 212), time: 0.02)
        XCTAssertTrue(tracker.wantsEscape, "The window moves with the pointer")
        await drag(tracker, access, to: CGPoint(x: 0, y: 400), time: 0.2)
        XCTAssertEqual(probe.previews, [leftHalf])
        XCTAssertEqual(access.writes, [], "Nothing moves before the release")

        tracker.mouseUp(at: CGPoint(x: 0, y: 400), time: 0.3)
        await tracker.settle()
        XCTAssertEqual(probe.previews, [leftHalf, nil])
        XCTAssertEqual(access.writes, [.frame(dragged, leftHalf)])
        XCTAssertEqual(access[focused], CGRect(x: 50, y: 50, width: 500, height: 400))
        let history = await mover.lastMove(of: dragged.id)
        XCTAssertEqual(history?.action, .leftHalf, "Restore can undo the snap")
        XCTAssertEqual(history?.frame, original, "Restore returns to where the drag began, not to where the window was dropped")
        XCTAssertEqual(probe.probes, [CGPoint(x: 410, y: 210)])
        XCTAssertLessThanOrEqual(probe.reads, 2)
        XCTAssertFalse(tracker.wantsRelease)
        XCTAssertEqual(tracker.phase, .idle)
    }

    func testAWindowThatMovesOnWhileItIsLookedUpStillSnaps() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        probe.probeDelay = .milliseconds(30)
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        // A quick drag: the pointer goes on 30 pt while the window under it is looked up.
        for (index, x) in [410, 420, 430, 440].enumerated() {
            let point = CGPoint(x: CGFloat(x), y: 210)
            access[dragged] = original.offsetBy(dx: point.x - grab.x, dy: 0)
            tracker.dragged(to: point, time: 0.01 * Double(index + 1))
        }
        await tracker.settle()
        await drag(tracker, access, to: CGPoint(x: 460, y: 212), time: 0.06)
        XCTAssertTrue(tracker.wantsEscape, "The window moves with the pointer")
        await drag(tracker, access, to: CGPoint(x: 0, y: 400), time: 0.2)
        tracker.mouseUp(at: CGPoint(x: 0, y: 400), time: 0.3)
        await tracker.settle()
        XCTAssertEqual(access[dragged], leftHalf)
    }

    func testAThrowReleasedBeforeAnyReadStillSnaps() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        await drag(tracker, access, to: CGPoint(x: 410, y: 210), time: 0.01)
        XCTAssertEqual(probe.reads, 0, "Looked up, not read again yet")
        let release = CGPoint(x: 0, y: 400)
        access[dragged] = original.offsetBy(dx: release.x - grab.x, dy: release.y - grab.y)
        tracker.mouseUp(at: release, time: 0.05)
        await tracker.settle()
        XCTAssertEqual(probe.reads, 1)
        XCTAssertEqual(access[dragged], leftHalf)
    }

    func testAThrowWithShiftHeldSnapsIntoNoZoneItNeverShowed() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        probe.shift = true
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        await drag(tracker, access, to: CGPoint(x: 410, y: 210), time: 0.01)
        let release = CGPoint(x: 1200, y: 500)
        access[dragged] = original.offsetBy(dx: release.x - grab.x, dy: release.y - grab.y)
        tracker.mouseUp(at: release, time: 0.05)
        await tracker.settle()
        XCTAssertEqual(probe.reads, 1)
        XCTAssertEqual(probe.zones, [])
        XCTAssertEqual(access.writes, [])
    }

    func testAThrownSnappedWindowGetsItsSizeBackOrSnapsRestoringItsFirstFrame() async throws {
        let snapped = leftHalf
        for (release, landing) in [(CGPoint(x: 700, y: 500), CGRect(x: 700 - 400, y: 500 - 10, width: 800, height: 600)),
                                   (CGPoint(x: 1439, y: 400), CGRect(x: 720, y: 25, width: 720, height: 875))] {
            let access = fixture(), mover = WindowMover(access: access), probe = Probe()
            try await mover.apply(.leftHalf, to: dragged, id: dragged.id, displays: [laptop])
            let tracker = makeTracker(access, mover, probe)
            // Grabbed halfway across, 10 pt below the top, and thrown before any read.
            let grabbed = CGPoint(x: 360, y: 35)
            tracker.mouseDown(at: grabbed, time: 0)
            access[dragged] = snapped.offsetBy(dx: 5, dy: 0)
            tracker.dragged(to: CGPoint(x: 365, y: 35), time: 0.01)
            await tracker.settle()
            access[dragged] = snapped.offsetBy(dx: release.x - grabbed.x, dy: release.y - grabbed.y)
            tracker.mouseUp(at: release, time: 0.05)
            await tracker.settle()
            XCTAssertEqual(access[dragged], landing, "\(release)")
            let history = await mover.lastMove(of: dragged.id)
            if release.x < 1000 {
                XCTAssertNil(history, "Its own size back, nothing left to restore")
            } else {
                XCTAssertEqual(history?.frame, original, "Restore returns to the frame before the first snap")
            }
        }
    }

    func testAWindowHeldBelowTheMenuBarIsFoundWhereTheButtonWentDown() async {
        let access = FixtureAccess(), mover = WindowMover(access: access), probe = Probe()
        probe.menuBar = 25
        let top = CGRect(x: 300, y: 25, width: 800, height: 600)
        access[dragged] = top
        let tracker = makeTracker(access, mover, probe)
        // Pressed 2 pt below the window's top, then dragged up into the menu bar and on.
        let pressed = CGPoint(x: 400, y: 27)
        tracker.mouseDown(at: pressed, time: 0)
        func move(to point: CGPoint, time: TimeInterval) async {
            // macOS keeps the window below the menu bar.
            access[dragged] = top.offsetBy(dx: point.x - pressed.x, dy: max(0, point.y - pressed.y))
            tracker.dragged(to: point, time: time)
            await tracker.settle()
        }
        await move(to: CGPoint(x: 401, y: 22), time: 0.01)
        XCTAssertEqual(probe.probes, [CGPoint(x: 401, y: 22), pressed])
        await move(to: CGPoint(x: 380, y: 300), time: 0.05)
        XCTAssertTrue(tracker.wantsEscape, "The window moves with the pointer")
        await move(to: CGPoint(x: 0, y: 400), time: 0.2)
        tracker.mouseUp(at: CGPoint(x: 0, y: 400), time: 0.3)
        await tracker.settle()
        XCTAssertEqual(access[dragged], leftHalf)
        let history = await mover.lastMove(of: dragged.id)
        XCTAssertEqual(history?.frame, top)
    }

    func testAPressAndReleaseOnAWindowThatDidNotMoveSnapsNothing() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        // Selecting text up to the left edge: the window stays.
        await drag(tracker, access, to: CGPoint(x: 410, y: 210), time: 0.01, moving: false)
        tracker.mouseUp(at: CGPoint(x: 0, y: 400), time: 0.05)
        await tracker.settle()
        XCTAssertEqual(probe.reads, 1)
        XCTAssertEqual(access.writes, [])
    }

    func testEscapeBeforeTheReleaseWritesNothing() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        await drag(tracker, access, to: CGPoint(x: 410, y: 210), time: 0.01)
        await drag(tracker, access, to: CGPoint(x: 420, y: 210), time: 0.02)
        await drag(tracker, access, to: CGPoint(x: 0, y: 400), time: 0.2)
        tracker.escape()
        XCTAssertEqual(probe.previews.last, .some(nil))
        XCTAssertFalse(tracker.wantsEscape)
        await drag(tracker, access, to: CGPoint(x: 0, y: 420), time: 0.25)
        tracker.mouseUp(at: CGPoint(x: 0, y: 420), time: 0.3)
        await tracker.settle()
        XCTAssertEqual(access.writes, [])
        XCTAssertEqual(probe.previews.count, 2, "Shown once, hidden once")
    }

    func testFrogsOwnWindowIsNeverSnapped() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        let own = DragWindow(pid: ProcessInfo.processInfo.processIdentifier, number: 9)
        access[own] = original
        probe.probed = own
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        for (index, x) in [410, 420, 200, 0].enumerated() {
            await drag(tracker, access, to: CGPoint(x: CGFloat(x), y: 400), time: 0.01 * Double(index + 1))
        }
        tracker.mouseUp(at: CGPoint(x: 0, y: 400), time: 0.3)
        await tracker.settle()
        XCTAssertEqual(probe.probes.count, 1)
        XCTAssertEqual(probe.reads, 0)
        XCTAssertEqual(probe.previews, [])
        XCTAssertEqual(access.writes, [])
    }

    func testNativeEdgeTilingPausesTheEdges() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        probe.edgeTiling = true
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        await drag(tracker, access, to: CGPoint(x: 410, y: 210), time: 0.01)
        await drag(tracker, access, to: CGPoint(x: 420, y: 210), time: 0.02)
        await drag(tracker, access, to: CGPoint(x: 0, y: 400), time: 0.2)
        await drag(tracker, access, to: CGPoint(x: 10, y: 5), time: 0.3)
        tracker.mouseUp(at: CGPoint(x: 10, y: 5), time: 0.4)
        await tracker.settle()
        XCTAssertEqual(probe.previews, [])
        XCTAssertEqual(access.writes, [])
    }

    func testFillingTheScreenFromTheMenuBarPausesOnlyTheTop() async {
        for (release, frame) in [(CGPoint(x: 10, y: 5), nil), (CGPoint(x: 700, y: 2), nil),
                                 (CGPoint(x: 0, y: 400), leftHalf)] as [(CGPoint, CGRect?)] {
            let access = fixture(), mover = WindowMover(access: access), probe = Probe()
            probe.topEdgeTiling = true
            let tracker = makeTracker(access, mover, probe)
            tracker.mouseDown(at: grab, time: 0)
            await drag(tracker, access, to: CGPoint(x: 410, y: 210), time: 0.01)
            await drag(tracker, access, to: CGPoint(x: 420, y: 210), time: 0.02)
            await drag(tracker, access, to: release, time: 0.2)
            tracker.mouseUp(at: release, time: 0.3)
            await tracker.settle()
            XCTAssertEqual(access[dragged], frame ?? original.offsetBy(dx: release.x - grab.x, dy: release.y - grab.y), "\(release)")
        }
    }

    func testMouseDownAloneCallsNoProbe() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        let tracker = makeTracker(access, mover, probe)
        for index in 0..<5 {
            tracker.mouseDown(at: CGPoint(x: 400 + CGFloat(index), y: 210), time: Double(index))
            tracker.mouseUp(at: CGPoint(x: 400 + CGFloat(index), y: 210), time: Double(index) + 0.1)
        }
        await tracker.settle()
        XCTAssertEqual(probe.probes.count, 0)
        XCTAssertEqual(probe.reads, 0)
        XCTAssertFalse(tracker.wantsRelease)
    }

    func testProbeRunsOnceAfterFourPoints() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        await drag(tracker, access, to: CGPoint(x: 402, y: 210), time: 0.01, moving: false)
        await drag(tracker, access, to: CGPoint(x: 403, y: 210), time: 0.02, moving: false)
        XCTAssertEqual(probe.probes.count, 0)
        XCTAssertFalse(tracker.wantsRelease, "No release watch for a click")
        await drag(tracker, access, to: CGPoint(x: 405, y: 210), time: 0.03)
        XCTAssertEqual(probe.probes, [CGPoint(x: 405, y: 210)], "The window under the pointer, which holds it")
        XCTAssertTrue(tracker.wantsRelease)
        await drag(tracker, access, to: CGPoint(x: 420, y: 210), time: 0.04)
        await drag(tracker, access, to: CGPoint(x: 440, y: 210), time: 0.05)
        XCTAssertEqual(probe.probes.count, 1)
    }

    func testUnconfirmedDragStopsAfterTenReads() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        // Selecting text: the pointer runs to the left edge, the window stays.
        for step in 1...30 {
            await drag(tracker, access, to: CGPoint(x: 400 - CGFloat(step) * 14, y: 400), time: Double(step) * 0.01, moving: false)
        }
        XCTAssertEqual(probe.reads, 10)
        XCTAssertEqual(probe.previews, [])
        XCTAssertFalse(tracker.wantsRelease, "Abandoned")
        XCTAssertEqual(tracker.phase, .abandoned)
        tracker.mouseUp(at: CGPoint(x: 0, y: 400), time: 1)
        await tracker.settle()
        XCTAssertEqual(access.writes, [])
        XCTAssertEqual(probe.reads, 10)
        XCTAssertEqual(tracker.phase, .idle)
    }

    func testOneFrameReadInFlight() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        probe.slowReads = true
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        await drag(tracker, access, to: CGPoint(x: 405, y: 210), time: 0.01, moving: false)
        for step in 1...20 {
            tracker.dragged(to: CGPoint(x: 405 + CGFloat(step), y: 210), time: 0.01 + Double(step) * 0.001)
            await Task.yield()
        }
        await tracker.settle()
        XCTAssertEqual(probe.mostAtOnce, 1)
        XCTAssertGreaterThanOrEqual(probe.reads, 1)
        XCTAssertLessThan(probe.reads, 20)
    }

    func testASnappedWindowGetsItsSizeBackWhenDraggedAway() async throws {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        try await mover.apply(.leftHalf, to: dragged, id: dragged.id, displays: [laptop])
        XCTAssertEqual(access[dragged], leftHalf)
        access.writes = []
        let tracker = makeTracker(access, mover, probe)
        // Grabbed 360 pt across, half the snapped width.
        let grabbed = CGPoint(x: 360, y: 35)
        tracker.mouseDown(at: grabbed, time: 0)
        func move(to point: CGPoint, time: TimeInterval) async {
            access[dragged] = leftHalf.offsetBy(dx: point.x - grabbed.x, dy: point.y - grabbed.y)
            tracker.dragged(to: point, time: time)
            await tracker.settle()
        }
        await move(to: CGPoint(x: 365, y: 35), time: 0.01)
        await move(to: CGPoint(x: 380, y: 40), time: 0.02)
        // Half of the earlier 800 pt width on each side of the pointer, 10 pt below the top as before.
        XCTAssertEqual(access.writes.last, .frame(dragged, CGRect(x: 380 - 400, y: 40 - 10, width: 800, height: 600)))
        tracker.mouseUp(at: CGPoint(x: 380, y: 40), time: 0.1)
        await tracker.settle()
        let history = await mover.lastMove(of: dragged.id)
        XCTAssertNil(history, "Dropped with its own size back, the window has nothing left to restore")
    }

    func testARestoredWindowKeepsItsSizeWhenDragged() async throws {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        try await mover.apply(.leftHalf, to: dragged, id: dragged.id, displays: [laptop])
        try await mover.apply(.restore, to: dragged, id: dragged.id, displays: [laptop])
        XCTAssertEqual(access[dragged], original)
        access.writes = []
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        await drag(tracker, access, to: CGPoint(x: 410, y: 210), time: 0.01)
        await drag(tracker, access, to: CGPoint(x: 440, y: 230), time: 0.02)
        await drag(tracker, access, to: CGPoint(x: 600, y: 400), time: 0.1)
        XCTAssertTrue(tracker.wantsEscape, "The window moves with the pointer")
        tracker.mouseUp(at: CGPoint(x: 600, y: 400), time: 0.2)
        await tracker.settle()
        XCTAssertEqual(access.writes, [], "Not shrunk back to the half it came from")
    }

    func testASnappedWindowDraggedAwayAndSnappedAgainRestoresItsFrameFromBeforeTheFirstSnap() async throws {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        try await mover.apply(.leftHalf, to: dragged, id: dragged.id, displays: [laptop])
        let tracker = makeTracker(access, mover, probe)
        var pointer = CGPoint(x: 360, y: 35)
        tracker.mouseDown(at: pointer, time: 0)
        // The window keeps its place under the pointer, whatever size it has.
        func move(to point: CGPoint, time: TimeInterval) async {
            access[dragged] = access[dragged]?.offsetBy(dx: point.x - pointer.x, dy: point.y - pointer.y)
            pointer = point
            tracker.dragged(to: point, time: time)
            await tracker.settle()
        }
        await move(to: CGPoint(x: 365, y: 35), time: 0.01)
        await move(to: CGPoint(x: 380, y: 40), time: 0.02)
        XCTAssertEqual(access[dragged]?.size, CGSize(width: 800, height: 600))
        await move(to: CGPoint(x: 1439, y: 400), time: 0.2)
        tracker.mouseUp(at: CGPoint(x: 1439, y: 400), time: 0.3)
        await tracker.settle()
        XCTAssertEqual(access[dragged], CGRect(x: 720, y: 25, width: 720, height: 875))
        try await mover.apply(.restore, to: dragged, id: dragged.id, displays: [laptop])
        XCTAssertEqual(access[dragged], original)
    }

    func testWithShiftHeldTheReleaseInTheRightThirdAppliesIt() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        // macOS tiles at the edges, so Frog's edges are paused; the zones still work.
        probe.edgeTiling = true
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        await drag(tracker, access, to: CGPoint(x: 410, y: 210), time: 0.01)
        await drag(tracker, access, to: CGPoint(x: 420, y: 210), time: 0.02)
        XCTAssertEqual(probe.zones, [])
        probe.shift = true
        tracker.modifiersChanged(shift: true, option: false)
        XCTAssertEqual(probe.zones.last??.frame, laptop.visibleFrame)
        XCTAssertEqual(probe.zones.last??.displayID, "laptop")
        XCTAssertEqual(probe.zones.last??.zones.map(\.action), [.leftThird, .centerThird, .rightThird])
        XCTAssertEqual(probe.zones.last??.highlight, .leftThird)
        await drag(tracker, access, to: CGPoint(x: 1200, y: 500), time: 0.2)
        XCTAssertEqual(probe.zones.last??.highlight, .rightThird)
        let rightThird = CGRect(x: 960, y: 25, width: 480, height: 875)
        XCTAssertEqual(probe.previews.last, rightThird)
        XCTAssertEqual(access.writes, [], "Nothing moves before the release")

        tracker.mouseUp(at: CGPoint(x: 1200, y: 500), time: 0.3)
        await tracker.settle()
        XCTAssertEqual(probe.zones.last, .some(nil), "The overlay hides")
        XCTAssertEqual(access[dragged], rightThird)
        let history = await mover.lastMove(of: dragged.id)
        XCTAssertEqual(history?.action, .rightThird)
    }

    func testShiftHeldBeforeTheDragAndReleasedMidway() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        probe.shift = true
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        await drag(tracker, access, to: CGPoint(x: 410, y: 210), time: 0.01)
        await drag(tracker, access, to: CGPoint(x: 420, y: 210), time: 0.02)
        XCTAssertEqual(probe.zones.last??.highlight, .leftThird, "Shown as soon as the window follows")
        probe.shift = false
        tracker.modifiersChanged(shift: false, option: false)
        XCTAssertEqual(probe.zones.last, .some(nil))
        await drag(tracker, access, to: CGPoint(x: 700, y: 500), time: 0.2)
        tracker.mouseUp(at: CGPoint(x: 700, y: 500), time: 0.3)
        await tracker.settle()
        XCTAssertEqual(access.writes, [], "Back to the edges, and the middle is no edge")
    }

    func testANewPressCancelsTheDragInProgress() async {
        let access = fixture(), mover = WindowMover(access: access), probe = Probe()
        let tracker = makeTracker(access, mover, probe)
        tracker.mouseDown(at: grab, time: 0)
        await drag(tracker, access, to: CGPoint(x: 410, y: 210), time: 0.01)
        await drag(tracker, access, to: CGPoint(x: 420, y: 210), time: 0.02)
        await drag(tracker, access, to: CGPoint(x: 0, y: 400), time: 0.2)
        XCTAssertEqual(probe.previews, [leftHalf])
        // The release was lost: the next press starts afresh and hides the preview.
        tracker.mouseDown(at: CGPoint(x: 600, y: 600), time: 1)
        XCTAssertEqual(probe.previews, [leftHalf, nil])
        XCTAssertEqual(tracker.phase, .pressed)
        tracker.mouseUp(at: CGPoint(x: 600, y: 600), time: 1.1)
        await tracker.settle()
        XCTAssertEqual(access.writes, [])
    }

    func testOnASecondDisplayTheSnapUsesThatDisplay() async {
        let access = FixtureAccess(), mover = WindowMover(access: access), probe = Probe()
        let start = CGRect(x: 1600, y: 200, width: 800, height: 600)
        access[dragged] = start
        let right = Displays.right, laptop = laptop, dragged = dragged
        let tracker = WindowDragTracker(environment: WindowDragEnvironment(
            probe: { _ in access[dragged].map { (dragged, $0) } },
            frame: { access[$0] },
            apply: { action, window, display, from in
                _ = try? await mover.apply(action, to: window, id: window.id, displays: [display], from: from)
            },
            setFrame: { _, _ in },
            preview: { probe.previews.append($0) },
            displays: { [laptop, right] }))
        let grabbed = CGPoint(x: 1700, y: 210)
        tracker.mouseDown(at: grabbed, time: 0)
        func move(to point: CGPoint, time: TimeInterval) async {
            access[dragged] = start.offsetBy(dx: point.x - grabbed.x, dy: point.y - grabbed.y)
            tracker.dragged(to: point, time: time)
            await tracker.settle()
        }
        await move(to: CGPoint(x: 1710, y: 210), time: 0.01)
        await move(to: CGPoint(x: 1720, y: 212), time: 0.02)
        // The right edge of the right display: its right half, not the laptop's.
        await move(to: CGPoint(x: 3999, y: 600), time: 0.2)
        tracker.mouseUp(at: CGPoint(x: 3999, y: 600), time: 0.3)
        await tracker.settle()
        XCTAssertEqual(access[dragged], CGRect(x: 1440 + 1280, y: 25, width: 1280, height: 1415))
    }
}
