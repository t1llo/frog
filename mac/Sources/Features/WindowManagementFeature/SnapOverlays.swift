import AppKit
import FrogKit
import FrogWindows
import Observation
import SwiftUI

/// A borderless panel that clicks pass through, never key and never activating Frog, above other windows on every
/// Desktop. Built once and reused.
@MainActor
final class PassThroughPanel {
    let panel: NSPanel

    init<Content: View>(@ViewBuilder content: () -> Content) {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.animationBehavior = .none
        let host = NSHostingView(rootView: content())
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
    }

    var isVisible: Bool { panel.isVisible }

    /// Shows the panel over `frame`, given in Accessibility coordinates.
    func show(accessibilityFrame frame: CGRect, below window: NSWindow? = nil) {
        let cocoa = Self.cocoaRect(frame, primaryTop: NSScreen.screens.first?.frame.maxY ?? 0)
        if panel.frame != cocoa { panel.setFrame(cocoa, display: true) }
        if let window, window.isVisible { panel.order(.below, relativeTo: window.windowNumber) }
        else if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() { if panel.isVisible { panel.orderOut(nil) } }

    func close() {
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    /// An Accessibility rectangle (origin top left of the primary display) in Cocoa's coordinates (origin bottom
    /// left), given the top edge of the primary display. The same formula converts back.
    nonisolated static func cocoaRect(_ rect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// Shows on screen where a window would go: the accent at 30 % with a 2 pt accent border.
@MainActor
final class WindowPreviewOverlay {
    private var surface: PassThroughPanel?

    var isVisible: Bool { surface?.isVisible == true }
    var window: NSWindow? { surface?.panel }

    func show(_ frame: CGRect, below window: NSWindow? = nil) {
        let surface = self.surface ?? PassThroughPanel { WindowPreviewShape() }
        self.surface = surface
        surface.show(accessibilityFrame: frame, below: window)
    }

    func hide() { surface?.hide() }

    func close() { surface?.close(); surface = nil }
}

private struct WindowPreviewShape: View {
    var body: some View {
        RoundedRectangle(cornerRadius: FrogStyle.panelRadius, style: .continuous)
            .fill(FrogStyle.accent.opacity(0.3))
            .overlay(RoundedRectangle(cornerRadius: FrogStyle.panelRadius, style: .continuous)
                .strokeBorder(FrogStyle.accent, lineWidth: 2))
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// The zones a window held with Shift can be dropped into: one pass-through panel per display, each built the first
/// time a drag shows zones there and reused after. Panels of displays no longer connected are closed.
@MainActor
final class SnapZoneOverlays {
    private struct Entry {
        let surface: PassThroughPanel
        let model: SnapZoneOverlayModel
    }

    private var entries: [String: Entry] = [:]
    private(set) var shown: String?

    var displayCount: Int { entries.count }

    func show(_ layout: SnapZoneLayout) {
        if let shown, shown != layout.displayID { entries[shown]?.surface.hide() }
        let entry = entries[layout.displayID] ?? {
            let model = SnapZoneOverlayModel()
            let entry = Entry(surface: PassThroughPanel { SnapZoneOverlayView(model: model) }, model: model)
            entries[layout.displayID] = entry
            return entry
        }()
        if entry.model.layout != layout { entry.model.layout = layout }
        entry.surface.show(accessibilityFrame: layout.frame)
        shown = layout.displayID
    }

    func hide() {
        if let shown { entries[shown]?.surface.hide() }
        shown = nil
    }

    /// Closes the panels of displays that are gone.
    func keep(displays ids: Set<String>) {
        for (id, entry) in entries where !ids.contains(id) {
            entry.surface.close()
            entries[id] = nil
            if shown == id { shown = nil }
        }
    }

    func close() {
        for entry in entries.values { entry.surface.close() }
        entries = [:]
        shown = nil
    }
}

@MainActor
@Observable
final class SnapZoneOverlayModel {
    var layout: SnapZoneLayout?
}

/// Tiles with a window's corner radius and the layout's name. The one under the pointer is tinted with the accent
/// and ringed in it, as macOS marks where a dragged window will go; the others are quiet outlines.
private struct SnapZoneOverlayView: View {
    let model: SnapZoneOverlayModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let layout = model.layout {
                ForEach(layout.zones) { zone in
                    // Whole points, so the outline's corners draw cleanly.
                    let local = zone.frame.offsetBy(dx: -layout.frame.minX, dy: -layout.frame.minY).insetBy(dx: 4, dy: 4).integral
                    let highlighted = zone.action == layout.highlight
                    let shape = RoundedRectangle(cornerRadius: FrogStyle.panelRadius, style: .continuous)
                    shape
                        .fill(highlighted ? FrogStyle.accent.opacity(0.22) : Color.black.opacity(0.06))
                        .overlay(shape.strokeBorder(highlighted ? FrogStyle.accent : Color.primary.opacity(0.3),
                                                    lineWidth: highlighted ? 2 : 1))
                        .overlay {
                            // Sized for a zone a third of a display wide, read at arm's length while dragging.
                            Text(zone.action.title)
                                .font(FrogType.title)
                                .foregroundStyle(highlighted ? FrogStyle.onAccent : FrogStyle.ink)
                                .padding(.horizontal, FrogStyle.space16).padding(.vertical, FrogStyle.space6)
                                .background(highlighted ? AnyShapeStyle(FrogStyle.accent) : AnyShapeStyle(.regularMaterial), in: Capsule())
                        }
                        .frame(width: max(0, local.width), height: max(0, local.height))
                        .offset(x: local.minX, y: local.minY)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
