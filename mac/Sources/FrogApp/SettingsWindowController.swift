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
    var onClose: ((SettingsRoute) -> Void)?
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
        window.collectionBehavior = [.fullScreenNone]
        window.tabbingMode = .disallowed
        attachContent()
        window.setContentSize(size)
        window.delegate = self
        if !window.setFrameUsingName(Self.frameName) { window.center() }
        window.setFrameAutosaveName(Self.frameName)
    }

    private func attachContent() {
        let hosting = NSHostingController(rootView: SettingsRootView(model: model))
        hosting.sizingOptions = [.minSize]
        window.contentViewController = hosting
    }

    /// Shows the window on `route` (or where it was), in front, with Frog active.
    func show(_ route: SettingsRoute? = nil) {
        if let route {
            if window.isVisible {
                model.navigate(to: route)
            } else {
                model.route = route
            }
        }
        if window.contentViewController == nil { attachContent() }
        if let app = NSApp, app.activationPolicy() != .regular { app.setActivationPolicy(.regular) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp?.activate()
    }

    func windowWillClose(_ notification: Notification) {
        window.saveFrame(usingName: Self.frameName)
        window.setFrameAutosaveName("")
        let lastRoute = model.route
        // Release the SwiftUI hosting hierarchy so active page tasks and observers stop while Settings is closed.
        window.contentViewController = nil
        // Back to the menu bar alone, unless another regular window is still open.
        if let app = NSApp {
            let others = app.windows.contains { $0 !== window && $0.isVisible && !($0 is NSPanel) && $0.styleMask.contains(.titled) }
            if !others { app.setActivationPolicy(.accessory) }
        }
        onClose?(lastRoute)
    }
}
