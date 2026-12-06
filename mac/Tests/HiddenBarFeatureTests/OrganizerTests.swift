import AppKit
import Testing
@testable import HiddenBarFeature

private func settings(_ change: (inout HiddenBarSettings) -> Void = { _ in }) -> HiddenBarSettings {
    var value = HiddenBarSettings()
    change(&value)
    return value
}

@MainActor
@Suite struct ScreenGeometryTests {
    @Test func aMenuBarTallerThanTheStatusBarThicknessIsStillTheMenuBar() {
        // An external display on macOS 26: a 30-point menu bar, no notch, status-bar thickness 22.
        let screen = MenuBarScreen(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                   visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1410),
                                   safeAreaTop: 0, thickness: 22, notchSides: nil)
        #expect(screen.menuRegions == [CGRect(x: 0, y: 1410, width: 2560, height: 30)])
        #expect(screen.menuBarContains(CGPoint(x: 1200, y: 1412), thickness: 22), "The lower edge of the bar is still the bar")
        #expect(!screen.menuBarContains(CGPoint(x: 1200, y: 1400), thickness: 22))
        let hidden = MenuBarScreen(frame: screen.frame, visibleFrame: screen.frame, safeAreaTop: 0, thickness: 22, notchSides: nil)
        #expect(hidden.menuRegions == [CGRect(x: 0, y: 1418, width: 2560, height: 22)], "An auto-hidden bar reserves no space")
        let notch = (CGRect(x: 0, y: 944, width: 650, height: 38), CGRect(x: 862, y: 944, width: 650, height: 38))
        let builtIn = MenuBarScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                    visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
                                    safeAreaTop: 38, thickness: 22, notchSides: notch)
        #expect(builtIn.menuRegions == [notch.0, notch.1])
    }

    @Test func collapsedLengthCoversTheWidestDisplayWithinBounds() {
        var env = MenuBarEnvironment(screens: [MenuBarScreen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), menuRegions: [])])
        #expect(env.collapsedLength == 2880)
        env.screens.append(MenuBarScreen(frame: CGRect(x: 1440, y: 0, width: 9000, height: 900), menuRegions: []))
        #expect(env.collapsedLength == 10_000)
        env.screens = [MenuBarScreen(frame: CGRect(x: 0, y: 0, width: 100, height: 100), menuRegions: [])]
        #expect(env.collapsedLength == 500)
        env.screens = []
        #expect(env.collapsedLength == 5000)
    }

    @Test func helpersGiveBackTheSystemsPadding() {
        #expect(HelperItem.toggle.revealedLength(padding: 0) == 24)
        #expect(HelperItem.divider.revealedLength(padding: 0) == 18)
        #expect(HelperItem.toggle.revealedLength(padding: 16) == 12)
        #expect(HelperItem.permanentDivider.revealedLength(padding: 16) == 8)
        #expect(HelperItem.divider.autosaveName == "Frog.MenuBarOrganizer.divider", "The old app's names keep its positions")
    }
}

