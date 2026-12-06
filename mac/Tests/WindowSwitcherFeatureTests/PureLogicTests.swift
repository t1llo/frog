import Foundation
import FrogCore
import FrogWindows
import Testing
@testable import WindowSwitcherFeature

// MARK: Search

@Suite struct WindowSearchTests {
    @Test func emptyQueryKeepsEverythingInOrder() {
        #expect(WindowSearch.filter(sampleWindows, query: "").map(\.id) == sampleWindows.map(\.id))
        #expect(WindowSearch.filter(sampleWindows, query: "   ").map(\.id) == sampleWindows.map(\.id))
    }

    @Test func lettersMustAppearInOrder() {
        #expect(WindowSearch.score("sfr", in: "Safari") != nil)
        #expect(WindowSearch.score("rfs", in: "Safari") == nil)
        #expect(WindowSearch.score("x", in: "Safari") == nil)
    }

    @Test func scoresAsTheOldSwitcher() {
        // "sa" at the start of "Safari": s 1 + word start 5, a adjacent 8 → 14.
        #expect(WindowSearch.score("sa", in: "Safari") == 14)
        // Skipped letters cost one each: "sf" skips "a" → 1 + 5 + 1 - 1 = 6.
        #expect(WindowSearch.score("sf", in: "Safari") == 6)
        // Spaces in the query are ignored.
        #expect(WindowSearch.score("s a", in: "Safari") == 14)
    }

    @Test func ignoresCaseAndAccents() {
        #expect(WindowSearch.score("CAFE", in: "Café menu") != nil)
        #expect(WindowSearch.score("café", in: "CAFE") != nil)
    }

    @Test func bestMatchFirstTiesKeepListOrder() {
        let result = WindowSearch.filter(sampleWindows, query: "safari")
        #expect(result.map(\.id) == [id(1), id(4)])
        let forums = WindowSearch.filter(sampleWindows, query: "forum")
        #expect(forums.map(\.id) == [id(4)])
        // A word start beats letters scattered in the middle.
        let ranked = WindowSearch.filter([window(10, app: "X", title: "abcterm"), window(11, app: "Terminal", title: "t")],
                                         query: "term")
        #expect(ranked.first?.id == id(11))
    }

    @Test func noMatchIsEmpty() {
        #expect(WindowSearch.filter(sampleWindows, query: "zzz").isEmpty)
    }
}

// MARK: Ordering

@Suite struct OrderingTests {
    @Test func frontWindowLeadsTheList() {
        let list = SwitcherOrdering.list(snapshot(sampleWindows, focused: 3), include: .init(), frontPID: 3)
        #expect(list.windows.map(\.id) == [id(3), id(1), id(2), id(4)])
        #expect(list.current == id(3))
    }

    @Test func focusedWindowOfAnotherAppIsNotCurrent() {
        // macOS reports app 2 in front, the snapshot still has window 1 focused: the app's first window leads.
        let list = SwitcherOrdering.list(snapshot(sampleWindows, focused: 1), include: .init(), frontPID: 2)
        #expect(list.current == id(2))
        #expect(list.windows.first?.id == id(2))
    }

    @Test func chosenWindowLeadsItsAppBeforeItsFocusIsRecorded() {
        // Window 4 was just chosen; app 1 is in front but the snapshot still says window 1.
        let list = SwitcherOrdering.list(snapshot(sampleWindows, focused: 1), include: .init(), frontPID: 1, chosen: id(4))
        #expect(list.current == id(4))
        #expect(list.windows.map(\.id) == [id(4), id(1), id(2), id(3)])
    }

    @Test func noFrontAppMeansNoCurrent() {
        let list = SwitcherOrdering.list(snapshot(sampleWindows, focused: 1), include: .init(), frontPID: nil)
        #expect(list.current == nil)
        #expect(list.windows.map(\.id) == sampleWindows.map(\.id))
    }

    @Test func inclusionFilters() {
        let windows = [window(1, pid: 1), window(2, pid: 2, minimized: true), window(3, pid: 3, otherSpace: true),
                       window(4, pid: 4, hidden: true)]
        let all = SwitcherOrdering.list(snapshot(windows), include: .init(), frontPID: 1)
        #expect(all.windows.count == 4)
        let none = SwitcherOrdering.list(snapshot(windows),
                                         include: .init(minimized: false, otherSpaces: false, hiddenApps: false), frontPID: 1)
        #expect(none.windows.map(\.id) == [id(1)])
        let noMinimized = SwitcherOrdering.list(snapshot(windows), include: .init(minimized: false), frontPID: 1)
        #expect(noMinimized.windows.map(\.id) == [id(1), id(3), id(4)])
    }

