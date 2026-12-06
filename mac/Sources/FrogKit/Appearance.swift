public import FrogCore

/// How Frog looks: light or dark, a theme, an accent, how translucent its windows and panels are, and the glow
/// inside its glass. Stored under `Appearance.id` in the settings file like a feature's settings; every field has a
/// default, so a file from an older or newer Frog always reads.
public struct Appearance: FeatureSettings {
    /// Where these settings live in the settings file.
    public static let id: FeatureID = "appearance"

    public enum Mode: String, Codable, CaseIterable, Sendable {
        case system, light, dark
        public var title: String {
            switch self {
            case .system: "System"
            case .light: "Light"
            case .dark: "Dark"
            }
        }
    }

    public enum Theme: String, Codable, CaseIterable, Sendable {
        case minimal, frog, tokyoNight, catppuccin, nord, gruvbox, dracula, rosePine, solarized, everforest, graphite,
             wool, pewter, deepSea, inkwell, polarNight, eggshell

        public var title: String {
            switch self {
            case .minimal: "Minimal"
            case .frog: "Frog"
            case .tokyoNight: "Tokyo Night"
            case .catppuccin: "Catppuccin"
            case .nord: "Nord"
            case .gruvbox: "Gruvbox"
            case .dracula: "Dracula"
            case .rosePine: "Rosé Pine"
            case .solarized: "Solarized"
            case .everforest: "Everforest"
            case .graphite: "Graphite"
            case .wool: "Wool"
            case .pewter: "Pewter"
            case .deepSea: "Deep Sea"
            case .inkwell: "Inkwell"
            case .polarNight: "Polar Night"
            case .eggshell: "Eggshell"
            }
        }
    }

    /// A light drawn inside Frog's glass: a soft glow in the accent's colours.
    public enum Glow: String, Codable, CaseIterable, Sendable {
        case off, halo, aurora, prism
        public var title: String {
            switch self {
            case .off: "Off"
            case .halo: "Halo"
            case .aurora: "Aurora"
            case .prism: "Prism"
            }
        }
    }

    /// The accent Frog had before themes chose their own; a custom accent equal to it means "the theme's".
    public static let legacyAccentHex = "A3D8AF"
    public static let defaultGlowStrength = 0.6
    /// The roles a palette override may set.
    public static let paletteKeys = ["background", "sidebar", "surface", "inset", "border", "text", "muted", "accent",
                                     "on-accent", "good", "warning", "critical"]

    public var mode: Mode = .system
    public var theme: Theme = .minimal
    /// Use the theme's own accent; false uses `accentHex`.
    public var useThemeAccent: Bool = true
    /// Six-digit RGB, without '#'.
    public var accentHex: String = Appearance.legacyAccentHex
    /// Zero is opaque; one is the strongest material translucency. For windows.
    public var transparency: Double = 0
    /// The same for popups and floating panels.
    public var popupTransparency: Double = 0
    public var glow: Glow = .off
    /// How bright the glow is, from 0 to 1.
    public var glowStrength: Double = Appearance.defaultGlowStrength
    /// The glow drifts slowly. Still under Reduce Motion.
    public var glowMotion: Bool = true
    /// Partial overrides of a theme's colours by role (`paletteKeys`), six-digit hex. Missing roles keep the theme's.
    public var lightPalette: [String: String] = [:]
    public var darkPalette: [String: String] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case mode, theme, useThemeAccent, accentHex, transparency, popupTransparency, glow, glowStrength, glowMotion,
             lightPalette, darkPalette
    }

    /// Every field is optional in the file, and a value this build does not know (a theme from a newer Frog) falls
    /// back to its default rather than failing the whole appearance.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        mode = value(.mode, Mode.system)
        theme = value(.theme, Theme.minimal)
        accentHex = value(.accentHex, Appearance.legacyAccentHex)
        // The old app left this unset and meant "theme accent" while the accent was still the legacy green.
        useThemeAccent = value(.useThemeAccent, accentHex.uppercased() == Appearance.legacyAccentHex)
        transparency = value(.transparency, 0.0)
        popupTransparency = value(.popupTransparency, 0.0)
        glow = value(.glow, Glow.off)
        glowStrength = value(.glowStrength, Appearance.defaultGlowStrength)
        glowMotion = value(.glowMotion, true)
        lightPalette = value(.lightPalette, [String: String]())
        darkPalette = value(.darkPalette, [String: String]())
    }

    /// Translucency as drawn: none while macOS reduces transparency or increases contrast.
    public func effectiveTransparency(popup: Bool, reduceTransparency: Bool, increasedContrast: Bool) -> Double {
        guard !reduceTransparency, !increasedContrast else { return 0 }
        return Self.clamped(popup ? popupTransparency : transparency, fallback: 0)
    }

    /// The glow as drawn: off while macOS reduces transparency or increases contrast.
    public func effectiveGlow(reduceTransparency: Bool, increasedContrast: Bool) -> Glow {
        reduceTransparency || increasedContrast ? .off : glow
    }

    public var effectiveGlowStrength: Double { Self.clamped(glowStrength, fallback: Self.defaultGlowStrength) }

    /// Whether every value is in range, as the Appearance page and an imported file are checked.
    public var isValid: Bool {
        func inUnit(_ value: Double) -> Bool { value.isFinite && (0...1).contains(value) }
        return inUnit(glowStrength) && inUnit(transparency) && inUnit(popupTransparency) && RGB(hex: accentHex) != nil
            && [lightPalette, darkPalette].allSatisfy { palette in
                palette.allSatisfy { Self.paletteKeys.contains($0.key) && RGB(hex: $0.value) != nil }
            }
    }

    private static func clamped(_ value: Double, fallback: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : fallback
    }

    /// Ready-made combinations of transparency and glow. Any other combination is custom.
    public enum Look: String, CaseIterable, Sendable {
        case solid, frosted, glass, aurora, prism

        public var title: String {
            switch self {
            case .solid: "Solid"
            case .frosted: "Frosted"
            case .glass: "Clear glass"
            case .aurora: "Aurora"
            case .prism: "Prism"
            }
        }

        private var values: (window: Double, popup: Double, glow: Glow, strength: Double) {
            switch self {
            case .solid: (0, 0, .off, Appearance.defaultGlowStrength)
            case .frosted: (0.4, 0.5, .halo, 0.45)
            case .glass: (0.8, 0.85, .halo, 0.7)
            case .aurora: (0.6, 0.65, .aurora, 0.7)
            case .prism: (0.6, 0.65, .prism, 0.6)
            }
        }

        /// Sets transparency and glow; colours, theme and motion stay.
        public func apply(to appearance: inout Appearance) {
            let values = values
            appearance.transparency = values.window
            appearance.popupTransparency = values.popup
            appearance.glow = values.glow
            appearance.glowStrength = values.strength
        }

        /// The look these settings are, or nil when they are custom.
        public static func matching(_ appearance: Appearance) -> Look? {
            func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.005 }
            return allCases.first { look in
                let values = look.values
                return near(appearance.transparency, values.window) && near(appearance.popupTransparency, values.popup)
                    && appearance.glow == values.glow
                    && (appearance.glow == .off || near(appearance.effectiveGlowStrength, values.strength))
            }
        }
    }
}
