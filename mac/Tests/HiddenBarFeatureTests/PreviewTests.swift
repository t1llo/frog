import AppKit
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

    @Test func eachSectionsNameIsCentredUnderItsItemsThatFit() {
        let sections: [PreviewSection?] = [.alwaysHidden, nil, .hidden, .hidden, nil, .shown]
        let widths: [CGFloat] = [16, 8, 16, 16, 4, 16]
        let placement = PreviewLayout.pack(widths: widths, available: 200, spacing: 10, leadingReserve: 0)
        let centres = PreviewLayout.sectionCentres(sections: sections, widths: widths, placement: placement)
        let hiddenStart = try! #require(placement.origins[2]), hiddenEnd = try! #require(placement.origins[3]) + 16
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
