import AppKit
import SwiftUI
import Testing
@testable import FrogMenuBar

@MainActor
struct MenuBarPopupFrameTests {
    @Test func anchorsCenteredBelowStatusButton() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let anchor = NSRect(x: 1000, y: 876, width: 40, height: 24)
        let frame = MenuBarPopupFrame.frame(anchor: anchor, size: NSSize(width: 300, height: 200), screen: screen)
        #expect(frame.origin.x == 870)
        #expect(frame.maxY == anchor.minY - MenuBarPopupFrame.gap)
        #expect(frame.size == NSSize(width: 300, height: 200))
    }

    @Test func growingKeepsTopEdgePinnedAndExpandsDownward() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let anchor = NSRect(x: 1000, y: 876, width: 40, height: 24)
        let small = MenuBarPopupFrame.frame(anchor: anchor, size: NSSize(width: 292, height: 180), screen: screen)
        let large = MenuBarPopupFrame.frame(anchor: anchor, size: NSSize(width: 292, height: 260), screen: screen)
        #expect(small.maxY == large.maxY)
        #expect(large.minY == small.minY - 80)
        #expect(large.height == 260)
    }

    @Test func clampsInsideScreenEdges() {
        let screen = NSRect(x: 0, y: 40, width: 1440, height: 860)
        // Near right edge.
        let rightAnchor = NSRect(x: 1400, y: 876, width: 32, height: 24)
        let right = MenuBarPopupFrame.frame(anchor: rightAnchor, size: NSSize(width: 300, height: 200), screen: screen)
        #expect(right.maxX == screen.maxX - MenuBarPopupFrame.margin)
        // Near left edge.
        let leftAnchor = NSRect(x: 10, y: 876, width: 32, height: 24)
        let left = MenuBarPopupFrame.frame(anchor: leftAnchor, size: NSSize(width: 300, height: 200), screen: screen)
        #expect(left.minX == screen.minX + MenuBarPopupFrame.margin)
        // Taller than available height: bottom clamped to screen.minY + margin.
        let tall = MenuBarPopupFrame.frame(anchor: rightAnchor, size: NSSize(width: 300, height: 1000), screen: screen)
        #expect(tall.minY == screen.minY + MenuBarPopupFrame.margin)
    }
}

@MainActor
struct ResizingHostingViewTests {
    @Test func notifiesWhenSwiftUIContentChangesHeight() {
        var reported: [NSSize] = []
        let view = ResizingHostingView(rootView: AnyView(Color.clear.frame(width: 292, height: 120)))
        view.onFittingSizeChange = { reported.append($0) }
        view.layoutSubtreeIfNeeded()
        #expect(reported.last?.height == 120)

        view.rootView = AnyView(Color.clear.frame(width: 292, height: 210))
        view.layoutSubtreeIfNeeded()
        #expect(reported.last?.height == 210)
        #expect(reported.count >= 2)
    }

    @Test func itemStartsHiddenWithoutPopupOrStatusItem() {
        let item = MenuBarItem(id: "test-item", label: { Text("OK") })
        #expect(!item.isVisible)
        #expect(item.button == nil)
        item.closePopup()
    }

    @Test func itemDeallocatesCleanlyWhenDropped() {
        weak var weakItem: MenuBarItem?
        do {
            let item = MenuBarItem(id: "deinit-test", label: { Text("OK") }, popup: { Text("Popup") })
            weakItem = item
            item.closePopup()
        }
        #expect(weakItem == nil)
    }

    @Test func resizeCallbackDefersOutsideLayout() async throws {
        var inLayout = false
        var sawSyncResizeDuringLayout = false
        let view = ResizingHostingView(rootView: AnyView(Color.clear.frame(width: 292, height: 120)))
        var deferredSizes: [NSSize] = []
        view.onFittingSizeChange = { size in
            // Mirrors MenuBarItem.scheduleResize: panel frame updates must defer off layout().
            if inLayout {
                DispatchQueue.main.async { deferredSizes.append(size) }
            } else {
                sawSyncResizeDuringLayout = true
            }
        }
        inLayout = true
        view.layoutSubtreeIfNeeded()
        inLayout = false
        #expect(!sawSyncResizeDuringLayout)
        #expect(deferredSizes.isEmpty, "Deferred resize must not run synchronously during layout")
        try await Task.sleep(for: .milliseconds(20))
        #expect(deferredSizes.last?.height == 120)
    }

    @Test func mutualExclusionClosesSiblingWithoutClosingSender() {
        let frog = MenuBarItem(id: "main", label: { Text("Frog") }, popup: { Text("Frog") })
        let monitor = MenuBarItem(id: "system-monitor", label: { Text("Sys") }, popup: { Text("Sys") })
        var frogClosed = 0
        var monitorClosed = 0
        frog.onClosePopup = { frogClosed += 1 }
        monitor.onClosePopup = { monitorClosed += 1 }

        NotificationCenter.default.post(name: .frogMenuPopupWillOpen, object: "main")
        #expect(frogClosed == 0)
        #expect(monitorClosed == 1)

        NotificationCenter.default.post(name: .frogMenuPopupWillOpen, object: "system-monitor")
        #expect(frogClosed == 1)
        #expect(monitorClosed == 1)
    }
}
