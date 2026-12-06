import Testing
@testable import FrogPasteboard

@Suite struct ChangeTrackerTests {
    private let snapshot = ReadOutcome.snapshot(PasteboardSnapshot(changeCount: 0))

    @Test func anUnchangedCountIsNeverRead() {
        var tracker = ChangeTracker(current: 5)
        do { let r = tracker.needsRead(5); #expect(!r) }
        do { let r = tracker.needsRead(6); #expect(r) }
    }

    @Test func severalCopiesBetweenTicksAreReadOnce() {
        var tracker = ChangeTracker(current: 5)
        // Counts 6, 7 and 8 happened between two ticks; only 8 is seen.
        do { let r = tracker.needsRead(8); #expect(r) }
        do { let r = tracker.finish(count: 8, outcome: snapshot); #expect(r == .emit) }
        do { let r = tracker.needsRead(8); #expect(!r) }
    }

    @Test func frogsOwnCountsSettleWithoutARead() {
        var tracker = ChangeTracker(current: 1)
        tracker.ignore(2)
        do { let r = tracker.needsRead(2); #expect(!r) }
        #expect(tracker.settled == 2)
        do { let r = tracker.needsRead(3); #expect(r, "The next copy after Frog's write is read") }
    }

    @Test func anIgnoredCountThatWasOvertakenDoesNotHideTheNewCopy() {
        var tracker = ChangeTracker(current: 1)
        tracker.ignore(2)
        do { let r = tracker.needsRead(3); #expect(r) }
    }

    @Test func anAppThatSuppliesTextLateGetsThreeTicks() {
        var tracker = ChangeTracker(current: 1)
        do { let r = tracker.needsRead(2); #expect(r) }
        do { let r = tracker.finish(count: 2, outcome: .incomplete); #expect(r == .wait) }
        do { let r = tracker.needsRead(2); #expect(r) }
        do { let r = tracker.finish(count: 2, outcome: .incomplete); #expect(r == .wait) }
        do { let r = tracker.finish(count: 2, outcome: .incomplete); #expect(r == .drop) }
        do { let r = tracker.needsRead(2); #expect(!r) }
    }

    @Test func lateTextThatArrivesInTimeIsReported() {
        var tracker = ChangeTracker(current: 1)
        do { let r = tracker.finish(count: 2, outcome: .incomplete); #expect(r == .wait) }
        do { let r = tracker.finish(count: 2, outcome: snapshot); #expect(r == .emit) }
    }

    @Test func aChangeDuringTheReadIsReadAgain() {
        var tracker = ChangeTracker(current: 1)
        do { let r = tracker.finish(count: 2, outcome: .changedDuringRead); #expect(r == .wait) }
        do { let r = tracker.needsRead(3); #expect(r) }
    }

    @Test func theGateRunsOnlyWithListenersWhileAwakeAndUnlocked() {
        var gate = WatchGate()
        #expect(!gate.shouldRun)
        gate.subscribers = 1
        #expect(gate.shouldRun)
        gate.asleep = true
        #expect(!gate.shouldRun)
        gate.asleep = false; gate.screenLocked = true
        #expect(!gate.shouldRun)
        gate.screenLocked = false; gate.sessionActive = false
        #expect(!gate.shouldRun)
    }
}

@Suite struct StrategyTests {
    @Test func knownAppsGetTheirFamily() {
        #expect(PasteStrategySelector.family(bundleID: "com.google.Chrome", traits: AppTraits()) == .chromium)
        #expect(PasteStrategySelector.family(bundleID: "net.imput.helium", traits: AppTraits()) == .chromium)
        #expect(PasteStrategySelector.family(bundleID: "company.thebrowser.Browser", traits: AppTraits()) == .chromium)
        #expect(PasteStrategySelector.family(bundleID: "com.tinyspeck.slackmacgap", traits: AppTraits()) == .electron)
        #expect(PasteStrategySelector.family(bundleID: "com.anthropic.claudefordesktop", traits: AppTraits()) == .electron)
        #expect(PasteStrategySelector.family(bundleID: "com.jetbrains.intellij", traits: AppTraits()) == .java)
        #expect(PasteStrategySelector.family(bundleID: "com.apple.Terminal", traits: AppTraits()) == .terminal)
        #expect(PasteStrategySelector.family(bundleID: "com.mitchellh.ghostty", traits: AppTraits()) == .terminal)
        #expect(PasteStrategySelector.family(bundleID: "com.apple.TextEdit", traits: AppTraits()) == .native)
    }

    @Test func unknownAppsAreJudgedByHowTheyAreBuilt() {
        #expect(PasteStrategySelector.family(bundleID: "com.example.new", traits: AppTraits(builtOnChromium: true)) == .chromium)
        #expect(PasteStrategySelector.family(bundleID: "com.example.new",
                                             traits: AppTraits(builtOnChromium: true, builtOnElectron: true)) == .electron)
        #expect(PasteStrategySelector.family(bundleID: nil, traits: AppTraits(builtOnJava: true)) == .java)
        #expect(PasteStrategySelector.family(bundleID: nil, traits: AppTraits()) == .native)
    }

    @Test func everyFamilyActivatesFirstAndChromiumWaitsForFocusToLeaveThePanel() {
        for family in AppFamily.allCases { #expect(PasteStrategy.for(family).activateAlways) }
        #expect(PasteStrategy.for(.chromium).settle >= .milliseconds(60))
        #expect(PasteStrategy.for(.electron).settle >= .milliseconds(60))
    }

    @Test func javaGetsKeysFromTheSessionAndOthersFromTheirProcess() {
        #expect(PasteStrategy.for(.java).route == .session)
        #expect(PasteStrategy.for(.java).command == .keyOnly)
        for family in [AppFamily.native, .chromium, .electron, .terminal] {
            #expect(PasteStrategy.for(family).route == .process)
            #expect(PasteStrategy.for(family).command == .menuThenKey)
        }
    }

    @Test func aPostedKeyWaitsLongerBeforeTheRestoreThanAMenuPress() {
        for family in AppFamily.allCases {
            let strategy = PasteStrategy.for(family)
            #expect(strategy.restoreDelay(viaMenu: false) >= strategy.restoreDelay(viaMenu: true))
        }
        #expect(PasteStrategy.for(.electron).restoreAfterKey > PasteStrategy.for(.native).restoreAfterKey)
        #expect(PasteStrategy.for(.chromium).restoreAfterMenu >= .seconds(1))
        #expect(PasteStrategy.for(.electron).restoreAfterMenu >= .seconds(1))
    }

    @Test func theCommandKeyFollowsTheLayout() {
        // Dvorak types V where QWERTY has "." (47); its ⌘ layer is Dvorak too.
        let dvorak: (UInt16, Bool) -> String? = { key, _ in [47: "v", 9: "k"][key] }
        #expect(CommandKey.code(for: "v", fallback: 9, character: dvorak) == 47)
        // "Dvorak – QWERTY ⌘": plain typing is Dvorak, the ⌘ layer QWERTY.
        let mixed: (UInt16, Bool) -> String? = { key, command in command ? [9: "v"][key] : [47: "v", 9: "k"][key] }
        #expect(CommandKey.code(for: "v", fallback: 9, character: mixed) == 9)
        #expect(CommandKey.code(for: "v", fallback: 9, character: { _, _ in nil }) == 9)
    }

    @Test func theMenuSearchFindsEnabledPasteInShownOrder() {
        final class Node {
            let role: String, character: String?, enabled: Bool, children: [Node]
            init(_ role: String, _ character: String? = nil, enabled: Bool = true, _ children: [Node] = []) {
                self.role = role; self.character = character; self.enabled = enabled; self.children = children
            }
        }
        let disabled = Node("AXMenuItem", "V", enabled: false)
        let paste = Node("AXMenuItem", "V")
        let bar = Node("AXMenuBar", nil, [
            Node("AXMenuBarItem", nil, [Node("AXMenu", nil, [Node("AXMenuItem", "Q")])]),
            Node("AXMenuBarItem", nil, [Node("AXMenu", nil, [Node("AXMenuItem", "C"), disabled, paste])]),
        ])
        let reader = MenuCommandSearch.Reader<Node>(role: { $0.role }, character: { $0.character },
                                                    modifiers: { _ in 0 }, enabled: { $0.enabled },
                                                    children: { $0.children })
        let found = MenuCommandSearch.find(character: "v", modifiers: 0, under: bar, depthLimit: 4, reader: reader)
        #expect(found === paste)
        #expect(MenuCommandSearch.find(character: "v", modifiers: 0, under: bar, depthLimit: 2, reader: reader) == nil)
    }
}
