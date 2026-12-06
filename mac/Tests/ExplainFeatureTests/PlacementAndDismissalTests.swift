import CoreGraphics
import Testing
@testable import ExplainFeature

struct PlacementAndDismissalTests {
    private let mainScreen = CGRect(x: 0, y: 0, width: 1440, height: 875)
    private let panelSize = CGSize(width: 360, height: 220)

    @Test func placesBelowSelectionWhenRoomExists() {
        let anchor = CGRect(x: 300, y: 600, width: 120, height: 20)
        let result = ExplainPanelPlacement.place(size: panelSize, anchor: anchor, pointer: .zero, screens: [mainScreen])
        #expect(result.above == false)
        #expect(result.frame.minX == 300)
        #expect(result.frame.maxY == anchor.minY - 8)
        #expect(result.frame.height == 220)
        #expect(mainScreen.contains(result.frame))
    }

    @Test func flipsAboveSelectionNearBottomOfScreen() {
        let anchor = CGRect(x: 300, y: 80, width: 120, height: 20)
        let result = ExplainPanelPlacement.place(size: panelSize, anchor: anchor, pointer: .zero, screens: [mainScreen])
        #expect(result.above == true)
        #expect(result.frame.minY == anchor.maxY + 8)
        #expect(mainScreen.contains(result.frame))
    }

    @Test func fallsBackToPointerWhenBoundsAreNil() {
        let pointer = CGPoint(x: 500, y: 500)
        let result = ExplainPanelPlacement.place(size: panelSize, anchor: nil, pointer: pointer, screens: [mainScreen])
        #expect(result.above == false)
        #expect(result.frame.minX == pointer.x + 12)
        #expect(result.frame.maxY == pointer.y - 12 - 8)
        #expect(mainScreen.contains(result.frame))
    }

    @Test func fallsBackToScreenCenterWhenBothBoundsAndPointerAreNil() {
        let result = ExplainPanelPlacement.place(size: panelSize, anchor: nil, pointer: nil, screens: [mainScreen])
        #expect(result.above == false)
        #expect(result.frame.minX == (mainScreen.midX - panelSize.width / 2).rounded())
        #expect(result.frame.minY == (mainScreen.midY - panelSize.height / 2).rounded())
        #expect(mainScreen.contains(result.frame))
    }

    @Test func clampsInsideScreenVisibleFrameAtEdges() {
        let nearRightEdge = CGRect(x: 1350, y: 500, width: 60, height: 18)
        let clampedRight = ExplainPanelPlacement.place(size: panelSize, anchor: nearRightEdge, pointer: .zero, screens: [mainScreen])
        #expect(clampedRight.frame.maxX <= mainScreen.maxX - 8)
        #expect(clampedRight.frame.minX >= mainScreen.minX + 8)

        let nearLeftEdge = CGRect(x: -40, y: 500, width: 30, height: 18)
        let clampedLeft = ExplainPanelPlacement.place(size: panelSize, anchor: nearLeftEdge, pointer: .zero, screens: [mainScreen])
        #expect(clampedLeft.frame.minX == mainScreen.minX + 8)
    }

    @Test func picksCorrectDisplayAcrossMultipleScreens() {
        let secondary = CGRect(x: 1440, y: 0, width: 1920, height: 1055)
        let anchor = CGRect(x: 2000, y: 700, width: 100, height: 20)
        let result = ExplainPanelPlacement.place(size: panelSize, anchor: anchor, pointer: .zero, screens: [mainScreen, secondary])
        #expect(result.screen == secondary)
        #expect(secondary.contains(result.frame))
    }

    @Test func resizeKeepsAnchoredEdgeFixed() {
        let belowAnchor = CGRect(x: 300, y: 600, width: 100, height: 20)
        let placedBelow = ExplainPanelPlacement.place(size: panelSize, anchor: belowAnchor, pointer: .zero, screens: [mainScreen])
        let grownBelow = ExplainPanelPlacement.resized(placedBelow, height: 340)
        #expect(grownBelow.frame.maxY == placedBelow.frame.maxY)
        #expect(grownBelow.frame.height == 340)

        let aboveAnchor = CGRect(x: 300, y: 80, width: 100, height: 20)
        let placedAbove = ExplainPanelPlacement.place(size: panelSize, anchor: aboveAnchor, pointer: .zero, screens: [mainScreen])
        let grownAbove = ExplainPanelPlacement.resized(placedAbove, height: 340)
        #expect(grownAbove.frame.minY == placedAbove.frame.minY)
        #expect(grownAbove.frame.height == 340)
    }

    @Test func maxHeightCapsAtTallestAndSixtyPercentOfScreen() {
        #expect(ExplainPanelPlacement.maxHeight(on: CGRect(x: 0, y: 0, width: 1440, height: 1000)) == ExplainPanelPlacement.tallest)
        #expect(ExplainPanelPlacement.maxHeight(on: CGRect(x: 0, y: 0, width: 1280, height: 600)) == 360)
        #expect(ExplainPanelPlacement.maxHeight(on: .zero) == ExplainPanelPlacement.tallest)
    }

    @Test func dismissalRulesRespectPinAndPolicy() {
        let standard = AnswerPanelDismissal.Policy.standard
        #expect(AnswerPanelDismissal.shouldClose(.closeButton, pinned: false, policy: standard))
        #expect(AnswerPanelDismissal.shouldClose(.closeButton, pinned: true, policy: standard))
        #expect(AnswerPanelDismissal.shouldClose(.escapeInPanel, pinned: true, policy: standard))
        #expect(AnswerPanelDismissal.shouldClose(.escapeElsewhere, pinned: false, policy: standard))
        #expect(!AnswerPanelDismissal.shouldClose(.escapeElsewhere, pinned: true, policy: standard))
        #expect(AnswerPanelDismissal.shouldClose(.clickOutside, pinned: false, policy: standard))
        #expect(!AnswerPanelDismissal.shouldClose(.clickOutside, pinned: true, policy: standard))
        #expect(!AnswerPanelDismissal.shouldClose(.appActivated(isSource: true), pinned: false, policy: standard))
        #expect(AnswerPanelDismissal.shouldClose(.appActivated(isSource: false), pinned: false, policy: standard))
        #expect(!AnswerPanelDismissal.shouldClose(.appActivated(isSource: false), pinned: true, policy: standard))

        let sticky = AnswerPanelDismissal.Policy(dismissOnClickOutside: false, dismissOnAppSwitch: false)
        #expect(!AnswerPanelDismissal.shouldClose(.clickOutside, pinned: false, policy: sticky))
        #expect(!AnswerPanelDismissal.shouldClose(.appActivated(isSource: false), pinned: false, policy: sticky))
        #expect(AnswerPanelDismissal.shouldClose(.closeButton, pinned: false, policy: sticky))
    }
}
