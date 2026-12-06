import Foundation
import FrogCore
import Testing
@testable import ShortcutsFeature

@MainActor
@Suite struct SettingsTests {
    private func decode(_ json: String) throws -> ShortcutsSettings {
        try JSONDecoder().decode(ShortcutsSettings.self, from: Data(json.utf8))
    }

    @Test func roundTrips() throws {
        let app = AppTarget(bundleID: "com.apple.Safari", path: "/Applications/Safari.app", name: "Safari")
        let settings = ShortcutsSettings(bindings: [
            ShortcutBinding(key: Keys.optionS, target: .app(app)),
            ShortcutBinding(key: nil, target: .action("clipboard.open")),
        ], referenceShortcut: Keys.controlOptionSlash, whenAppIsFrontmost: .hide)
        let decoded = try JSONDecoder().decode(ShortcutsSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
    }

    @Test func emptyAndPartialFilesTakeDefaults() throws {
        #expect(try decode("{}") == ShortcutsSettings())
        let partial = try decode(#"{"whenAppIsFrontmost": "stay"}"#)
        #expect(partial.bindings.isEmpty)
        #expect(partial.whenAppIsFrontmost == .stay)
        #expect(partial.referenceShortcut == nil)
    }

    @Test func garbageFieldsTakeTheirDefaults() throws {
        let settings = try decode(#"{"bindings": "nope", "referenceShortcut": 12, "whenAppIsFrontmost": "explode"}"#)
        #expect(settings == ShortcutsSettings())
    }

    @Test func aBadBindingIsSkippedAndTheOthersKept() throws {
        let settings = try decode("""
        {"bindings": [
            {"key": {"keyCode": 1, "modifiers": 2}, "action": "clipboard.open"},
            {"key": {"keyCode": 17, "modifiers": 2}},
            42,
            {"app": {"name": "Nothing"}},
            {"app": {"path": "/Applications/Safari.app"}, "key": "ctrl+alt+s"},
            {"action": ""}
        ]}
        """)
        #expect(settings.bindings.count == 2)
        #expect(settings.bindings[0].actionID == "clipboard.open")
        #expect(settings.bindings[0].key == Keys.optionS)
        // A key that doesn't read leaves the binding without one; the name comes from the path.
        #expect(settings.bindings[1].key == nil)
        #expect(settings.bindings[1].app?.name == "Safari")
        #expect(settings.bindings[1].app?.bundleID == nil)
    }

    @Test func bindingsWithoutIDsOrWithTheSameIDGetTheirOwn() throws {
        let id = UUID().uuidString
        let settings = try decode("""
        {"bindings": [{"id": "\(id)", "action": "a.one"}, {"id": "\(id)", "action": "a.two"}, {"action": "a.three"}]}
        """)
        #expect(Set(settings.bindings.map(\.id)).count == 3)
        #expect(settings.bindings[0].id.uuidString == id)
    }

    @Test func aBrokenFileStartsFromDefaultsInTheStore() async throws {
        let harness = Harness(json: #"{"version": 1, "enabled": {}, "features": {"shortcuts": {"bindings": [{"action": "x.y"}, 7]}}}"#)
        #expect(harness.settings.bindings.map(\.actionID) == ["x.y"])
        let garbage = Harness(json: "not json")
        #expect(garbage.settings == ShortcutsSettings())
    }

    @Test func changesAreSaved() async throws {
        let harness = Harness()
        harness.settings.add(.action("clipboard.open"))
        harness.store.flush()
        let saved = try #require(harness.persistence.stored)
        #expect(String(decoding: saved, as: UTF8.self).contains("clipboard.open"))
    }

    // MARK: Editing

    @Test func aKeyMovesFromOneBindingToAnother() {
        var settings = ShortcutsSettings()
        let first = settings.add(.action("a.one"))
        let second = settings.add(.action("a.two"))
        settings.setKey(Keys.optionS, for: first)
        settings.setKey(Keys.optionS, for: second)
        #expect(settings.binding(first)?.key == nil)
        #expect(settings.binding(second)?.key == Keys.optionS)
        settings.setReferenceShortcut(Keys.optionS)
        #expect(settings.binding(second)?.key == nil)
        settings.setKey(Keys.optionS, for: first)
        #expect(settings.referenceShortcut == nil)
    }

    @Test func addingTheSameTargetTwiceKeepsOne() {
        var settings = ShortcutsSettings()
        let first = settings.add(.action("a.one"))
        #expect(settings.add(.action("a.one")) == first)
        let safari = AppTarget(bundleID: "com.apple.Safari", path: "/Applications/Safari.app", name: "Safari")
        let app = settings.add(.app(safari))
        #expect(settings.add(.app(safari)) == app)
        // Another copy with the same bundle ID is another app.
        let beta = AppTarget(bundleID: "com.apple.Safari", path: "/Applications/Safari Technology Preview.app", name: "Preview")
        #expect(settings.add(.app(beta)) != app)
        #expect(settings.bindings.count == 3)
        settings.remove(first)
        #expect(settings.bindings.count == 2)
    }
}