@MainActor
@Suite struct ExpandCollapseTests {
    @Test func theArrowHidesAndShows() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings())
        #expect(fixture.items.created == [.toggle, .divider], "The recovery arrow is created first, so it lands on the right")
        #expect(fixture.organizer.isExpanded)
        #expect(fixture.items.lengths == [.toggle: 24, .divider: 18])
        fixture.organizer.toggle()
        #expect(!fixture.organizer.isExpanded)
        #expect(fixture.items.lengths[.divider] == 2880)
        #expect(fixture.items.expanded == false)
        fixture.organizer.toggle()
        #expect(fixture.organizer.isExpanded)
        #expect(fixture.items.lengths[.divider] == 18)
        fixture.organizer.hide()
        #expect(!fixture.organizer.isExpanded)
        fixture.organizer.hide()
        #expect(!fixture.organizer.isExpanded, "Hide never shows")
        fixture.organizer.reveal()
        fixture.organizer.reveal()
        #expect(fixture.organizer.isExpanded, "Show never hides")
        fixture.organizer.stop()
    }

    @Test func nothingHappensBeforeTheHelpersAreInstalled() {
        let fixture = OrganizerFixture()
        fixture.organizer.toggle(); fixture.organizer.hide(); fixture.organizer.reveal(); fixture.organizer.tick()
        fixture.organizer.setEditingArrangement(true)
        #expect(fixture.items.created.isEmpty)
        #expect(fixture.organizer.isExpanded)
    }

    @Test func helpersStayNarrowWhereTheSystemPadsEveryStatusItem() {
        let fixture = OrganizerFixture()
        let value = settings { $0.alwaysHiddenSection = true }
        fixture.organizer.configure(enabled: true, settings: value)
        #expect(fixture.items.lengths == [.toggle: 24, .divider: 18, .permanentDivider: 18])
        fixture.organizer.stop()
        fixture.env.statusItemPadding = 16; fixture.items.padding = 16
        fixture.organizer.configure(enabled: true, settings: value)
        #expect(fixture.items.lengths == [.toggle: 12, .divider: 8, .permanentDivider: 8])
        fixture.organizer.tick()
        #expect(fixture.organizer.issue == nil)
        fixture.organizer.toggle()
        #expect(!fixture.organizer.isExpanded)
        #expect(fixture.items.lengths[.toggle] == 12)
        #expect(fixture.items.lengths[.divider] == 2880)
        fixture.organizer.reveal()
        #expect(fixture.items.lengths[.divider] == 8)
        fixture.organizer.stop()
    }

    @Test func collapsesWhenStatusItemWindowsAreTallerThanTheKnownMenuBand() {
        let fixture = OrganizerFixture()
        fixture.env = MenuBarEnvironment(screens: [MenuBarScreen(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                                                 menuRegions: [CGRect(x: 0, y: 1418, width: 2560, height: 22)])])
        fixture.items.bar = (1410, 30)
        fixture.organizer.configure(enabled: true, settings: settings { $0.autoHideSeconds = 5 })
        fixture.organizer.tick()
        #expect(fixture.organizer.issue == nil)
        fixture.time = 5; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded, "Auto-hide must work on a display without a notch")
        #expect(fixture.items.lengths[.divider] == 5120)
        fixture.items.bar = (1440, 30)
        fixture.organizer.reveal(); fixture.organizer.toggle()
        fixture.time = 10; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded, "An arrow above the screen is unsafe")
        fixture.organizer.stop()
    }

    @Test func aSpacerResizeDoesNotReopenDuringWindowServerLayout() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings())
        fixture.items.delaysLayout = true
        fixture.organizer.toggle()
        #expect(!fixture.organizer.isExpanded)
        fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded, "A new width at the old origin is a pending layout, not a reversed divider")
        fixture.organizer.configure(enabled: true, settings: settings())
        #expect(!fixture.organizer.isExpanded, "Applying settings again respects the same transition")
        #expect(fixture.organizer.issue == nil)
        fixture.items.settleLayout()
        fixture.time = 2; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)
    }

    @Test func unsettledUnsafeGeometryStillRecoversAfterTheGrace() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings())
        fixture.items.delaysLayout = true
        fixture.organizer.toggle()
        fixture.time = 2; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        #expect(fixture.organizer.issue != nil)
        #expect(fixture.items.lengths[.divider] == 18, "The icons are back")
    }

    @Test func aReversedDividerNeverHidesItsRecoveryArrow() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings())
        fixture.items.reversed = true
        fixture.organizer.toggle()
        #expect(fixture.organizer.isExpanded)
        #expect(fixture.organizer.issue != nil)
        #expect(fixture.items.lengths[.divider] == 18)
        fixture.items.reversed = false
        fixture.organizer.tick()
        fixture.organizer.toggle()
        #expect(!fixture.organizer.isExpanded)
        fixture.items.reversed = true
        fixture.time = 2; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded, "A later Command-drag recovers too")
        #expect(fixture.items.lengths[.divider] == 18)
        fixture.organizer.stop()
    }

    @Test func anArrowTurnedOffInSystemSettingsBringsTheIconsBack() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings { $0.autoHide = false })
        fixture.organizer.tick()
        fixture.organizer.toggle()
        #expect(!fixture.organizer.isExpanded)
        fixture.items.arrowHidden = true
        fixture.time = 1; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded, "Without its arrow nothing could show the icons again")
        #expect(fixture.items.lengths[.divider] == 18)
        #expect(fixture.organizer.issue == MenuBarOrganizer.arrowRemoved)
        fixture.organizer.toggle()
        #expect(fixture.organizer.isExpanded, "The shortcut can't hide them either")
        fixture.items.arrowHidden = false
        fixture.time = 3; fixture.organizer.tick()
        #expect(fixture.organizer.issue == nil)
        fixture.organizer.toggle()
        #expect(!fixture.organizer.isExpanded)
        fixture.organizer.stop()
    }

    @Test func anArrowTurnedOffWithNoFrameImmediatelyReportsIssueInsteadOfQueueingCollapse() {
        let fixture = OrganizerFixture()
        var opened = 0
        fixture.organizer.onShowSettings = { opened += 1 }
        fixture.organizer.configure(enabled: true, settings: settings { $0.autoHide = false })
        fixture.organizer.tick()
        // Real AppKit stops reporting a window frame when an NSStatusItem's isVisible becomes false.
        fixture.items.arrowHidden = true
        fixture.items.arrowHiddenDropsFrame = true
        fixture.organizer.toggle()
        #expect(fixture.organizer.isExpanded)
        #expect(fixture.organizer.issue == MenuBarOrganizer.arrowRemoved)
        #expect(opened == 1, "Pressing the shortcut explains why immediately instead of waiting for frames")
        fixture.items.arrowHidden = false
        fixture.items.arrowHiddenDropsFrame = false
        fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded, "No queued pending collapse fires once the arrow returns")
        #expect(fixture.organizer.issue == nil)
        fixture.organizer.stop()
    }

    @Test func aCommandDragIsNeitherResizedNorRepairedUntilMouseUp() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings())
        fixture.organizer.toggle()
        let lengths = fixture.items.lengths
        fixture.env.mouseDown = true
        fixture.items.reversed = true
        fixture.organizer.tick()
        #expect(fixture.items.lengths == lengths, "Resizing during a Command-drag fights macOS's placement")
        #expect(!fixture.organizer.isExpanded)
        fixture.env.mouseDown = false
        fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded, "An unsafe order is repaired once the drag ends")
    }

    @Test func aMenuBarWithoutFramesDoesNotForgetTheHiddenState() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings())
        fixture.organizer.toggle()
        fixture.items.framesAvailable = false
        fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded, "A hidden menu bar or Space transition is not a reversed arrangement")
        fixture.items.framesAvailable = true
        fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)
        #expect(fixture.organizer.issue == nil)
    }

    @Test func aHideAskedForWithoutFramesHappensOnceTheyAreBack() {
        let fixture = OrganizerFixture()
        var opened = 0
        fixture.organizer.onShowSettings = { opened += 1 }
        fixture.organizer.configure(enabled: true, settings: settings())
        fixture.organizer.tick()
        fixture.items.framesAvailable = false
        fixture.organizer.toggle()
        #expect(fixture.organizer.isExpanded)
        #expect(fixture.organizer.issue == nil)
        #expect(opened == 0, "A bar that is only out of sight is nothing to explain")
        fixture.items.framesAvailable = true
        fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded, "The request is kept until the bar can be judged")

        // An open settings page holds back only the hide at start, not one that was asked for.
        fixture.organizer.reveal()
        fixture.organizer.setSettingsVisible(true)
        fixture.items.framesAvailable = false
        fixture.organizer.toggle()
        fixture.items.framesAvailable = true
        fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded, "The shortcut hides while the settings page is open")
        fixture.organizer.stop()
        fixture.organizer.configure(enabled: true, settings: settings { $0.startHidden = true })
        fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded, "Switching on from the settings page does not hide at once")
        fixture.organizer.stop()
    }

    @Test func aClickThatCannotHideLeadsToTheReason() {
        let fixture = OrganizerFixture()
        var opened = 0
        fixture.organizer.onShowSettings = { opened += 1 }
        fixture.organizer.configure(enabled: true, settings: settings { $0.alwaysHiddenSection = true })
        fixture.organizer.tick()
        fixture.time = 5; fixture.items.reversed = true
        fixture.organizer.toggle()
        #expect(fixture.organizer.isExpanded)
        #expect(fixture.organizer.issue != nil)
        #expect(opened == 1, "A click that cannot hide opens the page that says why")
        #expect(fixture.items.menuState?.issue == fixture.organizer.issue, "The arrow's menu has the reason at once")
        fixture.time = 60; fixture.organizer.tick()
        #expect(opened == 1, "Auto-hide that cannot hide opens nothing")
        fixture.items.reversed = false; fixture.organizer.tick()
        #expect(fixture.items.menuState?.issue == nil)
        fixture.time = 62; fixture.organizer.toggle()
        #expect(!fixture.organizer.isExpanded)
        #expect(opened == 1)
        fixture.organizer.stop()
    }
}

