import AppKit
import SwiftUI

/// Tells whether the window around a view is on screen. The settings window and the menu bar popup keep their
/// SwiftUI content mounted when they close or are ordered out, so `onAppear` alone would leave sampling running.
struct WindowVisibility: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> VisibilityView { VisibilityView(changed: changed) }
    func updateNSView(_ view: VisibilityView, context: Context) { view.changed = changed }
    static func dismantleNSView(_ view: VisibilityView, coordinator: ()) { view.stop() }

    final class VisibilityView: NSView {
        var changed: (Bool) -> Void
        private var observers: [any NSObjectProtocol] = []
        private var last: Bool?
        private var checkScheduled = false

        init(changed: @escaping (Bool) -> Void) {
            self.changed = changed
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            guard let window else { deliver(false); return }
            let names: [Notification.Name] = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                                              NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
                                              NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification]
            for name in names {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    let closing = note.name == NSWindow.willCloseNotification
                    MainActor.assumeIsolated { closing ? self?.deliver(false) : self?.scheduleCheck() }
                })
            }
            scheduleCheck()
        }

        private var isWindowVisible: Bool {
            guard let window else { return false }
            return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        }

        /// Reads the window's state on the next turn of the run loop: a notification can arrive while the window is
        /// still being ordered in or out.
        private func scheduleCheck() {
            guard !checkScheduled else { return }
            checkScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.checkScheduled = false
                self.deliver(self.isWindowVisible)
            }
        }

        private func deliver(_ visible: Bool) {
            guard last != visible else { return }
            last = visible
            // Never during a SwiftUI update: the model it tells may publish.
            let callback = changed
            DispatchQueue.main.async { [weak self] in
                guard visible ? (self?.last == true) : (self == nil || self?.last == false) else { return }
                callback(visible)
            }
        }

        /// Called while SwiftUI takes the view down, so the model hears that it is hidden on the next turn.
        func stop() {
            removeObservers()
            let wasVisible = last == true
            last = false
            guard wasVisible else { return }
            let callback = changed
            DispatchQueue.main.async { callback(false) }
        }

        private func removeObservers() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }

        isolated deinit { removeObservers() }
    }
}

/// Keeps a borderless popup window exactly as large as its SwiftUI content, anchored at its top edge, so a card that
/// appears or goes (the battery's, once its first reading arrives) never leaves the panel the wrong size.
struct PopupWindowSizing: NSViewRepresentable {
    func makeNSView(context: Context) -> SizeView { SizeView() }
    func updateNSView(_ view: SizeView, context: Context) { view.scheduleResize() }

    final class SizeView: NSView {
        private var scheduled = false
        private var resizing = false
        override var isOpaque: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); scheduleResize() }
        override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); resizeNow() }
        override func layout() { super.layout(); resizeNow() }

        func scheduleResize() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                self.resizeNow()
            }
        }

        private func resizeNow() {
            // Only borderless popups: the settings window sizes itself.
            guard !resizing, let window, window.styleMask == .borderless && window.isVisible, bounds.width > 0, bounds.height > 0 else { return }
            let size = NSSize(width: ceil(bounds.width), height: ceil(bounds.height))
            let current = window.contentRect(forFrameRect: window.frame).size
            guard abs(current.width - size.width) > 0.5 || abs(current.height - size.height) > 0.5 else { return }
            resizing = true
            defer { resizing = false }
            var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
            frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
            window.setFrame(frame, display: false)
            window.invalidateShadow()
        }
    }
}
