import AppKit
import FrogCore
import FrogKit
import SwiftUI

/// The history panel as the feature drives it. The live one is a `PrebuiltPanel`; tests pass one that records calls
/// and never puts a window on screen.
@MainActor
protocol ClipboardPanelHosting: AnyObject {
    var isShown: Bool { get }
    func show()
    func hide()
    /// Draws it once, invisibly, so the first show is as quick as every later one.
    func prewarm()
    /// Takes it down for good, as the feature stops.
    func tearDown()
}

/// The live panel: built once when the feature starts, with its SwiftUI content mounted, shown by the shortcut.
@MainActor
final class LiveClipboardPanel: ClipboardPanelHosting {
    private var panel: PrebuiltPanel<ClipboardPanelView>?
    private let field = ClipboardFieldHandle()

    init(model: ClipboardModel, icons: AppIconCache) {
        let pointer = PointerGate()
        let field = field
        var close: () -> Void = {}
        let panel = PrebuiltPanel(size: ClipboardPanelLayout.size, perfName: "shortcut to clipboard history") {
            ClipboardPanelView(model: model, icons: icons, pointer: pointer, field: field, close: { close() })
        }
        panel.panel.title = "Clipboard history"
        panel.onShow = { [weak model, field] in
            model?.panelDidShow()
            field.focus(text: model?.query ?? "")
        }
        panel.onHide = { [weak model, field] in
            model?.panelDidHide()
            field.clear()
        }
        close = { [weak panel] in panel?.hide() }
        self.panel = panel
    }

    var isShown: Bool { panel?.isShown ?? false }

    func show() {
        guard let panel else { return }
        let screen = PanelPlacement.activeScreen()
        if let visible = screen?.visibleFrame {
            panel.placement = ClipboardPanelLayout.placement(visibleHeight: visible.height)
        }
        panel.show(on: screen)
    }

    func hide() { panel?.hide() }

    func prewarm() { panel?.prewarm() }

    func tearDown() {
        panel?.hide()
        panel?.panel.close()
        panel = nil
    }
}