    @Test func duplicatesAreDropped() {
        let list = SwitcherOrdering.list(snapshot([window(1), window(1), window(2)]), include: .init(), frontPID: nil)
        #expect(list.windows.map(\.id) == [id(1), id(2)])
    }

    @Test func emptySnapshot() {
        let list = SwitcherOrdering.list(snapshot([]), include: .init(), frontPID: 1)
        #expect(list.windows.isEmpty)
        #expect(list.current == nil)
    }

    @Test func incompleteSnapshotIsSaid() {
        #expect(SwitcherOrdering.list(snapshot(sampleWindows, complete: false), include: .init(), frontPID: 1).isComplete == false)
    }
}

// MARK: Selection

@Suite struct SelectionTests {
    @Test func opensOnTheWindowAfterTheCurrentOne() {
        var selection = SwitcherSelection<Int>()
        selection.begin([1, 2, 3], current: 1, backwards: false)
        #expect(selection.selected == 2)
        selection.begin([1, 2, 3], current: 1, backwards: true)
        #expect(selection.selected == 3)
    }

    @Test func withoutCurrentOpensOnTheFirst() {
        var selection = SwitcherSelection<Int>()
        selection.begin([1, 2, 3], current: nil, backwards: false)
        #expect(selection.selected == 1)
        selection.begin([1, 2, 3], current: 9, backwards: true)
        #expect(selection.selected == 3)
    }

    @Test func stepsWrapAround() {
        var selection = SwitcherSelection<Int>()
        selection.begin([1, 2, 3], current: 1, backwards: false)
        selection.step(backwards: false)
        selection.step(backwards: false)
        #expect(selection.selected == 1)
        selection.step(backwards: true)
        #expect(selection.selected == 3)
    }

    @Test func emptyListSelectsNothing() {
        var selection = SwitcherSelection<Int>()
        selection.begin([], current: nil, backwards: false)
        #expect(selection.selected == nil)
        selection.step(backwards: true)
        #expect(selection.selected == nil)
    }

    @Test func oneWindowSelectsItself() {
        var selection = SwitcherSelection<Int>()
        selection.begin([1], current: 1, backwards: false)
        #expect(selection.selected == 1)
    }

    @Test func searchSelectsBestMatchAndClearingGoesBack() {
        var selection = SwitcherSelection<Int>()
        selection.search([3, 1], query: "x", current: 1, backwards: false)
        #expect(selection.selected == 3)
        selection.search([1, 2, 3], query: "", current: 1, backwards: true)
        #expect(selection.selected == 3)
        selection.search([1, 2, 3], query: "", current: 1, backwards: false)
        #expect(selection.selected == 2)
    }

    @Test func reconcileKeepsTheSelectedWindow() {
        var selection = SwitcherSelection<Int>()
        selection.begin([1, 2, 3, 4], current: 1, backwards: false)
        selection.step(backwards: false)   // 3
        selection.reconcile([4, 3, 1, 5])  // 2 closed, 5 opened; the order stays as it was opened
        #expect(selection.ids == [1, 3, 4, 5])
        #expect(selection.selected == 3)
    }

    @Test func selectedWindowClosingMovesToTheRowThatTookItsPlace() {
        var selection = SwitcherSelection<Int>()
        selection.begin([1, 2, 3, 4], current: 1, backwards: false)
        selection.step(backwards: false)   // 3
        selection.reconcile([1, 2, 4])
        #expect(selection.selected == 4)
        selection.reconcile([1, 2])        // the last row closed: the one before it
        #expect(selection.selected == 2)
        selection.reconcile([])
        #expect(selection.selected == nil)
        selection.reconcile([7])
        #expect(selection.selected == 7)
    }
}

// MARK: Keys and pointer

@Suite struct KeyAndPointerTests {
    @Test func classifiesKeys() {
        #expect(SwitcherKey.classify(keyCode: 51, text: "\u{8}") == .deleteBackward)
        #expect(SwitcherKey.classify(keyCode: 0, text: "a") == .text("a"))
        #expect(SwitcherKey.classify(keyCode: 0, text: nil) == .ignore)
        #expect(SwitcherKey.classify(keyCode: 122, text: "\u{10}") == .ignore)   // F1 types a control character
        #expect(SwitcherKey.classify(keyCode: 117, text: "\u{7f}") == .ignore)   // forward delete
    }

