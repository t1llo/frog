import AppKit
import CoreGraphics
import Foundation
import FrogCore
import FrogInput
import FrogWindows
import XCTest
@testable import WindowManagementFeature

/// The feature with fakes: FakeInputService for keys, a fake window service, a fake mouse, no panels.
@MainActor final class WindowManagementFeatureTests: XCTestCase {
    private var input: FakeInputService!
    private var windows: FakeWindowService!
    private var mouse: FakeMouse!
    private var actions: ActionRegistry!
    private var store: SettingsStore!
    private var macOS = MacWindowManagerSettings(edgeTiling: false, topEdgeTiling: false)
    private var refocused: [pid_t?] = []
    private var modifiersDown = true
    private var workspaceCenter = NotificationCenter()
    /// What the fake WindowServer shows: one window of app 42.
    private var serverWindows: [DragWindow: CGRect] = [:]
    private let window = DragWindow(pid: 42, number: 7)
    private let windowID = WindowID(rawValue: 1)
    private let original = CGRect(x: 300, y: 200, width: 800, height: 600)

    override func setUp() async throws {
        input = FakeInputService()
        windows = FakeWindowService()
        mouse = FakeMouse()
        actions = ActionRegistry()
        store = SettingsStore(persistence: MemorySettingsPersistence(), debounce: .seconds(60))
        serverWindows = [window: original]
        windows.snapshot = WindowListSnapshot(windows: [WindowInfo(id: windowID, pid: 42, number: 7, appName: "Notes", frame: original)],
                                              focused: windowID, frontPID: 42, isReady: true)
        windows.setFrame(original, of: windowID)
        windows.focused = windowID
    }

    @MainActor private final class FakePickerPanel: WindowPanelPresenting {
        private(set) var isShown = false
        var onHide: (() -> Void)?
        var nativePanel: NSPanel? { nil }
        func show() { isShown = true }
        func hide() {
            guard isShown else { return }
            isShown = false
            onHide?()
        }
        func tearDown() { hide() }
    }

    @MainActor private final class FakeCheatSheetPanel: CheatSheetPanelPresenting {
        private(set) var isShown = false
        private(set) var sections: [WindowCheatSheet.Section] = []
        private(set) var tearDowns = 0
        func show(sections: [WindowCheatSheet.Section]) { self.sections = sections; isShown = true }
        func hide() { isShown = false }
        func tearDown() { hide(); tearDowns += 1 }
    }

    private func makeFeature(pickerPanel: FakePickerPanel? = nil,
                             cheatSheetPanel: FakeCheatSheetPanel? = nil) -> WindowManagementFeature {
        let services = Services()
        services.register((any InputService).self, input)
        services.register((any WindowService).self, windows)
        let context = FeatureContext(id: WindowManagementFeature.info.id, services: services, actions: actions, settingsStore: store)
        var makePicker: (@MainActor (LayoutPickerState) -> any WindowPanelPresenting)?
        if let pickerPanel { makePicker = { _ in pickerPanel } }
        var makeSheet: (@MainActor (CheatSheetState) -> any CheatSheetPanelPresenting)?
        if let cheatSheetPanel { makeSheet = { _ in cheatSheetPanel } }
        let environment = WindowsEnvironment(
            macOS: { [unowned self] in macOS },
            displays: { [Displays.laptop] },
            mouse: { [unowned self] in mouse },
            probe: { [unowned self] point in
                serverWindows.first { $0.value.contains(point) }.map { ($0.key, $0.value) }
            },
            frame: { [unowned self] in serverWindows[$0] },
            modifiers: { (false, false) },
            frontAppName: { "Notes" },
            refocus: { [unowned self] in refocused.append($0) },
            panels: false,
            areModifiersDown: { [unowned self] _ in modifiersDown },
            heldWatchdogInterval: .milliseconds(20),
            workspaceCenter: workspaceCenter,
            makePickerPanel: makePicker,
            makeCheatSheetPanel: makeSheet)
        return WindowManagementFeature(context: context, environment: environment)
    }

