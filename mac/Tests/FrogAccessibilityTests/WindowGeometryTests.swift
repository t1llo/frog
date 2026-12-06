import CoreGraphics
import Testing
@testable import FrogWindows

@Suite struct WindowGeometryTests {
    let display = CGRect(x: 0, y: 25, width: 1200, height: 775)
    let window = CGRect(x: 100, y: 100, width: 400, height: 300)

    func target(_ action: WindowAction, window: CGRect? = nil, displays: [CGRect]? = nil,
                options: WindowLayoutOptions = .plain, step: Int = 0) -> CGRect? {
        WindowGeometry.target(action, window: window ?? self.window, displays: displays ?? [display], options: options, step: step)
    }

    @Test func halvesAndQuarters() {
        #expect(target(.leftHalf) == CGRect(x: 0, y: 25, width: 600, height: 775))
        #expect(target(.rightHalf) == CGRect(x: 600, y: 25, width: 600, height: 775))
        #expect(target(.topHalf) == CGRect(x: 0, y: 25, width: 1200, height: 387.5))
        #expect(target(.bottomHalf) == CGRect(x: 0, y: 412.5, width: 1200, height: 387.5))
        #expect(target(.topLeft) == CGRect(x: 0, y: 25, width: 600, height: 387.5))
        #expect(target(.bottomRight) == CGRect(x: 600, y: 412.5, width: 600, height: 387.5))
        #expect(target(.maximize) == display)
    }

    @Test func thirdsRunAlongATallDisplayWhenAsked() {
        #expect(target(.leftThird) == CGRect(x: 0, y: 25, width: 400, height: 775))
        #expect(target(.centerThird) == CGRect(x: 400, y: 25, width: 400, height: 775))
        #expect(target(.rightTwoThirds) == CGRect(x: 400, y: 25, width: 800, height: 775))
        let tall = CGRect(x: 0, y: 0, width: 900, height: 1500)
        let options = WindowLayoutOptions(portraitThirds: true)
        #expect(target(.leftThird, displays: [tall], options: options) == CGRect(x: 0, y: 0, width: 900, height: 500))
        #expect(target(.rightThird, displays: [tall], options: options) == CGRect(x: 0, y: 1000, width: 900, height: 500))
        #expect(target(.leftThird, displays: [tall]) == CGRect(x: 0, y: 0, width: 300, height: 1500), "Off by default")
    }

    @Test func centerKeepsTheSizeAndCenteredSizesScale() {
        #expect(target(.center) == CGRect(x: 400, y: 262.5, width: 400, height: 300))
        let huge = CGRect(x: 0, y: 0, width: 3000, height: 3000)
        #expect(target(.center, window: huge) == display, "Shrunk to fit")
        #expect(target(.centeredSmall) == CGRect(x: 300, y: 218.75, width: 600, height: 387.5))
    }

    @Test func halvesCycleThroughSizes() {
        #expect(target(.leftHalf, step: 1)?.width == 800)
        #expect(target(.rightHalf, step: 2).map { WindowGeometry.close($0, CGRect(x: 800, y: 25, width: 400, height: 775)) } == true)
        #expect(WindowSizeCycle.next(after: 2) == 0)
        #expect(!WindowSizeCycle.cycles(.leftThird))
    }

    @Test func nextDisplayKeepsTheRelativePlaceAndWraps() {
        let second = CGRect(x: 1200, y: 0, width: 800, height: 600)
        let moved = target(.nextDisplay, displays: [display, second])
        // x: 100 / (1200 - 400) = 0.125 of the free width; y: 75 / (775 - 300) of the free height.
        #expect(moved?.size == window.size)
        #expect(moved?.minX == 1200 + 0.125 * 400)
        let back = target(.nextDisplay, window: CGRect(x: 1300, y: 100, width: 400, height: 300), displays: [display, second])
        #expect(back.map { display.contains($0) } == true, "The last display wraps to the first")
        #expect(target(.previousDisplay, displays: [display]) == window, "One display: stays")
    }

    @Test func picksTheDisplayHoldingMostOfTheWindowElseTheNearest() {
        let second = CGRect(x: 1200, y: 0, width: 800, height: 600)
        #expect(WindowGeometry.displayIndex(for: CGRect(x: 1100, y: 100, width: 400, height: 300), displays: [display, second]) == 1)
        #expect(WindowGeometry.displayIndex(for: CGRect(x: 5000, y: 100, width: 10, height: 10), displays: [display, second]) == 1)
        #expect(WindowGeometry.displayIndex(for: window, displays: []) == nil)
    }

    @Test func gapsAndStageManagerInset() {
        let options = WindowLayoutOptions(gap: 10, leadingInset: WindowLayoutOptions.stageManagerInset)
        let area = options.usableArea(display)
        #expect(area == CGRect(x: 200, y: 35, width: 990, height: 755))
        let left = target(.leftHalf, options: options)!
        let right = target(.rightHalf, options: options)!
        #expect(left.minX == area.minX, "The area's own margin at the edge")
        #expect(right.minX - left.maxX == 10, "One gap between tiles")
        #expect(target(.minimize) == nil)
    }

