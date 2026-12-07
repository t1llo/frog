import Foundation

/// An sRGB colour, 0 to 1 per channel. The design system works out its colours on these, so contrast and themes are
/// plain arithmetic that tests check without AppKit.
public struct RGB: Hashable, Sendable {
    public var red, green, blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red; self.green = green; self.blue = blue
    }

    public init(_ hex: UInt32) {
        red = Double((hex >> 16) & 255) / 255
        green = Double((hex >> 8) & 255) / 255
        blue = Double(hex & 255) / 255
    }

    /// Six hex digits, with or without a leading '#'; nil for anything else.
    public init?(hex: String) {
        var text = Substring(hex.trimmingCharacters(in: .whitespaces))
        if text.hasPrefix("#") { text = text.dropFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(value)
    }

    public static let white = RGB(red: 1, green: 1, blue: 1)
    public static let black = RGB(red: 0, green: 0, blue: 0)

    public var hex: String {
        func byte(_ v: Double) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    /// WCAG relative luminance.
    public var luminance: Double {
        func linear(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast ratio, 1 to 21.
    public func contrast(with other: RGB) -> Double {
        let (x, y) = (luminance, other.luminance)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// This colour moved `fraction` of the way to `other`.
    public func blended(_ fraction: Double, with other: RGB) -> RGB {
        RGB(red: red + (other.red - red) * fraction, green: green + (other.green - green) * fraction,
            blue: blue + (other.blue - blue) * fraction)
    }

    public var hsb: (hue: Double, saturation: Double, brightness: Double) {
        let maxV = max(red, green, blue), minV = min(red, green, blue), delta = maxV - minV
        var hue = 0.0
        if delta > 0 {
            if maxV == red { hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxV == green { hue = (blue - red) / delta + 2 }
            else { hue = (red - green) / delta + 4 }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return (hue, maxV == 0 ? 0 : delta / maxV, maxV)
    }
}

/// A colour that is one value in light and another in dark.
public struct ColorPair: Hashable, Sendable {
    public var light: RGB
    public var dark: RGB
    public init(light: RGB, dark: RGB) { self.light = light; self.dark = dark }
    init(_ light: UInt32, _ dark: UInt32) { self.light = RGB(light); self.dark = RGB(dark) }
    public func value(dark isDark: Bool) -> RGB { isDark ? dark : light }
}

/// One appearance's colours by role, once the theme, the accent choice and any overrides are applied.
public struct Palette: Hashable, Sendable {
    public var canvas, sidebar, surface, inset, border, ink, muted: RGB
    public var accent, good, warning, critical: RGB
    /// An explicit colour for text on the accent, from an override; nil picks one by contrast.
    public var onAccentOverride: RGB?

    /// The theme's own colours in one appearance, before any settings.
    public static func preset(_ theme: Appearance.Theme, dark: Bool) -> Palette {
        let base = Self.base(theme, dark: dark), tones = Self.tones(theme)
        return Palette(canvas: RGB(base.0), sidebar: RGB(base.1), surface: RGB(base.2), inset: RGB(base.3),
                       border: RGB(base.4), ink: RGB(base.5), muted: RGB(base.6),
                       accent: themeAccent(theme).value(dark: dark), good: tones.good.value(dark: dark),
                       warning: tones.warning.value(dark: dark), critical: tones.critical.value(dark: dark))
    }

    /// The colours `appearance` draws with in one appearance.
    public static func resolve(_ appearance: Appearance, dark: Bool) -> Palette {
        var palette = preset(appearance.theme, dark: dark)
        if !appearance.useThemeAccent, let custom = RGB(hex: appearance.accentHex) { palette.accent = custom }
        let overrides = dark ? appearance.darkPalette : appearance.lightPalette
        let roles: [(String, WritableKeyPath<Palette, RGB>)] = [
            ("background", \.canvas), ("sidebar", \.sidebar), ("surface", \.surface), ("inset", \.inset),
            ("border", \.border), ("text", \.ink), ("muted", \.muted), ("accent", \.accent), ("good", \.good),
            ("warning", \.warning), ("critical", \.critical),
        ]
        for (name, key) in roles {
            if let hex = overrides[name], let value = RGB(hex: hex) { palette[keyPath: key] = value }
        }
        palette.onAccentOverride = overrides["on-accent"].flatMap { RGB(hex: $0) }
        return palette
    }

    // MARK: Derived colours

    /// The accent as text or a small glyph on a surface: the accent where it reads, otherwise eased toward white in
    /// dark (toward black in light) until it reaches 4.5:1 on light surfaces or 6.2:1 on dark surfaces so tinted
    /// badges (`accentSoft` over dark cards) stay above 4.5:1.
    public var accentText: RGB {
        surface.luminance <= 0.4 ? Self.readable(accent, on: surface, target: 6.2) : Self.readable(accent, on: surface)
    }

    /// `color` eased toward black or white, a tenth at a time, until it reaches 4.5:1 on `background` (or has moved
    /// 80 % of the way).
    public static func readable(_ color: RGB, on background: RGB, target: Double = 4.5) -> RGB {
        let toward: RGB = background.luminance > 0.4 ? .black : .white
        var result = color, step = 0.0
        while result.contrast(with: background) < target && step < 0.8 {
            step += 0.1
            result = color.blended(step, with: toward)
        }
        return result
    }

    /// Text and symbols on an accent fill: white, unless the accent is so light that the theme's dark surface (or a
    /// light theme's text) reads clearly better on it. White wins a near tie, as macOS letters an accent fill.
    public var onAccent: RGB {
        if let onAccentOverride { return onAccentOverride }
        let dark = surface.luminance > 0.4 ? ink : surface
        return accent.contrast(with: .white) >= accent.contrast(with: dark) * 0.8 ? .white : dark
    }

    // MARK: Presets

    /// canvas, sidebar, surface, inset, border, ink, muted.
    private static func base(_ theme: Appearance.Theme, dark: Bool) -> (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) {
        switch (theme, dark) {
        case (.frog, false): (0xFFFFFF, 0xF7F7F5, 0xFFFFFF, 0xF5F5F4, 0xE2E2DF, 0x252525, 0x73736F)
        case (.frog, true): (0x191919, 0x151515, 0x1E1E1F, 0x242424, 0x383839, 0xE8E8E8, 0xA0A0A3)
        case (.tokyoNight, false): (0xE1E2E7, 0xD5D6DB, 0xEBECF0, 0xDADBE0, 0xB4B5BD, 0x343B58, 0x565F89)
        case (.tokyoNight, true): (0x1A1B26, 0x16161E, 0x24283B, 0x1F2335, 0x414868, 0xC0CAF5, 0xA9B1D6)
        case (.catppuccin, false): (0xEFF1F5, 0xE6E9EF, 0xFFFFFF, 0xDCE0E8, 0xBCC0CC, 0x4C4F69, 0x6C6F85)
        case (.catppuccin, true): (0x1E1E2E, 0x181825, 0x313244, 0x242435, 0x45475A, 0xCDD6F4, 0xBAC2DE)
        case (.nord, false): (0xECEFF4, 0xE5E9F0, 0xF8FAFC, 0xE5E9F0, 0xC4CCD8, 0x2E3440, 0x4C566A)
        case (.nord, true): (0x2E3440, 0x272D38, 0x3B4252, 0x323A48, 0x4C566A, 0xECEFF4, 0xD8DEE9)
        case (.gruvbox, false): (0xFBF1C7, 0xF2E5BC, 0xFFF5D4, 0xEBDBB2, 0xD5C4A1, 0x3C3836, 0x665C54)
        case (.gruvbox, true): (0x282828, 0x202020, 0x32302F, 0x3C3836, 0x504945, 0xEBDBB2, 0xBDAE93)
        case (.dracula, false): (0xF5F2FA, 0xECE7F3, 0xFFFFFF, 0xEAE4F2, 0xCFC4DE, 0x302C43, 0x6B617D)
        case (.dracula, true): (0x282A36, 0x21222C, 0x303341, 0x343746, 0x4C5066, 0xF8F8F2, 0xB5B5CB)
        case (.rosePine, false): (0xFAF4ED, 0xF2E9E1, 0xFFFAF3, 0xF2E9E1, 0xDFDAD9, 0x575279, 0x797593)
        case (.rosePine, true): (0x191724, 0x16141F, 0x1F1D2E, 0x26233A, 0x403D52, 0xE0DEF4, 0xAAA6C5)
        case (.solarized, false): (0xFDF6E3, 0xEEE8D5, 0xFFFAEC, 0xEEE8D5, 0xD1CBB8, 0x425A61, 0x657B83)
        case (.solarized, true): (0x002B36, 0x00252F, 0x073642, 0x0C3D49, 0x28505A, 0xD3D9CD, 0x93A1A1)
        case (.everforest, false): (0xFDF6E3, 0xF0EED9, 0xFFFBEB, 0xEAECD4, 0xCDD4BE, 0x4F5850, 0x6F7A64)
        case (.everforest, true): (0x2D353B, 0x272E33, 0x343F44, 0x3D484D, 0x4F5B58, 0xD3C6AA, 0xA7B29C)
        case (.graphite, false): (0xFAFAFB, 0xF0F1F3, 0xFFFFFF, 0xE9EBEF, 0xD9DCE2, 0x242932, 0x626B78)
        case (.graphite, true): (0x17191D, 0x121418, 0x202329, 0x272B32, 0x393F49, 0xE4E7EC, 0xA1A9B5)
        case (.minimal, false): (0xFFFFFF, 0xF5F5F6, 0xFFFFFF, 0xF0F0F2, 0xE4E4E8, 0x23252A, 0x6B6F76)
        case (.minimal, true): (0x0F1011, 0x08090A, 0x141516, 0x1C1C1F, 0x2A2C32, 0xF7F8F8, 0x989DA7)
        // After palettes of the Rex terminal: Merino, Silver Point, Abyssal Trench, Ink Meridian, Midnight Tundra and
        // Porcelain Morning. A palette Rex has in one appearance only borrows the other's neutrals.
        case (.wool, false): (0xF6F7F9, 0xECEEF2, 0xF8F9FB, 0xFAFBFC, 0xD1D2D5, 0x202328, 0x6A6D71)
        case (.wool, true): (0x0C0E11, 0x131519, 0x101319, 0x1E2023, 0x424549, 0xE7EDF3, 0x83878B)
        case (.pewter, false): (0xF4F4F4, 0xEAEAEA, 0xF6F7F9, 0xF7F9FA, 0xCFCFCF, 0x1A1A1A, 0x6A6A6A)
        case (.pewter, true): (0x131313, 0x1A1A1A, 0x171717, 0x232323, 0x474747, 0xB4B4B4, 0x898989)
        case (.deepSea, false): (0xF7F9FA, 0xEEEFF0, 0xF9FBFC, 0xFAFBFC, 0xD0D3D6, 0x303A42, 0x666E75)
        case (.deepSea, true): (0x07101B, 0x0E1621, 0x0B141E, 0x17202B, 0x3A4652, 0xBCCCD8, 0x798894)
        case (.inkwell, false): (0xF7F9FA, 0xEEEFF0, 0xF9FBFC, 0xFAFBFC, 0xD0D3D6, 0x303A42, 0x666E75)
        case (.inkwell, true): (0x111622, 0x181D28, 0x161A25, 0x222632, 0x444A59, 0xCDD6E9, 0x858D9E)
        case (.polarNight, false): (0xF7F9FA, 0xEEEFF0, 0xF9FBFC, 0xFAFBFC, 0xD0D3D6, 0x303A42, 0x666E75)
        case (.polarNight, true): (0x0F141B, 0x161B21, 0x13181E, 0x1F242B, 0x424951, 0xCBD4DD, 0x838B94)
        case (.eggshell, false): (0xF7F9FA, 0xEEEFF0, 0xF9FBFC, 0xFAFBFC, 0xD0D3D6, 0x303A42, 0x666E75)
        case (.eggshell, true): (0x131313, 0x1A1A1A, 0x171717, 0x232323, 0x474747, 0xB4B4B4, 0x898989)
        }
    }

    /// Each theme's own accent.
    public static func themeAccent(_ theme: Appearance.Theme) -> ColorPair {
        switch theme {
        case .frog: ColorPair(0x397A4C, 0xA3D8AF)
        case .tokyoNight: ColorPair(0x34548A, 0x7AA2F7)
        case .catppuccin: ColorPair(0x8839EF, 0xCBA6F7)
        case .nord: ColorPair(0x466A83, 0x88C0D0)
        case .gruvbox: ColorPair(0x9D5500, 0xFABD2F)
        case .dracula: ColorPair(0x7040AE, 0xBD93F9)
        case .rosePine: ColorPair(0xA35169, 0xEBBCBA)
        case .solarized: ColorPair(0x217EAF, 0x2AA198)
        case .everforest: ColorPair(0x587D37, 0xA7C080)
        case .graphite: ColorPair(0x555D69, 0xB8C1D0)
        // Linear's indigo: a grey accent filled primary buttons with near-black in light and washed-out grey in dark.
        case .minimal: ColorPair(0x5E6AD2, 0x5E6AD2)
        case .wool: ColorPair(0x0B60ED, 0x4582F9)
        case .pewter: ColorPair(0x696969, 0x898989)
        case .deepSea: ColorPair(0x2F7D68, 0x57E7C1)
        case .inkwell: ColorPair(0x5A6FA1, 0x88A7F1)
        case .polarNight: ColorPair(0x5E7487, 0x96B7D6)
        case .eggshell: ColorPair(0x1D6ACE, 0x3D7FD4)
        }
    }

    /// Status tones from each theme's own palette: comfortably fine, worth watching, at the limit.
    public static func tones(_ theme: Appearance.Theme) -> (good: ColorPair, warning: ColorPair, critical: ColorPair) {
        switch theme {
        case .frog: (ColorPair(0x2F8F4E, 0x8FD9A0), ColorPair(0xB7791F, 0xE8B866), ColorPair(0xC8443C, 0xF07F78))
        case .tokyoNight: (ColorPair(0x33635C, 0x9ECE6A), ColorPair(0x8F5E15, 0xE0AF68), ColorPair(0x8C4351, 0xF7768E))
        case .catppuccin: (ColorPair(0x40A02B, 0xA6E3A1), ColorPair(0xDF8E1D, 0xF9E2AF), ColorPair(0xD20F39, 0xF38BA8))
        case .nord: (ColorPair(0x4F7F53, 0xA3BE8C), ColorPair(0xA9791C, 0xEBCB8B), ColorPair(0xBF616A, 0xD9737D))
        case .gruvbox: (ColorPair(0x79740E, 0xB8BB26), ColorPair(0xAF3A03, 0xFE8019), ColorPair(0x9D0006, 0xFB4934))
        case .dracula: (ColorPair(0x2E8B4E, 0x50FA7B), ColorPair(0xB26A1B, 0xFFB86C), ColorPair(0xC93B3B, 0xFF5555))
        case .rosePine: (ColorPair(0x286983, 0x9CCFD8), ColorPair(0xC47F1A, 0xF6C177), ColorPair(0xB4637A, 0xEB6F92))
        case .solarized: (ColorPair(0x859900, 0x859900), ColorPair(0xB58900, 0xB58900), ColorPair(0xDC322F, 0xDC322F))
        case .everforest: (ColorPair(0x6F8A00, 0xA7C080), ColorPair(0xC98F00, 0xDBBC7F), ColorPair(0xE0473F, 0xE67E80))
        case .graphite: (ColorPair(0x3E8E5A, 0x7FC796), ColorPair(0xB7791F, 0xDDB46A), ColorPair(0xC4453F, 0xE87C7C))
        case .minimal: (ColorPair(0x2B8A57, 0x4CB782), ColorPair(0xB7791F, 0xF2C94C), ColorPair(0xD0443C, 0xFF7A7A))
        case .wool: (ColorPair(0x14661E, 0x46BD3F), ColorPair(0x995C00, 0xCE9923), ColorPair(0xC6242C, 0xFF7368))
        // Pewter is grey through and through, so status keeps Graphite's tones to stay readable.
        case .pewter: (ColorPair(0x3E8E5A, 0x7FC796), ColorPair(0xB7791F, 0xDDB46A), ColorPair(0xC4453F, 0xE87C7C))
        case .deepSea: (ColorPair(0x3F8D6A, 0x59CA98), ColorPair(0x927D43, 0xD1B361), ColorPair(0xC85E5C, 0xDD6866))
        case .inkwell: (ColorPair(0x608D68, 0x83C08D), ColorPair(0x947C4F, 0xD5B171), ColorPair(0xC3626D, 0xD86C79))
        case .polarNight: (ColorPair(0x638865, 0x86B989), ColorPair(0x937C53, 0xD4B277), ColorPair(0xBE646E, 0xD36F7A))
        case .eggshell: (ColorPair(0x357C3B, 0x5FB066), ColorPair(0x906302, 0xD19A2E), ColorPair(0xB2493C, 0xE0705F))
        }
    }
}

extension Appearance {
    /// The main line of a graph: the accent, except on Minimal with its own accent, where it is indigo.
    public var series: ColorPair {
        let custom = lightPalette["accent"] != nil || darkPalette["accent"] != nil
        if theme == .minimal, useThemeAccent, !custom { return ColorPair(0x5E6AD2, 0x7B84EC) }
        return ColorPair(light: Palette.resolve(self, dark: false).accent, dark: Palette.resolve(self, dark: true).accent)
    }

    /// The second line of a graph: teal, or indigo beside an accent that is green or teal itself.
    public var seriesSecondary: ColorPair {
        let main = series.light.hsb
        if main.saturation > 0.15 && (0.22...0.55).contains(main.hue) { return ColorPair(0x5E6AD2, 0x8C94F0) }
        return ColorPair(0x14928F, 0x4FC4BE)
    }
}
