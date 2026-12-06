import AppKit
import FrogCore

// AppKit owns the app's lifecycle: a menu bar app with no Dock icon (LSUIElement), whose windows and panels are
// AppKit windows hosting SwiftUI content.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