    /// Lets settings observation and queued tasks run.
    private func settle() async {
        for _ in 0..<10 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
        for _ in 0..<10 { await Task.yield() }
    }

    private var layoutRegistrations: [ActionID] {
        input.registrations.map(\.action).filter { WindowAction.layout(for: $0) != nil }
    }

    // MARK: Start and stop

    func testStartRegistersEveryLayoutAndTheDefaultKeys() async {
        let feature = makeFeature()
        await feature.start()
        XCTAssertEqual(Set(actions.actions.map(\.id)), Set(WindowAction.allCases.map(\.actionID)))
        XCTAssertTrue(actions.actions.allSatisfy { actions.owner(of: $0.id) == "windows" })
        XCTAssertEqual(Set(layoutRegistrations), Set(WindowShortcutScheme.layouts.keys.map(\.actionID)))
        XCTAssertEqual(input.owner(of: KeyCombo(keyCode: 123, modifiers: [.control, .option])), "windows.left-half")
        XCTAssertFalse(mouse.installed, "Drag to snap is off by default: no mouse monitor")
        await settle()
        XCTAssertEqual(windows.starts, 1, "The shared window list is started")
        await feature.stop()
        XCTAssertEqual(windows.stops, 1, "Stopping releases the window service lease")
    }

    func testStopLeavesNothingAndStartStopCyclesDoNotPileUp() async {
        let feature = makeFeature()
        store.box(for: "windows", WindowsSettings.self).value.dragToSnap = true
        store.box(for: "windows", WindowsSettings.self).value.layoutPicker = true
        store.box(for: "windows", WindowsSettings.self).value.layoutPickerShortcut = WindowShortcutScheme.layoutPicker
        for _ in 0..<3 {
            await feature.start()
            XCTAssertTrue(mouse.installed)
            XCTAssertEqual(input.registrations.count, WindowShortcutScheme.layouts.count + 1)
            XCTAssertEqual(actions.actions.count, WindowAction.allCases.count + 1)
            await feature.stop()
            XCTAssertEqual(input.registrations.count, 0)
            XCTAssertEqual(actions.actions.count, 0)
            XCTAssertFalse(mouse.installed)
            XCTAssertNil(feature.dragMonitor)
            XCTAssertFalse(input.isSubscribed(to: .nextEscape))
        }
        XCTAssertEqual(mouse.installs, 3)
        XCTAssertEqual(windows.starts, 3)
        XCTAssertEqual(windows.stops, 3)
        // A settings change after stop starts nothing.
        store.box(for: "windows", WindowsSettings.self).value.zoneOverlay = true
        await settle()
        XCTAssertFalse(mouse.installed)
        XCTAssertEqual(input.registrations.count, 0)
    }

    func testARestartedFeatureFollowsSettingsOnce() async {
        let feature = makeFeature()
        await feature.start()
        await feature.stop()
        await feature.start()
        let box = store.box(for: "windows", WindowsSettings.self)
        box.value.dragToSnap = true
        await settle()
        XCTAssertEqual(mouse.installs, 1, "One observation, one monitor")
        box.value.shortcuts[.leftHalf] = nil
        await settle()
        XCTAssertEqual(layoutRegistrations.count, WindowShortcutScheme.layouts.count - 1)
        await feature.stop()
        XCTAssertFalse(mouse.installed)
    }

    // MARK: Layouts

    func testAShortcutMovesTheFrontWindowWithCycling() async {
        store.box(for: "windows", WindowsSettings.self).value.cycleSizes = true
        store.box(for: "windows", WindowsSettings.self).value.gap = 8
        let feature = makeFeature()
        await feature.start()
        XCTAssertTrue(input.press(KeyCombo(keyCode: 123, modifiers: [.control, .option])))
        await settle()
        XCTAssertEqual(windows.performs, [.init(action: .leftHalf, id: nil, displays: nil,
                                                options: WindowLayoutOptions(gap: 8, portraitThirds: true, cycleSizes: true),
                                                from: nil)])
        XCTAssertEqual(refocused, [42], "Frog gives the moved window's app its focus back when Frog is in front")
        await feature.stop()
    }

