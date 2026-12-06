import Foundation
import FrogWindows
import Testing
@testable import WindowSwitcherFeature

@Suite struct SessionTests {
    let list = SwitcherList(windows: sampleWindows, current: id(1))
    let delay: Duration = .milliseconds(80)
    let t0 = ContinuousClock.now

    @Test func quickPressAndReleaseSwitchesToThePreviousWindowWithoutThePanel() {
        var session = SwitcherSession()
        let begin = session.begin(.held, backwards: false, list: list, showDelay: delay)
        #expect(begin == [.schedulePanel(token: 1, after: delay)])
        let commit = session.commit(now: t0)
        #expect(commit.focusedIDs == [id(2)])
        #expect(!commit.shows)
        // The timer firing after the release shows nothing.
        do { let result = session.panelDue(1); #expect(result.isEmpty) }
        #expect(!session.isOpen)
    }

    @Test func holdingShowsThePanelWhenTheDelayRunsOut() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: list, showDelay: delay)
        do { let result = session.panelDue(1); #expect(result == [.showPanel]) }
        #expect(session.panelShown)
        // Only once.
        do { let result = session.panelDue(1); #expect(result.isEmpty) }
        session.step(backwards: false)
        #expect(session.selected == id(3))
        let commit = session.commit(now: t0)
        #expect(commit == [.hidePanel, .focus(sampleWindows[2])])
    }

    @Test func shiftAndArrowsGoBack() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: true, list: list, showDelay: delay)
        #expect(session.selected == id(4))
        session.step(backwards: true)
        #expect(session.selected == id(3))
        session.move(up: false)
        #expect(session.selected == id(4))
        session.move(up: false)
        #expect(session.selected == id(1))
    }

    @Test func escapeCancelsWithoutSwitching() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: list, showDelay: delay)
        _ = session.panelDue(1)
        do { let result = session.cancel(); #expect(result == [.hidePanel]) }
        do { let result = session.commit(now: t0); #expect(result.isEmpty) }
        do { let result = session.cancel(); #expect(result.isEmpty) }
    }

    @Test func aTimerOfAnEarlierSessionIsIgnored() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: list, showDelay: delay)
        _ = session.commit(now: t0)
        _ = session.begin(.held, backwards: false, list: list, showDelay: delay)
        do { let result = session.panelDue(1); #expect(result.isEmpty) }
        do { let result = session.panelDue(2); #expect(result == [.showPanel]) }
    }

    @Test func rapidSequencesEachSwitchOnce() {
        var session = SwitcherSession()
        var focused: [WindowID] = []
        for _ in 0..<50 {
            _ = session.begin(.held, backwards: false, list: list, showDelay: delay)
            session.step(backwards: false)
            session.step(backwards: true)
            focused += session.commit(now: t0).focusedIDs
            // Stray events after the release change nothing.
            session.step(backwards: false)
            focused += session.commit(now: t0).focusedIDs
        }
        #expect(focused == Array(repeating: id(2), count: 50))
    }

    @Test func emptyListCommitsToNothing() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: .empty, showDelay: delay)
        #expect(session.selected == nil)
        session.step(backwards: false)
        let commit = session.commit(now: t0)
        #expect(commit == [.hidePanel])
    }

    @Test func listModeShowsAtOnceAndTakesTheSearch() {
        var session = SwitcherSession()
        do { let result = session.begin(.list, backwards: false, list: list, showDelay: delay); #expect(result == [.showPanel]) }
        #expect(session.selected == id(2))
        session.setQuery("term")
        #expect(session.rows.map(\.id) == [id(3)])
        #expect(session.selected == id(3))
        session.setQuery("")
        #expect(session.rows.count == 4)
        #expect(session.selected == id(2))
        do { let result = session.commit(now: t0); #expect(result.focusedIDs == [id(2)]) }
    }

    @Test func typingSearchesAndBackspaceTakesItBack() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: list, showDelay: delay)
        session.type("s")
        session.type("w")
        #expect(session.query == "sw")
        #expect(session.rows.map(\.id) == [id(4)])
        #expect(session.selected == id(4))
        session.deleteBackward()
        session.deleteBackward()
        session.deleteBackward()   // nothing left: no change
        #expect(session.query.isEmpty)
        #expect(session.rows.count == 4)
        #expect(session.selected == id(2))
    }

    @Test func noMatchCommitsToNothing() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: list, showDelay: delay)
        session.type("q")
        session.type("q")
        #expect(session.rows.isEmpty)
        do { let result = session.commit(now: t0); #expect(result == [.hidePanel]) }
    }

    @Test func clickingARowSwitchesToIt() {
        var session = SwitcherSession()
        _ = session.begin(.list, backwards: false, list: list, showDelay: delay)
        do { let result = session.choose(id(4), now: t0); #expect(result.focusedIDs == [id(4)]) }
        #expect(!session.isOpen)
    }

    @Test func clickingAWindowNotListedDoesNothing() {
        var session = SwitcherSession()
        _ = session.begin(.list, backwards: false, list: list, showDelay: delay)
        do { let result = session.choose(id(99), now: t0); #expect(result.isEmpty) }
        #expect(session.isOpen)
    }

    @Test func pointerSelects() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: list, showDelay: delay)
        session.select(id(3))
        #expect(session.selected == id(3))
        session.select(id(99))
        #expect(session.selected == id(3))
    }

    // MARK: Windows closing and opening mid-session

    @Test func selectedWindowClosingMidSession() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: list, showDelay: delay)
        #expect(session.selected == id(2))
        let without2 = SwitcherList(windows: sampleWindows.filter { $0.id != id(2) }, current: id(1))
        _ = session.update(without2)
        #expect(session.rows.map(\.id) == [id(1), id(3), id(4)])
        #expect(session.selected == id(3))
        do { let result = session.commit(now: t0); #expect(result.focusedIDs == [id(3)]) }
    }

    @Test func newWindowsJoinAtTheEndAndTitlesFollow() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: list, showDelay: delay)
        var renamed = sampleWindows
        renamed[1].title = "Shopping"
        let fresh = window(9, pid: 9, app: "Mail")
        _ = session.update(SwitcherList(windows: [fresh] + renamed, current: id(9)))
        #expect(session.rows.map(\.id) == [id(1), id(2), id(3), id(4), id(9)])
        #expect(session.rows[1].title == "Shopping")
        #expect(session.selected == id(2))
    }

    @Test func everyWindowClosingLeavesNothingToSwitchTo() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: list, showDelay: delay)
        _ = session.update(.empty)
        #expect(session.rows.isEmpty)
        #expect(session.selected == nil)
        do { let result = session.commit(now: t0); #expect(result == [.hidePanel]) }
    }

    @Test func updateWhileSearchingKeepsTheSearch() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: list, showDelay: delay)
        session.type("safari")
        #expect(session.rows.map(\.id) == [id(1), id(4)])
        _ = session.update(SwitcherList(windows: sampleWindows + [window(5, pid: 1, app: "Safari", title: "Docs")], current: id(1)))
        #expect(session.rows.map(\.id) == [id(1), id(4), id(5)])
        #expect(session.selected == id(1))
    }

    @Test func updateAfterCloseIsIgnored() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: list, showDelay: delay)
        _ = session.cancel()
        do { let result = session.update(list); #expect(result.isEmpty) }
        #expect(session.rows.isEmpty)
    }

    // MARK: The first list still loading

    @Test func stepsWhileLoadingApplyWhenTheListArrives() {
        var session = SwitcherSession()
        do { let result = session.begin(.held, backwards: false, list: nil, showDelay: delay); #expect(result == [.schedulePanel(token: 1, after: delay)]) }
        #expect(session.isLoading)
        // The delay runs out while loading: the panel waits for rows.
        do { let result = session.panelDue(1); #expect(result.isEmpty) }
        session.step(backwards: false)
        let loaded = session.loaded(list, now: t0)
        #expect(loaded == [.showPanel])
        #expect(session.selected == id(3))
    }

    @Test func releasedWhileLoadingSwitchesWhenTheListArrives() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: nil, showDelay: delay)
        do { let result = session.commit(now: t0); #expect(result.isEmpty) }
        #expect(session.isOpen)
        // The panel never shows for it.
        do { let result = session.panelDue(1); #expect(result.isEmpty) }
        let loaded = session.loaded(list, now: t0.advanced(by: .milliseconds(300)))
        #expect(loaded.focusedIDs == [id(2)])
        #expect(!loaded.shows)
        #expect(!session.isOpen)
    }

    @Test func aListArrivingLongAfterTheReleaseSwitchesNothing() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: nil, showDelay: delay)
        _ = session.commit(now: t0)
        let loaded = session.loaded(list, now: t0.advanced(by: .seconds(3)))
        #expect(loaded == [.hidePanel])
        #expect(!session.isOpen)
    }

    @Test func cancelWhileLoading() {
        var session = SwitcherSession()
        _ = session.begin(.held, backwards: false, list: nil, showDelay: delay)
        _ = session.commit(now: t0)
        do { let result = session.cancel(); #expect(result == [.hidePanel]) }
        do { let result = session.loaded(list, now: t0); #expect(result.isEmpty) }
    }

    @Test func listModeLoadingShowsAtOnceAndFillsIn() {
        var session = SwitcherSession()
        do { let result = session.begin(.list, backwards: false, list: nil, showDelay: delay); #expect(result == [.showPanel]) }
        session.type("notes")
        #expect(session.rows.isEmpty)
        do { let result = session.loaded(list, now: t0); #expect(result.isEmpty) }   // already shown
        #expect(session.rows.map(\.id) == [id(2)])
        #expect(session.selected == id(2))
    }

    @Test func aNewSessionReplacesAnOpenOne() {
        var session = SwitcherSession()
        _ = session.begin(.list, backwards: false, list: list, showDelay: delay)
        session.setQuery("zsh")
        let held = session.begin(.held, backwards: false, list: list, showDelay: delay)
        #expect(held == [.hidePanel, .schedulePanel(token: 2, after: delay)])
        #expect(session.query.isEmpty)
        #expect(session.mode == .held)
        #expect(session.selected == id(2))
    }

    @Test func zeroDelayStillGoesThroughTheTimer() {
        var session = SwitcherSession()
        do { let result = session.begin(.held, backwards: false, list: list, showDelay: .zero); #expect(result == [.schedulePanel(token: 1, after: .zero)]) }
    }
}
