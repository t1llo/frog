import AppKit
import Foundation
import FrogCore
import FrogInput
import Testing
@testable import ShortcutsFeature

@MainActor
@Suite struct ReferenceTests {
    private let clipboard = FeatureInfo(id: "clipboard", name: "Clipboard history", symbol: "doc.on.clipboard",
                                        group: .keyboard, summary: "")
    private let writing = FeatureInfo(id: "writing", name: "Writing", symbol: "pencil", group: .text, summary: "")

    @Test func heldKeyShowsTheReferenceAndReleaseHidesIt() async {
        var settings = ShortcutsSettings()
        settings.referenceShortcut = Keys.controlOptionSlash
        let harness = Harness(settings: settings)
        await harness.feature.start()
        #expect(harness.input.press(Keys.controlOptionSlash, release: false))
        #expect(harness.panel.isShown)
        #expect(harness.feature.referenceModel.groups.map(\.title) == ["Shortcuts"])
        #expect(harness.feature.referenceModel.groups.first?.items.map(\.title) == ["Show shortcuts"])
        // Held presentations also subscribe Escape so the reference panel can never get stuck open.
        #expect(harness.input.isSubscribed(to: .nextEscape))
        // Down while already shown changes nothing; the release puts it away.
        harness.input.press(Keys.controlOptionSlash)
        #expect(!harness.panel.isShown)
        #expect(!harness.input.isSubscribed(to: .nextEscape))
    }

    @Test func heldReferencePanelDismissesOnEscapeShortcutChangeWorkspaceNotificationAndModifierWatchdog() async {
        var settings = ShortcutsSettings()
        settings.referenceShortcut = Keys.controlOptionSlash
        let harness = Harness(settings: settings)
        await harness.feature.start()

        // Escape dismisses a held reference panel.
        #expect(harness.input.press(Keys.controlOptionSlash, release: false))
        #expect(harness.panel.isShown)
        harness.input.send(.escape, to: .nextEscape)
        #expect(!harness.panel.isShown)

        // Changing/clearing the reference shortcut while held hides the panel in sync().
        #expect(harness.input.press(Keys.controlOptionSlash, release: false))
        #expect(harness.panel.isShown)
        harness.settings.referenceShortcut = nil
        await harness.settle()
        #expect(!harness.panel.isShown)

        // Workspace sleep / session resign dismisses the open reference panel.
        harness.settings.referenceShortcut = Keys.controlOptionSlash
        await harness.settle()
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            #expect(harness.input.press(Keys.controlOptionSlash, release: false))
            #expect(harness.panel.isShown)
            harness.workspaceCenter.post(name: name, object: nil)
            #expect(!harness.panel.isShown)
        }

        // Modifier watchdog dismisses the held panel when modifiers release off-tap.
        #expect(harness.input.press(Keys.controlOptionSlash, release: false))
        #expect(harness.panel.isShown)
        harness.modifiersDown = false
        let deadline = ContinuousClock.now + .seconds(2)
        while harness.panel.isShown && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(!harness.panel.isShown)