@MainActor
@Suite struct AlwaysHiddenSectionTests {
    @Test func theSectionStaysHiddenOnAnOrdinaryShowAndArrangingOpensBoth() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings { $0.alwaysHiddenSection = true })
        #expect(fixture.items.lengths[.permanentDivider] == 18, "Restored geometry is validated first")
        fixture.organizer.tick()
        #expect(fixture.items.lengths[.permanentDivider]! > 1000)
        fixture.organizer.toggle(); fixture.organizer.reveal()
        #expect(fixture.items.lengths[.divider] == 18)
        #expect(fixture.items.lengths[.permanentDivider]! > 1000)
        fixture.organizer.setEditingArrangement(true)
        #expect(fixture.items.lengths[.permanentDivider] == 18)
        fixture.time = 100; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded, "Arranging pauses auto-hide")
        fixture.organizer.setEditingArrangement(false)
        #expect(fixture.items.lengths[.permanentDivider]! > 1000)
        fixture.organizer.stop()
    }

    @Test func switchingTheSectionOnShowsEverythingToPlaceTheNewDivider() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings())
        fixture.organizer.tick(); fixture.organizer.toggle()
        fixture.organizer.configure(enabled: true, settings: settings { $0.alwaysHiddenSection = true })
        #expect(fixture.organizer.isEditingArrangement)
        #expect(fixture.organizer.isExpanded)
        #expect(fixture.items.active == [.toggle, .divider, .permanentDivider])
        fixture.organizer.configure(enabled: true, settings: settings())
        #expect(fixture.items.active == [.toggle, .divider])
        #expect(fixture.items.removedLengths[.permanentDivider] == 18, "Taken out at its compact width")
        fixture.organizer.stop()
    }

    @Test func theArrowEndsArrangingAndHidesBothSections() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings { $0.alwaysHiddenSection = true })
        fixture.organizer.tick()
        fixture.time = 5; fixture.organizer.setEditingArrangement(true)
        #expect(fixture.items.lengths[.permanentDivider] == 18)
        fixture.time = 10; fixture.items.delaysLayout = true
        fixture.organizer.toggle()
        #expect(!fixture.organizer.isEditingArrangement)
        #expect(!fixture.organizer.isExpanded)
        #expect(fixture.items.lengths[.divider] == 2880)
        #expect(fixture.items.lengths[.permanentDivider] == 2880)
        #expect(fixture.items.menuState == OrganizerMenuState(expanded: false, arranging: false, autoHide: true))
        fixture.items.settleLayout(); fixture.items.delaysLayout = false
        fixture.time = 12; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)

        // A held mouse button keeps the icons shown; arranging still ends.
        fixture.organizer.setEditingArrangement(true)
        fixture.env.mouseDown = true
        fixture.organizer.toggle()
        #expect(!fixture.organizer.isEditingArrangement)
        #expect(fixture.organizer.isExpanded)
        #expect(fixture.items.lengths[.divider] == 18)
        fixture.organizer.stop()
    }

    @Test func aProblemShowsTheSectionOnlyWhileItLasts() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings { $0.alwaysHiddenSection = true; $0.autoHideSeconds = 5 })
        fixture.organizer.tick()
        fixture.items.reversed = true
        fixture.time = 2; fixture.organizer.tick()
        #expect(fixture.organizer.issue != nil)
        #expect(fixture.items.lengths[.permanentDivider] == 18, "Everything is shown while the arrow is unsafe")
        fixture.items.reversed = false
        fixture.time = 3; fixture.organizer.tick()
        #expect(fixture.organizer.issue == nil)
        #expect(fixture.items.lengths[.permanentDivider]! > 1000)
        fixture.time = 6.9; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        fixture.time = 7; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded, "Auto-hide counts from the last moment the problem was seen")
        fixture.organizer.stop()
    }

    @Test func changingSettingsNeverHidesAnUnsafeDoubleDivider() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings { $0.alwaysHiddenSection = true })
        fixture.items.reversed = true
        fixture.organizer.configure(enabled: true, settings: settings { $0.alwaysHiddenSection = true; $0.autoHide = false })
        #expect(fixture.items.lengths[.permanentDivider] == 18)
        #expect(fixture.organizer.isExpanded)
    }

    @Test func startHiddenHidesBothSectionsWhileTheSecondDividerIsSettling() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true,
                                    settings: settings { $0.alwaysHiddenSection = true; $0.startHidden = true; $0.autoHide = false })
        #expect(fixture.items.lengths[.permanentDivider] == 18, "Validate restored geometry first")
        fixture.items.delaysLayout = true
        fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded, "Both sections collapse in one resize")
        #expect(fixture.items.lengths[.divider] == 2880)
        #expect(fixture.items.lengths[.permanentDivider] == 2880)
        fixture.time = 0.5; fixture.organizer.tick()
        fixture.items.settleLayout()
        fixture.time = 2; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)
        #expect(fixture.organizer.issue == nil)
        fixture.organizer.stop()
    }

    @Test func aDoubleDividerRightOfTheSingleDividerKeepsEverythingShown() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings { $0.alwaysHiddenSection = true })
        fixture.items.permanentReversed = true
        fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        #expect(fixture.organizer.issue?.contains("double divider") == true)
        #expect(fixture.items.lengths[.permanentDivider] == 18)
        fixture.items.permanentReversed = false
        fixture.time = 2; fixture.organizer.tick()
        #expect(fixture.organizer.issue == nil)
        #expect(fixture.items.lengths[.permanentDivider] == 2880)
        fixture.organizer.stop()
    }

    @Test func exitingArrangingOnAutoHiddenBarOrSettlingSpacerDoesNotGetStuck() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings { $0.alwaysHiddenSection = true; $0.autoHide = false })
        fixture.organizer.tick()

        // 1. Auto-hidden bar (no frames): exiting arranging must not get stuck or publish a spurious issue.
        fixture.time = 5
        fixture.organizer.setEditingArrangement(true)
        #expect(fixture.organizer.isEditingArrangement)
        fixture.time = 7
        fixture.items.framesAvailable = false
        fixture.organizer.setEditingArrangement(false)
        #expect(!fixture.organizer.isEditingArrangement, "Exiting arranging on an auto-hidden bar must not get stuck")
        #expect(fixture.organizer.issue == nil)
        #expect(fixture.organizer.scheduledTickInterval == 0.5, "Validation stays due until frames return")
        #expect(fixture.items.lengths[.permanentDivider] == 18, "Permanent divider stays safe until validated")
        // Once frames return, tick validates and collapses the permanent divider.
        fixture.items.framesAvailable = true
        fixture.time = 8
        fixture.organizer.tick()
        #expect(fixture.organizer.issue == nil)
        #expect(fixture.items.lengths[.permanentDivider] == 2880)

        // 2. Settling spacer (now < layoutSettlesAt): immediate Done after Arrange must not get stuck.
        fixture.items.delaysLayout = true
        fixture.time = 10
        fixture.organizer.setEditingArrangement(true)
        #expect(fixture.organizer.isEditingArrangement)
        // layoutSettlesAt is now 11; call Done immediately at t=10 while frames are still unsettled.
        fixture.items.permanentReversed = true
        fixture.organizer.setEditingArrangement(false)
        #expect(!fixture.organizer.isEditingArrangement, "Must not block exit while spacer is still settling")
        #expect(fixture.organizer.issue == nil)
        #expect(fixture.organizer.scheduledTickInterval == 0.5)
        // Once settled and still reversed, tick() surfaces the real arrangement issue.
        fixture.items.settleLayout(); fixture.items.delaysLayout = false
        fixture.time = 12
        fixture.organizer.tick()
        #expect(fixture.organizer.issue?.contains("double divider") == true)
        fixture.organizer.stop()
    }

    @Test func collapsedBarDoesNotRequirePermanentDividerFrameForHoverOrChecks() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true,
                                    settings: settings { $0.alwaysHiddenSection = true; $0.showOnHover = true; $0.autoHide = false })
        fixture.organizer.tick()
        fixture.time = 2
        fixture.organizer.toggle()
        #expect(!fixture.organizer.isExpanded)

        // Simulate macOS dropping the pushed-off-screen permanent divider's frame while collapsed.
        fixture.items.permanentDividerDropsFrame = true
        fixture.time = 4; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)
        #expect(fixture.organizer.issue == nil)

        // Hover-to-reveal still works even without a permanent divider frame while collapsed.
        fixture.env.pointerInMenuBar = true
        fixture.time = 5; fixture.organizer.tick()
        fixture.time = 5.6; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded, "Hover must still reveal when permanentDivider has no frame while collapsed")

        // Re-collapse and test a bogus/repositioned permanent divider frame while collapsed is ignored until expanded.
        fixture.env.pointerInMenuBar = false
        fixture.items.permanentDividerDropsFrame = false
        fixture.time = 7; fixture.organizer.toggle()
        #expect(!fixture.organizer.isExpanded)
        fixture.items.permanentReversed = true
        fixture.time = 9; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded, "Collapsed bar skips permanentDivider frame check")
        #expect(fixture.organizer.issue == nil)

        // Once expanded, the reversed permanent divider IS caught.
        fixture.organizer.reveal()
        fixture.time = 11; fixture.organizer.tick()
        #expect(fixture.organizer.issue?.contains("double divider") == true)
        fixture.organizer.stop()
    }
}

