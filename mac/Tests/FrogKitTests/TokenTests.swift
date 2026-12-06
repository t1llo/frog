import Foundation
import Testing
import FrogCore
@testable import FrogKit

struct ContrastTests {
    @Test func blackOnWhiteIsTwentyOne() {
        #expect(abs(RGB.white.contrast(with: .black) - 21) < 0.001)
        #expect(abs(RGB.white.contrast(with: .white) - 1) < 0.001)
        #expect(RGB.white.luminance == 1)
        #expect(RGB.black.luminance == 0)
    }

    @Test func hexParsesAndPrints() throws {
        let color = try #require(RGB(hex: "#5E6AD2"))
        #expect(color == RGB(0x5E6AD2))
        #expect(color.hex == "5E6AD2")
        #expect(RGB(hex: "5e6ad2") == color)
        #expect(RGB(hex: "12345") == nil)
        #expect(RGB(hex: "GGGGGG") == nil)
    }

    @Test func readableReachesTheTarget() {
        // A pale green on white fails 4.5:1 until it is darkened.
        let pale = RGB(0xA3D8AF)
        #expect(pale.contrast(with: .white) < 4.5)
        let readable = Palette.readable(pale, on: .white)
        #expect(readable.contrast(with: .white) >= 4.5)
        // A colour that already reads is left alone.
        #expect(Palette.readable(.black, on: .white) == .black)
    }

    @Test func hueOfPrimaries() {
        #expect(abs(RGB(red: 1, green: 0, blue: 0).hsb.hue - 0) < 0.001)
        #expect(abs(RGB(red: 0, green: 1, blue: 0).hsb.hue - 1.0 / 3) < 0.001)
        #expect(abs(RGB(red: 0, green: 0, blue: 1).hsb.hue - 2.0 / 3) < 0.001)
        #expect(RGB(0x808080).hsb.saturation == 0)
    }
}

struct ThemeTests {
    @Test func thereAreSeventeenThemes() {
        #expect(Appearance.Theme.allCases.count == 17)
        #expect(Set(Appearance.Theme.allCases.map(\.title)).count == 17)
    }

    @Test(arguments: Appearance.Theme.allCases)
    func everyThemeReadsInBothAppearances(_ theme: Appearance.Theme) {
        for dark in [false, true] {
            let palette = Palette.preset(theme, dark: dark)
            // Text reads on the page and on cards.
            #expect(palette.ink.contrast(with: palette.canvas) >= 4.5, "\(theme) \(dark ? "dark" : "light") ink")
            #expect(palette.ink.contrast(with: palette.surface) >= 4.5, "\(theme) \(dark ? "dark" : "light") ink on surface")
            // Secondary text is lighter than text but still readable.
            #expect(palette.muted.contrast(with: palette.canvas) >= 3, "\(theme) \(dark ? "dark" : "light") muted")
            #expect(palette.muted.contrast(with: palette.canvas) < palette.ink.contrast(with: palette.canvas))
            // The accent as text is eased until it reads, or as far as it may go.
            let accentText = palette.accentText
            #expect(accentText.contrast(with: palette.surface) >= 4.5
                    || accentText == Palette.readable(palette.accent, on: palette.surface))
            // Text on the accent is whichever of white and the dark candidate reads better (white wins near ties).
            let onAccent = palette.onAccent
            let dark = palette.surface.luminance > 0.4 ? palette.ink : palette.surface
            #expect(onAccent == .white || onAccent == dark)
            #expect(onAccent.contrast(with: palette.accent) >= 0.8 * max(palette.accent.contrast(with: .white),
                                                                      palette.accent.contrast(with: dark)))
        }
    }

    @Test func darkPalettesAreDarkAndLightOnesLight() {
        for theme in Appearance.Theme.allCases {
            #expect(Palette.preset(theme, dark: true).canvas.luminance < Palette.preset(theme, dark: false).canvas.luminance)
        }
    }

    @Test func themeAccentAndCustomAccent() {
        var appearance = Appearance()
        appearance.theme = .nord
        #expect(Palette.resolve(appearance, dark: false).accent == RGB(0x466A83))
        #expect(Palette.resolve(appearance, dark: true).accent == RGB(0x88C0D0))
        appearance.useThemeAccent = false
        appearance.accentHex = "FF0000"
        #expect(Palette.resolve(appearance, dark: false).accent == RGB(0xFF0000))
        #expect(Palette.resolve(appearance, dark: true).accent == RGB(0xFF0000))
    }

    @Test func overridesReplaceOnlyTheirRole() {
        var appearance = Appearance()
        appearance.darkPalette = ["background": "000000", "accent": "00FF00", "bogus": "123456"]
        let dark = Palette.resolve(appearance, dark: true), preset = Palette.preset(.minimal, dark: true)
        #expect(dark.canvas == .black)
        #expect(dark.accent == RGB(0x00FF00))
        #expect(dark.ink == preset.ink)
        #expect(Palette.resolve(appearance, dark: false) == Palette.preset(.minimal, dark: false))
    }

    @Test func seriesIsIndigoOnMinimalAndTheAccentElsewhere() {
        var appearance = Appearance()
        #expect(appearance.series.dark == RGB(0x7B84EC))
        appearance.theme = .dracula
        #expect(appearance.series.dark == Palette.themeAccent(.dracula).dark)
        // A green or teal accent gets an indigo second series, others a teal one.
        appearance.theme = .everforest
        #expect(appearance.seriesSecondary.light == RGB(0x5E6AD2))
        appearance.theme = .dracula
        #expect(appearance.seriesSecondary.light == RGB(0x14928F))
    }

    @MainActor @Test func colorsResolveForEveryTheme() {
        for theme in Appearance.Theme.allCases {
            var appearance = Appearance()
            appearance.theme = theme
            let colors = FrogColors(appearance)
            #expect(colors.light == Palette.resolve(appearance, dark: false))
            #expect(colors.dark == Palette.resolve(appearance, dark: true))
        }
    }
}