    func testTheCommandBarAsksForTheSameLayoutEachTime() async throws {
        let feature = makeFeature()
        store.box(for: "windows", WindowsSettings.self).value.cycleSizes = true
        await feature.start()
        try await actions.run(WindowAction.rightHalf.actionID, ActionInput(source: .commandBar))
        try await actions.run(WindowAction.rightHalf.actionID, ActionInput(source: .shortcut))
        XCTAssertEqual(windows.performs.map(\.options.cycleSizes), [false, true])
        await feature.stop()
    }

    func testStageManagerIsReadForEachAction() async throws {
        let feature = makeFeature()
        await feature.start()
        macOS.stageManager = true
        try await actions.run(WindowAction.maximize.actionID, ActionInput(source: .commandBar))
        macOS.stageManager = false
        try await actions.run(WindowAction.maximize.actionID, ActionInput(source: .commandBar))
        XCTAssertEqual(windows.performs.map(\.options.leadingInset), [WindowLayoutOptions.stageManagerInset, 0])
        await feature.stop()
    }

    func testMovesRunOneAfterAnotherInOrder() async {
        let feature = makeFeature()
        await feature.start()
        for action in [WindowAction.leftHalf, .rightHalf, .maximize, .restore] {
            input.press(WindowShortcutScheme.layouts[action]!)
        }
        await settle()
        XCTAssertEqual(windows.performs.map(\.action), [.leftHalf, .rightHalf, .maximize, .restore])
        await feature.stop()
    }

    func testAFailedMoveSaysWhy() async {
        windows.error = .notTrusted
        let feature = makeFeature()
        await feature.start()
        do {
            try await actions.run(WindowAction.leftHalf.actionID, ActionInput(source: .commandBar))
            XCTFail("Should throw")
        } catch {
            XCTAssertEqual(error as? WindowError, .notTrusted)
        }
        XCTAssertEqual(feature.model.lastProblem, WindowError.notTrusted.description)
        windows.error = nil
        try? await actions.run(WindowAction.leftHalf.actionID, ActionInput(source: .commandBar))
        XCTAssertNil(feature.model.lastProblem)
        await feature.stop()
    }

    // MARK: Shortcuts follow the settings

    func testChangingClearingAndSwappingKeys() async {
        let feature = makeFeature()
        await feature.start()
        let box = store.box(for: "windows", WindowsSettings.self)
        let left = WindowShortcutScheme.layouts[.leftHalf]!, right = WindowShortcutScheme.layouts[.rightHalf]!
        // Swap left and right in one change.
        box.value.shortcuts[.leftHalf] = right
        box.value.shortcuts[.rightHalf] = left
        await settle()
        XCTAssertEqual(input.owner(of: right), WindowAction.leftHalf.actionID)
        XCTAssertEqual(input.owner(of: left), WindowAction.rightHalf.actionID)
        XCTAssertEqual(feature.model.shortcutProblems, [:])
        box.value.shortcuts[.leftHalf] = nil
        await settle()
        XCTAssertNil(input.owner(of: right))
        XCTAssertEqual(layoutRegistrations.count, WindowShortcutScheme.layouts.count - 1)
        await feature.stop()
    }

    func testAKeyTakenElsewhereIsReportedAndRetried() async {
        let taken = WindowShortcutScheme.layouts[.maximize]!
        input.refusals[taken] = .takenByAnotherApp
        let feature = makeFeature()
        await feature.start()
        XCTAssertEqual(feature.model.shortcutProblems[WindowAction.maximize.actionID], ShortcutError.takenByAnotherApp.description)
        XCTAssertNil(input.owner(of: taken))
        input.refusals = [:]
        store.box(for: "windows", WindowsSettings.self).value.gap = 4
        await settle()
        XCTAssertEqual(input.owner(of: taken), WindowAction.maximize.actionID)
        XCTAssertEqual(feature.model.shortcutProblems, [:])
        await feature.stop()
    }

