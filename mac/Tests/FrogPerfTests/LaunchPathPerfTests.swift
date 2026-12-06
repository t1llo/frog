import Foundation
import FrogCore
import SwiftUI
import Testing
@testable import FrogApp

// Budgets on the launch path that can be measured without a screen: the settings file, the composition root and
// starting every feature. The whole launch (process start to menu bar item) has 300 ms; check-launch.py measures that
// on the built app. These keep each in-process piece well inside it.

/// A feature's settings the size of a real one: a dozen fields of mixed types.
struct SampleSettings: FeatureSettings {
    var enabledShortcut = true
    var shortcutKey = "space"
    var modifiers = ["command", "option"]
    var limit = 200
    var retentionDays = 30
    var ratio = 0.75
    var excludedApps = (0..<20).map { "com.example.app\($0)" }
    var mode = "toggle"
    var showInMenuBar = true
    var refreshSeconds = 60.0
    var labels = Dictionary(uniqueKeysWithValues: (0..<10).map { ("key\($0)", "value \($0)") })
    var notes = String(repeating: "x", count: 200)
}

/// A settings file as written after a long time of use: every feature in the catalog with settings, plus a few from
/// features no longer in this build, which a save must keep.
@MainActor
func sampleSettingsFile() throws -> Data {
    var enabled: [String: Bool] = [:]
    var features: [String: JSONValue] = [:]
    for type in FeatureCatalog.all {
        enabled[type.info.id.rawValue] = true
        features[type.info.id.rawValue] = try JSONValue(encoding: SampleSettings())
    }
    for index in 0..<5 { features["retired.\(index)"] = try JSONValue(encoding: SampleSettings()) }
    let file: [String: JSONValue] = [
        "version": .number(Double(SettingsStore.schemaVersion)),
        "enabled": .object(enabled.mapValues { .bool($0) }),
        "features": .object(features),
    ]
    return try JSONEncoder().encode(JSONValue.object(file))
}

@MainActor
@Suite(.serialized)
struct LaunchPathPerfTests {
    @Test func settingsLoadAndBoxForEveryFeature() throws {
        let data = try sampleSettingsFile()
        let ids = FeatureCatalog.all.map { $0.info.id }
        let durations = Budget.durations(iterations: 20) {
            let store = SettingsStore(persistence: MemorySettingsPersistence(data))
            for id in ids {
                let box = store.box(for: id, SampleSettings.self)
                precondition(box.value.limit == 200)
            }
        }
        Budget.expect("settings load + box \(ids.count) features", durations, under: 15)
    }

    @Test func settingsSave() throws {
        let data = try sampleSettingsFile()
        let persistence = MemorySettingsPersistence(data)
        let store = SettingsStore(persistence: persistence)
        let boxes = FeatureCatalog.all.map { store.box(for: $0.info.id, SampleSettings.self) }
        var counter = 0
        let durations = Budget.durations(iterations: 20) {
            counter += 1
            boxes[counter % boxes.count].value.limit = counter
            store.flush()
        }
        #expect(persistence.stored != nil)
        Budget.expect("settings save", durations, under: 15)
    }

    @Test func compositionRootAndStartingTheWholeCatalog() async throws {
        let data = try sampleSettingsFile()
        let clock = ContinuousClock()
        var build: [Double] = []
        var start: [Double] = []
        for _ in 0..<5 {
            let began = clock.now
            let environment = AppEnvironment(persistence: MemorySettingsPersistence(data))
            build.append((clock.now - began).milliseconds)
            let starting = clock.now
            await environment.features.startEnabled()
            start.append((clock.now - starting).milliseconds)
            #expect(environment.features.running.count == FeatureCatalog.all.count)
            await environment.features.stopAll()
        }
        // The first run pays for every type's first use (AppKit/SwiftUI panels, Carbon hotkeys, status items),
        // running asynchronously after the menu bar item is already shown (< 300 ms).
        Budget.expect("composition root (first)", [build[0]], under: 50)
        Budget.expect("start \(FeatureCatalog.all.count) features (first)", [start[0]], under: 600)
        Budget.expect("start \(FeatureCatalog.all.count) features (warm)", Array(start.dropFirst()), under: 150)
    }

    @Test func everyFeatureBuildsItsSettingsPage() throws {
        let environment = AppEnvironment(persistence: MemorySettingsPersistence())
        let durations = Budget.durations(iterations: 5) {
            for type in FeatureCatalog.all {
                let context = FeatureContext(id: type.info.id, services: environment.services,
                                             actions: environment.actions, settingsStore: environment.settings)
                _ = type.init(context: context).settingsView()
            }
        }
        Budget.expect("construct \(FeatureCatalog.all.count) features + settings views", durations, under: 30)
    }
}