struct AppearanceSettingsTests {
    @Test func emptyObjectDecodesToDefaults() throws {
        let decoded = try JSONDecoder().decode(Appearance.self, from: Data("{}".utf8))
        #expect(decoded == Appearance())
        #expect(decoded.theme == .minimal)
        #expect(decoded.mode == .system)
        #expect(decoded.useThemeAccent)
        #expect(decoded.glowStrength == Appearance.defaultGlowStrength)
    }

    @Test func partialAndUnknownValuesKeepTheRest() throws {
        let json = #"{"theme":"nord","mode":"sepia","transparency":0.4,"glow":"aurora","future":true}"#
        let decoded = try JSONDecoder().decode(Appearance.self, from: Data(json.utf8))
        #expect(decoded.theme == .nord)
        #expect(decoded.mode == .system)
        #expect(decoded.transparency == 0.4)
        #expect(decoded.glow == .aurora)
    }

    @Test func oldFilesWithACustomAccentKeepIt() throws {
        let custom = try JSONDecoder().decode(Appearance.self, from: Data(#"{"accentHex":"FF8800"}"#.utf8))
        #expect(!custom.useThemeAccent)
        let legacy = try JSONDecoder().decode(Appearance.self, from: Data(#"{"accentHex":"A3D8AF"}"#.utf8))
        #expect(legacy.useThemeAccent)
    }

    @Test func roundTrips() throws {
        var appearance = Appearance()
        appearance.theme = .rosePine
        appearance.mode = .dark
        appearance.lightPalette = ["accent": "112233"]
        Appearance.Look.glass.apply(to: &appearance)
        let decoded = try JSONDecoder().decode(Appearance.self, from: JSONEncoder().encode(appearance))
        #expect(decoded == appearance)
    }

    @Test func transparencyIsClampedAndOffForAccessibility() {
        var appearance = Appearance()
        appearance.transparency = 3
        appearance.popupTransparency = .nan
        #expect(appearance.effectiveTransparency(popup: false, reduceTransparency: false, increasedContrast: false) == 1)
        #expect(appearance.effectiveTransparency(popup: true, reduceTransparency: false, increasedContrast: false) == 0)
        #expect(appearance.effectiveTransparency(popup: false, reduceTransparency: true, increasedContrast: false) == 0)
        appearance.glow = .prism
        #expect(appearance.effectiveGlow(reduceTransparency: false, increasedContrast: true) == .off)
        #expect(!appearance.isValid)
    }

    @Test func looksMatchWhatTheySet() {
        for look in Appearance.Look.allCases {
            var appearance = Appearance()
            look.apply(to: &appearance)
            #expect(Appearance.Look.matching(appearance) == look)
        }
        var custom = Appearance()
        custom.transparency = 0.33
        #expect(Appearance.Look.matching(custom) == nil)
    }

    @Test func validation() {
        var appearance = Appearance()
        #expect(appearance.isValid)
        appearance.darkPalette = ["nope": "FFFFFF"]
        #expect(!appearance.isValid)
        appearance.darkPalette = ["text": "FFFFFF"]
        appearance.accentHex = "xyz"
        #expect(!appearance.isValid)
    }

    @MainActor @Test func storedUnderAppearanceThroughTheSettingsStore() throws {
        let disk = MemorySettingsPersistence()
        let store = SettingsStore(persistence: disk, debounce: .zero)
        let model = FrogAppearance()
        model.attach(store)
        model.update { $0.theme = .gruvbox; $0.mode = .light }
        #expect(model.settings.theme == .gruvbox)
        #expect(model.colors.light == Palette.resolve(model.settings, dark: false))
        store.flush()
        let saved = String(decoding: try #require(disk.stored), as: UTF8.self)
        #expect(saved.contains("\"appearance\""))
        #expect(saved.contains("\"gruvbox\""))
        let again = FrogAppearance()
        again.attach(SettingsStore(persistence: disk))
        #expect(again.settings.theme == .gruvbox)
        #expect(again.settings.mode == .light)
    }
}