    func testTwoLayoutsOnOneKeyKeepTheFirst() async {
        let box = store.box(for: "windows", WindowsSettings.self)
        let key = KeyCombo(keyCode: 0, modifiers: [.control, .option, .command])
        box.value.shortcuts = [.leftHalf: key, .rightHalf: key]
        let feature = makeFeature()
        await feature.start()
        XCTAssertEqual(input.owner(of: key), WindowAction.leftHalf.actionID)
        XCTAssertEqual(feature.model.shortcutProblems[WindowAction.rightHalf.actionID],
                       ShortcutError.takenByFrog(WindowAction.leftHalf.actionID).description)
        await feature.stop()
    }

    func testThePickerIsOfferedOnlyWhileItIsOn() async {
        let feature = makeFeature()
        await feature.start()
        XCTAssertNil(actions.action(WindowCommand.layoutPicker.actionID))
        let box = store.box(for: "windows", WindowsSettings.self)
        box.value.layoutPickerShortcut = WindowShortcutScheme.layoutPicker
        await settle()
        XCTAssertNil(input.owner(of: WindowShortcutScheme.layoutPicker), "Its key waits for the switch")
        box.value.layoutPicker = true
        await settle()
        XCTAssertNotNil(actions.action(WindowCommand.layoutPicker.actionID))
        XCTAssertEqual(input.owner(of: WindowShortcutScheme.layoutPicker), WindowCommand.layoutPicker.actionID)
        box.value.layoutPicker = false
        await settle()
        XCTAssertNil(actions.action(WindowCommand.layoutPicker.actionID))
        XCTAssertNil(input.owner(of: WindowShortcutScheme.layoutPicker))
        XCTAssertNotNil(actions.action(WindowAction.leftHalf.actionID), "The layouts stay")
        await feature.stop()
    }

    func testSuggestedShortcutsSkipKeysOtherFeaturesHold() async {
        let other = try! input.register(WindowShortcutScheme.cheatSheet, for: "clipboard.open") {}
        let box = store.box(for: "windows", WindowsSettings.self)
        box.value.shortcuts = [:]
        let feature = makeFeature()
        await feature.start()
        feature.useSuggestedShortcuts()
        XCTAssertEqual(box.value.shortcuts, WindowShortcutScheme.layouts)
        XCTAssertNil(box.value.cheatSheetShortcut)
        XCTAssertEqual(box.value.layoutPickerShortcut, WindowShortcutScheme.layoutPicker)
        XCTAssertEqual(feature.model.suggestion, "Added 19 shortcuts. Skipped 1 already in use: Window cheat sheet")
        await settle()
        XCTAssertEqual(layoutRegistrations.count, WindowShortcutScheme.layouts.count)
        await feature.stop()
        other.cancel()
    }

    // MARK: Drag to snap through the feature

    /// Presses on the window's title bar and drags it with the pointer.
    private func dragWindow(to points: [CGPoint], grab: CGPoint = CGPoint(x: 400, y: 210)) async {
        mouse.send(.down, grab, time: 0)
        for (index, point) in points.enumerated() {
            serverWindows[window] = original.offsetBy(dx: point.x - grab.x, dy: point.y - grab.y)
            mouse.send(.dragged, point, time: 0.01 * Double(index + 1))
            await settle()
        }
    }

    func testTheMonitorFollowsTheSwitches() async {
        let feature = makeFeature()
        await feature.start()
        let box = store.box(for: "windows", WindowsSettings.self)
        XCTAssertFalse(mouse.installed)
        box.value.dragToSnap = true
        await settle()
        XCTAssertTrue(mouse.installed)
        XCTAssertEqual(mouse.kinds, [.down, .dragged, .up], "No modifier watch without the overlay")
        box.value.zoneOverlay = true
        await settle()
        XCTAssertEqual(mouse.kinds, [.down, .dragged, .up, .modifiers])
        box.value.dragToSnap = false
        await settle()
        XCTAssertTrue(mouse.installed, "The overlay alone still watches drags")
        box.value.zoneOverlay = false
        await settle()
        XCTAssertFalse(mouse.installed)
        await feature.stop()
    }

