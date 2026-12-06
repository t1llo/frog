import Foundation
import FrogCore
import FrogSensors
import Testing
@testable import SystemMonitorFeature

struct SettingsTests {
    private func decode(_ json: String) throws -> SystemMonitorSettings {
        try JSONDecoder().decode(SystemMonitorSettings.self, from: Data(json.utf8))
    }

    @Test func defaults() {
        let settings = SystemMonitorSettings()
        #expect(settings.menuBarItem)
        #expect(settings.menuBarReadings == .cpuGpu)
        #expect(settings.menuBarStyle == .segments)
        #expect(settings.menuBarPalette == .spectrum)
        #expect(settings.interval == 2)
        #expect(settings.duration == .seconds(2))
    }

    @Test func roundTrips() throws {
        var settings = SystemMonitorSettings()
        settings.menuBarItem = false
        settings.menuBarReadings = .cpuGpuMemory
        settings.menuBarStyle = .columns
        settings.menuBarPalette = .level
        settings.interval = 5
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(SystemMonitorSettings.self, from: data) == settings)
    }

    @Test func partialAndGarbageKeepWhatTheyCan() throws {
        #expect(try decode("{}") == SystemMonitorSettings())
        let partial = try decode(#"{"menuBarStyle": "bars", "menuBarReadings": "cpu-memory"}"#)
        #expect(partial.menuBarStyle == .bars)
        #expect(partial.menuBarReadings == .cpuMemory)
        #expect(partial.menuBarItem)
        let garbage = try decode(#"{"menuBarItem": "yes", "menuBarStyle": "sparkles", "menuBarPalette": 4, "interval": "fast", "extra": [1]}"#)
        #expect(garbage == SystemMonitorSettings())
        #expect(try decode(#"{"interval": 3.4}"#).interval == 2)
        #expect(try decode(#"{"interval": 3.6}"#).interval == 5)
        #expect(try decode(#"{"interval": 1.4}"#).interval == 1)
        #expect(try decode(#"{"interval": 60}"#).interval == 5)
        #expect(try decode(#"{"interval": -1}"#).interval == 2)
        #expect(try decode(#"{"interval": 0}"#).interval == 2)
        #expect(try decode(#"{"interval": 1}"#).interval == 1)
        #expect(SystemMonitorSettings.nearestInterval(.nan) == 2)
        #expect(SystemMonitorSettings.nearestInterval(.infinity) == 2)
    }

    @Test func readingsNames() {
        #expect(SystemMonitorSettings.Readings.allCases.map(\.rawValue) == ["cpu", "cpu-gpu", "cpu-memory", "cpu-gpu-memory"])
        #expect(SystemMonitorSettings.Readings.cpuGpuMemory.gpu && SystemMonitorSettings.Readings.cpuGpuMemory.memory)
        #expect(!SystemMonitorSettings.Readings.cpu.gpu && !SystemMonitorSettings.Readings.cpu.memory)
    }
}

@MainActor
struct FeatureLifecycleTests {
    private final class FakeNavigation: AppNavigation {
        private(set) var opened: [FeatureID?] = []
        func showSettings(_ feature: FeatureID?) { opened.append(feature) }
    }

    /// The menu bar item is off here, so no test puts a status item on screen.
    private func make(_ sensors: FakeSensors, navigation: FakeNavigation? = nil) -> (SystemMonitorFeature, ActionRegistry, SettingsStore) {
        let services = Services()
        services.register((any SensorService).self, sensors)
        if let navigation { services.register((any AppNavigation).self, navigation) }
        let actions = ActionRegistry()
        let file = #"{"version":1,"enabled":{},"features":{"system-monitor":{"menuBarItem":false}}}"#
        let store = SettingsStore(persistence: MemorySettingsPersistence(Data(file.utf8)))
        let context = FeatureContext(id: SystemMonitorFeature.info.id, services: services, actions: actions, settingsStore: store)
        let feature = SystemMonitorFeature(context: context)
        feature.placesStatusItem = false
        return (feature, actions, store)
    }

    @Test func startStopCyclesLeaveNothingBehind() async throws {
        let sensors = FakeSensors()
        let (feature, actions, _) = make(sensors)
        for _ in 0..<3 {
            await feature.start()
            #expect(actions.action(SystemMonitorFeature.menuBarItemAction) != nil)
            #expect(actions.action(SystemMonitorFeature.openAction) != nil)
            #expect(feature.item == nil)
            #expect(sensors.requests.isEmpty, "With the meter off and no overview shown, nothing is read")
            feature.model?.setPresented(true, for: .page)
            #expect(sensors.requests.count == 1)
            await feature.stop()
            #expect(feature.model == nil)
            #expect(actions.actions.isEmpty)
            try await waitUntil { sensors.requests.isEmpty }
        }
    }

    @Test func theMenuBarActionTurnsTheMeterOnAndOff() async throws {
        let sensors = FakeSensors()
        let (feature, actions, store) = make(sensors)
        await feature.start()
        let box = store.box(for: SystemMonitorFeature.info.id, SystemMonitorSettings.self)
        #expect(!box.value.menuBarItem)
        try await actions.run(SystemMonitorFeature.menuBarItemAction, ActionInput(source: .test))
        #expect(box.value.menuBarItem)
        try await waitUntil { feature.meterShown }
        #expect(sensors.requests == [SensorRequest(kinds: .load, interval: .seconds(2))])
        sensors.send(.load(cpu: 0.5))
        try await waitUntil { feature.model?.menuReading != nil }

        box.value.interval = 1
        try await waitUntil { sensors.requests.first?.interval == .seconds(1) }
        #expect(sensors.requests.count == 1)

        try await actions.run(SystemMonitorFeature.menuBarItemAction, ActionInput(source: .test))
        try await waitUntil { !feature.meterShown }
        try await waitUntil { sensors.requests.isEmpty }
        #expect(feature.model?.menuReading == nil)
        await feature.stop()
    }

    @Test func stoppingWithTheMeterOnEndsItsReadings() async throws {
        let sensors = FakeSensors()
        let (feature, _, store) = make(sensors)
        store.box(for: SystemMonitorFeature.info.id, SystemMonitorSettings.self).value.menuBarItem = true
        await feature.start()
        #expect(feature.meterShown)
        #expect(sensors.requests.count == 1)
        await feature.stop()
        #expect(!feature.meterShown)
        try await waitUntil { sensors.requests.isEmpty }
    }

    @Test func theSettingsPageIsBuiltFromTheRunningModel() async {
        let sensors = FakeSensors()
        let (feature, _, _) = make(sensors)
        _ = feature.settingsView()
        #expect(sensors.subscribed.isEmpty, "Before start, placeholder view samples nothing")
        await feature.start()
        _ = feature.settingsView()
        #expect(sensors.subscribed.isEmpty, "Building the page samples nothing until it is on screen")
        await feature.stop()
        _ = feature.settingsView()
        #expect(sensors.subscribed.isEmpty)
    }

    @Test func openActionOpensSettingsPageWhenMenuBarItemIsOff() async throws {
        let sensors = FakeSensors()
        let navigation = FakeNavigation()
        let (feature, actions, _) = make(sensors, navigation: navigation)
        await feature.start()
        try await actions.run(SystemMonitorFeature.openAction, ActionInput(source: .commandBar))
        #expect(navigation.opened == [SystemMonitorFeature.info.id])
        await feature.stop()
    }

    @Test func repeatedStartAndStopAreIdempotent() async throws {
        let sensors = FakeSensors()
        let (feature, actions, store) = make(sensors)
        store.box(for: SystemMonitorFeature.info.id, SystemMonitorSettings.self).value.menuBarItem = true
        await feature.start()
        await feature.start()
        #expect(sensors.requests.count == 1)
        #expect(actions.actions.count == 2)
        await feature.stop()
        await feature.stop()
        try await waitUntil { sensors.requests.isEmpty }
        #expect(actions.actions.isEmpty)
        await feature.start()
        #expect(feature.meterShown)
        #expect(sensors.requests.count == 1)
        await feature.stop()
        try await waitUntil { sensors.requests.isEmpty }
    }
}
