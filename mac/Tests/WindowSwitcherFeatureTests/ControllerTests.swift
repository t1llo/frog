import Foundation
import FrogCore
import FrogInput
import FrogWindows
import SwiftUI
import Testing
@testable import WindowSwitcherFeature

@MainActor
@Suite(.serialized) struct ControllerTests {
    let chord = Gesture.switcher(keyCode: 48, modifiers: .command)

    @MainActor final class Rig {
        let windows: FakeWindowService
        let input = FakeInputService()
        let presenter = FakePresenter()
        let controller: WindowSwitcherController
        var front: pid_t? = 1
        var modifiersDown = true

        @MainActor
        init(_ snapshot: WindowListSnapshot = snapshot(sampleWindows, focused: 1, front: 1),
             settings: WindowSwitcherSettings = WindowSwitcherSettings(shortcut: WindowSwitcherSettings.defaultShortcut,
                                                                         showDelayMilliseconds: 0)) {
            windows = FakeWindowService(snapshot)
            let presenter = presenter
            controller = WindowSwitcherController(windows: windows, input: input, icons: AppIconCache(load: { _ in nil }),
                                                  makePresenter: { _ in presenter })
            controller.observesWorkspace = false
            controller.keyText = { code in [0: "a", 1: "s", 13: "w", 17: "t"][code] }
            controller.pointerLocation = { .zero }
            controller.heldWatchdogInterval = .milliseconds(20)
            controller.start(settings: settings)
            controller.frontmostPID = { [unowned self] in self.front }
            controller.areModifiersDown = { [unowned self] _ in self.modifiersDown }
        }

        @MainActor func send(_ event: SwitcherEvent) {
            input.send(.switcher(event), to: .switcher(keyCode: 48, modifiers: .command))
        }
    }