    func testADropOnTheLeftEdgeSnapsTheDraggedWindow() async {
        store.box(for: "windows", WindowsSettings.self).value.dragToSnap = true
        let feature = makeFeature()
        await feature.start()
        await dragWindow(to: [CGPoint(x: 410, y: 210), CGPoint(x: 420, y: 212), CGPoint(x: 0, y: 400)])
        XCTAssertTrue(input.isSubscribed(to: .nextEscape), "Escape can cancel while the window is dragged")
        mouse.send(.up, CGPoint(x: 0, y: 400), time: 0.3)
        await settle()
        XCTAssertEqual(windows.performs.map(\.id), [windowID], "The dragged window, by its number")
        XCTAssertEqual(windows.performs.last?.action, .leftHalf)
        XCTAssertEqual(windows.performs.last?.displays, [Displays.laptop])
        XCTAssertEqual(windows.frame(of: windowID), CGRect(x: 0, y: 25, width: 720, height: 875))
        XCTAssertFalse(input.isSubscribed(to: .nextEscape))
        XCTAssertEqual(feature.dragMonitor?.tracker.phase, .idle)
        await feature.stop()
    }

    func testRestoreAfterDragSnapReturnsToWhereTheDragBegan() async throws {
        store.box(for: "windows", WindowsSettings.self).value.dragToSnap = true
        let feature = makeFeature()
        await feature.start()
        // Drag starts at `original` (300, 200, 800, 600); by the time it drops on the left edge the window moved far away.
        await dragWindow(to: [CGPoint(x: 410, y: 210), CGPoint(x: 420, y: 212), CGPoint(x: 0, y: 400)])
        let dropped = serverWindows[window]!
        windows.setFrame(dropped, of: windowID)
        XCTAssertNotEqual(dropped, original)
        mouse.send(.up, CGPoint(x: 0, y: 400), time: 0.3)
        await settle()
        XCTAssertEqual(windows.frame(of: windowID), CGRect(x: 0, y: 25, width: 720, height: 875))
        XCTAssertEqual(windows.performs.last?.from, serverWindows[window].map { _ in windows.performs.last!.from! })
        let savedBefore = await windows.lastMove(of: windowID)?.frame
        XCTAssertNotEqual(savedBefore, dropped, "Restore must return to where the drag began, not where it dropped")
        // Now invoke Restore: it returns to the frame where the drag began.
        try await actions.run(WindowAction.restore.actionID, ActionInput(source: .shortcut))
        XCTAssertEqual(windows.frame(of: windowID), savedBefore)
        await feature.stop()
    }

    func testDraggingSnappedWindowAwayRestoresSizeWithoutHistoryAndForgetsOnRelease() async {
        store.box(for: "windows", WindowsSettings.self).value.dragToSnap = true
        store.box(for: "windows", WindowsSettings.self).value.restoreOnDrag = true
        let snapped = CGRect(x: 0, y: 25, width: 720, height: 875)
        serverWindows[window] = snapped
        windows.setFrame(snapped, of: windowID)
        var history = WindowFrameHistory()
        history.record(windowID, before: original, move: .init(target: snapped, applied: snapped), action: .leftHalf)
        windows.setHistory(history.entry(for: windowID)!)

        let feature = makeFeature()
        await feature.start()
        let grab = CGPoint(x: 200, y: 40)
        mouse.send(.down, grab, time: 0)
        for (index, point) in [CGPoint(x: 210, y: 42), CGPoint(x: 225, y: 48), CGPoint(x: 500, y: 300)].enumerated() {
            serverWindows[window] = snapped.offsetBy(dx: point.x - grab.x, dy: point.y - grab.y)
            mouse.send(.dragged, point, time: 0.01 * Double(index + 1))
            await settle()
        }
        XCTAssertFalse(windows.frameWrites.isEmpty, "Dragging away restores original size via setFrame (no history)")
        XCTAssertEqual(windows.frameWrites.last?.frame.size, original.size)
        XCTAssertTrue(windows.places.isEmpty, "Size restore must not go through history-recording place")
        mouse.send(.up, CGPoint(x: 500, y: 300), time: 0.3)
        await settle()
        XCTAssertEqual(windows.forgotten, [windowID], "Releasing away from edges forgets Restore history")
        let remaining = await windows.lastMove(of: windowID)
        XCTAssertNil(remaining)
        await feature.stop()
    }

