public import SwiftUI
import AppKit

/// What a surface sits on, which decides its material and how much of the transparency setting it takes.
public enum FrogSurfaceKind: Sendable {
    /// The content of a window.
    case window
    /// A window's sidebar.
    case sidebar
    /// The content of a popover, which draws its own material: this adds only the tint.
    case popover
    /// A floating borderless panel: command bar, switchers, status pills, menu bar popups.
    case hud

    /// Popovers and panels follow the popup transparency; windows and sidebars the window transparency.
    public var isPopup: Bool { self == .popover || self == .hud }

    var material: NSVisualEffectView.Material {
        switch self {
        case .window: .underWindowBackground
        case .sidebar: .sidebar
        case .popover, .hud: .popover
        }
    }

    var defaultRadius: CGFloat { self == .hud ? FrogStyle.panelRadius : 0 }
    /// How much of the transparency reaches the tint: at 100 % a fifth of the fill stays.
    static let strength = 0.8
}

/// How a surface is drawn: an opaque fill, a tint over a popover's own material, or a tint over a blur.
public enum FrogSurfaceRendering: Equatable, Sendable {
    case opaque, tint, material

    public static func choose(_ kind: FrogSurfaceKind, amount: Double) -> FrogSurfaceRendering {
        if amount <= 0 { return .opaque }
        if kind == .popover { return .tint }
        return .material
    }
}

extension View {
    /// Frog's one background for windows, sidebars, popovers and floating panels. Opaque (transparency 0, Reduce
    /// Transparency or Increase Contrast) is a plain fill with no blur at all; translucent is a blur under the
    /// theme's colour. Put it once on the root of a surface, never on its rows.
    public func frogSurface(_ kind: FrogSurfaceKind, cornerRadius: CGFloat? = nil,
                            cornerStyle: RoundedCornerStyle = .continuous) -> some View {
        modifier(FrogSurfaceModifier(kind: kind, radius: cornerRadius ?? kind.defaultRadius, style: cornerStyle))
    }

    /// Popups and floating panels: the panel surface, a faint edge, the panel corner. `pill` is for 36-point
    /// status pills.
    public func frogPanel(pill: Bool = false) -> some View {
        modifier(FrogPanelSurface(corner: pill ? FrogStyle.pillRadius : FrogStyle.panelRadius, pill: pill))
    }

    /// The card every grouped surface uses: lists, tables, settings groups, previews.
    public func frogCardSurface() -> some View {
        modifier(FrogCardSurface())
    }

    /// The fill every filled control shares: secondary buttons, fields, search boxes, segments. `faded` draws the
    /// fill of a disabled control at `disabledOpacity`.
    public func frogControlSurface(hovering: Bool = false, pressed: Bool = false,
                                   height: CGFloat? = FrogStyle.controlHeight, capsule: Bool = false,
                                   radius: CGFloat? = nil, faded: Bool = false) -> some View {
        modifier(FrogControlSurface(hovering: hovering, pressed: pressed, height: height, capsule: capsule,
                                    radius: radius, faded: faded))
    }

    /// A row that highlights on hover and when chosen, as in lists, menus and the sidebar.
    public func frogRowHighlight(hovering: Bool, selected: Bool = false) -> some View {
        modifier(RowHighlight(hovering: hovering, selected: selected))
    }

    /// A list row that keeps its own hover state.
    public func frogHoverRow(selected: Bool = false) -> some View {
        modifier(HoverRowHighlight(selected: selected))
    }
}

private struct FrogSurfaceModifier: ViewModifier {
    let kind: FrogSurfaceKind
    let radius: CGFloat
    let style: RoundedCornerStyle
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let amount = FrogAppearance.shared.settings.effectiveTransparency(
            popup: kind.isPopup, reduceTransparency: reduceTransparency, increasedContrast: contrast == .increased)
        content
            .background { FrogSurfaceBackground(kind: kind, radius: radius, style: style, amount: amount) }
            .environment(\.frogPopupSurface, kind.isPopup)
    }
}

private struct FrogSurfaceBackground: View {
    let kind: FrogSurfaceKind
    let radius: CGFloat
    let style: RoundedCornerStyle
    let amount: Double