    /// Waits until `condition` holds, up to two seconds, letting queued main-actor work run meanwhile.
    func until(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(2)) }
    }

    /// Lets queued main-actor work (timers, the focus task) run.
    func settle(_ time: Duration = .milliseconds(30)) async {
        try? await Task.sleep(for: time)
    }

    @Test func subscribesTheChordOnStart() {
        let rig = Rig()
        #expect(rig.input.isSubscribed(to: chord))
        #expect(rig.controller.isRunning)
    }

    @Test func holdStepReleaseFocusesTheWindow() async {
        let rig = Rig()
        rig.send(.began(backwards: false))
        await until { !rig.presenter.shows.isEmpty }
        #expect(rig.presenter.shows == [false])   // shown, never taking the keyboard
        #expect(rig.controller.model.rows.map(\.id) == [id(1), id(2), id(3), id(4)])
        #expect(rig.controller.model.selected == id(2))
        rig.send(.step(backwards: false))
        #expect(rig.controller.model.selected == id(3))
        rig.send(.commit)
        #expect(!rig.presenter.isShown)
        await until { !rig.windows.focused.isEmpty }
        #expect(rig.windows.focused == [id(3)])
    }

    @Test func quickTapSwitchesWithoutShowingThePanel() async {
        let rig = Rig(settings: WindowSwitcherSettings(shortcut: WindowSwitcherSettings.defaultShortcut, showDelayMilliseconds: 80))
        rig.send(.began(backwards: false))
        rig.send(.commit)
        await until { !rig.windows.focused.isEmpty }
        await settle(.milliseconds(150))
        #expect(rig.presenter.shows.isEmpty)
        #expect(rig.windows.focused == [id(2)])
    }

    @Test func showDelayIsKept() async {
        let rig = Rig(settings: WindowSwitcherSettings(shortcut: WindowSwitcherSettings.defaultShortcut, showDelayMilliseconds: 80))
        rig.send(.began(backwards: false))
        await settle(.milliseconds(20))
        #expect(rig.presenter.shows.isEmpty)
        await until { !rig.presenter.shows.isEmpty }
        #expect(rig.presenter.shows == [false])
        rig.send(.cancel)
        #expect(!rig.presenter.isShown)
        await settle()
        #expect(rig.windows.focused.isEmpty)
    }

    @Test func typingDuringTheSessionSearches() async {
        let rig = Rig()
        rig.send(.began(backwards: false))
        rig.send(.key(1))   // s
        rig.send(.key(13))  // w
        #expect(rig.controller.model.query == "sw")
        #expect(rig.controller.model.rows.map(\.id) == [id(4)])
        rig.send(.key(51))
        rig.send(.key(51))
        #expect(rig.controller.model.query.isEmpty)
        rig.send(.key(122))  // a key that types nothing: ignored
        #expect(rig.controller.session.isOpen)
        rig.send(.commit)
        await until { !rig.windows.focused.isEmpty }
        #expect(rig.windows.focused == [id(2)])
    }

    @Test func arrowsMove() {
        let rig = Rig()
        rig.send(.began(backwards: false))
        rig.send(.move(.down))
        #expect(rig.controller.model.selected == id(3))
        rig.send(.move(.up))
        rig.send(.move(.left))
        #expect(rig.controller.model.selected == id(1))
        rig.send(.move(.right))
        #expect(rig.controller.model.selected == id(2))
        rig.send(.cancel)
    }

    @Test func secondQuickTapGoesBackBeforeTheFocusIsRecorded() async {
        let rig = Rig()
        rig.windows.set(focusResult: true, delay: .milliseconds(200))
        rig.send(.began(backwards: false))
        rig.send(.commit)                  // → window 2 (app 2), not recorded yet
        await settle(.milliseconds(5))
        // macOS still says app 1 is in front; the switcher asked for app 2.
        rig.send(.began(backwards: false))
        #expect(rig.controller.model.rows.first?.id == id(2))
        #expect(rig.controller.model.selected == id(1))
        rig.send(.commit)
        await until { rig.windows.focused.count == 2 }
        #expect(rig.windows.focused == [id(2), id(1)])
    }

    @Test func listOpensTakingTheKeyboard() async {
        let rig = Rig()
        #expect(rig.controller.showList())
        #expect(rig.presenter.shows == [true])
        #expect(rig.controller.model.mode == .list)
        rig.controller.model.onQuery("notes")
        #expect(rig.controller.model.rows.map(\.id) == [id(2)])
        rig.controller.model.onCommit()
        await until { !rig.windows.focused.isEmpty }
        #expect(rig.windows.focused == [id(2)])
    }

    @Test func listClosingByItselfCancels() async {
        let rig = Rig()
        rig.controller.showList()
        rig.presenter.closeByItself()
        #expect(!rig.controller.session.isOpen)
        await settle()
        #expect(rig.windows.focused.isEmpty)
    }

    @Test func gestureEventsDoNotDriveAnOpenList() {
        let rig = Rig()
        rig.controller.showList()
        rig.send(.commit)
        rig.send(.step(backwards: false))
        #expect(rig.controller.session.isOpen)
        #expect(rig.controller.model.selected == id(2))
    }

    @Test func clickingARowSwitches() async {
        let rig = Rig()
        rig.controller.showList()
        rig.controller.model.onChoose(id(3))
        await until { !rig.windows.focused.isEmpty }
        #expect(rig.windows.focused == [id(3)])
    }

    @Test func windowClosingWhileTheListIsOpen() async {
        let rig = Rig()
        rig.send(.began(backwards: false))
        await settle()
        rig.windows.publish(snapshot(sampleWindows.filter { $0.id != id(2) }, focused: 1, front: 1))
        await until { rig.controller.model.rows.count == 3 }
        #expect(rig.controller.model.rows.map(\.id) == [id(1), id(3), id(4)])
        #expect(rig.controller.model.selected == id(3))
        rig.send(.commit)
        await until { !rig.windows.focused.isEmpty }
        #expect(rig.windows.focused == [id(3)])
    }

    @Test func firstListStillLoading() async {
        let rig = Rig(snapshot([], ready: false))
        rig.send(.began(backwards: false))
        rig.send(.step(backwards: false))
        rig.send(.commit)
        await settle()
        #expect(rig.presenter.shows.isEmpty)
        rig.windows.publish(snapshot(sampleWindows, focused: 1, front: 1))
        await until { !rig.windows.focused.isEmpty }
        #expect(rig.windows.focused == [id(3)])
        #expect(rig.presenter.shows.isEmpty)
    }

    @Test func emptyListShowsAndSwitchesToNothing() async {
        let rig = Rig(snapshot([]))
        rig.controller.showList()
        #expect(rig.controller.model.rows.isEmpty)
        rig.controller.model.onCommit()
        await settle()
        #expect(rig.windows.focused.isEmpty)
        #expect(!rig.presenter.isShown)
    }

    @Test func unresponsiveAppSaysSo() async {
        let rig = Rig(snapshot(sampleWindows, focused: 1, front: 1, complete: false))
        rig.windows.set(focusResult: false)
        rig.send(.began(backwards: false))
        await settle()
        #expect(rig.controller.model.isComplete == false)
        rig.send(.commit)
        await until { rig.controller.model.problem != nil }
        #expect(rig.windows.focused == [id(2)])
        #expect(rig.controller.model.problem != nil)
    }

    @Test func anotherAppComingForwardClosesAHeldList() async {
        let rig = Rig()
        rig.send(.began(backwards: false))
        await settle()
        rig.controller.appActivated(7)
        #expect(!rig.controller.session.isOpen)
        #expect(!rig.presenter.isShown)
    }

    @Test func theAppTheSwitcherAskedForChangesNothing() async {
        let rig = Rig()
        rig.windows.set(focusResult: true, delay: .milliseconds(100))
        rig.send(.began(backwards: false))
        rig.send(.commit)                     // asks for app 2
        await settle(.milliseconds(5))
        rig.send(.began(backwards: false))    // opened again before macOS reports app 2
        rig.controller.appActivated(2)        // the report arrives
        #expect(rig.controller.session.isOpen)
        rig.send(.cancel)
    }

    @Test func aNewSessionRetiresASwitchOnItsWay() async {
        let rig = Rig()
        rig.windows.set(focusResult: true, delay: .milliseconds(100))
        rig.send(.began(backwards: false))
        rig.send(.commit)
        await settle(.milliseconds(5))
        rig.send(.began(backwards: false))
        await settle(.milliseconds(200))
        // The first switch saw it was no longer wanted and reported no problem.
        #expect(rig.controller.model.problem == nil)
        rig.send(.cancel)
    }

    @Test func changingTheShortcutResubscribes() {
        let rig = Rig()
        let option = KeyCombo(keyCode: 48, modifiers: .option)
        rig.controller.apply(WindowSwitcherSettings(shortcut: option))
        #expect(!rig.input.isSubscribed(to: chord))
        #expect(rig.input.isSubscribed(to: .switcher(keyCode: 48, modifiers: .option)))
        rig.controller.apply(WindowSwitcherSettings(shortcut: nil))
        #expect(rig.input.gestures.isEmpty)
        #expect(rig.controller.showList())
        rig.controller.cancel()
        // A chord the switcher can't tell the release of is not subscribed.
        rig.controller.apply(WindowSwitcherSettings(shortcut: KeyCombo(keyCode: 48, modifiers: .shift)))
        #expect(rig.input.gestures.isEmpty)
    }

    @Test func inclusionSettingsApplyToTheNextSession() {
        let windows = [window(1, pid: 1), window(2, pid: 2, minimized: true), window(3, pid: 3)]
        let rig = Rig(snapshot(windows, focused: 1, front: 1))
        rig.controller.apply(WindowSwitcherSettings(shortcut: WindowSwitcherSettings.defaultShortcut, includeMinimized: false,
                                                    showDelayMilliseconds: 0))
        rig.send(.began(backwards: false))
        #expect(rig.controller.model.rows.map(\.id) == [id(1), id(3)])
        rig.send(.cancel)
    }

    @Test func stopLeavesNothing() async {
        let rig = Rig()
        rig.send(.began(backwards: false))
        await settle()
        rig.controller.stop()
        #expect(rig.input.gestures.isEmpty)
        #expect(!rig.presenter.isShown)
        #expect(!rig.controller.session.isOpen)
        #expect(!rig.controller.showList())
        await settle()
        #expect(rig.windows.subscribers == 0)
        // Events after stop do nothing.
        rig.controller.handle(.switcher(.began(backwards: false)))
        rig.controller.handle(.switcher(.commit))
        await settle()
        #expect(rig.windows.focused.isEmpty)
    }

    @Test func switcherChordClaimsOwnershipAndPanelShrinksToRows() {
        #expect(SwitcherLayout.size(rowCount: 0) == CGSize(width: 680, height: SwitcherLayout.chromeHeight + SwitcherLayout.rowHeight))
        #expect(SwitcherLayout.size(rowCount: 1) == CGSize(width: 680, height: SwitcherLayout.chromeHeight + SwitcherLayout.rowHeight))
        #expect(SwitcherLayout.size(rowCount: 4) == CGSize(width: 680, height: SwitcherLayout.chromeHeight + 4 * SwitcherLayout.rowHeight))
        #expect(SwitcherLayout.size(rowCount: 20) == CGSize(width: 680, height: SwitcherLayout.chromeHeight + CGFloat(SwitcherLayout.visibleRows) * SwitcherLayout.rowHeight))

        let rig = Rig()
        let cmdTab = WindowSwitcherSettings.defaultShortcut
        let shiftCmdTab = KeyCombo(keyCode: cmdTab.keyCode, modifiers: cmdTab.modifiers.union(.shift))
        #expect(rig.input.owner(of: cmdTab) == WindowSwitcherFeature.switchAction)
        #expect(rig.input.owner(of: shiftCmdTab) == WindowSwitcherFeature.switchAction)
        #expect(rig.input.registeredShortcuts().contains { $0.combo == cmdTab && $0.action == WindowSwitcherFeature.switchAction })

        // Opening with 4 windows sizes the panel to 4 rows.
        rig.controller.showList()
        #expect(rig.presenter.sizes.last == SwitcherLayout.size(rowCount: 4))

        // Filtering down to 1 matching window shrinks the panel cleanly to 1 row.
        rig.controller.model.onQuery("notes")
        #expect(rig.controller.model.rows.count == 1)
        #expect(rig.presenter.sizes.last == SwitcherLayout.size(rowCount: 1))

        // Clearing the query grows it back to 4 rows.
        rig.controller.model.onQuery("")
        #expect(rig.controller.model.rows.count == 4)
        #expect(rig.presenter.sizes.last == SwitcherLayout.size(rowCount: 4))
        rig.controller.cancel()
    }

    @Test func panelDueCommitsImmediatelyWhenModifiersAreAlreadyUp() async {
        let rig = Rig()
        rig.modifiersDown = false
        rig.send(.began(backwards: false))
        await until { !rig.windows.focused.isEmpty }
        #expect(rig.presenter.shows.isEmpty)
        #expect(!rig.controller.session.isOpen)
        #expect(rig.windows.focused == [id(2)])
        #expect(rig.input.endedSwitcherSessions == 1)
    }

    @Test func heldWatchdogCommitsWhenModifiersReleaseOffTap() async {
        let rig = Rig()
        rig.send(.began(backwards: false))
        await until { !rig.presenter.shows.isEmpty }
        #expect(rig.presenter.isShown)
        rig.modifiersDown = false
        await until { !rig.windows.focused.isEmpty }
        #expect(!rig.presenter.isShown)
        #expect(!rig.controller.session.isOpen)
        #expect(rig.windows.focused == [id(2)])
        #expect(rig.input.endedSwitcherSessions == 1)
    }

    @Test func clickingARowOrDismissingHeldSessionEndsInputSwitcherSession() async {
        let rig = Rig()
        rig.send(.began(backwards: false))
        await until { rig.presenter.isShown }
        rig.controller.model.onChoose(id(3))
        await until { rig.windows.focused == [id(3)] }
        #expect(rig.input.endedSwitcherSessions == 1)

        rig.send(.began(backwards: false))
        await until { rig.presenter.isShown }
        rig.controller.model.onCancel()
        #expect(!rig.controller.session.isOpen)
        #expect(rig.input.endedSwitcherSessions == 2)

        rig.send(.began(backwards: false))
        await until { rig.presenter.isShown }
        rig.presenter.closeByItself()
        #expect(!rig.controller.session.isOpen)
        #expect(rig.input.endedSwitcherSessions == 3)
    }

    @Test func searchKeyHandlerIgnoresKeysDuringIMEComposition() {
        let model = SwitcherModel()
        var steps: [Bool] = []
        var cancels = 0
        model.onStep = { steps.append($0) }
        model.onCancel = { cancels += 1 }

        #expect(SwitcherSearchKeyHandler.handle(.downArrow, composing: true, model: model) == .ignored)
        #expect(SwitcherSearchKeyHandler.handle(.upArrow, composing: true, model: model) == .ignored)
        #expect(SwitcherSearchKeyHandler.handle(.tab, shift: true, composing: true, model: model) == .ignored)
        #expect(SwitcherSearchKeyHandler.handle(.escape, composing: true, model: model) == .ignored)
        #expect(steps.isEmpty)
        #expect(cancels == 0)

        #expect(SwitcherSearchKeyHandler.handle(.downArrow, composing: false, model: model) == .handled)
        #expect(SwitcherSearchKeyHandler.handle(.upArrow, composing: false, model: model) == .handled)
        #expect(SwitcherSearchKeyHandler.handle(.tab, shift: true, composing: false, model: model) == .handled)
        #expect(SwitcherSearchKeyHandler.handle(.escape, composing: false, model: model) == .handled)
        #expect(steps == [false, true, true])
        #expect(cancels == 1)
    }

    @Test func actionsOverlayKeyboardAndSentenceCaseBadge() {
        let otherSpaceRow = SwitcherRow(id: WindowID(rawValue: 1), pid: 101, title: "Terminal", appName: "Ghostty", isOnOtherSpace: true)
        #expect(otherSpaceRow.badge?.title == "Other desktop")

        let model = SwitcherModel()
        model.rows = [otherSpaceRow]
        model.selected = otherSpaceRow.id
        var toggled = 0
        var actionMoves: [Int] = []
        var ran: [SwitcherRowAction.Kind] = []
        model.onToggleActions = {
            toggled += 1
            model.actionSelection = 0
            model.actionsShown.toggle()
        }
        model.onMoveAction = { actionMoves.append($0) }
        model.onRunAction = { ran.append($0) }

        #expect(model.selectedActions.map(\.title) == ["Switch to window", "Copy window title", "Hide app"])
        #expect(SwitcherSearchKeyHandler.handleCommand("k", composing: true, model: model) == .ignored)
        #expect(SwitcherSearchKeyHandler.handleCommand("k", composing: false, model: model) == .handled)
        #expect(toggled == 1)
        #expect(model.actionsShown)

        #expect(SwitcherSearchKeyHandler.handle(.downArrow, composing: false, model: model) == .handled)
        #expect(SwitcherSearchKeyHandler.handle(.upArrow, composing: false, model: model) == .handled)
        #expect(actionMoves == [1, -1])

        #expect(SwitcherSearchKeyHandler.handle(.escape, composing: false, model: model) == .handled)
        #expect(!model.actionsShown)

        #expect(SwitcherSearchKeyHandler.handleCommand("h", composing: false, model: model) == .handled)
        #expect(ran == [.hideApp])
    }
}