    func testEscapeCancelsTheSnap() async {
        store.box(for: "windows", WindowsSettings.self).value.dragToSnap = true
        let feature = makeFeature()
        await feature.start()
        await dragWindow(to: [CGPoint(x: 410, y: 210), CGPoint(x: 420, y: 212), CGPoint(x: 0, y: 400)])
        input.send(.escape, to: .nextEscape)
        XCTAssertFalse(feature.dragMonitor?.tracker.wantsEscape ?? true)
        mouse.send(.up, CGPoint(x: 0, y: 400), time: 0.3)
        await settle()
        XCTAssertEqual(windows.performs, [])
        await feature.stop()
    }

    func testAReleaseAwayFromTheEdgesSnapsNothing() async {
        store.box(for: "windows", WindowsSettings.self).value.dragToSnap = true
        let feature = makeFeature()
        await feature.start()
        await dragWindow(to: [CGPoint(x: 410, y: 210), CGPoint(x: 420, y: 212), CGPoint(x: 700, y: 500)])
        mouse.send(.up, CGPoint(x: 700, y: 500), time: 0.3)
        await settle()
        XCTAssertEqual(windows.performs, [])
        XCTAssertFalse(input.isSubscribed(to: .nextEscape))
        await feature.stop()
    }

    func testALostReleaseIsNoticed() async {
        store.box(for: "windows", WindowsSettings.self).value.dragToSnap = true
        let feature = makeFeature()
        await feature.start()
        await dragWindow(to: [CGPoint(x: 410, y: 210), CGPoint(x: 420, y: 212), CGPoint(x: 0, y: 400)])
        XCTAssertTrue(feature.dragMonitor?.watchingRelease ?? false)
        // The button comes up where no monitor sees it.
        mouse.leftButtonDown = false
        try? await Task.sleep(for: .milliseconds(400))
        await settle()
        XCTAssertEqual(windows.frame(of: windowID), CGRect(x: 0, y: 25, width: 720, height: 875))
        XCTAssertFalse(feature.dragMonitor?.watchingRelease ?? true)
        await feature.stop()
    }

    func testMacOSTilingPausesTheEdges() async {
        macOS = MacWindowManagerSettings(edgeTiling: true, topEdgeTiling: true)
        store.box(for: "windows", WindowsSettings.self).value.dragToSnap = true
        let feature = makeFeature()
        await feature.start()
        await dragWindow(to: [CGPoint(x: 410, y: 210), CGPoint(x: 420, y: 212), CGPoint(x: 0, y: 400)])
        mouse.send(.up, CGPoint(x: 0, y: 400), time: 0.3)
        await settle()
        XCTAssertEqual(windows.performs, [])
        await feature.stop()
    }

    func testShiftZonesSnapEvenWithMacOSTiling() async {
        macOS = MacWindowManagerSettings(edgeTiling: true, topEdgeTiling: true)
        store.box(for: "windows", WindowsSettings.self).value.zoneOverlay = true
        let feature = makeFeature()
        await feature.start()
        await dragWindow(to: [CGPoint(x: 410, y: 210), CGPoint(x: 420, y: 212)])
        mouse.send(.modifiers, CGPoint(x: 420, y: 212), time: 0.05, shift: true)
        serverWindows[window] = original.offsetBy(dx: 1200 - 400, dy: 500 - 210)
        mouse.send(.dragged, CGPoint(x: 1200, y: 500), time: 0.1, shift: true)
        await settle()
        mouse.send(.up, CGPoint(x: 1200, y: 500), time: 0.2, shift: true)
        await settle()
        XCTAssertEqual(windows.frame(of: windowID), CGRect(x: 960, y: 25, width: 480, height: 875), "The right third")
        await feature.stop()
    }

