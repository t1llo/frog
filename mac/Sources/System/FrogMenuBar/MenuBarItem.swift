public import AppKit
public import SwiftUI
import FrogKit
import FrogCore

/// Computes the screen frame of a popup anchored beneath a status bar button, keeping its top edge pinned as its
/// content grows or shrinks and keeping it inside the visible screen area.
enum MenuBarPopupFrame {
    static let gap: CGFloat = 6
    static let margin: CGFloat = 8

    static func frame(anchor: NSRect, size: NSSize, screen: NSRect) -> NSRect {
        let width = max(size.width, 1)
        let height = max(size.height, 1)
        var x = anchor.midX - width / 2
        var y = anchor.minY - height - gap
        if screen.width > 0, screen.height > 0 {
            let maxX = screen.maxX - width - margin
            if maxX >= screen.minX + margin {
                x = min(max(x, screen.minX + margin), maxX)
            } else {
                x = screen.minX + margin
            }
            y = max(y, screen.minY + margin)
        }
        return NSRect(x: x.rounded(), y: y.rounded(), width: width.rounded(.up), height: height.rounded(.up))
    }
}

/// An `NSHostingView` that notifies whenever its SwiftUI content changes intrinsic fitting size, so a menu bar popup
/// resizes immediately when rows appear, expand or collapse (such as Stay awake's custom duration row).
@MainActor
final class ResizingHostingView: NSHostingView<AnyView> {
    var onFittingSizeChange: ((NSSize) -> Void)?
    private var lastSize: NSSize = .zero

    override func layout() {
        super.layout()
        notifyIfNeeded()
    }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        notifyIfNeeded()
    }

    func notifyIfNeeded() {
        let size = fittingSize
        guard size.width > 0, size.height > 0 else { return }
        if abs(size.width - lastSize.width) >= 0.5 || abs(size.height - lastSize.height) >= 0.5 {
            lastSize = size
            onFittingSizeChange?(size)
        }
    }
}

/// A feature's own menu bar item: a live SwiftUI label in the status bar and, optionally, a popup in Frog's style
/// that opens under it. Created by a feature in `start()` and removed in `stop()`.
///
///     let item = MenuBarItem(id: "system-monitor", label: { MeterLabel(model: model) },
///                            popup: { MonitorPopup(model: model) })
///     item.isVisible = true
@MainActor
public final class MenuBarItem {
    public let id: String
    private var statusItem: NSStatusItem?
    private var hosting: NSHostingView<AnyView>?
    private let label: () -> AnyView
    private let popupContent: (() -> AnyView)?
    private var popup: FrogFloatingPanel?
    private var outsideClick: Any?
    private var pendingResizeSize: NSSize?
    private var resizeScheduled = false
    /// Called on a click when there's no popup.
    public var onClick: (() -> Void)?

    public init<Label: View>(id: String, @ViewBuilder label: @escaping () -> Label) {
        self.id = id
        self.label = { AnyView(label()) }
        self.popupContent = nil
    }

    public init<Label: View, Popup: View>(id: String, @ViewBuilder label: @escaping () -> Label,
                                          @ViewBuilder popup: @escaping () -> Popup) {
        self.id = id
        self.label = { AnyView(label()) }
        self.popupContent = { AnyView(popup()) }
    }

    isolated deinit {
        remove()
    }

    public var isVisible: Bool {
        get { statusItem != nil }
        set { newValue ? show() : remove() }
    }

    /// The status item's button, for placement (Hidden bar) or tests.
    public var button: NSStatusBarButton? { statusItem?.button }

    private func show() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "xyz.beffa.frog.\(id)"
        let hosting = NSHostingView(rootView: AnyView(label().fixedSize()))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        if let button = item.button {
            button.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                hosting.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                button.widthAnchor.constraint(equalTo: hosting.widthAnchor, constant: 8),
            ])
            button.target = self
            button.action = #selector(clicked)
        }
        self.hosting = hosting
        statusItem = item
    }

    private func remove() {
        closePopup()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
        hosting = nil
        popup = nil
    }

    @objc private func clicked() {
        guard popupContent != nil else { onClick?(); return }
        if popup?.isVisible == true { closePopup() } else { openPopup() }
    }

    public func openPopup() {
        guard let popupContent, let button = statusItem?.button, let window = button.window else { return }
        let panel = popup ?? makePopup(popupContent)
        popup = panel
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = panel.contentView?.fittingSize ?? NSSize(width: 320, height: 200)
        positionPopup(panel, size: size, button: button, window: window)
        pendingResizeSize = nil
        panel.orderFrontRegardless()
        panel.makeKey()
        button.highlight(true)
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.closePopup() }
        }
    }

    public func closePopup() {
        pendingResizeSize = nil
        popup?.orderOut(nil)
        statusItem?.button?.highlight(false)
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
    }

    private func scheduleResize(to size: NSSize) {
        pendingResizeSize = size
        guard !resizeScheduled else { return }
        resizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeScheduled = false
            guard let size = self.pendingResizeSize else { return }
            self.pendingResizeSize = nil
            self.resizePopup(to: size)
        }
    }

    private func resizePopup(to size: NSSize) {
        guard let panel = popup, panel.isVisible,
              let button = statusItem?.button, let window = button.window else { return }
        positionPopup(panel, size: size, button: button, window: window)
    }

    private func positionPopup(_ panel: FrogFloatingPanel, size: NSSize, button: NSStatusBarButton, window: NSWindow) {
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let target = MenuBarPopupFrame.frame(anchor: anchor, size: size, screen: screen)
        guard panel.frame != target else { return }
        panel.setFrame(target, display: true)
        panel.invalidateShadow()
    }

    private func makePopup(_ content: () -> AnyView) -> FrogFloatingPanel {
        let panel = FrogFloatingPanel(size: CGSize(width: 320, height: 200))
        let hosting = ResizingHostingView(rootView: AnyView(content().environment(\.frogPopupSurface, true)))
        hosting.onFittingSizeChange = { [weak self] size in
            self?.scheduleResize(to: size)
        }
        panel.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        panel.setContentSize(hosting.fittingSize)
        panel.onCancel = { [weak self] in self?.closePopup() }
        panel.onResignKey = { [weak self] in self?.closePopup() }
        return panel
    }
}
