import AppKit
import FrogAccessibility
import Testing
@testable import HiddenBarFeature

@Suite struct PreviewLayoutTests {
    @Test func itemsPackAgainstTheTrailingEdgeWithEvenSpacing() {
        let placement = PreviewLayout.pack(widths: [16, 16, 60], available: 300, spacing: 10, leadingReserve: 40)
        #expect(placement.origins == [188, 214, 240])
        #expect(placement.omitted == 0)
    }

    @Test func whatRunsIntoTheLeadingReserveIsLeftOutFromTheLeft() {
        let placement = PreviewLayout.pack(widths: [20, 20, 20, 20], available: 100, spacing: 10, leadingReserve: 30)
        // 80...100, 50...70, then 20 would start left of the reserve: it and everything before it are left out.
        #expect(placement.origins == [nil, nil, 50, 80])
        #expect(placement.omitted == 2)
    }

    @Test func nothingFitsInATinyBar() {
        let placement = PreviewLayout.pack(widths: [20], available: 10, spacing: 4, leadingReserve: 0)
        #expect(placement.origins == [nil])
        #expect(PreviewLayout.pack(widths: [], available: 100, spacing: 4, leadingReserve: 0).origins.isEmpty)
    }

    @Test func eachSectionsNameIsCentredUnderItsItemsThatFit() throws {
        let sections: [PreviewSection?] = [.alwaysHidden, nil, .hidden, .hidden, nil, .shown]
        let widths: [CGFloat] = [16, 8, 16, 16, 4, 16]
        let placement = PreviewLayout.pack(widths: widths, available: 200, spacing: 10, leadingReserve: 0)
        let centres = PreviewLayout.sectionCentres(sections: sections, widths: widths, placement: placement)
        let hiddenStart = try #require(placement.origins[2]), hiddenEnd = try #require(placement.origins[3]) + 16
        #expect(centres[.hidden] == (hiddenStart + hiddenEnd) / 2)
        #expect(centres[.alwaysHidden] == placement.origins[0]! + 8)
        let cramped = PreviewLayout.pack(widths: widths, available: 60, spacing: 10, leadingReserve: 0)
        let none = PreviewLayout.sectionCentres(sections: sections, widths: widths, placement: cramped)
        #expect(none[.alwaysHidden] == nil, "A section left out gets no name")
    }
}

@Suite struct ArrangementTests {
    private func entry(_ name: String, x: CGFloat, width: CGFloat = 20) -> MenuBarEntry {
        MenuBarEntry(id: name, pid: 1, appName: name, frame: CGRect(x: x, y: 0, width: width, height: 24))
    }

    private func names(_ elements: [PreviewElement]) -> [String] {
        elements.map { element in
            switch element {
            case .entry(let entry, let section): "\(entry.appName):\(section.rawValue)"
            case .frogItem(let index, let section): "frog\(index):\(section.rawValue)"
            case .divider: "|"
            case .doubleDivider: "||"
            case .arrow: ">"
            }
        }
    }