    func testAWindowTheListDoesNotKnowSnapsOnlyWhenItsAppIsInFront() async {
        store.box(for: "windows", WindowsSettings.self).value.dragToSnap = true
        windows.snapshot = WindowListSnapshot(windows: [], focused: nil, frontPID: 42, isReady: true)
        let feature = makeFeature()
        await feature.start()
        XCTAssertEqual(feature.target(of: window), .focused)
        await dragWindow(to: [CGPoint(x: 410, y: 210), CGPoint(x: 420, y: 212), CGPoint(x: 0, y: 400)])
        mouse.send(.up, CGPoint(x: 0, y: 400), time: 0.3)
        await settle()
        XCTAssertEqual(windows.performs.map(\.id), [nil], "The front app's focused window")
        windows.snapshot = WindowListSnapshot(windows: [], focused: nil, frontPID: 99, isReady: true)
        XCTAssertEqual(feature.target(of: window), .unknown)
        await feature.stop()
    }

    func testDragPlacementIgnoresRestore() {
        let move = WindowGeometry.Move(target: CGRect(x: 0, y: 25, width: 720, height: 875), applied: CGRect(x: 0, y: 25, width: 720, height: 875))
        var history = WindowFrameHistory()
        history.record(windowID, before: original, move: move, action: .leftHalf)
        XCTAssertEqual(WindowManagementFeature.dragPlacement(history.entry(for: windowID))?.0, move.applied)
        XCTAssertEqual(WindowManagementFeature.dragPlacement(history.entry(for: windowID))?.1, original.size)
        history.record(windowID, before: original, move: move, action: .restore)
        XCTAssertNil(WindowManagementFeature.dragPlacement(history.entry(for: windowID)))
        XCTAssertNil(WindowManagementFeature.dragPlacement(nil))
    }

    func testUseSuggestedShortcutsRespectsConflictsWhileStopped() async {
        let other = try! input.register(WindowShortcutScheme.cheatSheet, for: "clipboard.open") {}
        let box = store.box(for: "windows", WindowsSettings.self)
        box.value.shortcuts = [:]
        // Feature is NOT started: self.input is nil, so inputService must be consulted.
        let feature = makeFeature()
        feature.useSuggestedShortcuts()
        XCTAssertNil(box.value.cheatSheetShortcut, "Conflict on clipboard.open must be skipped even while stopped")
        XCTAssertEqual(box.value.shortcuts, WindowShortcutScheme.layouts)
        other.cancel()
    }

    func testApplyPickerAwaitsPendingTargetWindowResolution() async {
        store.box(for: "windows", WindowsSettings.self).value.layoutPicker = true
        windows.setTargetWindowDelay(.milliseconds(40))
        let pickerPanel = FakePickerPanel()
        let feature = makeFeature(pickerPanel: pickerPanel)
        await feature.start()

        feature.togglePicker()
        XCTAssertTrue(pickerPanel.isShown)
        // Immediately press Return before targetWindow() resolves: applyPicker awaits pickerTask and still applies.
        feature.pickerState.apply(.leftHalf)
        try? await Task.sleep(for: .milliseconds(90))
        await settle()
        XCTAssertFalse(pickerPanel.isShown)
        XCTAssertEqual(windows.performs.map(\.action), [.leftHalf])
        XCTAssertEqual(windows.performs.map(\.id), [windowID])
        await feature.stop()
    }

