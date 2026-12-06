import Foundation
import FrogCore
import FrogSensors
import Testing
@testable import SystemMonitorFeature

@MainActor
struct ModelTests {
    private func make(_ sensors: FakeSensors, settings: SystemMonitorSettings = SystemMonitorSettings(),
                      now: @escaping @MainActor () -> Date = { Date() }) -> SystemMonitorModel {
        let store = SettingsStore(persistence: MemorySettingsPersistence())
        let box = store.box(for: SystemMonitorFeature.info.id, SystemMonitorSettings.self)
        box.value = settings
        return SystemMonitorModel(sensors: sensors, settings: box, now: now)
    }

    @Test func nothingIsSubscribedWhileNothingShowsTheReadings() {
        let sensors = FakeSensors()
        let model = make(sensors)
        #expect(sensors.subscribed.isEmpty)
        #expect(!model.isSampling)
        #expect(model.wantedRequest == nil)
    }

    @Test func theMeterAsksForTheLoadAndTheOverviewForEverythingAtTheChosenInterval() async throws {
        let sensors = FakeSensors()
        var settings = SystemMonitorSettings()
        settings.interval = 1
        let model = make(sensors, settings: settings)
        model.setLiveReadout(true)
        #expect(sensors.requests == [SensorRequest(kinds: .load, interval: .seconds(1))])

        model.setPresented(true, for: .popup)
        try await waitUntil { sensors.requests.count == 1 }
        #expect(sensors.requests == [SensorRequest(kinds: SystemMonitorModel.overviewKinds, interval: .seconds(1))])

        model.setPresented(true, for: .page)
        model.setPresented(false, for: .popup)
        #expect(sensors.subscribed.count == 2, "A popup closing leaves the open page live")

        model.setPresented(false, for: .page)
        try await waitUntil { sensors.requests.map(\.kinds) == [.load] }
        model.setLiveReadout(false)
        try await waitUntil { sensors.requests.isEmpty }
        #expect(!model.isSampling)
    }

    @Test func theMeterHearsReadingsWithoutRedrawingAClosedOverview() async throws {
        let sensors = FakeSensors()
        let model = make(sensors)
        var changes: [MenuReading?] = []
        model.onMenuReadingChange = { changes.append($0) }
        model.setLiveReadout(true)
        sensors.send(.load(cpu: 0.421))
        try await waitUntil { model.menuReading != nil }
        #expect(model.menuReading == MenuReading(cpu: .value(0.42), gpu: .value(0.5), memory: .value(0.25)))
        #expect(model.history.isEmpty, "Nothing is published to an overview nobody sees")
        #expect(model.snapshot == SensorSnapshot())

        // A change too small to see publishes nothing.
        sensors.send(.load(cpu: 0.4249))
        sensors.send(.load(cpu: 0.4201))
        try await Task.sleep(for: .milliseconds(30))
        #expect(changes.count == 1)

        // Opening an overview shows what the meter recorded at once.
        model.setPresented(true, for: .page)
        #expect(model.history.count >= 1)
        sensors.send(.full(cpu: 0.6))
        try await waitUntil { model.snapshot.power != nil }
        #expect(model.snapshot.cpu == .value(0.6))
        #expect(model.history.last?.cpu == 0.6)

        model.setLiveReadout(false)
        #expect(model.menuReading == nil, "Without the meter, no stale load stays around")
        #expect(changes.last == .some(nil))
    }

    @Test func aMeterOnlyReadingDoesNotWipeTheOverviewsCards() async throws {
        let sensors = FakeSensors()
        let model = make(sensors)
        model.setPresented(true, for: .page)
        sensors.send(.full())
        try await waitUntil { model.snapshot.power != nil }
        sensors.send(.load(cpu: 0.9))
        try await waitUntil { model.history.last?.cpu == 0.9 }
        #expect(model.snapshot.power != nil)
        #expect(model.snapshot.storage != nil)
    }

    @Test func barsRoundToFivePercentAndChangingStyleRequantisesFromRawReading() async throws {
        let sensors = FakeSensors()
        var settings = SystemMonitorSettings()
        settings.menuBarStyle = .bars
        let model = make(sensors, settings: settings)
        var changes: [MenuReading?] = []
        model.onMenuReadingChange = { changes.append($0) }
        model.setLiveReadout(true)
        sensors.send(.load(cpu: 0.43))
        try await waitUntil { model.menuReading != nil }
        #expect(model.menuReading?.cpu == .value(0.45))

        // Switching to numbers restores exact whole-percent precision without waiting for the next sample.
        model.settings.value.menuBarStyle = .numbers
        model.settingsChanged()
        #expect(model.menuReading?.cpu == .value(0.43))
        #expect(changes.count == 2)

        // Switching back to columns rounds to 5% steps again.
        model.settings.value.menuBarStyle = .columns
        model.settingsChanged()
        #expect(model.menuReading?.cpu == .value(0.45))
        #expect(changes.count == 3)

        #expect(MenuReading.quantised(.value(0.43), style: .numbers) == .value(0.43))
        #expect(MenuReading.quantised(.value(1.7), style: .numbers) == .value(1))
        #expect(MenuReading.quantised(.value(.nan), style: .numbers) == .unavailable)
        #expect(MenuReading.quantised(.measuring, style: .bars) == .measuring)
    }

    @Test func anIntervalChangeResubscribes() async throws {
        let sensors = FakeSensors()
        let model = make(sensors)
        model.setLiveReadout(true)
        model.settings.value.interval = 5
        model.settingsChanged()
        try await waitUntil { sensors.requests.count == 1 }
        #expect(sensors.requests.first?.interval == .seconds(5))
        model.stop()
        try await waitUntil { sensors.requests.isEmpty }
    }

    @Test func stopForgetsEverything() async throws {
        let sensors = FakeSensors()
        let model = make(sensors)
        model.setLiveReadout(true)
        model.setPresented(true, for: .popup)
        sensors.send(.full())
        try await waitUntil { model.snapshot.power != nil }
        model.stop()
        #expect(model.history.isEmpty)
        #expect(model.snapshot == SensorSnapshot())
        #expect(model.menuReading == nil)
        #expect(!model.isSampling)
        try await waitUntil { sensors.requests.isEmpty }
        // Late readings and late visibility callbacks cannot restart a stopped model.
        sensors.send(.full())
        model.setPresented(true, for: .page)
        model.setLiveReadout(true)
        model.settingsChanged()
        try await Task.sleep(for: .milliseconds(20))
        #expect(model.history.isEmpty)
        #expect(!model.isSampling)
        #expect(sensors.requests.isEmpty)
    }
}
