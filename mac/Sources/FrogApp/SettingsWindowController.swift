import AppKit
import FrogCore
import FrogKit
import SwiftUI

/// The settings window: an AppKit window hosting `SettingsRootView`, built the first time it is opened. Its frame is
/// remembered. Opening it makes Frog a regular app (Dock icon, menu bar, ⌘-Tab) and activates it; closing it returns
/// Frog to the menu bar alone.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let frameName = "FrogSettingsWindow"

    let window: NSWindow
    let model: SettingsModel
    private let log = Log(category: "settings-window")

    init(model: SettingsModel) {
        self.model = model
        let size = SettingsRootView.defaultSize
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: true)
        super.init()
        window.title = "Frog"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // An empty unified toolbar makes the title bar tall, so the window's buttons sit inside the sidebar panel.
        let toolbar = NSToolbar(identifier: "FrogSettings")
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.contentMinSize = SettingsRootView.minimumSize
        window.collectionBehavior = [.fullScreenPrimary]
        window.tabbingMode = .disallowed
        let hosting = NSHostingController(rootView: SettingsRootView(model: model))
        hosting.sizingOptions = [.minSize]
        window.contentViewController = hosting
        window.setContentSize(size)
        window.delegate = self
        if !window.setFrameUsingName(Self.frameName) { window.center() }
        window.setFrameAutosaveName(Self.frameName)
    }

    /// Shows the window on `route` (or where it was), in front, with Frog active.
    func show(_ route: SettingsRoute? = nil) {
        if let route { model.route = route }
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        window.saveFrame(usingName: Self.frameName)
        // Back to the menu bar alone, unless another regular window is still open.
        let others = NSApp.windows.contains { $0 !== window && $0.isVisible && !($0 is NSPanel) && $0.styleMask.contains(.titled) }
        if !others { NSApp.setActivationPolicy(.accessory) }
    }
}