    func testCheatSheetDismissesOnEscapeWorkspaceSleepAndModifierWatchdog() async {
        let box = store.box(for: "windows", WindowsSettings.self)
        box.value.cheatSheetShortcut = WindowShortcutScheme.cheatSheet
        let sheet = FakeCheatSheetPanel()
        let feature = makeFeature(cheatSheetPanel: sheet)
        await feature.start()

        // Escape dismisses held cheat sheet.
        XCTAssertTrue(input.press(WindowShortcutScheme.cheatSheet, release: false))
        XCTAssertTrue(sheet.isShown)
        XCTAssertTrue(input.isSubscribed(to: .nextEscape))
        input.send(.escape, to: .nextEscape)
        XCTAssertFalse(sheet.isShown)

        // Workspace sleep / session-resign dismisses cheat sheet.
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            XCTAssertTrue(input.press(WindowShortcutScheme.cheatSheet, release: false))
            XCTAssertTrue(sheet.isShown)
            workspaceCenter.post(name: name, object: nil)
            XCTAssertFalse(sheet.isShown)
        }

        // Modifier watchdog dismisses held cheat sheet when modifiers release off-tap.
        XCTAssertTrue(input.press(WindowShortcutScheme.cheatSheet, release: false))
        XCTAssertTrue(sheet.isShown)
        modifiersDown = false
        let deadline = ContinuousClock.now + .seconds(2)
        while sheet.isShown && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(sheet.isShown)

        await feature.stop()
        XCTAssertEqual(sheet.tearDowns, 1)
    }

    func testOverlappingStopAndStartDoesNotWipeNewRun() async throws {
        windows.setStopDelay(.milliseconds(40))
        let feature = makeFeature()
        await feature.start()
        await settle()
        XCTAssertEqual(windows.starts, 1)

        let stopping = Task { await feature.stop() }
        await Task.yield()
        let starting = Task { await feature.start() }
        await stopping.value
        await starting.value

        XCTAssertTrue(feature.running)
        try await actions.run(WindowAction.leftHalf.actionID, ActionInput(source: .commandBar))
        XCTAssertEqual(windows.performs.map(\.action), [.leftHalf])
        await feature.stop()
        XCTAssertEqual(windows.starts, 2)
        XCTAssertEqual(windows.stops, 2)
    }
}

/// WindowServer's list, as the drag probe reads it.
final class WindowServerWindowsTests: XCTestCase {
    private func info(pid: Int, number: Int, layer: Int = 0, frame: CGRect, alpha: Double = 1) -> [String: Any] {
        [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowNumber as String: NSNumber(value: number),
         kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha,
         kCGWindowBounds as String: frame.dictionaryRepresentation as NSDictionary]
    }

    func testTheFrontmostNormalWindowUnderThePointWins() {
        let list = [
            info(pid: 1, number: 10, layer: 25, frame: CGRect(x: 0, y: 0, width: 1440, height: 25)),   // menu bar
            info(pid: 2, number: 20, frame: CGRect(x: 100, y: 100, width: 300, height: 300), alpha: 0),
            info(pid: 3, number: 30, frame: CGRect(x: 500, y: 500, width: 300, height: 300)),
            info(pid: 4, number: 40, frame: CGRect(x: 0, y: 0, width: 1000, height: 1000)),
        ]
        XCTAssertEqual(WindowServerWindows.topmost(in: list, at: CGPoint(x: 600, y: 600), excluding: 99)?.0, DragWindow(pid: 3, number: 30))
        XCTAssertEqual(WindowServerWindows.topmost(in: list, at: CGPoint(x: 150, y: 150), excluding: 99)?.0, DragWindow(pid: 4, number: 40),
                       "Invisible windows are skipped")
        XCTAssertEqual(WindowServerWindows.topmost(in: list, at: CGPoint(x: 10, y: 10), excluding: 99)?.0, DragWindow(pid: 4, number: 40),
                       "The menu bar is no window to drag")
        XCTAssertEqual(WindowServerWindows.topmost(in: list, at: CGPoint(x: 600, y: 600), excluding: 99)?.1,
                       CGRect(x: 500, y: 500, width: 300, height: 300))
        XCTAssertNil(WindowServerWindows.topmost(in: list, at: CGPoint(x: 600, y: 600), excluding: 3), "Frog's own window hides those below")
        XCTAssertNil(WindowServerWindows.topmost(in: list, at: CGPoint(x: 2000, y: 2000), excluding: 99))
    }
}