@MainActor
@Suite struct AutoHideTimingTests {
    @Test func hidesAfterTheDelayOnTheInjectedClock() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings { $0.autoHideSeconds = 5 })
        fixture.time = 4.9; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        fixture.time = 5; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)
        // Shown again by the arrow, the delay counts from the click.
        fixture.time = 20; fixture.organizer.toggle()
        fixture.time = 24.9; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        fixture.time = 25; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)
        fixture.organizer.stop()
    }

    @Test func autoHideOffKeepsTheIconsShown() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings { $0.autoHide = false })
        fixture.time = 10_000; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        fixture.organizer.stop()
    }

    @Test func pointerDragAndSettingsDeferThenTheFullDelayRuns() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings { $0.autoHideSeconds = 5 })
        fixture.time = 6; fixture.env.pointerInMenuBar = true; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        fixture.env.pointerInMenuBar = false; fixture.env.mouseDown = true
        fixture.time = 12; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        fixture.env.mouseDown = false; fixture.organizer.setSettingsVisible(true)
        fixture.time = 20; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        fixture.organizer.setSettingsVisible(false)
        fixture.time = 24; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        fixture.time = 25; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)
        fixture.organizer.stop()
    }

    @Test func anOpenMenuDefersAutoHideAndItsSwitchGoesThroughTheSettings() {
        let fixture = OrganizerFixture()
        var stored = settings { $0.autoHideSeconds = 5 }
        fixture.organizer.onSettingsChange = { value in
            stored = value
            fixture.organizer.configure(enabled: true, settings: value)
        }
        fixture.organizer.configure(enabled: true, settings: stored)
        fixture.items.menuAction?(.tracking(true))
        fixture.time = 20; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        fixture.items.menuAction?(.tracking(false))
        fixture.time = 24; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        fixture.time = 25; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)
        fixture.items.menuAction?(.autoHide)
        #expect(!stored.autoHide)
        #expect(fixture.items.menuState?.autoHide == false)
        fixture.organizer.stop()
    }

    @Test func hoverNeedsHalfASecondOfDwell() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings { $0.showOnHover = true; $0.startHidden = true })
        fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)
        fixture.env.pointerInMenuBar = true; fixture.organizer.tick()
        fixture.time = 0.4; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)
        // Leaving resets the dwell timer.
        fixture.env.pointerInMenuBar = false; fixture.organizer.tick()
        fixture.time = 1.0; fixture.env.pointerInMenuBar = true; fixture.organizer.tick()
        fixture.time = 1.4; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)
        fixture.time = 1.5; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        fixture.organizer.stop()
    }

    @Test func startHiddenWaitsUntilThePointerHasLeftTheMenuBar() {
        let fixture = OrganizerFixture()
        fixture.env.pointerInMenuBar = true
        fixture.organizer.configure(enabled: true, settings: settings { $0.startHidden = true; $0.autoHide = false })
        fixture.organizer.tick(); fixture.time = 3; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        #expect(fixture.organizer.scheduledTickInterval == 0.5)
        fixture.env.pointerInMenuBar = false; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)
        fixture.time = 4; fixture.organizer.tick()
        #expect(fixture.organizer.scheduledTickInterval == 2)
        fixture.organizer.stop()
    }

    @Test func theTimerLooksTwiceASecondOnlyWhileSomethingWaits() {
        let fixture = OrganizerFixture()
        let organizer = fixture.organizer
        #expect(organizer.scheduledTickInterval == nil, "No helpers, no timer")
        var value = settings { $0.autoHideSeconds = 5 }
        organizer.configure(enabled: true, settings: value)
        #expect(organizer.scheduledTickInterval == 0.5, "The order macOS restored is validated without delay")
        organizer.tick()
        #expect(organizer.scheduledTickInterval == 0.5, "Shown icons wait for the auto-hide delay")
        fixture.time = 5; organizer.tick()
        #expect(!organizer.isExpanded)
        #expect(organizer.scheduledTickInterval == 0.5, "The spacer's new width gets its second to settle")
        fixture.time = 6; organizer.tick()
        #expect(organizer.scheduledTickInterval == 2, "Hidden icons leave only the arrangement to check")

        value.autoHide = false
        organizer.configure(enabled: true, settings: value)
        organizer.tick()
        #expect(organizer.scheduledTickInterval == 2)
        fixture.items.reversed = true; organizer.tick()
        #expect(organizer.scheduledTickInterval == 0.5, "A problem is rechecked until it is gone")
        fixture.items.reversed = false; fixture.time = 8; organizer.tick()
        fixture.time = 9; organizer.tick()
        #expect(organizer.scheduledTickInterval == 2)
        fixture.env.competingOrganizer = "Ice"; organizer.tick()
        #expect(organizer.scheduledTickInterval == nil, "Removed helpers need no timer")
        fixture.env.competingOrganizer = nil
        organizer.stop()
        #expect(organizer.scheduledTickInterval == nil)
    }
}

