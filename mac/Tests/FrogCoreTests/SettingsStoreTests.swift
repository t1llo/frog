import Foundation
import Testing
@testable import FrogCore

struct Sample: FeatureSettings {
    var count = 1
    var name = "a"
}

@MainActor
struct SettingsStoreTests {
    @Test func defaultsWhenEmpty() {
        let store = SettingsStore(persistence: MemorySettingsPersistence())
        #expect(store.box(for: "x", Sample.self).value == Sample())
    }

    @Test func changesAreSavedAndReadBack() async throws {
        let disk = MemorySettingsPersistence()
        let store = SettingsStore(persistence: disk, debounce: .zero)
        store.box(for: "x", Sample.self).value.count = 5
        store.setEnabled(false, for: "y")
        store.flush()
        let again = SettingsStore(persistence: disk)
        #expect(again.box(for: "x", Sample.self).value.count == 5)
        #expect(again.enabled["y"] == false)
    }

    @Test func unknownFeaturesSurviveASave() throws {
        let json = #"{"version":1,"enabled":{},"features":{"gone":{"keep":true}}}"#
        let disk = MemorySettingsPersistence(Data(json.utf8))
        let store = SettingsStore(persistence: disk)
        store.box(for: "x", Sample.self).value.count = 2
        store.flush()
        let saved = String(decoding: try #require(disk.stored), as: UTF8.self)
        #expect(saved.contains("\"keep\" : true"))
    }

    @Test func unreadableSettingsFallBackToDefaults() {
        let json = #"{"version":1,"enabled":{},"features":{"x":{"count":"many"}}}"#
        let store = SettingsStore(persistence: MemorySettingsPersistence(Data(json.utf8)))
        #expect(store.box(for: "x", Sample.self).value == Sample())
    }
}

@MainActor
struct LenientSettingsFileTests {
    @Test func missingTopLevelKeysKeepTheRest() {
        let json = #"{"features":{"x":{"count":7}}}"#
        let store = SettingsStore(persistence: MemorySettingsPersistence(Data(json.utf8)))
        #expect(store.box(for: "x", Sample.self).value.count == 7)
    }

    @Test func damagedEnabledTableKeepsFeatures() {
        let json = #"{"version":1,"enabled":"nonsense","features":{"x":{"count":3}}}"#
        let store = SettingsStore(persistence: MemorySettingsPersistence(Data(json.utf8)))
        #expect(store.box(for: "x", Sample.self).value.count == 3)
        #expect(store.enabled.isEmpty)
    }
}
