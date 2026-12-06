import AppKit
import Foundation
import FrogCore
import FrogInput
import Testing
@testable import HiddenBarFeature

@Suite struct SettingsDecodingTests {
    private func decode(_ json: String) throws -> HiddenBarSettings {
        try JSONDecoder().decode(HiddenBarSettings.self, from: Data(json.utf8))
    }

    @Test func defaults() throws {
        let value = try decode("{}")
        #expect(value == HiddenBarSettings())
        #expect(value.autoHide && value.autoHideSeconds == 10 && !value.startHidden && !value.showOnHover)
        #expect(!value.alwaysHiddenSection && value.shortcut == nil, "No shortcut is taken unasked")
    }

    @Test func partialAndWrongTypedFieldsFallBackOneByOne() throws {
        let value = try decode(#"{"autoHide": false, "autoHideSeconds": "soon", "startHidden": 1, "showOnHover": true, "shortcut": 7, "unknown": "ignored"}"#)
        #expect(!value.autoHide)
        #expect(value.autoHideSeconds == 10)
        #expect(!value.startHidden)
        #expect(value.showOnHover)
        #expect(value.shortcut == nil)
    }

    @Test func theDelayIsKeptWithinOneSecondAndAnHour() throws {
        #expect(try decode(#"{"autoHideSeconds": 0}"#).autoHideSeconds == 1)
        #expect(try decode(#"{"autoHideSeconds": -10}"#).autoHideSeconds == 1)
        #expect(try decode(#"{"autoHideSeconds": 99999}"#).autoHideSeconds == 3600)
        #expect(try decode(#"{"autoHideSeconds": 2.5}"#).autoHideSeconds == 2.5)
        var value = HiddenBarSettings()
        value.autoHideSeconds = .infinity
        #expect(value.normalized.autoHideSeconds == 10)
        value.autoHideSeconds = .nan
        #expect(value.normalized.autoHideSeconds == 10)
        value.autoHideSeconds = -4
        #expect(value.normalized.autoHideSeconds == 1)
    }

    @Test func roundTrips() throws {
        var value = HiddenBarSettings()
        value.autoHide = false; value.autoHideSeconds = 30; value.startHidden = true; value.showOnHover = true
        value.alwaysHiddenSection = true; value.shortcut = KeyCombo(keyCode: 11, modifiers: [.control, .option])
        let data = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(HiddenBarSettings.self, from: data) == value)
    }

    @MainActor @Test func garbageInTheSettingsFileGivesDefaults() throws {
        let file = #"{"version": 1, "enabled": {"hidden-bar": true}, "features": {"hidden-bar": [1, 2, 3]}}"#
        let store = SettingsStore(persistence: MemorySettingsPersistence(Data(file.utf8)))
        #expect(store.box(for: "hidden-bar", HiddenBarSettings.self).value == HiddenBarSettings())
    }
}

@MainActor
@Suite struct FeatureLifecycleTests {
    @MainActor
    struct Harness {
        let fixture: OrganizerFixture
        let input: FakeInputService
        let navigation: FakeAppNavigation
        let actions: ActionRegistry
        let store: SettingsStore
        let feature: HiddenBarFeature

        init() {
            fixture = OrganizerFixture()
            input = FakeInputService()
            navigation = FakeAppNavigation()
            actions = ActionRegistry()
            store = SettingsStore(persistence: MemorySettingsPersistence(), debounce: .milliseconds(1))
            let services = Services()
            services.register((any InputService).self, input)
            services.register((any AppNavigation).self, navigation)
            let fixture = self.fixture
            services.register(HiddenBarSystem.self, HiddenBarSystem { fixture.makeOrganizer() })
            feature = HiddenBarFeature(context: FeatureContext(id: HiddenBarFeature.info.id, services: services,
                                                               actions: actions, settingsStore: store))
        }

        var settings: SettingsBox<HiddenBarSettings> { store.box(for: HiddenBarFeature.info.id) }
    }

    @Test func offByDefault() {
        #expect(!HiddenBarFeature.info.enabledByDefault)
        #expect(HiddenBarFeature.info.id == "hidden-bar")
    }

    @Test func startStopStartLeavesNothingBehind() async {
        let harness = Harness()
        harness.settings.value.alwaysHiddenSection = true
        harness.settings.value.shortcut = KeyCombo(keyCode: 11, modifiers: [.control, .option])
        for _ in 0..<3 {
            await harness.feature.start()
            #expect(harness.fixture.items.active == [.toggle, .divider, .permanentDivider])
            #expect(harness.input.registrations.map(\.action) == [HiddenBarFeature.ActionIDs.toggle])
            #expect(harness.actions.actions.count == 4)
            harness.feature.model.organizer?.toggle()
            #expect(harness.fixture.items.lengths[.divider] == 2880)
            await harness.feature.stop()
            #expect(harness.fixture.items.active.isEmpty, "No status item is left behind")
            #expect(harness.fixture.items.removedLengths[.divider] == 18, "Hidden icons come back")
            #expect(harness.input.registrations.isEmpty, "The shortcut is released")
            #expect(harness.actions.actions.isEmpty)
            #expect(harness.feature.model.organizer == nil)
        }
        await harness.feature.stop()
        #expect(harness.fixture.items.active.isEmpty, "Stopping twice is harmless")
    }

