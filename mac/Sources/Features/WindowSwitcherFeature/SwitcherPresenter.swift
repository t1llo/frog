import AppKit
import FrogCore
import FrogKit
import SwiftUI

/// Shows and hides the switcher's panel. The live one is a prebuilt floating panel; tests use a fake, so no test
/// puts a window on screen.
@MainActor
protocol SwitcherPresenter: AnyObject {
    /// Orders the panel front. A list takes the keyboard (its search field); a held session never does.
    func show(takingKeyboard: Bool)
    func hide()
    /// Resizes the panel to fit the current row count, keeping its top edge in place.
    func resize(to size: CGSize)
    var isShown: Bool { get }
    /// The panel went away on its own: Escape in its field, or another window took the keyboard.
    var onHide: (() -> Void)? { get set }
}

/// The panel, built once when the feature starts with its content mounted and laid out (rule 4), so the shortcut
/// only places it and orders it front.
@MainActor
final class PanelSwitcherPresenter: SwitcherPresenter {
    static let perfName = "shortcut to window switcher"
    let prebuilt: PrebuiltPanel<SwitcherPanelView>
    var onHide: (() -> Void)?

    init(model: SwitcherModel) {
        prebuilt = PrebuiltPanel(size: SwitcherLayout.size(rowCount: model.rows.count), placement: .upperCenter,
                                 allowsKey: true, perfName: Self.perfName) {
            SwitcherPanelView(model: model)
        }
        // Over full-screen apps and menus, as the old switcher sat.
        prebuilt.panel.level = .popUpMenu
        // The pointer selects rows while the panel is not key (a held session never makes it key).
        prebuilt.panel.acceptsMouseMovedEvents = true
        prebuilt.panel.setAccessibilityIdentifier("frog.window-switcher")
        prebuilt.onHide = { [weak self] in self?.onHide?() }
    }

    var isShown: Bool { prebuilt.isShown }

    func resize(to size: CGSize) {
        prebuilt.resize(to: size)
    }

    func show(takingKeyboard: Bool) {
        if takingKeyboard {
            prebuilt.show()
            return
        }
        // Held: placed and ordered front without becoming key, so the app being left keeps the keyboard.
        Perf.measureSync(Self.perfName) {
            let screen = PanelPlacement.activeScreen()
            if let visible = screen?.visibleFrame {
                let frame = prebuilt.placement.frame(size: prebuilt.size, in: visible)
                if prebuilt.panel.frame != frame { prebuilt.panel.setFrame(frame, display: false) }
            }
            prebuilt.panel.orderFrontRegardless()
            prebuilt.panel.invalidateShadow()
        }
    }

    func hide() {
        let handler = onHide
        onHide = nil
        prebuilt.hide()
        onHide = handler
    }

    /// Draws the panel once, invisibly, so the first switch finds its layers rendered.
    func prewarm() { prebuilt.prewarm() }

    /// Takes the panel off screen for good.
    func tearDown() {
        hide()
        prebuilt.panel.close()
    }
}