    @Test func shownBarPutsItemsInTheirSectionsInBarOrder() {
        // Revealed: always hidden | double divider | hidden | divider | arrow | shown.
        let elements = MenuBarArrangement.elements(
            entries: [entry("clock", x: 1350, width: 80), entry("dropbox", x: 900), entry("vpn", x: 1000), entry("old", x: 700),
                      entry("wifi", x: 1300)],
            frogItems: [CGRect(x: 1200, y: 0, width: 30, height: 24)],
            arrow: CGRect(x: 1250, y: 0, width: 24, height: 24), divider: CGRect(x: 1100, y: 0, width: 18, height: 24),
            permanent: CGRect(x: 800, y: 0, width: 18, height: 24))
        #expect(names(elements) == ["old:alwaysHidden", "||", "dropbox:hidden", "vpn:hidden", "|", "frog0:shown", ">",
                                    "wifi:shown", "clock:shown"])
    }

    @Test func anInflatedDividerStandsAtItsTrailingEdge() {
        // Hidden: the divider's window reaches far left; the hidden items sit somewhere off to the left of its mark.
        let elements = MenuBarArrangement.elements(
            entries: [entry("dropbox", x: -1500), entry("vpn", x: -1480), entry("wifi", x: 1300)],
            arrow: CGRect(x: 1250, y: 0, width: 24, height: 24), divider: CGRect(x: -1632, y: 0, width: 2880, height: 24),
            permanent: nil)
        #expect(names(elements) == ["dropbox:hidden", "vpn:hidden", "|", ">", "wifi:shown"])
    }

    @Test func withoutHelpersEverythingIsShownAndZeroWidthItemsAreLeftOut() {
        let elements = MenuBarArrangement.elements(entries: [entry("a", x: 10), entry("gone", x: 5, width: 0)],
                                                   arrow: nil, divider: nil, permanent: nil)
        #expect(names(elements) == ["a:shown"])
    }

    @Test func itemsAtOnePlaceKeepTheirReportedOrder() {
        let elements = MenuBarArrangement.elements(entries: [entry("first", x: -5000), entry("second", x: -5000)],
                                                   arrow: nil, divider: CGRect(x: 0, y: 0, width: 18, height: 24), permanent: nil)
        #expect(names(elements) == ["first:hidden", "second:hidden", "|"])
    }

    @Test func theSamplePictureFollowsTheAlwaysHiddenSetting() {
        let plain = MenuBarArrangement.sample(alwaysHidden: false)
        #expect(!plain.contains(.doubleDivider))
        #expect(plain.contains(.divider) && plain.contains(.arrow))
        let both = MenuBarArrangement.sample(alwaysHidden: true)
        #expect(both.first?.section == .alwaysHidden)
        #expect(both.contains(.doubleDivider))
        #expect(both.compactMap(\.section).contains(.hidden))
    }
}

@Suite struct ScannerTests {
    @MainActor @Test func scansOffTheMainThreadAndExtractsEntries() async {
        let ax = FakeAccessibilityService()
        ax.setApp(10, config: .init(items: [
            .init(frame: CGRect(x: 1300, y: 0, width: 22, height: 24), identifier: "com.apple.menuextra.wifi", description: "Wi-Fi"),
            .init(frame: CGRect(x: 1340, y: 0, width: 80, height: 24), identifier: "com.apple.menuextra.clock", title: "Sat 13:40"),
            .init(frame: CGRect(x: 1200, y: 0, width: 0, height: 24), identifier: "zero-width"),
            .init(frame: nil, identifier: "no-frame"),
        ]))
        ax.setApp(20, config: .init(items: [
            .init(frame: CGRect(x: 900, y: 0, width: 24, height: 24), description: "", title: "Dropbox"),
        ]))
        let scanner = MenuBarScanner(accessibility: ax)
        let entries = await scanner.scan([
            .init(pid: 20, bundleID: "com.dropbox.client", name: "Dropbox"),
            .init(pid: 10, bundleID: "com.apple.controlcenter", name: "Control Center"),
        ])
        #expect(!ax.sawMainThread, "AX reads never run on the main thread")
        #expect(ax.queriedPIDs == [10, 20], "System menu-bar owners are scanned first")
        #expect(entries.count == 3)
        #expect(entries[0].identifier == "com.apple.menuextra.wifi")
        #expect(entries[0].label == "Wi-Fi")
        #expect(entries[1].isClock)
        #expect(entries[1].label == "Sat 13:40")
        #expect(entries[2].appName == "Dropbox")
        #expect(entries[2].label == "Dropbox", "Empty description falls back to title")
    }

    @Test func untrustedReturnsEmptyWithoutQueryingAnyApp() async {
        let ax = FakeAccessibilityService()
        ax.isTrusted = false
        ax.setApp(10, config: .init(items: [.init(frame: CGRect(x: 1000, y: 0, width: 20, height: 24))]))
        let entries = await MenuBarScanner(accessibility: ax).scan([.init(pid: 10, bundleID: nil, name: "App")])
        #expect(entries.isEmpty)
        #expect(ax.queriedPIDs.isEmpty)
    }

