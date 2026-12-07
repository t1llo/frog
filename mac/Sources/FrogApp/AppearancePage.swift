import FrogKit
import SwiftUI

/// How Frog looks: colour scheme, window surface, theme, accent, and how much glass and glow its windows and panels
/// have. Every change applies at once and is saved.
struct AppearancePage: View {
    @Environment(\.colorScheme) private var activeColorScheme
    private var appearance: FrogAppearance { FrogAppearance.shared }
    private var settings: Appearance { appearance.settings }

    private enum WindowSurface: String, CaseIterable {
        case classic, glass

        var title: String {
            switch self {
            case .classic: "Classic"
            case .glass: "Glass"
            }
        }
    }

    private var surface: WindowSurface {
        settings.transparency > 0.005 || settings.popupTransparency > 0.005 ? .glass : .classic
    }

    var body: some View {
        FrogPage {
            FrogPageHeader("Appearance", subtitle: "Theme, colors and glass") {
                if settings != Appearance() {
                    Button("Reset") { appearance.apply(Appearance()) }
                }
            }
            FrogSection("Style") {
                schemeAndSurface
                VStack(alignment: .leading, spacing: FrogStyle.space8) {
                    HStack(alignment: .firstTextBaseline, spacing: FrogStyle.space6) {
                        SectionCaption("Theme")
                        Text(Appearance.Theme.allCases.count.formatted())
                            .font(FrogType.caption.monospacedDigit())
                            .foregroundStyle(FrogStyle.muted)
                    }
                    ThemeGrid(selected: settings.theme) { theme in appearance.update { $0.theme = theme } }
                }
                .padding(.vertical, FrogStyle.space10)
            }
            FrogSection("Accent") {
                FrogRow("Theme accent", caption: "Each theme's own color for switches, selection and the main action") {
                    Toggle("Theme accent", isOn: binding(\.useThemeAccent))
                }
                if !settings.useThemeAccent {
                    FrogRow("Color") {
                        AccentSwatches(selected: settings.accentHex) { hex in appearance.update { $0.accentHex = hex } }
                    }
                }
            }
            FrogSection("Glass", footer: "Reduce Transparency and Increase Contrast in System Settings turn glass and glow off.") {
                FrogRow("Look", caption: "Transparency and glow presets") {
                    FrogDropdown(selected: Appearance.Look.matching(settings), sections: [
                        FrogDropdownSection(values: Appearance.Look.allCases.map(Optional.some)),
                    ], placeholder: "Custom", item: { FrogDropdownItem($0?.title ?? "Custom") }) { look in
                        appearance.update { look?.apply(to: &$0) }
                    }
                }
                FrogRow("Window transparency") { slider(\.transparency) }
                FrogRow("Panel transparency", caption: "Command bar, clipboard history and switchers") { slider(\.popupTransparency) }
                FrogRow("Glow") {
                    FrogDropdown(selection: binding(\.glow), options: Appearance.Glow.allCases, title: \.title)
                }
                if settings.glow != .off {
                    FrogRow("Glow strength") { slider(\.glowStrength) }
                    FrogRow("Glow drifts", caption: "Still while Reduce Motion is on") {
                        Toggle("Glow drifts", isOn: binding(\.glowMotion))
                    }
                }
            }
        }
    }

