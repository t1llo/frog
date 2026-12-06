public import AppKit
import FrogCore
public import Observation
public import SwiftUI

/// A floating panel that never activates Frog: borderless, non-activating, above other windows, on every space and
/// beside full-screen apps. When it may become key it takes the keyboard without activating Frog, so the frontmost
/// app keeps its place and its focused field. Escape and losing key hand back to `onCancel` and `onResignKey`.
public final class FrogFloatingPanel: NSPanel {
    public let allowsKey: Bool
    /// Escape, or a cancel sent up the responder chain from a field.
    public var onCancel: (() -> Void)?
    /// Another window (in Frog or any app) took the keyboard.
    public var onResignKey: (() -> Void)?

    public init(size: CGSize, allowsKey: Bool = true, movable: Bool = false) {
        self.allowsKey = allowsKey
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        isMovableByWindowBackground = movable
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    public override var canBecomeKey: Bool { allowsKey }
    public override var canBecomeMain: Bool { false }

    public override func cancelOperation(_ sender: Any?) {
        if let onCancel { onCancel() } else { super.cancelOperation(sender) }
    }

    public override func keyDown(with event: NSEvent) {
        // Escape that no view took.
        if event.keyCode == 53, let onCancel { onCancel(); return }
        super.keyDown(with: event)
    }

    public override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
}

/// A hosting view that takes the first click while another app stays active.
public final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Where a panel opens on a display: a pure function of its size and the display's visible frame.
public struct PanelPlacement: Sendable, Equatable {
    /// The panel's top edge sits this fraction of the visible height down from its top.
    public var fromTop: Double
    /// Vertically centred instead.
    public var centered: Bool

    /// Spotlight's place: centred across, the top a fifth of the way down, so a list growing below has room.
    public static let upperCenter = PanelPlacement(fromTop: 0.2, centered: false)
    public static let center = PanelPlacement(fromTop: 0, centered: true)

    public init(fromTop: Double, centered: Bool) { self.fromTop = fromTop; self.centered = centered }

    /// The panel's frame on a display whose visible frame is `visible`, kept inside it, on whole points.
    public func frame(size: CGSize, in visible: CGRect) -> CGRect {
        let width = min(size.width, visible.width), height = min(size.height, visible.height)
        let x = visible.midX - width / 2
        var y = centered ? visible.midY - height / 2 : visible.maxY - visible.height * fromTop - height
        y = max(visible.minY, min(y, visible.maxY - height))
        return CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }

    /// Resizes `current` to `newSize`, keeping its top centre pinned while clamping size and origin inside `visible`
    /// (shifting up only as needed to stay above `visible.minY`).
    public static func resizedFrame(from current: CGRect, to newSize: CGSize, in visible: CGRect?) -> CGRect {
        var width = max(1, newSize.width.rounded())
        var height = max(1, newSize.height.rounded())
        if let visible {
            width = min(width, max(1, visible.width.rounded(.down)))
            height = min(height, max(1, visible.height.rounded(.down)))
        }
        var x = (current.origin.x + (current.width - width) / 2).rounded()
        var y = (current.origin.y + current.height - height).rounded()
        if let visible {
            x = max(visible.minX, min(x, visible.maxX - width))
            y = max(visible.minY, min(y, visible.maxY - height))
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// The display a panel opens on: the one with the pointer, else the key window's, else the main one.
    @MainActor public static func activeScreen(pointer: CGPoint = NSEvent.mouseLocation) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSApp?.keyWindow?.screen ?? NSScreen.main
    }
}

/// What a prebuilt panel's content can read: whether it is on screen, and a count that rises on every show, so the
/// content can reset its query and focus its field each time without being rebuilt.
@MainActor
@Observable
public final class PanelPresentation {
    public internal(set) var isPresented = false
    public internal(set) var count = 0
    public init() {}
}

@MainActor
@Observable
private final class PanelSize {
    var value: CGSize
    init(_ value: CGSize) { self.value = value }
}

private struct SizedPanelRoot<Content: View>: View {
    let size: PanelSize
    let content: Content