    @Test func unresponsiveAppsGoLastAndTimeoutsAbortTheirRemainingChildren() async {
        let ax = FakeAccessibilityService()
        ax.setApp(1, config: .init(items: [.init(frame: CGRect(x: 100, y: 0, width: 20, height: 24))], unresponsive: true))
        ax.setApp(2, config: .init(items: [
            .init(frame: CGRect(x: 200, y: 0, width: 20, height: 24), attributeError: .timedOut(pid: 2)),
            .init(frame: CGRect(x: 240, y: 0, width: 20, height: 24)),
        ]))
        ax.setApp(3, config: .init(items: [.init(frame: CGRect(x: 300, y: 0, width: 20, height: 24), title: "Healthy")]))
        let entries = await MenuBarScanner(accessibility: ax).scan([
            .init(pid: 1, bundleID: nil, name: "Hung"),
            .init(pid: 2, bundleID: nil, name: "Stalling"),
            .init(pid: 3, bundleID: nil, name: "Healthy"),
        ])
        #expect(ax.queriedPIDs == [2, 3, 1], "Responsive apps go before unresponsive ones")
        #expect(entries.map(\.appName) == ["Healthy"])
        #expect(ax.queriedChildren == 2, "The second child of the stalling app is not queried after the timeout")
    }

    @Test func notTrustedErrorStopsTheWholeScan() async {
        let ax = FakeAccessibilityService()
        ax.setApp(1, config: .init(error: .notTrusted))
        ax.setApp(2, config: .init(items: [.init(frame: CGRect(x: 300, y: 0, width: 20, height: 24))]))
        let entries = await MenuBarScanner(accessibility: ax).scan([
            .init(pid: 1, bundleID: nil, name: "First"),
            .init(pid: 2, bundleID: nil, name: "Second"),
        ])
        #expect(entries.isEmpty)
        #expect(ax.queriedPIDs == [1], "Revoked permission stops scanning immediately")
    }

    @Test func deadlineBoundsASlowScan() async {
        let ax = FakeAccessibilityService()
        ax.setApp(1, config: .init(items: [.init(frame: CGRect(x: 100, y: 0, width: 20, height: 24), title: "Fast")]))
        ax.setApp(2, config: .init(items: [.init(frame: CGRect(x: 200, y: 0, width: 20, height: 24), title: "Slow")], delay: .milliseconds(60)))
        ax.setApp(3, config: .init(items: [.init(frame: CGRect(x: 300, y: 0, width: 20, height: 24), title: "Skipped")]))
        let entries = await MenuBarScanner(accessibility: ax).scan([
            .init(pid: 1, bundleID: nil, name: "Fast"),
            .init(pid: 2, bundleID: nil, name: "Slow"),
            .init(pid: 3, bundleID: nil, name: "Skipped"),
        ], deadline: .milliseconds(40))
        #expect(ax.queriedPIDs == [1, 2], "The scan stops once its deadline has passed and skips later apps")
        #expect(entries.map(\.appName) == ["Fast"], "A slow app past the deadline does not keep querying its children")
    }

    @Test func cancellationStopsScanning() async {
        let ax = FakeAccessibilityService()
        ax.setApp(1, config: .init(items: [.init(frame: CGRect(x: 100, y: 0, width: 20, height: 24))], delay: .milliseconds(80)))
        ax.setApp(2, config: .init(items: [.init(frame: CGRect(x: 200, y: 0, width: 20, height: 24))]))
        let scanner = MenuBarScanner(accessibility: ax)
        let task = Task {
            await scanner.scan([
                .init(pid: 1, bundleID: nil, name: "First"),
                .init(pid: 2, bundleID: nil, name: "Second"),
            ])
        }
        try? await Task.sleep(for: .milliseconds(20))
        task.cancel()
        _ = await task.value
        #expect(ax.queriedPIDs == [1])
    }
}