    private var schemeAndSurface: some View {
        HStack(alignment: .top, spacing: FrogStyle.space16) {
            AppearanceTileGroup("Color scheme") {
                ForEach(Appearance.Mode.allCases, id: \.self) { mode in
                    AppearanceSketchTile(title: mode.title, selected: settings.mode == mode) {
                        WindowSketch(scheme: mode, glass: false)
                    } choose: {
                        appearance.update { $0.mode = mode }
                    }
                }
            }
            Spacer().frame(width: FrogStyle.space12)
            AppearanceTileGroup("Window surface") {
                let surfaceScheme: Appearance.Mode = activeColorScheme == .dark ? .dark : .light
                ForEach(WindowSurface.allCases, id: \.self) { kind in
                    AppearanceSketchTile(title: kind.title, selected: surface == kind) {
                        WindowSketch(scheme: surfaceScheme, glass: kind == .glass, shapesBehind: true)
                    } choose: {
                        guard surface != kind else { return }
                        appearance.update { value in
                            if kind == .classic {
                                Appearance.Look.solid.apply(to: &value)
                            } else {
                                Appearance.Look.frosted.apply(to: &value)
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, FrogStyle.space10)
        .padding(.bottom, FrogStyle.space6)
    }

    private func binding<T>(_ key: WritableKeyPath<Appearance, T>) -> Binding<T> {
        Binding(get: { appearance.settings[keyPath: key] }, set: { value in appearance.update { $0[keyPath: key] = value } })
    }

    private func slider(_ key: WritableKeyPath<Appearance, Double>) -> some View {
        Slider(value: binding(key), in: 0...1).frame(width: 200).controlSize(.small)
    }
}

/// A labelled group of visual sketch tiles (Color scheme, Window surface).
private struct AppearanceTileGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space8) {
            SectionCaption(title)
            HStack(alignment: .top, spacing: FrogStyle.space10) { content }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// One visual choice drawn as a mini-window sketch with its label below and an accent ring when chosen.
private struct AppearanceSketchTile<Picture: View>: View {
    let title: String
    let selected: Bool
    @ViewBuilder let picture: Picture
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: choose) {
            VStack(spacing: FrogStyle.space6) {
                picture
                    .frame(width: 76, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous)
                        .strokeBorder(FrogStyle.ink.opacity(0.14), lineWidth: 0.75))
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: FrogStyle.controlRadius + 3, style: .continuous)
                        .strokeBorder(selected ? FrogStyle.accent : hovering ? FrogStyle.hairline : .clear, lineWidth: 2))
                Text(title)
                    .font(selected ? FrogType.bodyMedium : FrogType.small)
                    .foregroundStyle(selected || hovering ? FrogStyle.ink : FrogStyle.muted)
                    .lineLimit(1)
                    .fixedSize()
            }
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A mini Frog window sketch: Light, Dark, or diagonally split for System; optionally with a soft band behind the
/// window so Classic (opaque) and Glass (translucent) read apart immediately.
private struct WindowSketch: View {
    let scheme: Appearance.Mode
    let glass: Bool
    var shapesBehind = false

    var body: some View {
        ZStack {
            switch scheme {
            case .light: desktop(dark: false)
            case .dark: desktop(dark: true)
            case .system:
                ZStack {
                    desktop(dark: false)
                    desktop(dark: true).mask(DiagonalHalf())
                }
            }
            if shapesBehind { backdropBand }
            switch scheme {
            case .light: window(dark: false)
            case .dark: window(dark: true)
            case .system:
                ZStack {
                    window(dark: false)
                    window(dark: true).mask(DiagonalHalf())
                }
            }
        }
    }

    private func desktop(dark: Bool) -> some View {
        LinearGradient(
            colors: dark ? [Color(white: 0.28), Color(white: 0.12)] : [Color(white: 0.96), Color(white: 0.84)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var backdropBand: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: [FrogStyle.accent.opacity(0.90), FrogTint.indigo.color.opacity(0.75)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 44, height: 44)
                .offset(x: -18, y: -12)
            Circle()
                .fill(LinearGradient(colors: [FrogTint.teal.color.opacity(0.80), FrogStyle.accent.opacity(0.65)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 40, height: 40)
                .offset(x: 20, y: 14)
            Capsule(style: .continuous)
                .fill(LinearGradient(colors: [FrogTint.indigo.color.opacity(0.85), FrogStyle.accent.opacity(0.90), FrogTint.teal.color.opacity(0.75)],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: 112, height: 18)
                .rotationEffect(.degrees(-26))
        }
    }

    private func window(dark: Bool) -> some View {
        let base = dark ? Color(white: 0.12) : Color(white: 0.98)
        let pane = dark ? Color.white.opacity(0.15) : Color.black.opacity(0.09)
        let stroke = glass
            ? (dark ? Color.white.opacity(0.32) : Color.white.opacity(0.82))
            : Color.black.opacity(0.24)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                ForEach([Color.red, .yellow, .green], id: \.self) {
                    Circle().fill($0.opacity(0.85)).frame(width: 4, height: 4)
                }
            }
            RoundedRectangle(cornerRadius: FrogStyle.smallRadius / 2).fill(pane).frame(height: 9)
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: FrogStyle.smallRadius / 2).fill(pane)
                RoundedRectangle(cornerRadius: FrogStyle.smallRadius / 2).fill(pane)
            }
        }
        .padding(5)
        .frame(width: 50, height: 38)
        .background(base.opacity(glass ? 0.50 : 1), in: RoundedRectangle(cornerRadius: FrogStyle.smallRadius + 2, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FrogStyle.smallRadius + 2, style: .continuous)
            .strokeBorder(stroke, lineWidth: glass ? 0.75 : 0.5))
    }
}

/// The lower-right half of a rectangle for the System colour-scheme tile's dark side.
private struct DiagonalHalf: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX + 6, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX - 6, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// Every theme as a crisp mini-window swatch in its own colours, drawn in the active Light or Dark appearance.
private struct ThemeGrid: View {
    let selected: Appearance.Theme
    let choose: (Appearance.Theme) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: FrogStyle.space10, alignment: .top)],
                  alignment: .leading, spacing: FrogStyle.space12) {
            ForEach(Appearance.Theme.allCases, id: \.self) { theme in
                ThemeCard(theme: theme, dark: scheme == .dark, selected: theme == selected) { choose(theme) }
            }
        }
    }
}