    @Test func pointerMustSettleThenTravel() {
        let start = ContinuousClock.now
        var pointer = SwitcherPointer()
        pointer.rest(at: .zero, now: start)
        // Moving at once is carried over from before the list was there.
        do { let selects = pointer.selects(at: CGPoint(x: 40, y: 0), now: start.advanced(by: .milliseconds(100))); #expect(!selects) }
        // Settled, but a small move is not a choice.
        do { let selects = pointer.selects(at: CGPoint(x: 45, y: 0), now: start.advanced(by: .milliseconds(500))); #expect(!selects) }
        do { let selects = pointer.selects(at: CGPoint(x: 70, y: 0), now: start.advanced(by: .milliseconds(600))); #expect(selects) }
        // Engaged: every move selects, a pointer that does not move does not.
        do { let selects = pointer.selects(at: CGPoint(x: 71, y: 0), now: start.advanced(by: .milliseconds(610))); #expect(selects) }
        do { let selects = pointer.selects(at: CGPoint(x: 71, y: 0), now: start.advanced(by: .milliseconds(620))); #expect(!selects) }
    }

    @Test func relaidRowsUnderAStillPointerSelectNothing() {
        let start = ContinuousClock.now
        var pointer = SwitcherPointer()
        pointer.rest(at: .zero, now: start)
        pointer.relaid(at: CGPoint(x: 100, y: 0))
        do { let selects = pointer.selects(at: CGPoint(x: 100, y: 0), now: start.advanced(by: .seconds(1))); #expect(!selects) }
    }
}

// MARK: Settings

@Suite struct SettingsTests {
    private func decode(_ json: String) throws -> WindowSwitcherSettings {
        try JSONDecoder().decode(WindowSwitcherSettings.self, from: Data(json.utf8))
    }

    @Test func defaults() {
        let settings = WindowSwitcherSettings()
        #expect(settings.shortcut == KeyCombo(keyCode: 48, modifiers: .command))
        #expect(settings.includeMinimized && settings.includeOtherSpaces && settings.includeHiddenApps)
        #expect(settings.showDelayMilliseconds == 80)
    }

    @Test func emptyAndGarbageDecodeToDefaults() throws {
        #expect(try decode("{}") == WindowSwitcherSettings())
        #expect(try decode(#"{"shortcut": "⌘Tab", "includeMinimized": "yes", "showDelayMilliseconds": "soon"}"#)
                == WindowSwitcherSettings())
        #expect(try decode("[1, 2]") == WindowSwitcherSettings())
        #expect(try decode("42") == WindowSwitcherSettings())
    }

    @Test func partialKeepsWhatItHas() throws {
        let settings = try decode(#"{"includeHiddenApps": false, "unknown": 1}"#)
        #expect(settings.includeHiddenApps == false)
        #expect(settings.includeMinimized == true)
        #expect(settings.shortcut == WindowSwitcherSettings.defaultShortcut)
    }

    @Test func nullShortcutMeansNone() throws {
        #expect(try decode(#"{"shortcut": null}"#).shortcut == nil)
    }

    @Test func delayIsClamped() throws {
        #expect(try decode(#"{"showDelayMilliseconds": -50}"#).showDelayMilliseconds == 0)
        #expect(try decode(#"{"showDelayMilliseconds": 99999}"#).showDelayMilliseconds == 1000)
        #expect(try decode(#"{"showDelayMilliseconds": 1e300}"#).showDelayMilliseconds == 1000)
        #expect(try decode(#"{"showDelayMilliseconds": 150.7}"#).showDelayMilliseconds == 150)
    }

    @Test func roundTripsIncludingNoShortcut() throws {
        let settings = WindowSwitcherSettings(shortcut: nil, includeMinimized: false, includeOtherSpaces: true,
                                              includeHiddenApps: false, showDelayMilliseconds: 250)
        let decoded = try JSONDecoder().decode(WindowSwitcherSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
        let option = WindowSwitcherSettings(shortcut: KeyCombo(keyCode: 48, modifiers: .option))
        #expect(try JSONDecoder().decode(WindowSwitcherSettings.self, from: JSONEncoder().encode(option)) == option)
    }

    @Test func usableChordsNeedAModifierThatIsHeld() {
        #expect(WindowSwitcherSettings.isUsableChord(KeyCombo(keyCode: 48, modifiers: .command)))
        #expect(WindowSwitcherSettings.isUsableChord(KeyCombo(keyCode: 50, modifiers: [.option, .shift])))
        #expect(!WindowSwitcherSettings.isUsableChord(KeyCombo(keyCode: 48, modifiers: .shift)))
        #expect(!WindowSwitcherSettings.isUsableChord(KeyCombo(keyCode: 122, modifiers: [])))
        #expect(!WindowSwitcherSettings.isUsableChord(KeyCombo(keyCode: 48, modifiers: [.function, .command])))
    }
}
