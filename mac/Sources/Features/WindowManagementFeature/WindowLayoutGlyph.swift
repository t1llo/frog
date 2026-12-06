import AppKit
import FrogKit
import FrogWindows
import SwiftUI

/// A small picture of where a layout puts the window: a display outline with the target filled in the accent colour.
/// Layouts without a place of their own draw the same outline with a small accent symbol inside, so every layout
/// reads as one family.
struct WindowLayoutGlyph: View {
    let action: WindowAction
    /// The display outline's size; the symbol grows with it.
    var size = CGSize(width: 22, height: 14)

    private static let display = CGRect(x: 0, y: 0, width: 16, height: 10)
    /// How far the filled area keeps from the outline.
    private static let fillInset: CGFloat = 1.5

    /// The symbol for a layout that has no target area, or that keeps the window's size.
    static func symbol(for action: WindowAction) -> String? {
        switch action {
        case .minimize: "minus"
        case .restore: "arrow.uturn.backward"
        case .toggleFullScreen: "arrow.up.left.and.arrow.down.right"
        case .nextDisplay: "arrow.right"
        case .previousDisplay: "arrow.left"
        case .center: "rectangle.center.inset.filled"
        default: nil
        }
    }

    /// The filled area, as a fraction of the display.
    static func area(for action: WindowAction) -> CGRect? {
        guard symbol(for: action) == nil,
              let target = WindowGeometry.target(action, window: CGRect(x: 4, y: 3, width: 8, height: 8), displays: [display])
        else { return nil }
        return CGRect(x: target.minX / display.width, y: target.minY / display.height,
                      width: target.width / display.width, height: target.height / display.height)
    }

    var body: some View {
        let symbol = Self.symbol(for: action)
        let area = Self.area(for: action)
        let accent = FrogStyle.accent, muted = FrogStyle.muted
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
            if let area {
                let fill = CGRect(x: bounds.minX + area.minX * bounds.width, y: bounds.minY + area.minY * bounds.height,
                                  width: area.width * bounds.width, height: area.height * bounds.height)
                    .insetBy(dx: Self.fillInset, dy: Self.fillInset)
                // Concentric with the outline's corners, and never rounder than a narrow area allows.
                let corner = max(0, min(FrogStyle.smallRadius - Self.fillInset, min(fill.width, fill.height) / 2))
                context.fill(Path(roundedRect: fill, cornerRadius: corner), with: .color(accent))
            }
            context.stroke(Path(roundedRect: bounds, cornerRadius: FrogStyle.smallRadius), with: .color(muted), lineWidth: 1)
        }
        .overlay {
            if let symbol {
                Image(systemName: symbol).font(.system(size: size.height * 0.55, weight: .bold)).foregroundStyle(accent)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }
}