        await harness.feature.stop()
    }

    @Test func fromTheCommandBarEscapeHidesIt() async throws {
        let harness = Harness()
        await harness.feature.start()
        try await harness.actions.run(ShortcutsFeature.referenceActionID, ActionInput(source: .commandBar))
        #expect(harness.panel.isShown)
        harness.input.send(.escape, to: .nextEscape)
        #expect(!harness.panel.isShown)
        // Run twice, it toggles.
        try await harness.actions.run(ShortcutsFeature.referenceActionID, ActionInput(source: .commandBar))
        try await harness.actions.run(ShortcutsFeature.referenceActionID, ActionInput(source: .commandBar))
        #expect(!harness.panel.isShown)
        #expect(!harness.input.isSubscribed(to: .nextEscape))
    }

    @Test func listsEveryFeaturesKeysGroupedInSidebarOrder() async {
        let safari = ShortcutBinding(key: Keys.optionS, target: .app(AppTarget(bundleID: "com.apple.Safari",
                                                                            path: "/Applications/Safari.app", name: "Safari")))
        let unkeyed = ShortcutBinding(key: nil, target: .action("clipboard.open"))
        let harness = Harness(settings: ShortcutsSettings(bindings: [safari, unkeyed]))
        harness.switcher.locations["Safari"] = URL(fileURLWithPath: "/Applications/Safari.app")
        harness.actions.register([Recorder().action("clipboard.open", title: "Clipboard history")], owner: "clipboard")
        harness.actions.register([Recorder().action("writing.fix", title: "Fix grammar"),
                                  Recorder().action("writing.shorten", title: "Shorten")], owner: "writing")
        let directory = FakeDirectory()
        directory.infos = ["clipboard": clipboard, "writing": writing]
        directory.shortcuts = [
            RegisteredShortcut(combo: Keys.commandShiftV, action: "clipboard.open"),
            RegisteredShortcut(combo: KeyCombo(keyCode: 3, modifiers: [.control, .option]), action: "writing.shorten"),
            RegisteredShortcut(combo: KeyCombo(keyCode: 4, modifiers: [.control, .option]), action: "writing.fix"),
            // Shortcuts' own registrations come from its bindings, not twice.
            RegisteredShortcut(combo: Keys.optionS, action: safari.inputID),
        ]
        harness.services.register((any ShortcutDirectory).self, directory)
        await harness.feature.start()

        let groups = harness.feature.referenceGroups()
        #expect(groups.map(\.title) == ["Writing", "Clipboard history", "Shortcuts"])
        #expect(groups[0].items.map(\.title) == ["Fix grammar", "Shorten"])
        #expect(groups[2].items.map(\.title) == ["Safari"])
        #expect(groups[2].items.first?.appPath == "/Applications/Safari.app")
    }

    @Test func withoutADirectoryItListsTheDefaultKeysFeaturesHold() async throws {
        let harness = Harness()
        harness.actions.register([
            Recorder().action("clipboard.open", title: "Clipboard history", defaultShortcut: Keys.commandShiftV),
            Recorder().action("writing.fix", title: "Fix grammar", defaultShortcut: Keys.optionT),
        ], owner: "clipboard")
        // Only the clipboard holds its default; Writing's user changed it, so it isn't listed by default.
        let held = try harness.input.register(Keys.commandShiftV, for: "clipboard.open") {}
        await harness.feature.start()
        let groups = harness.feature.referenceGroups()
        #expect(groups.map(\.title) == ["Clipboard"])
        #expect(groups.first?.items.map(\.combo) == [Keys.commandShiftV])
        held.cancel()
    }

    @Test func unregisteredBindingsAreNotListed() async {
        let binding = ShortcutBinding(key: Keys.optionS, target: .action("gone.away"))
        let harness = Harness(settings: ShortcutsSettings(bindings: [binding]))
        await harness.feature.start()
        #expect(harness.feature.referenceGroups().isEmpty)
    }

    @Test func heightFitsTheRowsUpToTheDisplay() {
        let item = ReferenceItem(id: "a", title: "A", symbol: "a", combo: Keys.optionS, appPath: nil)
        let one = [ReferenceGroup(id: "g", title: "G", items: [item])]
        let small = ReferenceLayout.height(for: one, maximum: 900)
        #expect(small < 200)
        let many = [ReferenceGroup(id: "g", title: "G", items: Array(repeating: item, count: 60))]
        #expect(ReferenceLayout.height(for: many, maximum: 700) == 700)
        #expect(ReferenceLayout.height(for: [], maximum: 700) == ReferenceLayout.emptyHeight)
        // A tiny display still gets a usable panel.
        #expect(ReferenceLayout.height(for: many, maximum: 100) == 320)
    }
}