    var body: some View {
        content.frame(width: size.value.width, height: size.value.height)
    }
}

/// A floating panel built once (rule 4: panels exist before you ask): created at launch with its SwiftUI content
/// mounted and laid out, hidden until a shortcut asks for it. Showing it only places the window on the active display
/// and orders it front, which is well under the 50 ms budget; the time is recorded under `perfName`.
///
/// Its content reads `PanelPresentation` from the environment. Escape and losing key hide it.
@MainActor
public final class PrebuiltPanel<Content: View> {
    public let panel: FrogFloatingPanel
    public let presentation = PanelPresentation()
    public var placement: PanelPlacement
    /// Hide when another window takes the keyboard.
    public var hidesOnResignKey = true
    /// The name the show is timed under (`Perf`), such as "shortcut to command bar".
    public var perfName: String
    public var onShow: (() -> Void)?
    public var onHide: (() -> Void)?
    private let host: FirstMouseHostingView<AnyView>
    private let panelSize: PanelSize
    private var hiding = false
    private(set) public var size: CGSize
    var contentSize: CGSize { panelSize.value }

    public init(size: CGSize, placement: PanelPlacement = .upperCenter, allowsKey: Bool = true,
                perfName: String = "shortcut to panel", @ViewBuilder content: () -> Content) {
        self.size = size
        self.panelSize = PanelSize(size)
        self.placement = placement
        self.perfName = perfName
        panel = FrogFloatingPanel(size: size, allowsKey: allowsKey)
        let root = SizedPanelRoot(size: panelSize, content: content())
            .environment(presentation)
            .environment(\.frogPopupSurface, true)
        host = FirstMouseHostingView(rootView: AnyView(root))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.cornerRadius = FrogStyle.panelRadius
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true
        panel.contentView = host
        // Builds the view graph and lays it out now, at launch, rather than when the shortcut fires.
        host.layoutSubtreeIfNeeded()
        panel.onCancel = { [weak self] in self?.hide() }
        panel.onResignKey = { [weak self] in
            guard let self, hidesOnResignKey, presentation.isPresented, panel.isVisible else { return }
            hide()
        }
    }

    public var isShown: Bool { panel.isVisible }

    /// Places the panel on the active display and orders it front, taking the keyboard when it may.
    public func show(on screen: NSScreen? = nil) {
        show(in: (screen ?? PanelPlacement.activeScreen())?.visibleFrame)
    }

    func show(in visible: CGRect?) {
        Perf.measureSync(perfName) {
            if let visible {
                let frame = placement.frame(size: size, in: visible)
                if panelSize.value != frame.size {
                    panelSize.value = frame.size
                    host.frame = NSRect(origin: .zero, size: frame.size)
                }
                if panel.frame != frame { panel.setFrame(frame, display: false) }
            }
            presentation.count += 1
            presentation.isPresented = true
            if panel.allowsKey { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
            panel.invalidateShadow()
        }
        onShow?()
    }

    public func hide() {
        guard !hiding, panel.isVisible || presentation.isPresented else { return }
        hiding = true
        defer { hiding = false }
        presentation.isPresented = false
        panel.orderOut(nil)
        onHide?()
    }

    public func toggle() {
        if panel.isVisible { hide() } else { show() }
    }

    /// Gives the panel a new size, keeping its top centre where it is, clamped to the display's visible frame, and
    /// resizes its SwiftUI content to match.
    public func resize(to newSize: CGSize) {
        resize(to: newSize, in: (panel.screen ?? PanelPlacement.activeScreen())?.visibleFrame)
    }

    func resize(to newSize: CGSize, in visible: CGRect?) {
        let frame = PanelPlacement.resizedFrame(from: panel.frame, to: newSize, in: visible)
        let target = frame.size
        guard target != size || panel.frame != frame else { return }
        size = target
        panelSize.value = target
        panel.setFrame(frame, display: panel.isVisible)
        host.frame = NSRect(origin: .zero, size: target)
        host.layoutSubtreeIfNeeded()
        if panel.isVisible { panel.invalidateShadow() }
    }

    /// Draws the panel once, invisibly, so even the first show finds its layers rendered. Call after launch.
    public func prewarm() {
        guard !panel.isVisible else { return }
        let alpha = panel.alphaValue
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        panel.orderOut(nil)
        panel.alphaValue = alpha
    }
}