@MainActor
@Suite struct LifecycleTests {
    @Test func configuringTwiceInstallsOnceAndStopReleasesEverything() {
        let fixture = OrganizerFixture()
        let value = settings { $0.alwaysHiddenSection = true }
        fixture.organizer.configure(enabled: true, settings: value)
        fixture.organizer.configure(enabled: true, settings: value)
        #expect(fixture.items.created == [.toggle, .divider, .permanentDivider])
        fixture.organizer.tick()
        fixture.organizer.stop()
        #expect(fixture.items.active.isEmpty)
        #expect(!fixture.organizer.isEnabled)
        fixture.time = 1000; fixture.organizer.tick()
        #expect(fixture.items.active.isEmpty, "A late tick must not recreate items")
        fixture.organizer.screensChanged()
        #expect(fixture.organizer.scheduledTickInterval == nil, "A late display change starts nothing")
        fixture.organizer.configure(enabled: true, settings: value)
        #expect(fixture.items.active.count == 3)
        fixture.organizer.configure(enabled: false, settings: value)
        #expect(fixture.items.active.isEmpty, "Configuring off is a stop")
    }

    @Test func helpersLeaveAtTheirCompactWidthWhenStoppedOrReleasedWhileHidden() {
        let fixture = OrganizerFixture()
        let value = settings { $0.startHidden = true }
        for released in [false, true] {
            fixture.items.removedLengths = [:]
            var organizer: MenuBarOrganizer? = fixture.makeOrganizer()
            organizer?.configure(enabled: true, settings: value)
            organizer?.tick()
            #expect(organizer?.isExpanded == false)
            #expect(fixture.items.lengths[.divider] == 2880)
            if released { organizer = nil } else { organizer?.stop() }
            #expect(fixture.items.active.isEmpty)
            // A helper taken out wide would leave the icons pushed away and its saved place off by that width.
            #expect(fixture.items.removedLengths == [.toggle: 24, .divider: 18], released ? "Released" : "Stopped")
        }
    }

