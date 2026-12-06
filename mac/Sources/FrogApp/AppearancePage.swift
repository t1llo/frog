import FrogKit
import SwiftUI

/// How Frog looks: light or dark, a theme, the accent, and how much glass and glow its windows and panels have.
/// Every change applies at once and is saved.
struct AppearancePage: View {
    private var appearance: FrogAppearance { FrogAppearance.shared }
    private var settings: Appearance { appearance.settings }

    var body: some View {
        FrogPage {
            FrogSection("Appearance") {
                FrogRow("Mode") {
                    FrogSegments(Appearance.Mode.allCases, selected: settings.mode, title: \.title) { mode in
                        appearance.update { $0.mode = mode }
                    }
                }
                FrogRow("Look", caption: "Transparency and glow together") {
                    FrogDropdown(selected: Appearance.Look.matching(settings), sections: [
                        FrogDropdownSection(values: Appearance.Look.allCases.map(Optional.some)),
                    ], placeholder: "Custom", item: { FrogDropdownItem($0?.title ?? "Custom") }) { look in
                        appearance.update { look?.apply(to: &$0) }
                    }
                }
            }
            FrogSection("Theme") {
                ThemeGrid(selected: settings.theme) { theme in appearance.update { $0.theme = theme } }
                    .padding(.vertical, FrogStyle.space10)
            }
            FrogSection("Accent") {
                FrogRow("Theme accent", caption: "Each theme's own colour for switches, selection and the main action") {
                    Toggle("Theme accent", isOn: binding(\.useThemeAccent))
                }
                if !settings.useThemeAccent {
                    FrogRow("Colour") {
                        AccentSwatches(selected: settings.accentHex) { hex in appearance.update { $0.accentHex = hex } }
                    }
                }
            }
            FrogSection("Glass", footer: "Reduce Transparency and Increase Contrast in System Settings turn glass and glow off.") {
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
            HStack {
                Spacer()
                Button("Reset Appearance") { appearance.apply(Appearance()) }
                    .disabled(settings == Appearance())
            }
        }
    }

    private func binding<T>(_ key: WritableKeyPath<Appearance, T>) -> Binding<T> {
        Binding(get: { appearance.settings[keyPath: key] }, set: { value in appearance.update { $0[keyPath: key] = value } })
    }

    private func slider(_ key: WritableKeyPath<Appearance, Double>) -> some View {
        Slider(value: binding(key), in: 0...1).frame(width: 200).controlSize(.small)
    }
}

/// Every theme as a small card: its canvas, a surface with text, and its accent and status colours, drawn in the
/// appearance on screen.
private struct ThemeGrid: View {
    let selected: Appearance.Theme
    let choose: (Appearance.Theme) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: FrogStyle.space10)], spacing: FrogStyle.space10) {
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
        Button(action: action) {
            VStack(alignment: .leading, spacing: FrogStyle.space6) {
                VStack(alignment: .leading, spacing: FrogStyle.space4) {
                    Text("Aa").font(FrogType.bodyMedium).foregroundStyle(Color(palette.ink))
                    HStack(spacing: 3) {
                        ForEach([palette.accent, palette.good, palette.warning, palette.critical, palette.muted], id: \.self) {
                            Circle().fill(Color($0)).frame(width: 7, height: 7)
                        }
                    }
                }
                .padding(FrogStyle.space8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(palette.surface), in: RoundedRectangle(cornerRadius: FrogStyle.smallRadius + 2, style: .continuous))
                .padding(FrogStyle.space6)
                .background(Color(palette.canvas), in: RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous)
                        .strokeBorder(selected ? FrogStyle.accent : FrogStyle.hairline, lineWidth: selected ? 2 : 1)
                }
                Text(theme.title).font(selected ? FrogType.bodyMedium : FrogType.small)
                    .foregroundStyle(selected || hovering ? FrogStyle.ink : FrogStyle.muted)
                    .padding(.horizontal, FrogStyle.space2)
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
