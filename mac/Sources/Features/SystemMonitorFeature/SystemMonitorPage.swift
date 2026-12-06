import AppKit
import FrogCore
import FrogKit
import SwiftUI

/// System monitor's page: the overview, then the menu bar item and how often readings refresh.
struct SystemMonitorPage: View {
    let model: SystemMonitorModel
    @Bindable var settings: SettingsBox<SystemMonitorSettings>

    /// What the previews show, so every look can be judged on the same load.
    static let sample = MenuReading(cpu: .value(0.42), gpu: .value(0.78), memory: .value(0.61))

    var body: some View {
        FrogPage {
            VStack(alignment: .leading, spacing: FrogStyle.space8) {
                FrogSectionHeader("Load")
                MonitorOverview(model: model, presenter: .page, wide: true)
            }
            FrogSection("Menu bar") {
                FrogRow("Show in the menu bar", caption: "CPU, GPU or memory as a meter; click it for the overview") {
                    Toggle("Show in the menu bar", isOn: $settings.value.menuBarItem).labelsHidden()
                        .toggleStyle(.frogSwitch).controlSize(.small)
                }
                if settings.value.menuBarItem {
                    FrogRow("Readings") {
                        FrogDropdown(selection: $settings.value.menuBarReadings, options: SystemMonitorSettings.Readings.allCases,
                                     width: 180, title: { $0.title })
                    }
                    MenuBarStyleGallery(sample: "system|\(settings.value.menuBarReadings.rawValue)",
                                        style: settings.value.menuBarStyle, palette: settings.value.menuBarPalette,
                                        render: { style, palette, dark in
                                            var shown = settings.value
                                            shown.menuBarStyle = style
                                            shown.menuBarPalette = palette
                                            return MenuBarMeter.image(MonitorFormat.face(Self.sample, settings: shown, dark: dark))
                                        },
                                        chooseStyle: { settings.value.menuBarStyle = $0 },
                                        choosePalette: { settings.value.menuBarPalette = $0 })
                        .padding(.horizontal, FrogStyle.rowPadding)
                }
                FrogRow("Update every", caption: "Readings are taken only while the meter or an overview is on screen") {
                    FrogSegments(SystemMonitorSettings.intervals, selection: $settings.value.interval) { "\(Int($0)) s" }
                }
            }
        }
    }
}

/// One card per look, each drawn as the menu bar will show it with its name under it; the chosen one has the accent
/// ring and its name in ink. Styles and colours share one grid, so every card is one width.
struct MenuBarStyleGallery: View {
    /// Names what the previews show, such as the readings, so a different sample draws anew.
    let sample: String
    let style: MenuBarMeterStyle
    let palette: MenuBarMeterPalette
    let render: (MenuBarMeterStyle, MenuBarMeterPalette, Bool) -> NSImage
    let chooseStyle: (MenuBarMeterStyle) -> Void
    let choosePalette: (MenuBarMeterPalette) -> Void

    @MainActor private static var cache: [String: NSImage] = [:]
    static let columns = max(MenuBarMeterStyle.allCases.count, MenuBarMeterPalette.allCases.count)

    var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space12) {
            group("Style") {
                DesignTiles(choices: MenuBarMeterStyle.allCases, selected: style, title: \.title,
                            image: { cached($0, palette, $1) }, columns: Self.columns, choose: chooseStyle)
            }
            group("Colors") {
                DesignTiles(choices: MenuBarMeterPalette.allCases, selected: palette, title: \.title,
                            image: { cached(style, $0, $1) }, columns: Self.columns, choose: choosePalette)
            }
        }.padding(.vertical, FrogStyle.space8)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: FrogStyle.space8) {
            Text(title).font(FrogType.body).foregroundStyle(FrogStyle.muted)
            content()
        }.accessibilityElement(children: .contain).accessibilityLabel(title)
    }

    private func cached(_ style: MenuBarMeterStyle, _ palette: MenuBarMeterPalette, _ dark: Bool) -> NSImage {
        let key = "\(sample)|\(style.rawValue)|\(palette.rawValue)|\(dark)"
        if let image = Self.cache[key] { return image }
        let image = render(style, palette, dark)
        Self.cache[key] = image
        return image
    }
}

private struct DesignTiles<Choice: Hashable>: View {
    let choices: [Choice]
    let selected: Choice
    let title: (Choice) -> String
    let image: (Choice, Bool) -> NSImage
    let columns: Int
    let choose: (Choice) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FrogStyle.space10, alignment: .top), count: max(1, columns)),
                  alignment: .leading, spacing: FrogStyle.space10) {
            ForEach(choices, id: \.self) { choice in
                DesignTile(title: title(choice), image: image(choice, scheme == .dark), chosen: choice == selected) { choose(choice) }
            }
        }
    }
}

private struct DesignTile: View {
    let title: String
    let image: NSImage
    let chosen: Bool
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: choose) {
            VStack(spacing: FrogStyle.space6) {
                MenuBarPreviewStrip(image: image, radius: FrogStyle.controlRadius)
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: FrogStyle.controlRadius + 3, style: .continuous)
                        .strokeBorder(chosen ? FrogStyle.accent : hovering ? FrogStyle.hairline : .clear, lineWidth: 2.5))
                Text(title).font(chosen ? FrogType.rowMedium : FrogType.body)
                    .foregroundStyle(chosen ? FrogStyle.ink : FrogStyle.muted).lineLimit(1)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityLabel(title).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// A strip of menu bar with one item on it, at the menu bar's own size and in its light or dark look.
struct MenuBarPreviewStrip: View {
    let image: NSImage
    var radius: CGFloat = FrogStyle.smallRadius
    /// The menu bar's height on a Mac without a notch.
    static let barHeight: CGFloat = 24
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Image(nsImage: image).renderingMode(image.isTemplate ? .template : .original)
            .foregroundStyle(dark ? Color.white : Color.black)
            .frame(maxWidth: .infinity).frame(height: Self.barHeight)
            .background(dark ? Color(white: 0.14) : Color(white: 0.95), in: shape)
            .overlay(shape.strokeBorder(FrogStyle.hairline, lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}
