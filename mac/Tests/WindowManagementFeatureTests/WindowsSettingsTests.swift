import CoreGraphics
import Foundation
import FrogCore
import FrogWindows
import XCTest
@testable import WindowManagementFeature

final class WindowsSettingsTests: XCTestCase {
    private func decode(_ json: String) throws -> WindowsSettings {
        try JSONDecoder().decode(WindowsSettings.self, from: Data(json.utf8))
    }

    func testDefaults() {
        let settings = WindowsSettings()
        XCTAssertEqual(settings.shortcuts, WindowShortcutScheme.layouts)
        XCTAssertEqual(settings.shortcuts[.leftHalf], KeyCombo(keyCode: 123, modifiers: [.control, .option]))
        XCTAssertEqual(settings.shortcuts[.nextDisplay], KeyCombo(keyCode: 124, modifiers: [.control, .option, .command]))
        XCTAssertEqual(settings.gap, 0)
        XCTAssertFalse(settings.cycleSizes)
        XCTAssertTrue(settings.portraitThirds)
        XCTAssertTrue(settings.respectStageManager)
        XCTAssertFalse(settings.dragToSnap)
        XCTAssertTrue(settings.restoreOnDrag)
        XCTAssertFalse(settings.zoneOverlay)
        XCTAssertEqual(settings.zones, .thirds)
        XCTAssertFalse(settings.layoutPicker)
        XCTAssertNil(settings.layoutPickerShortcut)
        XCTAssertNil(settings.cheatSheetShortcut)
        XCTAssertFalse(settings.watchesDrags)
        XCTAssertEqual(Set(WindowShortcutScheme.layouts.values).count, WindowShortcutScheme.layouts.count, "No two layouts share a key")
    }

