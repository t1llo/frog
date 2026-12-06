import AppKit
import SwiftUI
import Testing
import FrogCore
@testable import FrogKit

struct KeyTests {
    @Test func shortcutsSplitIntoCaps() {
        #expect(KeyCaps.split("⌃⌥Space") == ["⌃", "⌥", "Space"])
        #expect(KeyCaps.split("⌘K") == ["⌘", "K"])
        #expect(KeyCaps.split("esc") == ["esc"])
    }

    @Test func combosNameTheirKeysInMacOrder() {
        let combo = KeyCombo(keyCode: 0x31, modifiers: [.command, .option, .shift, .control])
        #expect(KeyNames.keys(combo) == ["⌃", "⌥", "⇧", "⌘", "Space"])
        #expect(KeyNames.text(KeyCombo(keyCode: 0x28, modifiers: .command)) == "⌘K")
        #expect(KeyNames.name(keyCode: 0x35) == "esc")
    }

    @Test func hintLinesSplitShortcutsFromWords() {
        #expect(KeyHintLine.parts("⌥Space to stop · Esc to cancel") == [["⌥Space", "to stop"], ["Esc", "to cancel"]])
    }
}

struct NavigationTests {
    @Test func wrapsBothWays() {
        let nav = FrogListNavigation(values: [1, 2, 3])
        #expect(nav.next(after: nil, by: 1) == 1)
        #expect(nav.next(after: nil, by: -1) == 3)
        #expect(nav.next(after: 3, by: 1) == 1)
        #expect(nav.next(after: 1, by: -1) == 3)
        #expect(FrogListNavigation<Int>(values: []).next(after: 1, by: 1) == nil)
    }

    @Test func meterClamps() {
        #expect(FrogMeter.clamp(1.4) == 1)
        #expect(FrogMeter.clamp(-1) == 0)
        #expect(FrogMeter.clamp(.nan) == 0)
    }

    @Test func surfacesPickTheirRendering() {
        #expect(FrogSurfaceRendering.choose(.hud, amount: 0) == .opaque)
        #expect(FrogSurfaceRendering.choose(.popover, amount: 0.5) == .tint)
        #expect(FrogSurfaceRendering.choose(.window, amount: 0.5) == .material)
    }

    @Test func tokensNest() {
        #expect(FrogStyle.cardRadius == FrogStyle.controlRadius + FrogStyle.listInset)
        #expect(FrogStyle.panelRadius == FrogStyle.controlRadius + FrogStyle.panelInset)
        #expect(FrogStyle.rowPadding + FrogStyle.listInset == FrogStyle.cardPadding)
        #expect(FrogStyle.sidebarRadius + FrogStyle.sidebarInset == FrogStyle.windowRadius)
    }
}

struct PanelPlacementTests {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)

    @Test func upperCenterSitsAFifthDown() {
        let frame = PanelPlacement.upperCenter.frame(size: CGSize(width: 680, height: 420), in: screen)
        #expect(frame.midX == screen.midX)
        #expect(frame.maxY == (screen.maxY - screen.height * 0.2).rounded())
        #expect(frame.size == CGSize(width: 680, height: 420))
    }

    @Test func staysOnASmallDisplay() {
        let small = CGRect(x: 2000, y: 100, width: 500, height: 300)
        let frame = PanelPlacement.upperCenter.frame(size: CGSize(width: 680, height: 420), in: small)
        #expect(small.contains(frame))
        let centered = PanelPlacement.center.frame(size: CGSize(width: 200, height: 100), in: small)
        #expect(centered.midX == small.midX && centered.midY == small.midY)
    }

    @Test func resizedFrameClampsToVisibleAndKeepsTopWhenPossible() {
        let visible = CGRect(x: 0, y: 40, width: 1000, height: 700)
        // Fits comfortably: top edge stays pinned.
        let grown = PanelPlacement.resizedFrame(from: CGRect(x: 200, y: 400, width: 400, height: 200),
                                                to: CGSize(width: 400, height: 350), in: visible)
        #expect(grown.maxY == 600)
        #expect(grown.minY == 250)

        // Growing past visible.minY shifts up just enough to stay inside visibleFrame.
        let shifted = PanelPlacement.resizedFrame(from: CGRect(x: 200, y: 200, width: 400, height: 200),
                                                  to: CGSize(width: 400, height: 500), in: visible)
        #expect(shifted.minY == visible.minY)
        #expect(visible.contains(shifted))

        // Target larger than visible is clamped to visible.size.
        let clamped = PanelPlacement.resizedFrame(from: CGRect(x: 200, y: 200, width: 400, height: 200),
                                                  to: CGSize(width: 1400, height: 900), in: visible)
        #expect(clamped.size == visible.size)
        #expect(visible.contains(clamped))
    }
}