    private var color: Color {
        switch kind {
        case .window, .hud: FrogStyle.canvas
        case .sidebar: FrogStyle.opaqueSidebar
        case .popover: FrogStyle.surface
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: style)
        let tint = color.opacity(1 - amount * FrogSurfaceKind.strength)
        ZStack {
            switch FrogSurfaceRendering.choose(kind, amount: amount) {
            case .opaque: shape.fill(color)
            case .tint: shape.fill(tint)
            case .material:
                FrogMaterial(material: kind.material, cornerRadius: radius > 0 ? radius : nil)
                    .overlay(shape.fill(tint))
                    .overlay {
                        if kind == .hud {
                            shape.fill(LinearGradient(colors: [FrogStyle.glassSheen, .clear], startPoint: .top, endPoint: .center))
                        }
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A behind-window blur, masked to a corner radius so its square corners never leak behind a rounded panel.
public struct FrogMaterial: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public var cornerRadius: CGFloat?

    public init(material: NSVisualEffectView.Material, cornerRadius: CGFloat? = nil) {
        self.material = material
        self.cornerRadius = cornerRadius
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = MaskedEffectView()
        view.blendingMode = .behindWindow
        // Active even in non-activating panels: the blur must not depend on focus.
        view.state = .active
        updateNSView(view, context: context)
        return view
    }

    public func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        (view as? MaskedEffectView)?.radius = cornerRadius
    }

    private final class MaskedEffectView: NSVisualEffectView {
        var radius: CGFloat? {
            didSet { if radius != oldValue { maskedSize = nil; needsLayout = true } }
        }
        private var maskedSize: NSSize?

        override func layout() {
            super.layout()
            guard maskedSize != bounds.size else { return }
            maskedSize = bounds.size
            guard let radius, bounds.width > 0, bounds.height > 0 else { maskImage = nil; return }
            maskImage = NSImage(size: bounds.size, flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
                return true
            }
        }
    }
}

private struct FrogPanelSurface: ViewModifier {
    let corner: CGFloat
    let pill: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let appearance = FrogAppearance.shared
        let shape = RoundedRectangle(cornerRadius: corner, style: pill ? .circular : .continuous)
        let glass = appearance.settings.effectiveTransparency(popup: true, reduceTransparency: reduceTransparency,
                                                              increasedContrast: contrast == .increased) > 0
        content
            .environment(\.frogDenseContainer, true)
            .frogSurface(.hud, cornerRadius: corner, cornerStyle: pill ? .circular : .continuous)
            .overlay { FrogGlowLayer(radius: corner).clipShape(shape) }
            .foregroundStyle(FrogStyle.ink)
            .tint(FrogStyle.accent)
            .clipShape(shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(FrogStyle.ink)
                } else if glass {
                    shape.strokeBorder(LinearGradient(colors: [FrogStyle.glassEdge, FrogStyle.hairline, FrogStyle.hairline],
                                                      startPoint: .top, endPoint: .bottom))
                } else {
                    shape.strokeBorder(FrogStyle.hairline)
                }
            }
            .preferredColorScheme(appearance.preferredColorScheme)
    }
}

private struct FrogCardSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: FrogStyle.cardRadius, style: .continuous)
        // No border: the card is a thin layer over the page. Increase Contrast brings the outline back.
        content.environment(\.frogDenseContainer, true)
            .background(FrogStyle.card, in: shape)
            .clipShape(shape)
            .overlay { if contrast == .increased { shape.strokeBorder(FrogStyle.muted) } }
    }
}

private struct FrogControlSurface: ViewModifier {
    let hovering: Bool
    let pressed: Bool
    let height: CGFloat?
    let capsule: Bool
    let radius: CGFloat?
    let faded: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.frogKeyboardSurface) private var keyboardSurface

    func body(content: Content) -> some View {
        let corner = radius ?? (capsule ? (height ?? FrogStyle.controlHeight) / 2 : FrogStyle.controlRadius)
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        content.frame(minHeight: height)
            .background {
                ZStack {
                    shape.fill(FrogStyle.control).opacity(faded ? FrogStyle.disabledOpacity : 1)
                    shape.fill(pressed ? FrogStyle.pressed : hovering ? FrogStyle.hover : .clear)
                        .animation(FrogMotion.hover(hovering || pressed, keyboardSurface: keyboardSurface),
                                   value: hovering || pressed)
                }
            }
            .overlay { if contrast == .increased { shape.strokeBorder(FrogStyle.muted) } }
            .contentShape(shape)
    }
}

private struct RowHighlight: ViewModifier {
    let hovering: Bool
    let selected: Bool
    @Environment(\.frogKeyboardSurface) private var keyboardSurface
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous)
        content.background {
            shape.fill(selected ? FrogStyle.selection : hovering ? FrogStyle.hover : .clear)
                .animation(FrogMotion.hover(hovering, keyboardSurface: keyboardSurface), value: hovering)
        }
        .contentShape(shape)
    }
}

private struct HoverRowHighlight: ViewModifier {
    let selected: Bool
    @State private var hovering = false
    func body(content: Content) -> some View {
        content.frogRowHighlight(hovering: hovering, selected: selected).onHover { hovering = $0 }
    }
}

extension View {
    /// Fades the bottom edge of a scroll view, so a row cut off by it reads as "more below". Apply to the
    /// `ScrollView`. No state and no geometry reads.
    public func bottomScrollFade(height: CGFloat = 20) -> some View {
        contentMargins(.bottom, height, for: .scrollContent).mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: height)
            }
        }
    }

    /// Fades the top edge of a scroll view, so a row scrolled up under a field above it slips away softly.
    public func topScrollFade(height: CGFloat = 12) -> some View {
        contentMargins(.top, height, for: .scrollContent).mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom).frame(height: height)
                Rectangle()
            }
        }
    }
}