    @Test func stoppingRestoresPaddedCompactWidthsEvenWhenConfiguredDuringMouseDown() {
        let fixture = OrganizerFixture()
        fixture.env.statusItemPadding = 16
        fixture.items.padding = 16
        fixture.env.mouseDown = true
        fixture.organizer.configure(enabled: true, settings: settings())
        fixture.organizer.stop()
        #expect(fixture.items.removedLengths == [.toggle: 12, .divider: 8])
    }

    @Test func oneMenuActionServesTheOrganizerForItsWholeLife() {
        let fixture = OrganizerFixture()
        var opened = 0
        fixture.organizer.onShowSettings = { opened += 1 }
        fixture.organizer.configure(enabled: true, settings: settings())
        fixture.organizer.stop()
        fixture.organizer.configure(enabled: true, settings: settings())
        #expect(fixture.items.menuActionsSet == 1)
        fixture.items.menuAction?(.settings)
        #expect(opened == 1)
        fixture.items.menuAction?(.toggle)
        #expect(!fixture.organizer.isExpanded)
        fixture.items.menuAction?(.arrange)
        #expect(fixture.organizer.isEditingArrangement)
        fixture.organizer.toggle()
        #expect(!fixture.organizer.isEditingArrangement, "The arrow ends arranging by hiding")
        #expect(!fixture.organizer.isExpanded)
        fixture.organizer.stop()
    }