@MainActor
struct PrebuiltPanelTests {
    @Test func isANonActivatingFloatingPanelOnEverySpace() {
        let panel = FrogFloatingPanel(size: CGSize(width: 300, height: 200))
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.styleMask.contains(.borderless))
        #expect(panel.level == .floating)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(!panel.hidesOnDeactivate)
        #expect(!FrogFloatingPanel(size: .zero, allowsKey: false).canBecomeKey)
    }

    @Test func contentIsMountedBeforeItIsShown() {
        var built = 0
        let controller = PrebuiltPanel(size: CGSize(width: 320, height: 200)) {
            Counter { built += 1 }
        }
        #expect(!controller.isShown)
        #expect(controller.panel.contentView != nil)
        #expect(built > 0, "SwiftUI content is built at creation, not at the first show")
    }

    @Test func escapeHides() {
        var hidden = 0
        let controller = PrebuiltPanel(size: CGSize(width: 320, height: 200)) { Text("Hi") }
        controller.onHide = { hidden += 1 }
        // Not shown: hiding again does nothing.
        controller.panel.cancelOperation(nil)
        #expect(hidden == 0)
    }

    /// Shows an invisible, non-key panel (so nothing on screen changes and no app loses focus) and checks the show
    /// is inside the shortcut-to-panel budget.
    @Test func showIsWithinTheBudget() {
        let name = "test panel show \(UUID().uuidString)"
        let controller = PrebuiltPanel(size: CGSize(width: 680, height: 420), allowsKey: false, perfName: name) {
            VStack { ForEach(0..<40) { Text("Row \($0)") } }.frogPanel()
        }
        controller.panel.alphaValue = 0
        controller.show()
        #expect(controller.isShown)
        #expect(controller.presentation.isPresented)
        #expect(controller.presentation.count == 1)
        controller.hide()
        #expect(!controller.isShown)
        #expect(!controller.presentation.isPresented)
        controller.show()
        controller.hide()
        let durations = Perf.durations(name)
        #expect(durations.count == 2)
        #expect(durations.allSatisfy { $0 < Perf.Budget.shortcutToPanel }, "\(durations)")
    }

    @Test func resizeUpdatesPanelFrameTopCenterAndSwiftUIContent() {
        var measured: CGSize = .zero
        let controller = PrebuiltPanel(size: CGSize(width: 680, height: 460), allowsKey: false) {
            GeometryReader { proxy in
                Color.clear.onAppear { measured = proxy.size }
                    .onChange(of: proxy.size) { _, new in measured = new }
            }
        }
        controller.panel.setFrame(NSRect(x: 200, y: 100, width: 680, height: 460), display: false)
        let originalTop = controller.panel.frame.maxY
        let originalMidX = controller.panel.frame.midX
        #expect(measured == CGSize(width: 680, height: 460))

        controller.resize(to: CGSize(width: 680, height: 182))
        #expect(controller.size == CGSize(width: 680, height: 182))
        #expect(controller.panel.frame.size == CGSize(width: 680, height: 182))
        #expect(controller.panel.contentView?.frame.size == CGSize(width: 680, height: 182))
        #expect(controller.panel.frame.maxY == originalTop, "Top edge stays pinned when shrinking")
        #expect(controller.panel.frame.midX == originalMidX, "Horizontal center stays pinned")
        #expect(measured == CGSize(width: 680, height: 182), "SwiftUI content must follow resize(to:)")

        controller.resize(to: CGSize(width: 500, height: 300))
        #expect(controller.size == CGSize(width: 500, height: 300))
        #expect(controller.panel.frame.size == CGSize(width: 500, height: 300))
        #expect(controller.panel.frame.maxY == originalTop)
        #expect(controller.panel.frame.midX == originalMidX)
        #expect(measured == CGSize(width: 500, height: 300))
    }

    @Test func reentrantHideAndResignKeyFireOnHideAtMostOnce() {
        var hideCount = 0
        let controller = PrebuiltPanel(size: CGSize(width: 320, height: 200), allowsKey: false) { Text("Hi") }
        controller.panel.alphaValue = 0
        controller.onHide = {
            hideCount += 1
            // Re-entrant hide and resignKey during onHide must not fire onHide a second time.
            controller.hide()
            controller.panel.onResignKey?()
        }
        controller.show()
        controller.hide()
        #expect(hideCount == 1)
    }

    @Test func showOnSmallScreenSyncsPanelContentSizeToClampedFrame() {
        let controller = PrebuiltPanel(size: CGSize(width: 800, height: 600), allowsKey: false) { Text("Hi") }
        controller.panel.alphaValue = 0
        let tiny = CGRect(x: 0, y: 0, width: 500, height: 300)
        controller.show(in: tiny)
        #expect(controller.panel.frame.size == tiny.size)
        #expect(controller.contentSize == tiny.size)
        controller.hide()
    }

    @Test func glowLayerPausesWhenPanelPresentationIsHidden() {
        let presentation = PanelPresentation()
        #expect(FrogGlowLayer.isPaused(presentation: presentation))
        presentation.isPresented = true
        #expect(!FrogGlowLayer.isPaused(presentation: presentation))
        #expect(!FrogGlowLayer.isPaused(presentation: nil))
    }

    @Test func pageActionsEmitFreshTokensForDynamicToolbarUpdates() {
        let first = FrogPageActions(id: "Clipboard".hashValue, view: AnyView(Button("Clear") {}.disabled(true)))
        let second = FrogPageActions(id: "Clipboard".hashValue, view: AnyView(Button("Clear") {}.disabled(false)))
        #expect(first == first)
        #expect(first != second, "Re-evaluated header actions must not be swallowed by Equatable")
    }
}