@MainActor
@Suite struct ResolutionTests {
    @Test func actionGroupsFollowTheSidebarWithMacLast() async {
        let harness = Harness()
        harness.actions.register([Recorder().action("window.left", title: "Left half")], owner: "window.management")
        harness.actions.register([Recorder().action("writing.fix", title: "Fix grammar"),
                                  Recorder().action("writing.bar", title: "Bar only", surfaces: [.commandBar])], owner: "writing")
        await harness.feature.start()
        let infos: [FeatureID: FeatureInfo] = [
            "writing": FeatureInfo(id: "writing", name: "Writing", symbol: "pencil", group: .text, summary: ""),
            "window.management": FeatureInfo(id: "window.management", name: "Window management", symbol: "macwindow",
                                             group: .windows, summary: ""),
        ]
        let groups = ActionCatalog.groups(harness.actions, own: "shortcuts", info: { infos[$0] })
        #expect(groups.map(\.name) == ["Writing", "Window management", "Mac"])
        #expect(groups[0].actions == ["writing.fix"])
        #expect(groups.last?.actions.count == MacCommand.allCases.count)
        #expect(groups.last?.actions.contains(ShortcutsFeature.referenceActionID) == false)
    }

    @Test func labelsOfMissingActionsAreReadable() async {
        let harness = Harness()
        await harness.feature.start()
        let missing = ShortcutBinding(target: .action("clipboard.open-history"))
        let label = harness.feature.label(of: missing)
        #expect(label.title == "Open history")
        #expect(label.featureName == "Clipboard")
        #expect(BindingResolver.readable(FeatureID("window.switcher")) == "Window switcher")
        let command = ShortcutBinding(target: .action(MacCommand.lockScreen.actionID))
        await harness.feature.stop()
        // A Mac command keeps its name while Shortcuts' actions are gone.
        #expect(harness.feature.label(of: command).title == "Lock screen")
    }

    @Test func locatorPrefersTheStoredCopyWhileItIsStillTheApp() {
        let stored = URL(fileURLWithPath: "/Applications/Xcode-beta.app")
        let found = URL(fileURLWithPath: "/Applications/Xcode.app")
        var bundleIDs = [stored.path: "com.apple.dt.Xcode"]
        var existing: Set<String> = [stored.path]
        func locator() -> AppLocator {
            let ids = bundleIDs, present = existing
            return AppLocator(exists: { present.contains($0.path) }, bundleID: { ids[$0.path] },
                              lookup: { $0 == "com.apple.dt.Xcode" ? found : nil },
                              folders: [URL(fileURLWithPath: "/Applications")])
        }
        let app = AppTarget(bundleID: "com.apple.dt.Xcode", path: stored.path, name: "Xcode-beta")
        #expect(locator().resolve(app) == stored)
        // Replaced by another app: the bundle ID finds it.
        bundleIDs[stored.path] = "com.other"
        #expect(locator().resolve(app) == found)
        // Gone: the bundle ID finds it.
        existing = []
        #expect(locator().resolve(app) == found)
        // No bundle ID: by name in the app folders.
        existing = ["/Applications/Tool.app"]
        #expect(locator().resolve(AppTarget(bundleID: nil, path: "/Old/Tool.app", name: "Tool"))?.path == "/Applications/Tool.app")
        #expect(locator().resolve(AppTarget(bundleID: "com.none", path: nil, name: "Nothing")) == nil)
    }

    @Test func windowCycleGoesThroughEveryWindow() {
        #expect(AppWindowCycle.next(in: [1], focused: 1) == nil)
        #expect(AppWindowCycle.next(in: [Int](), focused: nil) == nil)
        #expect(AppWindowCycle.next(in: [1, 2, 3], focused: 1) == 3)
        #expect(AppWindowCycle.next(in: [1, 2], focused: 2) == 1)
        // Pressing again and again: the most recent list puts the focused one first each time.
        var order = [1, 2, 3]
        var seen: [Int] = []
        for _ in 0..<3 {
            let next = AppWindowCycle.next(in: order, focused: order[0])!
            seen.append(next)
            order.removeAll { $0 == next }
            order.insert(next, at: 0)
        }
        #expect(Set(seen) == [1, 2, 3])
    }
}