    @Test func theShortcutTogglesAndFollowsTheSettings() async throws {
        let harness = Harness()
        let first = KeyCombo(keyCode: 11, modifiers: [.control, .option])
        harness.settings.value.shortcut = first
        await harness.feature.start()
        let organizer = try #require(harness.feature.model.organizer)
        harness.input.press(first)
        #expect(!organizer.isExpanded)
        harness.input.press(first)
        #expect(organizer.isExpanded)

        let second = KeyCombo(keyCode: 5, modifiers: [.command, .shift])
        harness.settings.value.shortcut = second
        try await Task.sleep(for: .milliseconds(20))
        #expect(harness.input.registrations.map(\.combo) == [second])
        harness.settings.value.shortcut = nil
        try await Task.sleep(for: .milliseconds(20))
        #expect(harness.input.registrations.isEmpty)

        // A clash is refused and said on the page; once freed, a settings reapply claims it.
        harness.input.refusals[first] = .takenByAnotherApp
        harness.settings.value.shortcut = first
        try await Task.sleep(for: .milliseconds(20))
        #expect(harness.feature.model.shortcutError == ShortcutError.takenByAnotherApp.description)
        #expect(harness.input.registrations.isEmpty)
        harness.input.refusals[first] = nil
        harness.settings.value.autoHide.toggle()
        try await Task.sleep(for: .milliseconds(20))
        #expect(harness.feature.model.shortcutError == nil)
        #expect(harness.input.registrations.map(\.combo) == [first])
        harness.settings.value.shortcut = nil
        try await Task.sleep(for: .milliseconds(20))
        #expect(harness.feature.model.shortcutError == nil)
        #expect(harness.input.registrations.isEmpty)
        await harness.feature.stop()
    }

    @Test func settingsChangesReachTheOrganizer() async throws {
        let harness = Harness()
        await harness.feature.start()
        #expect(harness.fixture.items.active == [.toggle, .divider])
        harness.settings.value.alwaysHiddenSection = true
        try await Task.sleep(for: .milliseconds(20))
        #expect(harness.fixture.items.active == [.toggle, .divider, .permanentDivider])
        harness.settings.value.autoHideSeconds = 0
        try await Task.sleep(for: .milliseconds(20))
        #expect(harness.settings.value.autoHideSeconds == 1, "Stored normalized")
        // The arrow's menu switches auto-hide through the settings.
        harness.fixture.items.menuAction?(.autoHide)
        #expect(!harness.settings.value.autoHide)
        await harness.feature.stop()
        harness.settings.value.alwaysHiddenSection = false
        try await Task.sleep(for: .milliseconds(20))
        #expect(harness.fixture.items.active.isEmpty, "A stopped feature doesn't follow its settings")
    }

    @Test func actionsDriveTheArrowAndExplainWhenTheyCant() async throws {
        let harness = Harness()
        await harness.feature.start()
        let organizer = try #require(harness.feature.model.organizer)
        try await harness.actions.run(HiddenBarFeature.ActionIDs.hide, ActionInput(source: .test))
        #expect(!organizer.isExpanded)
        try await harness.actions.run(HiddenBarFeature.ActionIDs.show, ActionInput(source: .test))
        #expect(organizer.isExpanded)
        try await harness.actions.run(HiddenBarFeature.ActionIDs.toggle, ActionInput(source: .test))
        #expect(!organizer.isExpanded)
        try await harness.actions.run(HiddenBarFeature.ActionIDs.arrange, ActionInput(source: .test))
        #expect(organizer.isEditingArrangement && organizer.isExpanded)

        harness.fixture.env.competingOrganizer = "Hidden Bar"
        organizer.tick()
        await #expect(throws: HiddenBarError(message: "Hidden Bar is running. Quit it to use Frog's hidden bar.")) {
            try await harness.actions.run(HiddenBarFeature.ActionIDs.toggle, ActionInput(source: .test))
        }
        await harness.feature.stop()
    }

    @Test func theArrowsSettingsItemOpensOwnSettingsPage() async throws {
        let harness = Harness()
        await harness.feature.start()
        harness.fixture.items.menuAction?(.settings)
        #expect(harness.navigation.shown == [HiddenBarFeature.info.id])
        await harness.feature.stop()
    }

    @Test func appTerminationRestoresCompactWidthsWhileHidden() async throws {
        let harness = Harness()
        harness.settings.value.alwaysHiddenSection = true
        await harness.feature.start()
        let organizer = try #require(harness.feature.model.organizer)
        organizer.tick()
        organizer.toggle()
        #expect(harness.fixture.items.lengths[.divider] == 2880)
        #expect(harness.fixture.items.lengths[.permanentDivider] == 2880)
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(harness.fixture.items.active.isEmpty, "Quitting takes every helper out of the bar")
        #expect(harness.fixture.items.removedLengths == [.toggle: 24, .divider: 18, .permanentDivider: 18],
                "Hidden icons come back before the process exits")
        await harness.feature.stop()
    }

    @Test func pageVisibilityDoesNotLeakTrueAfterDeallocButDeliversFalse() async throws {
        var events: [Bool] = []
        do {
            var view: PageVisibility.VisibilityView? = PageVisibility.VisibilityView { events.append($0) }
            view?.deliver(true)
            view = nil
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(events.isEmpty, "A deallocated VisibilityView must not deliver a stale true")

        var events2: [Bool] = []
        var view2: PageVisibility.VisibilityView? = PageVisibility.VisibilityView { events2.append($0) }
        view2?.deliver(true)
        try await Task.sleep(for: .milliseconds(30))
        #expect(events2 == [true])
        view2?.deliver(false)
        view2 = nil
        try await Task.sleep(for: .milliseconds(30))
        #expect(events2 == [true, false], "A queued false still delivers after dealloc")
    }
}
