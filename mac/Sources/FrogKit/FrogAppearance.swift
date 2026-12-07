import AppKit
public import FrogCore
public import Observation
public import SwiftUI

/// The appearance Frog draws with, observable, so a view that reads a colour re-renders when the theme changes and
/// at no other time. Colours are worked out once per change (`FrogColors`), never per view or per frame.
///
/// The app attaches it to the settings store at launch; the Appearance page changes it through `update`.
@MainActor
@Observable
public final class FrogAppearance {
    public static let shared = FrogAppearance()

    public private(set) var settings: Appearance
    public private(set) var colors: FrogColors
    @ObservationIgnored private var box: SettingsBox<Appearance>?

    public init(settings: Appearance = Appearance()) {
        self.settings = settings
        colors = FrogColors(settings)
    }

    /// Reads the saved appearance and keeps every later change saved.
    public func attach(_ store: SettingsStore) {
        let box = store.box(for: Appearance.id, Appearance.self)
        self.box = box
        apply(box.value)
    }

    /// Changes the appearance, applies it everywhere and saves it.
    public func update(_ change: (inout Appearance) -> Void) {
        var next = settings
        change(&next)
        apply(next)
    }

    public func apply(_ next: Appearance) {
        if next != settings {
            settings = next
            colors = FrogColors(next)
        }
        if let box, box.value != next { box.value = next }
        NSApp?.appearance = switch next.mode {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    /// The colour scheme a floating panel forces, so it follows Frog's mode rather than the app it floats over.
    public var preferredColorScheme: ColorScheme? {
        switch settings.mode {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Every colour token, resolved for one `Appearance`. Each is a dynamic colour that picks its light or dark value
/// when drawn, from values worked out here once.
public struct FrogColors: Sendable {
    public let light: Palette
    public let dark: Palette

    public let canvas, sidebarOpaque, surface, inset, border, ink, muted, placeholder: Color
    public let accent, accentSoft, accentText, onAccent, good, warning, critical: Color
    public let hover, pressed, card, control, track, separator, hairline, selection, sidebar, skeleton: Color
    public let switchTrack, switchOnInactive, footerBand, glassSheen, glassEdge: Color
    public let series, seriesSecondary: Color

    public init(_ appearance: Appearance) {
        let light = Palette.resolve(appearance, dark: false), dark = Palette.resolve(appearance, dark: true)
        self.light = light
        self.dark = dark
        func role(_ key: KeyPath<Palette, RGB>) -> Color { .frog(light: light[keyPath: key], dark: dark[keyPath: key]) }
        func ink(_ lightAlpha: Double, _ darkAlpha: Double) -> Color {
            .frog(light: light.ink, dark: dark.ink, lightAlpha: lightAlpha, darkAlpha: darkAlpha)
        }
        canvas = role(\.canvas)
        sidebarOpaque = role(\.sidebar)
        surface = role(\.surface)
        inset = role(\.inset)
        border = role(\.border)
        self.ink = role(\.ink)
        muted = role(\.muted)
        placeholder = .frog(light: light.muted, dark: dark.muted, lightAlpha: 0.72, darkAlpha: 0.72)
        accent = role(\.accent)
        accentSoft = .frog(light: light.accent, dark: dark.accent, lightAlpha: 0.15, darkAlpha: 0.15)
        accentText = .frog(light: light.accentText, dark: dark.accentText)
        onAccent = .frog(light: light.onAccent, dark: dark.onAccent)
        good = role(\.good)
        warning = role(\.warning)
        critical = role(\.critical)
        // Neutral layers of the text colour over whatever they sit on, so they read the same in every theme. Dark
        // themes need the stronger layer; Light mode needs a clear 3-step lift (canvas → card → control) and a
        // distinct footer band so white popups and pages feel layered without divider lines.
        hover = ink(0.055, 0.05)
        pressed = ink(0.11, 0.1)
        card = ink(0.048, 0.075)
        control = ink(0.08, 0.12)
        track = ink(0.10, 0.13)
        separator = ink(0.10, 0.15)
        hairline = ink(0.11, 0.12)
        selection = ink(0.09, 0.1)
        sidebar = ink(0.038, 0.045)
        skeleton = ink(0.12, 0.14)
        switchTrack = ink(0.14, 0.22)
        switchOnInactive = ink(0.38, 0.42)
        footerBand = .frog(light: light.ink, dark: .black, lightAlpha: 0.055, darkAlpha: 0.22)
        glassSheen = .frog(light: .white, dark: .white, lightAlpha: 0.18, darkAlpha: 0.05)
        glassEdge = .frog(light: .white, dark: .white, lightAlpha: 0.7, darkAlpha: 0.22)
        let series = appearance.series, secondary = appearance.seriesSecondary
        self.series = .frog(light: series.light, dark: series.dark)
        seriesSecondary = .frog(light: secondary.light, dark: secondary.dark)
    }

    /// The palette of one appearance.
    public func palette(dark isDark: Bool) -> Palette { isDark ? dark : light }
}

extension Color {
    /// A colour that is `light` in light mode and `dark` in dark mode, resolved by AppKit when drawn.
    public static func frog(light: RGB, dark: RGB, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let value = isDark ? dark : light
            return NSColor(srgbRed: value.red, green: value.green, blue: value.blue, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }

    /// One sRGB colour.
    public init(_ rgb: RGB, opacity: Double = 1) {
        self.init(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: opacity)
    }
}