    @Test func settingsReportedHiddenTwiceEndNoArrangementStartedFromTheArrow() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings())
        fixture.items.menuAction?(.arrange)
        fixture.organizer.setSettingsVisible(false)
        #expect(fixture.organizer.isEditingArrangement, "Opening Settings must not end arranging")
        fixture.organizer.setSettingsVisible(true); fixture.organizer.setSettingsVisible(true)
        fixture.organizer.setSettingsVisible(false)
        #expect(!fixture.organizer.isEditingArrangement, "Leaving the page that was showing ends arranging")
        fixture.organizer.stop()
    }

    @Test func displaysChangingResizeTheSpacerAndANotchOverTheArrowRecovers() {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings())
        fixture.organizer.toggle()
        #expect(fixture.items.lengths[.divider] == 2880)
        fixture.env.screens.append(MenuBarScreen(frame: CGRect(x: -4000, y: 0, width: 4000, height: 2000), menuRegions: []))
        fixture.items.framesAvailable = false
        fixture.organizer.screensChanged()
        #expect(fixture.organizer.scheduledTickInterval == 0.5, "A wider display is looked at soon")
        #expect(fixture.items.lengths[.divider] == 2880, "Frames of the old arrangement are not judged")
        fixture.items.framesAvailable = true
        fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded)
        #expect(fixture.items.lengths[.divider] == 8000)
        // A notched display: the arrow at x 1276...1300 falls in the notch.
        fixture.env.screens[0].menuRegions = [CGRect(x: 0, y: 876, width: 1100, height: 24),
                                              CGRect(x: 1350, y: 876, width: 90, height: 24)]
        fixture.time = 2; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded)
        #expect(fixture.organizer.issue != nil)
        #expect(fixture.items.lengths[.divider] == 18)
        fixture.organizer.stop()
    }

    @Test func anotherOrganizerOrAnUnsupportedMacOSNeverInstalls() {
        let fixture = OrganizerFixture()
        fixture.env.competingOrganizer = "Hidden Bar"
        fixture.organizer.configure(enabled: true, settings: settings())
        #expect(fixture.items.created.isEmpty)
        #expect(fixture.organizer.isEnabled, "The requested state is kept so Retry works")
        #expect(fixture.organizer.menuNotice == "Hidden Bar is running. Quit it to use Frog's hidden bar.")
        fixture.env.competingOrganizer = nil
        fixture.organizer.configure(enabled: true, settings: settings())
        #expect(fixture.organizer.isInstalled)
        #expect(fixture.organizer.menuNotice == nil)
        fixture.organizer.toggle()
        fixture.env.supportsLengthTechnique = false; fixture.organizer.tick()
        #expect(fixture.items.active.isEmpty)
        #expect(fixture.items.removedLengths[.divider] == 18, "Hidden icons come back when the helpers go")
        #expect(fixture.organizer.issue != nil)
        fixture.organizer.stop()
        #expect(fixture.organizer.menuNotice == nil, "Switched off is not a failure to explain")
    }

    @Test func theOrganizerStartsByItselfOnceTheOtherOneQuits() {
        let fixture = OrganizerFixture()
        fixture.env.competingOrganizer = "Hidden Bar"
        fixture.organizer.configure(enabled: true, settings: settings())
        #expect(!fixture.organizer.isInstalled)
        fixture.applications.changed?()
        #expect(fixture.items.created.isEmpty, "Another app quitting changes nothing")
        fixture.env.competingOrganizer = nil
        fixture.applications.changed?()
        #expect(fixture.organizer.isInstalled)
        #expect(fixture.organizer.issue == nil)
        #expect(fixture.applications.changed == nil, "Nothing is left to wait for")
        fixture.organizer.stop()
    }

    @Test func aSwitchedOffOrganizerNeverStartsWhenTheOtherOneQuits() {
        let fixture = OrganizerFixture()
        fixture.env.competingOrganizer = "Ice"
        fixture.organizer.configure(enabled: true, settings: settings())
        let late = fixture.applications.changed
        #expect(late != nil)
        fixture.organizer.stop()
        #expect(fixture.applications.changed == nil, "Switching off ends the wait")
        fixture.env.competingOrganizer = nil
        late?()
        #expect(fixture.items.created.isEmpty, "A change already on its way installs nothing")
    }
}

