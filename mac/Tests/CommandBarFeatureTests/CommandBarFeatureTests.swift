import Foundation
import FrogApps
import FrogCore
import FrogInput
import Testing
@testable import CommandBarFeature

@MainActor
@Suite(.serialized) struct CommandBarFeatureTests {
    struct Setup {
        let feature: CommandBarFeature
        let input: FakeInputService
        let actions: ActionRegistry
        let store: SettingsStore
    }

    func make(settingsJSON: String? = nil) -> Setup {
        let services = Services()
        let input = FakeInputService()
        services.register((any InputService).self, input)
        services.register((any AppsService).self, FakeApps())
        services.register((any FileSearching).self, FakeFiles())
        services.register((any SystemCommandPerforming).self, FakeSystem())
        services.register(AppCatalog.self, AppCatalog { sampleApps })
        services.register(MacSettingsIndex.self, MacSettingsIndex { SystemSettingsCatalog.defaults })
        let actions = ActionRegistry()
        let data = settingsJSON.map { Data("{\"features\": {\"command-bar\": \($0)}}".utf8) }
        let store = SettingsStore(persistence: MemorySettingsPersistence(data), debounce: .seconds(3_600))
        let context = FeatureContext(id: CommandBarFeature.info.id, services: services, actions: actions, settingsStore: store)
        return Setup(feature: CommandBarFeature(context: context), input: input, actions: actions, store: store)
    }

    @Test func startRegistersTheDefaultShortcutAndStopLeavesNothing() async {
        let setup = make()
        for _ in 0..<3 {
            await setup.feature.start()
            #expect(setup.input.registrations.map(\.combo) == [CommandBarSettings.defaultShortcut])
            #expect(setup.input.registrations.map(\.action) == [CommandBarFeature.openAction])
            #expect(setup.actions.action(CommandBarFeature.openAction)?.surfaces == [.shortcut])
            #expect(setup.feature.model != nil)
            await setup.feature.stop()
            #expect(setup.input.registrations.isEmpty)
            #expect(setup.actions.actions.isEmpty)
            #expect(setup.feature.model == nil)
            #expect(!setup.feature.isShown)
        }
    }

    @Test func aClearedShortcutRegistersNothingAndANewOneReplacesTheOld() async {
        let setup = make(settingsJSON: #"{"shortcut": null}"#)
        await setup.feature.start()
        #expect(setup.input.registrations.isEmpty)
        let combo = KeyCombo(keyCode: 49, modifiers: [.command, .option])
        setup.feature.setShortcut(combo)
        #expect(setup.input.registrations.map(\.combo) == [combo])
        setup.feature.setShortcut(nil)
        #expect(setup.input.registrations.isEmpty)
        await setup.feature.stop()
    }

    @Test func aTakenShortcutIsReportedOnThePage() async {
        let setup = make()
        setup.input.refusals[CommandBarSettings.defaultShortcut] = .takenByAnotherApp
        await setup.feature.start()
        #expect(setup.input.registrations.isEmpty)
        #expect(setup.feature.shortcutProblem == ShortcutError.takenByAnotherApp.description)
        setup.input.refusals = [:]
        setup.feature.setShortcut(CommandBarSettings.defaultShortcut)
        #expect(setup.feature.shortcutProblem == nil)
        #expect(setup.input.registrations.count == 1)
        await setup.feature.stop()
    }

    @Test func aShortcutTakenByAnotherFrogActionNamesItsTitleAndStopClearsTheProblem() async {
        let setup = make()
        let clipboardAction: ActionID = "clipboard.open"
        setup.actions.register([
            Action(id: clipboardAction, title: "Clipboard history", symbol: "doc.on.clipboard") { _ in },
        ], owner: "clipboard")
        setup.input.refusals[CommandBarSettings.defaultShortcut] = .takenByFrog(clipboardAction)
        await setup.feature.start()
        #expect(setup.feature.shortcutProblem == "Frog already uses this shortcut for Clipboard history.")
        await setup.feature.stop()
        #expect(setup.feature.shortcutProblem == nil)
    }

    @Test func theSettingsPageBuilds() async {
        let setup = make()
        await setup.feature.start()
        _ = setup.feature.settingsView()
        setup.feature.setLearning(false)
        setup.feature.resetRanking()
        await setup.feature.stop()
        // Without a running bar the page still changes the settings.
        setup.feature.setLearning(true)
        #expect(setup.store.box(for: CommandBarFeature.info.id, CommandBarSettings.self).value.learnChoices)
    }
}

@MainActor
@Suite struct CommandBarSettingsTests {
    func decode(_ json: String) throws -> CommandBarSettings {
        try JSONDecoder().decode(CommandBarSettings.self, from: Data(json.utf8))
    }

    @Test func emptyAndPartialFilesKeepEveryDefault() throws {
        let empty = try decode("{}")
        #expect(empty == CommandBarSettings())
        #expect(empty.shortcut == CommandBarSettings.defaultShortcut)
        #expect(empty.learnChoices)
        let partial = try decode(#"{"sources": {"files": false}, "learnChoices": false}"#)
        #expect(!partial.sources.files)
        #expect(partial.sources.applications)
        #expect(!partial.learnChoices)
        #expect(partial.shortcut == CommandBarSettings.defaultShortcut)
    }

    @Test func garbageLosesOnlyTheFieldsItBroke() throws {
        let settings = try decode(#"{"shortcut": "cmd+space", "sources": {"emoji": "yes", "calculator": false}, "learnChoices": 3, "choices": {"pairs": 7}, "unknown": [1]}"#)
        #expect(settings.shortcut == CommandBarSettings.defaultShortcut)
        #expect(settings.sources.emoji)
        #expect(!settings.sources.calculator)
        #expect(settings.learnChoices)
        #expect(settings.choices == CommandChoices())
        // A whole value of the wrong kind is defaults, through the store.
        let store = SettingsStore(persistence: MemorySettingsPersistence(Data(#"{"features": {"command-bar": [1, 2]}}"#.utf8)))
        #expect(store.box(for: "command-bar", CommandBarSettings.self).value == CommandBarSettings())
    }

    @Test func aClearedShortcutStaysClearedAndEverythingRoundTrips() throws {
        var settings = CommandBarSettings()
        settings.shortcut = nil
        settings.sources.emoji = false
        settings.choices.record(typed: "ca", id: "app:/Applications/Calendar.app", now: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let data = try JSONEncoder().encode(settings)
        #expect(String(decoding: data, as: UTF8.self).contains(#""shortcut":null"#))
        #expect(try JSONDecoder().decode(CommandBarSettings.self, from: data) == settings)
        // A newer choices format is dropped rather than misread.
        let newer = try decode(#"{"choices": {"version": 2, "pairs": [], "items": []}}"#)
        #expect(newer.choices == CommandChoices())
    }
}