@MainActor
@Suite struct PreviewModelTests {
    @Test func refreshCombinesFakeAXFrogItemsAndHelpersAndFallsBackWhenEmpty() async {
        let fixture = OrganizerFixture()
        fixture.organizer.configure(enabled: true, settings: HiddenBarSettings())
        let ax = FakeAccessibilityService()
        ax.setApp(10, config: .init(items: [
            .init(frame: CGRect(x: 1000, y: 0, width: 24, height: 24), title: "VPN"),
            .init(frame: CGRect(x: 1350, y: 0, width: 22, height: 24), identifier: "com.apple.menuextra.wifi"),
        ]))
        let frogIcon = NSImage(size: NSSize(width: 22, height: 18))
        let model = HiddenBarModel(
            accessibility: ax,
            runningApps: { [.init(pid: 10, bundleID: "com.apple.controlcenter", name: "Control Center")] },
            frogStatusItems: { _ in [(frame: CGRect(x: 1310, y: 876, width: 22, height: 24), image: frogIcon)] }
        )
        model.attach(fixture.organizer)
        await model.refreshPreview()

        let elements = try! #require(model.liveElements)
        #expect(model.frogItemImages.count == 1)
        #expect(elements.contains(.divider))
        #expect(elements.contains(.arrow))
        #expect(elements.contains { if case .entry(let e, .hidden) = $0 { e.label == "VPN" } else { false } })
        #expect(elements.contains { if case .entry(let e, .shown) = $0 { e.identifier == "com.apple.menuextra.wifi" } else { false } })
        #expect(elements.contains { if case .frogItem(index: 0, .shown) = $0 { true } else { false } })

        // Untrusted AX clears back to sample fallback and drops snapshots.
        ax.isTrusted = false
        await model.refreshPreview()
        #expect(model.liveElements == nil)
        #expect(model.frogItemImages.isEmpty)

        // Detaching on stop clears everything.
        ax.isTrusted = true
        await model.refreshPreview()
        #expect(model.liveElements != nil)
        model.attach(nil)
        #expect(model.liveElements == nil)
        #expect(model.frogItemImages.isEmpty)
        fixture.organizer.stop()
    }

    @Test func pageVisibilityDrivesOrganizerAndPreviewLoop() async throws {
        let fixture = OrganizerFixture()
        var settings = HiddenBarSettings()
        settings.autoHideSeconds = 5
        fixture.organizer.configure(enabled: true, settings: settings)
        let ax = FakeAccessibilityService()
        ax.setApp(10, config: .init(items: [.init(frame: CGRect(x: 1350, y: 0, width: 22, height: 24), title: "Wifi")]))
        let model = HiddenBarModel(
            accessibility: ax,
            runningApps: { [.init(pid: 10, bundleID: "com.apple.controlcenter", name: "Control Center")] },
            frogStatusItems: { _ in [] }
        )
        model.attach(fixture.organizer)

        model.setPageVisible(true)
        let deadline = ContinuousClock.now + .seconds(2)
        while model.liveElements == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.liveElements != nil, "Showing the page starts refreshing the preview")
        fixture.time = 20; fixture.organizer.tick()
        #expect(fixture.organizer.isExpanded, "Auto-hide waits while the settings page is visible")

        model.setPageVisible(false)
        fixture.time = 25; fixture.organizer.tick()
        #expect(!fixture.organizer.isExpanded, "Auto-hide resumes once the page is hidden")
        fixture.organizer.stop()
    }

    @Test func formattingHelpers() {
        #expect(HiddenBarPage.delayTitle(5) == "5 seconds")
        #expect(HiddenBarPage.delayTitle(10) == "10 seconds")
        #expect(HiddenBarPage.delayTitle(2.5) == "2.5 seconds")
        let clock = MenuBarPicture.clock(Date(timeIntervalSince1970: 1_700_000_000))
        #expect(!clock.isEmpty && !clock.contains(" at "))
    }
}