@MainActor
@Suite struct NativeMenuTests {
    @Test func theArrowsMenuOffersShowArrangeAutoHideAndSettings() throws {
        _ = NSApplication.shared
        let adapter = NativeHelperStatusItems()
        var chosen: [OrganizerMenuAction] = []
        adapter.setMenuAction { chosen.append($0) }
        adapter.updateMenu(OrganizerMenuState(expanded: false, arranging: false, autoHide: true))
        let separators = adapter.contextMenu.items.filter(\.isSeparatorItem)
        #expect(separators.isEmpty, "Frog's menus have no lines")
        #expect(adapter.contextMenu.items.map(\.title)
                == ["Show hidden icons", "Show all & arrange…", "Automatically hide icons", "Hidden bar settings…"])
        let autoHide = try #require(adapter.contextMenu.items.first { $0.title == "Automatically hide icons" })
        #expect(autoHide.state == .on)
        #expect(NSApp.sendAction(try #require(autoHide.action), to: autoHide.target, from: autoHide))
        let settingsItem = try #require(adapter.contextMenu.items.last)
        #expect(NSApp.sendAction(try #require(settingsItem.action), to: settingsItem.target, from: settingsItem))
        #expect(chosen == [.autoHide, .settings])
        adapter.updateMenu(OrganizerMenuState(expanded: true, arranging: true, autoHide: false))
        #expect(adapter.contextMenu.items[0].title == "Hide menu bar icons")
        #expect(adapter.contextMenu.items[1].title == "Done arranging")
        #expect(adapter.contextMenu.items[2].state == .off)
    }

    @Test func whileAProblemLastsTheMenuStartsWithTheReason() {
        _ = NSApplication.shared
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: settings())
        fixture.items.reversed = true; fixture.organizer.tick()
        let issue = fixture.organizer.issue ?? ""
        fixture.organizer.stop()
        let adapter = NativeHelperStatusItems()
        adapter.updateMenu(OrganizerMenuState(expanded: true, arranging: false, autoHide: true, issue: issue))
        let reason = Array(adapter.contextMenu.items.prefix { !$0.isEnabled })
        #expect(reason.count == 2, "A menu doesn't wrap, so each sentence gets its own line")
        #expect(reason.map(\.title).joined(separator: " ") == issue)
        #expect(NativeHelperStatusItems.arrowToolTip(expanded: true, issue: issue) == issue)
        #expect(NativeHelperStatusItems.arrowToolTip(expanded: false, issue: nil)
                == "Show hidden icons. Right-click for options; Option-click to arrange all icons.")
    }

    @Test func theDividerMarkSitsAtTheTrailingEdgeAndTakesNoClicks() {
        let button = NSButton(frame: CGRect(x: 0, y: 0, width: 8, height: 22))
        let single = HelperDividerView(button: button, isDouble: false, width: 8)
        #expect(single.frame == CGRect(x: 0, y: 0, width: 8, height: 22))
        #expect(single.lineOrigins == [4])
        #expect(HelperDividerView(button: button, isDouble: true, width: 8).lineOrigins == [2, 6])
        let wide = NSButton(frame: CGRect(x: 0, y: 0, width: 18, height: 22))
        let mark = HelperDividerView(button: wide, isDouble: false)
        wide.frame.size.width = 5000
        #expect(mark.frame.maxX == 5000, "Inflated, the mark stays next to the arrow")
        #expect(mark.hitTest(NSPoint(x: 4990, y: 10)) == nil)
        #expect(HelperMarks.arrowImage(expanded: true).isTemplate)
    }
}
