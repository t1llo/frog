import Foundation
import FrogCore
import FrogInput
import FrogWindows
import Testing
@testable import WindowSwitcherFeature

@MainActor
@Suite(.serialized) struct FeatureTests {
    @MainActor struct Rig {
        let windows = FakeWindowService(snapshot(sampleWindows, focused: 1, front: 1))
        let input = FakeInputService()
        let presenter = FakePresenter()
        let store = SettingsStore(persistence: MemorySettingsPersistence(), debounce: .zero)
        let actions = ActionRegistry()

        @MainActor func feature() -> WindowSwitcherFeature {
            let services = Services()
            services.register((any WindowService).self, windows)
            services.register((any InputService).self, input)
            let context = FeatureContext(id: WindowSwitcherFeature.info.id, services: services, actions: actions,
                                         settingsStore: store)
            let feature = WindowSwitcherFeature(context: context)
            let presenter = presenter
            feature.makePresenter = { _ in presenter }
            feature.areModifiersDown = { _ in true }
            feature.observesWorkspace = false
            return feature
        }
    }

    func until(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(2)) }
    }

    @Test func keepsItsID() {
        #expect(WindowSwitcherFeature.info.id == "window-switcher")
        #expect(WindowSwitcherFeature.showListAction == "window-switcher.show")
    }

    @Test func startRegistersStopRemovesEverything() async {
        let rig = Rig()
        let feature = rig.feature()
        await feature.start()
        #expect(rig.actions.action(WindowSwitcherFeature.showListAction)?.title == "Show window list")
        #expect(rig.input.isSubscribed(to: .switcher(keyCode: 48, modifiers: .command)))
        await until { rig.windows.starts == 1 }
        #expect(rig.windows.starts == 1)

        await feature.stop()
        #expect(rig.actions.actions.isEmpty)
        #expect(rig.input.gestures.isEmpty)
        #expect(rig.windows.stops == 1)
        #expect(feature.controller == nil)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(rig.windows.subscribers == 0)
    }

    @Test func startStopStartCycles() async {
        let rig = Rig()
        let feature = rig.feature()
        for _ in 0..<5 {
            await feature.start()
            await feature.stop()
        }
        await feature.start()
        #expect(rig.actions.actions.count == 1)
        #expect(rig.input.gestures.count == 1)
        await feature.stop()
        #expect(rig.windows.starts == 6)
        #expect(rig.windows.stops == 6)
        #expect(rig.input.gestures.isEmpty)
    }

    @Test func showWindowListAction() async throws {
        let rig = Rig()
        let feature = rig.feature()
        await feature.start()
        try await rig.actions.run(WindowSwitcherFeature.showListAction, ActionInput(source: .commandBar))
        #expect(rig.presenter.shows == [true])
        await feature.stop()
        #expect(!rig.presenter.isShown)
    }

    @Test func settingsChangesReachTheRunningSwitcher() async {
        let rig = Rig()
        let feature = rig.feature()
        await feature.start()
        let box = rig.store.box(for: WindowSwitcherFeature.info.id, WindowSwitcherSettings.self)
        box.value.shortcut = KeyCombo(keyCode: 50, modifiers: .option)
        await until { rig.input.isSubscribed(to: .switcher(keyCode: 50, modifiers: .option)) }
        #expect(rig.input.isSubscribed(to: .switcher(keyCode: 50, modifiers: .option)))
        #expect(!rig.input.isSubscribed(to: .switcher(keyCode: 48, modifiers: .command)))
        // And keep reaching it after the first change.
        box.value.shortcut = nil
        await until { rig.input.gestures.isEmpty }
        #expect(rig.input.gestures.isEmpty)
        await feature.stop()
        // After stop a change subscribes nothing.
        box.value.shortcut = WindowSwitcherSettings.defaultShortcut
        try? await Task.sleep(for: .milliseconds(30))
        #expect(rig.input.gestures.isEmpty)
    }

    @Test func storedSettingsAreRead() async {
        let json = #"{"version":1,"enabled":{},"features":{"window-switcher":{"shortcut":null,"includeMinimized":false}}}"#
        let store = SettingsStore(persistence: MemorySettingsPersistence(Data(json.utf8)))
        let box = store.box(for: WindowSwitcherFeature.info.id, WindowSwitcherSettings.self)
        #expect(box.value.shortcut == nil)
        #expect(box.value.includeMinimized == false)
        #expect(box.value.showDelayMilliseconds == WindowSwitcherSettings.defaultShowDelay)
    }

    @Test func settingsPageBuilds() async {
        let rig = Rig()
        let feature = rig.feature()
        _ = feature.settingsView()
        await feature.start()
        #expect(feature.controller?.model === feature.model)
        _ = feature.settingsView()
        await feature.stop()
    }

    @Test func overlappingStopAndStartSerializesWithoutWipingNewStart() async {
        let rig = Rig()
        rig.windows.set(stopDelay: .milliseconds(40))
        let feature = rig.feature()
        await feature.start()
        await until { rig.windows.starts == 1 }

        let stopping = Task { await feature.stop() }
        await Task.yield()
        let starting = Task { await feature.start() }
        await stopping.value
        await starting.value

        #expect(feature.controller != nil)
        #expect(rig.input.isSubscribed(to: .switcher(keyCode: 48, modifiers: .command)))
        await until { rig.windows.starts == 2 && rig.windows.stops == 1 }
        #expect(rig.windows.starts == 2)
        #expect(rig.windows.stops == 1)

        await feature.stop()
        #expect(rig.windows.stops == 2)
        #expect(feature.controller == nil)
    }
}
