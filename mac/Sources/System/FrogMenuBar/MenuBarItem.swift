public import AppKit
public import SwiftUI
public import FrogKit
import FrogCore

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
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let size = panel.contentView?.fittingSize ?? NSSize(width: 320, height: 200)
        let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        var x = anchor.midX - size.width / 2
        x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        panel.setFrame(NSRect(x: x, y: anchor.minY - size.height - 6, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        button.highlight(true)
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.closePopup() }
        }
    }

    public func closePopup() {
        popup?.orderOut(nil)
        statusItem?.button?.highlight(false)
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
    }

    private func makePopup(_ content: () -> AnyView) -> FrogFloatingPanel {
        let panel = FrogFloatingPanel(size: CGSize(width: 320, height: 200))
        let hosting = NSHostingView(rootView: content().environment(\.frogPopupSurface, true))
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        panel.onCancel = { [weak self] in self?.closePopup() }
        panel.onResignKey = { [weak self] in self?.closePopup() }
        return panel
    }
}