    @Test func convertsCocoaToAccessibilityCoordinates() {
        // A 1000-point-tall primary display: Cocoa y 0 at the bottom is Accessibility y 1000 - height.
        #expect(WindowGeometry.accessibilityRect(CGRect(x: 0, y: 0, width: 100, height: 50), primaryTop: 1000)
                == CGRect(x: 0, y: 950, width: 100, height: 50))
    }

    @Test func ordersDisplaysLeftToRightThenTopToBottom() {
        let a = DisplayInfo(id: "a", name: "A", frame: .zero, visibleFrame: CGRect(x: 1000, y: 0, width: 10, height: 10))
        let b = DisplayInfo(id: "b", name: "B", frame: .zero, visibleFrame: CGRect(x: 0, y: 500, width: 10, height: 10))
        let c = DisplayInfo(id: "c", name: "C", frame: .zero, visibleFrame: CGRect(x: 0, y: -500, width: 10, height: 10))
        #expect(DisplayInfo.ordered([a, b, c]).map(\.id) == ["c", "b", "a"])
    }
}

@Suite struct WindowLayoutPlanTests {
    let display = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let start = CGRect(x: 100, y: 100, width: 300, height: 200)
    let id = WindowID(rawValue: 1)

    @Test func restoreNeedsHistory() {
        #expect(throws: WindowError.noPreviousFrame) {
            try WindowLayoutPlan.plan(.restore, current: start, displays: [display], options: .plain, saved: nil)
        }
    }

    @Test func restoreReturnsToTheFrameBeforeTheFirstOfSeveralLayouts() throws {
        var history = WindowFrameHistory()
        // Left half.
        let left = try #require(try WindowLayoutPlan.plan(.leftHalf, current: start, displays: [display], options: .plain, saved: nil))
        history.record(id, before: left.before, move: .init(target: left.target, applied: left.target), action: .leftHalf)
        // Right half, from where the left half put it.
        let right = try #require(try WindowLayoutPlan.plan(.rightHalf, current: left.target, displays: [display], options: .plain,
                                                           saved: history.entry(for: id)))
        #expect(right.before == start)
        history.record(id, before: right.before, move: .init(target: right.target, applied: right.target), action: .rightHalf)
        // Restore.
        let restore = try #require(try WindowLayoutPlan.plan(.restore, current: right.target, displays: [display], options: .plain,
                                                             saved: history.entry(for: id)))
        #expect(restore.target == start)
    }

    @Test func aWindowMovedAwayByHandStartsAfreshHistory() throws {
        var history = WindowFrameHistory()
        history.record(id, before: start, move: .init(target: CGRect(x: 0, y: 0, width: 500, height: 800),
                                                      applied: CGRect(x: 0, y: 0, width: 500, height: 800)), action: .leftHalf)
        let elsewhere = CGRect(x: 600, y: 300, width: 200, height: 200)
        let plan = try #require(try WindowLayoutPlan.plan(.maximize, current: elsewhere, displays: [display], options: .plain,
                                                          saved: history.entry(for: id)))
        #expect(plan.before == elsewhere)
    }

    @Test func aHalfPressedAgainTakesTheNextSizeWhenCycling() throws {
        let options = WindowLayoutOptions(cycleSizes: true)
        let first = try #require(try WindowLayoutPlan.plan(.leftHalf, current: start, displays: [display], options: options, saved: nil))
        var history = WindowFrameHistory()
        history.record(id, before: first.before, move: .init(target: first.target, applied: first.target), action: .leftHalf, step: first.step)
        let second = try #require(try WindowLayoutPlan.plan(.leftHalf, current: first.target, displays: [display], options: options,
                                                            saved: history.entry(for: id)))
        #expect(second.step == 1)
        #expect(abs(second.target.width - 1000 * 2 / 3) < 0.001)
        // Without cycling, the same half again changes nothing.
        #expect(try WindowLayoutPlan.plan(.leftHalf, current: first.target, displays: [display], options: .plain,
                                          saved: history.entry(for: id)) == nil)
    }

    @Test func restoreCentersAFrameOnADisplayNoLongerThere() throws {
        var history = WindowFrameHistory()
        let gone = CGRect(x: 3000, y: 0, width: 300, height: 200)
        history.record(id, before: gone, move: .init(target: display, applied: display), action: .maximize)
        let plan = try #require(try WindowLayoutPlan.plan(.restore, current: display, displays: [display], options: .plain,
                                                          saved: history.entry(for: id)))
        #expect(plan.target == CGRect(x: 350, y: 300, width: 300, height: 200))
    }

    @Test func historyIsBoundedAndKeepsOneEntryPerWindow() {
        var history = WindowFrameHistory(limit: 3)
        let move = WindowGeometry.Move(target: display, applied: display)
        for raw in 1...5 { history.record(WindowID(rawValue: UInt64(raw)), before: start, move: move) }
        #expect(history.entries.map(\.window.rawValue) == [3, 4, 5])
        history.record(WindowID(rawValue: 4), before: display, move: move)
        #expect(history.entries.map(\.window.rawValue) == [3, 5, 4])
        #expect(history.entry(for: WindowID(rawValue: 4))?.frame == display)
    }

    @Test func aRepeatedMoveIsWithinAPoint() {
        let move = WindowGeometry.Move(target: CGRect(x: 0, y: 0, width: 333.33, height: 800),
                                       applied: CGRect(x: 0, y: 0, width: 333, height: 800))
        #expect(move.isRepeated(by: CGRect(x: 0, y: 0, width: 333.33, height: 800), from: CGRect(x: 0.5, y: 0, width: 333, height: 800)))
        #expect(!move.isRepeated(by: CGRect(x: 0, y: 0, width: 500, height: 800), from: CGRect(x: 0, y: 0, width: 333, height: 800)))
    }
}
