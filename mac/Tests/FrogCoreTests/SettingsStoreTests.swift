import Foundation
import Synchronization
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

    @Test func debouncedSaveRunsOffMainThreadAndFlushWinsOrdering() async throws {
        final class TrackingPersistence: SettingsPersistence, @unchecked Sendable {
            private let lock = NSLock()
            private var _data: Data?
            private var _saveOnMainThread: [Bool] = []
            private var _delayFirstSave = false

            init(delayFirstSave: Bool = false) { _delayFirstSave = delayFirstSave }
            var data: Data? { lock.withLock { _data } }
            var saveOnMainThread: [Bool] { lock.withLock { _saveOnMainThread } }

            func load() throws -> Data? { lock.withLock { _data } }
            func save(_ data: Data) throws {
                let isMain = Thread.isMainThread
                let shouldDelay: Bool = lock.withLock {
                    _saveOnMainThread.append(isMain)
                    let d = _delayFirstSave
                    _delayFirstSave = false
                    return d
                }
                if shouldDelay { Thread.sleep(forTimeInterval: 0.04) }
                lock.withLock { _data = data }
            }
        }

        let disk = TrackingPersistence(delayFirstSave: true)
        let store = SettingsStore(persistence: disk, debounce: .milliseconds(10))
        store.box(for: "x", Sample.self).value.count = 11
        // Wait for the debounced background write to start.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while disk.saveOnMainThread.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(disk.saveOnMainThread.first == false, "Debounced save must run off the main thread")

        // Now flush a newer value synchronously while the slow background write is running.
        store.box(for: "x", Sample.self).value.count = 99
        store.flush()
        let reloaded = SettingsStore(persistence: disk)
        #expect(reloaded.box(for: "x", Sample.self).value.count == 99)
    }

    @Test func fileSettingsPersistenceSetsRestrictiveDirectoryPermissions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("frog-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        let persistence = FileSettingsPersistence(url: dir.appendingPathComponent("settings.json"))
        try persistence.save(Data("{}".utf8))
        let attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        let permissions = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(permissions == 0o700)
    }

    @Test func emptySupportDirEnvFallsBackToApplicationSupport() {
        let previous = getenv("FROG_SUPPORT_DIR").map { String(cString: $0) }
        defer {
            if let previous { setenv("FROG_SUPPORT_DIR", previous, 1) } else { unsetenv("FROG_SUPPORT_DIR") }
        }
        setenv("FROG_SUPPORT_DIR", "", 1)
        #expect(AppDirectories.support.path.contains("Application Support"))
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