private struct ThemeCard: View {
    let theme: Appearance.Theme
    let dark: Bool
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let palette = Palette.preset(theme, dark: dark)
        let canvas = Color(palette.canvas)
        let ink = Color(palette.ink)
        let accent = Color(palette.accent)
        let dots = [palette.accent, palette.good, palette.warning, palette.critical, palette.muted]
        Button(action: action) {
            VStack(spacing: FrogStyle.space6) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: FrogStyle.space6) {
                        Text("Aa")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(ink)
                        Spacer(minLength: 2)
                        RoundedRectangle(cornerRadius: FrogStyle.smallRadius, style: .continuous)
                            .fill(Color(palette.sidebar))
                            .overlay(
                                RoundedRectangle(cornerRadius: FrogStyle.smallRadius, style: .continuous)
                                    .strokeBorder(ink.opacity(0.12), lineWidth: 0.5)
                            )
                            .frame(width: 20, height: 18)
                        RoundedRectangle(cornerRadius: FrogStyle.smallRadius, style: .continuous)
                            .fill(accent)
                            .frame(width: 8, height: 18)
                    }
                    HStack(spacing: -3) {
                        ForEach(Array(dots.enumerated()), id: \.offset) { _, dot in
                            Circle()
                                .fill(Color(dot))
                                .frame(width: 12, height: 12)
                                .overlay(Circle().strokeBorder(canvas, lineWidth: 1))
                        }
                    }
                }
                .padding(.horizontal, FrogStyle.space10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .frame(height: 60)
                .background(canvas, in: RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous)
                    .strokeBorder(ink.opacity(dark ? 0.14 : 0.18), lineWidth: 0.75))
                .padding(3)
                .overlay {
                    RoundedRectangle(cornerRadius: FrogStyle.controlRadius + 3, style: .continuous)
                        .strokeBorder(selected ? FrogStyle.accent : hovering ? FrogStyle.hairline : .clear, lineWidth: 2)
                }
                Text(theme.title)
                    .font(selected ? FrogType.bodyMedium : FrogType.small)
                    .foregroundStyle(selected || hovering ? FrogStyle.ink : FrogStyle.muted)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(theme.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A row of accent colours to choose from.
private struct AccentSwatches: View {
    let selected: String
    let choose: (String) -> Void

    var body: some View {
        HStack(spacing: FrogStyle.space6) {
            ForEach(FrogTint.allCases, id: \.self) { tint in
                let hex = tint.rgb.hex
                Button { choose(hex) } label: {
                    Circle().fill(tint.color).frame(width: 18, height: 18)
                        .overlay { if selected.uppercased() == hex { Circle().strokeBorder(.white, lineWidth: 2).padding(2) } }
                }
                .buttonStyle(.plain).help(tint.rawValue.capitalized).accessibilityLabel(tint.rawValue.capitalized)
                .accessibilityAddTraits(selected.uppercased() == hex ? .isSelected : [])
            }
        }
    }
}