private struct Counter: View {
    let onBuild: () -> Void
    var body: some View {
        onBuild()
        return Text("Counted")
    }
}

@MainActor
struct ViewBuildTests {
    /// Every component lays out in a hosting view without a window, in light and dark.
    @Test func componentsLayOut() {
        let gallery = VStack(alignment: .leading) {
            FrogPageHeader("Title", subtitle: "Subtitle") { Button("Act") {} }
            FrogSection("Section", count: 3, footer: "Footer.") {
                FrogRow("Switch", caption: "Caption") { Toggle("Switch", isOn: .constant(true)) }
                FrogRow("Dropdown") {
                    FrogDropdown(selection: .constant(1), options: [1, 2, 3], title: { "Value \($0)" })
                }
                FrogRow("Segments") { FrogSegments([1, 2], selection: .constant(1), title: { "\($0)" }) }
                FrogRowNote("A note.")
            }
            FrogCard { SectionCaption("Caption") }
            FrogSearchField(text: .constant("query"))
            KeyCaps("⌘K")
            ShortcutBadge(KeyCombo(keyCode: 0x31, modifiers: .option))
            FrogMeter(0.8)
            FrogBadge("New", tone: .accent)
            FrogStatusLabel("Running")
            FrogEmptyState(symbol: "tray", title: "Empty", message: "Nothing here.", tint: .green)
            FrogSkeleton()
            Toggle("Box", isOn: .constant(true)).toggleStyle(.frogCheckbox)
            Button("Primary") {}.buttonStyle(.frog(.primary))
            Button("Destructive") {}.buttonStyle(.frog(.destructive))
            IconAction("Remove", symbol: "xmark") {}
            PanelFooter(symbol: "magnifyingglass", name: "Command bar", primaryTitle: "Open")
            FrogMark()
        }
        for appearance in [NSAppearance(named: .aqua), NSAppearance(named: .darkAqua)] {
            let host = NSHostingView(rootView: gallery.frame(width: 700))
            host.appearance = appearance
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.height > 400)
        }
    }

    @Test func menuIconIsATemplate() {
        #expect(FrogMenuIcon.image.isTemplate)
        #expect(FrogMenuIcon.image.size == NSSize(width: 22, height: 18))
    }
}
