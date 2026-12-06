public import SwiftUI

/// The light inside Frog's glass: a soft glow in the accent's colours, high on the leading side where light usually
/// falls. `frogPanel()` draws it on floating panels; a view never adds it itself. Drawn with gradients (no shader,
/// no timer unless it drifts), and off while macOS reduces transparency or increases contrast.
struct FrogGlowLayer: View {
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(PanelPresentation.self) private var presentation: PanelPresentation?

    static func isPaused(presentation: PanelPresentation?) -> Bool {
        !(presentation?.isPresented ?? true)
    }

    var body: some View {
        let settings = FrogAppearance.shared.settings
        let style = settings.effectiveGlow(reduceTransparency: reduceTransparency, increasedContrast: contrast == .increased)
        if style != .off {
            let palette = FrogAppearance.shared.colors.palette(dark: scheme == .dark)
            let hues = FrogGlow.hues(of: palette.accent)
            let strength = settings.effectiveGlowStrength * (scheme == .dark ? 0.55 : 0.4)
            if settings.glowMotion && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 20, paused: Self.isPaused(presentation: presentation))) { context in
                    FrogGlowField(style: style, hues: hues, strength: strength,
                                  phase: context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600))
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            } else {
                FrogGlowField(style: style, hues: hues, strength: strength, phase: 0)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

private struct FrogGlowField: View {
    let style: Appearance.Glow
    let hues: [Color]
    let strength: Double
    let phase: Double

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size, reach = max(size.width, size.height)
            let drift = CGFloat(sin(phase / 9)) * 0.06
            ZStack {
                switch style {
                case .off: EmptyView()
                case .halo:
                    spot(hues[0], at: UnitPoint(x: 0.28 + drift, y: 0.08), reach: reach * 0.7)
                case .aurora:
                    spot(hues[0], at: UnitPoint(x: 0.2 + drift, y: 0.05), reach: reach * 0.6)
                    spot(hues[1], at: UnitPoint(x: 0.75 - drift, y: 0.15), reach: reach * 0.5)
                case .prism:
                    spot(hues[0], at: UnitPoint(x: 0.15, y: 0.1 + drift), reach: reach * 0.45)
                    spot(hues[1], at: UnitPoint(x: 0.5 + drift, y: 0.0), reach: reach * 0.45)
                    spot(hues[2], at: UnitPoint(x: 0.85, y: 0.1 - drift), reach: reach * 0.45)
                }
            }
            .blendMode(.plusLighter)
        }
    }

    private func spot(_ color: Color, at point: UnitPoint, reach: CGFloat) -> some View {
        RadialGradient(colors: [color.opacity(strength), color.opacity(0)], center: point, startRadius: 0, endRadius: reach)
    }
}

public enum FrogGlow {
    /// The accent and its two neighbours on the colour wheel, saturated enough to glow. A grey accent lights in a
    /// cool blue.
    public static func hues(of accent: RGB) -> [Color] {
        var (hue, saturation, brightness) = accent.hsb
        if saturation < 0.08 { hue = 0.6 }
        func shifted(_ offset: Double) -> Color {
            Color(hue: (hue + offset + 1).truncatingRemainder(dividingBy: 1),
                  saturation: min(0.85, max(0.55, saturation * 1.25)), brightness: max(0.8, brightness))
        }
        return [shifted(0), shifted(0.1), shifted(-0.12)]
    }
}