    func testRoundTrip() throws {
        var settings = WindowsSettings()
        settings.shortcuts = [.leftHalf: KeyCombo(keyCode: 0, modifiers: [.command, .option])]
        settings.gap = 12
        settings.dragToSnap = true
        settings.zones = .mainSide
        settings.layoutPicker = true
        settings.layoutPickerShortcut = WindowShortcutScheme.layoutPicker
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(WindowsSettings.self, from: data), settings)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"leftHalf\""), "Shortcuts are keyed by layout name: \(text)")
        XCTAssertTrue(text.contains("\"main-side\""))
    }

    func testEmptyAndPartialFilesKeepDefaults() throws {
        XCTAssertEqual(try decode("{}"), WindowsSettings())
        let partial = try decode(#"{"gap": 8, "dragToSnap": true}"#)
        XCTAssertEqual(partial.gap, 8)
        XCTAssertTrue(partial.dragToSnap)
        XCTAssertEqual(partial.shortcuts, WindowShortcutScheme.layouts, "No shortcuts key: the scheme")
    }

    func testClearedShortcutsStayCleared() throws {
        XCTAssertEqual(try decode(#"{"shortcuts": {}}"#).shortcuts, [:])
    }

    func testGarbageIsDroppedFieldByField() throws {
        let settings = try decode("""
        {"gap": "wide", "cycleSizes": 3, "zones": "hexagons", "portraitThirds": false,
         "shortcuts": {"leftHalf": {"keyCode": 0, "modifiers": 1}, "sideways": {"keyCode": 1, "modifiers": 1},
                       "rightHalf": "⌘R", "topHalf": null},
         "layoutPickerShortcut": [1, 2], "futureField": true}
        """)
        XCTAssertEqual(settings.gap, 0)
        XCTAssertFalse(settings.cycleSizes)
        XCTAssertEqual(settings.zones, .thirds)
        XCTAssertFalse(settings.portraitThirds, "A good field next to bad ones is kept")
        XCTAssertEqual(settings.shortcuts, [.leftHalf: KeyCombo(keyCode: 0, modifiers: .command)])
        XCTAssertNil(settings.layoutPickerShortcut)
        // Not even an object.
        XCTAssertEqual(try decode("[1, 2, 3]"), WindowsSettings())
        XCTAssertEqual(try decode("\"windows\""), WindowsSettings())
    }

    func testGapIsKeptToItsRange() throws {
        XCTAssertEqual(try decode(#"{"gap": 400}"#).gap, 40)
        XCTAssertEqual(try decode(#"{"gap": -5}"#).gap, 0)
        var settings = WindowsSettings()
        settings.gap = 99
        XCTAssertEqual(settings.clampedGap, 40)
        XCTAssertEqual(settings.layoutOptions(MacWindowManagerSettings()).gap, 40)
    }

    func testLayoutOptionsFollowTheSettingsAndStageManager() {
        var settings = WindowsSettings()
        settings.gap = 10
        settings.cycleSizes = true
        let plain = settings.layoutOptions(MacWindowManagerSettings(stageManager: false))
        XCTAssertEqual(plain, WindowLayoutOptions(gap: 10, portraitThirds: true, leadingInset: 0, cycleSizes: true))
        let staged = settings.layoutOptions(MacWindowManagerSettings(stageManager: true))
        XCTAssertEqual(staged.leadingInset, WindowLayoutOptions.stageManagerInset)
        XCTAssertFalse(settings.layoutOptions(MacWindowManagerSettings(), cycling: false).cycleSizes, "Only a shortcut cycles")
        settings.respectStageManager = false
        XCTAssertEqual(settings.layoutOptions(MacWindowManagerSettings(stageManager: true)).leadingInset, 0)
    }

    func testSuggestedShortcutsFillOnlyFreeGaps() {
        var settings = WindowsSettings()
        settings.shortcuts = [.leftHalf: KeyCombo(keyCode: 0, modifiers: [.command, .option])]
        let taken = WindowShortcutScheme.layouts[.rightHalf]!
        let result = WindowShortcutScheme.apply(to: settings) { $0 == taken }
        XCTAssertEqual(result.settings.shortcuts[.leftHalf], KeyCombo(keyCode: 0, modifiers: [.command, .option]), "A set key stays")
        XCTAssertNil(result.settings.shortcuts[.rightHalf], "In use elsewhere")
        XCTAssertEqual(result.settings.shortcuts[.maximize], WindowShortcutScheme.layouts[.maximize])
        XCTAssertEqual(result.settings.layoutPickerShortcut, WindowShortcutScheme.layoutPicker)
        XCTAssertEqual(result.settings.cheatSheetShortcut, WindowShortcutScheme.cheatSheet)
        XCTAssertEqual(result.skipped, ["Right half"])
        XCTAssertEqual(result.added.count, WindowShortcutScheme.layouts.count - 2 + 2)
        XCTAssertTrue(result.summary.hasPrefix("Added 18 shortcuts. Skipped 1 already in use: Right half"), result.summary)

        let again = WindowShortcutScheme.apply(to: result.settings) { $0 == taken }
        XCTAssertEqual(again.added, [])
        XCTAssertEqual(again.settings, result.settings)
    }

    func testActionIDsKeepTheOldAppsNames() {
        XCTAssertEqual(WindowAction.leftHalf.actionID, "windows.left-half")
        XCTAssertEqual(WindowAction.leftTwoThirds.actionID, "windows.left-two-thirds")
        XCTAssertEqual(WindowAction.topLeft.actionID, "windows.top-left-quarter")
        XCTAssertEqual(WindowAction.maximize.actionID, "windows.maximize-on-display")
        XCTAssertEqual(WindowAction.restore.actionID, "windows.restore-previous-size")
        XCTAssertEqual(WindowAction.centeredMedium.actionID, "windows.centered-70")
        XCTAssertEqual(Set(WindowAction.allCases.map(\.actionID)).count, WindowAction.allCases.count)
        for action in WindowAction.allCases { XCTAssertEqual(WindowAction.layout(for: action.actionID), action) }
    }

    func testCheatSheetListsWhatHasAKeyInGroupOrder() {
        var settings = WindowsSettings()
        settings.shortcuts = [.restore: KeyCombo(keyCode: 51, modifiers: [.control, .option]),
                              .rightHalf: KeyCombo(keyCode: 124, modifiers: [.control, .option]),
                              .leftHalf: KeyCombo(keyCode: 123, modifiers: [.control, .option])]
        settings.cheatSheetShortcut = WindowShortcutScheme.cheatSheet
        settings.layoutPickerShortcut = WindowShortcutScheme.layoutPicker
        let sections = WindowCheatSheet.sections(settings)
        XCTAssertEqual(sections.map(\.title), ["Halves", "Undo", "Windows"])
        XCTAssertEqual(sections[0].items.map(\.action), [.leftHalf, .rightHalf])
        XCTAssertEqual(sections[2].items.map(\.command), [.cheatSheet], "The picker is off, so its key is not listed")
        settings.layoutPicker = true
        XCTAssertEqual(WindowCheatSheet.sections(settings)[2].items.map(\.command), [.layoutPicker, .cheatSheet])
        XCTAssertEqual(WindowCheatSheet.sections(WindowsSettings.emptyKeys), [])
    }

    func testEveryLayoutIsOnThePageOnce() {
        let listed = WindowLayoutGroups.page.flatMap(\.actions)
        XCTAssertEqual(Set(listed), Set(WindowAction.allCases))
        XCTAssertEqual(listed.count, WindowAction.allCases.count)
    }
}

extension WindowsSettings {
    static var emptyKeys: WindowsSettings {
        var settings = WindowsSettings()
        settings.shortcuts = [:]
        return settings
    }
}
