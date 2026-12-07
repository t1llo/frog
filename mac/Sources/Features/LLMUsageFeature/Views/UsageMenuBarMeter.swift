// Menu bar meter styles and palettes for LLM usage, matching the old app's MenuBarMeter and style gallery.
import AppKit
import FrogKit
import SwiftUI

/// How the menu bar item draws its limits.
enum UsageMenuBarStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    /// A percentage per reading with a tiny track under it.
    case numbers
    /// Five steps per reading, stacked; each step is 20%, lit or empty, never half lit.
    case segments
    /// A smooth bar per reading, stacked.
    case bars
    /// Upright bars side by side, each beside its label.
    case columns

    var id: Self { self }
    init(choice: String) { self = Self(rawValue: choice) ?? .numbers }
    var title: String {
        switch self {
        case .numbers: "Numbers"
        case .segments: "Steps"
        case .bars: "Bars"
        case .columns: "Columns"
        }
    }
}

enum UsageMenuBarPalette: String, CaseIterable, Identifiable, Codable, Sendable {
    /// The menu bar's own colour, like the system's icons.
    case clean
    /// Green, amber or red, by how full each meter is.
    case level
    /// Green to red along each meter.
    case spectrum

    var id: Self { self }
    init(choice: String) { self = Self(rawValue: choice) ?? .clean }
    var title: String {
        switch self {
        case .clean: "Clean"
        case .level: "Traffic light"
        case .spectrum: "Spectrum"
        }
    }
}

/// One reading in a meter: a short label such as "5h" or "A" and how full it is.
struct UsageMenuBarMeterRow: Equatable, Sendable {
    let label: String
    /// 0 to 1 in whole percents, so a change too small to see draws nothing; nil without a reading.
    let fraction: Double?
    /// The reading as text, for the numbers style: "37%", or "—" without one.
    let value: String
    let dimmed: Bool

    init(label: String, fraction: Double?, value: String? = nil, dimmed: Bool = false) {
        let fraction = fraction.flatMap { $0.isFinite ? (min(1, max(0, $0)) * 100).rounded() / 100 : nil }
        self.label = label
        self.fraction = fraction
        self.value = value ?? fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
        self.dimmed = dimmed
    }
}

/// Everything a meter image shows. Two equal faces draw the same image.
struct UsageMenuBarMeterFace: Equatable, Sendable {
    var rows: [UsageMenuBarMeterRow]
    var style: UsageMenuBarStyle
    var palette: UsageMenuBarPalette
    /// A reading that could not be refreshed stays readable but recedes.
    var dimmed = false
    /// Whether the menu bar is dark. Only colours depend on it; a clean meter is a template.
    var dark = false
}

/// Draws meters for the menu bar, 22 points high. A clean meter is a template image, so macOS tints it like its own
/// icons; a coloured one draws its text for the menu bar it is in.
enum UsageMenuBarMeter {
    static let height: CGFloat = 22
    static let steps = 5
    /// At most this many readings fit in a meter.
    static let maximumRows = 3

    static func image(_ face: UsageMenuBarMeterFace) -> NSImage {
        let rows = Array(face.rows.prefix(maximumRows))
        let ink = Ink(palette: face.palette, dark: face.dark)
        let layout: Layout
        switch face.style {
        case .numbers: layout = numbersLayout(rows)
        case .segments, .bars: layout = stackedLayout(rows, style: face.style)
        case .columns: layout = columnsLayout(rows)
        }
        let image = NSImage(size: NSSize(width: max(1, layout.width), height: height), flipped: true) { _ in
            layout.draw(rows, face, ink)
            return true
        }
        image.isTemplate = face.palette == .clean
        return image
    }

    // MARK: Colours

    struct Ink {
        let palette: UsageMenuBarPalette
        let dark: Bool
        /// Text and the empty part of a track. Black in a template, which macOS then tints.
        var base: NSColor { palette == .clean || !dark ? .black : .white }
        func text(_ strength: Double) -> NSColor { base.withAlphaComponent((palette == .clean ? 1 : dark ? 0.92 : 0.82) * strength) }
        func track(_ strength: Double) -> NSColor { base.withAlphaComponent((dark && palette != .clean ? 0.22 : 0.17) * strength) }

        /// The filled part of a meter `fraction` full, at `position` along it (0 to 1).
        func fill(fraction: Double, position: Double, strength: Double) -> NSColor {
            if strength < 1 { return base.withAlphaComponent(0.88 * strength) }
            switch palette {
            case .clean: return base.withAlphaComponent(0.88 * strength)
            case .level: return UsageMenuBarMeter.level(fraction, dark: dark).withAlphaComponent(strength)
            case .spectrum: return UsageMenuBarMeter.spectrum(position, dark: dark).withAlphaComponent(strength)
            }
        }

        /// Colour for a reading shown as a number; nil keeps the text colour.
        func value(_ fraction: Double?, strength: Double) -> NSColor {
            guard palette != .clean, let fraction else { return text(strength) }
            return fill(fraction: fraction, position: fraction, strength: strength)
        }
    }

    private static func rgb(_ red: Double, _ green: Double, _ blue: Double) -> NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
    private static func green(_ dark: Bool) -> NSColor { dark ? rgb(0.20, 0.84, 0.36) : rgb(0.06, 0.48, 0.20) }
    private static func lime(_ dark: Bool) -> NSColor { dark ? rgb(0.62, 0.88, 0.18) : rgb(0.42, 0.70, 0.08) }
    private static func yellow(_ dark: Bool) -> NSColor { dark ? rgb(1.00, 0.84, 0.04) : rgb(0.93, 0.68, 0.00) }
    private static func orange(_ dark: Bool) -> NSColor { dark ? rgb(1.00, 0.60, 0.04) : rgb(0.76, 0.34, 0.00) }
    private static func red(_ dark: Bool) -> NSColor { dark ? rgb(1.00, 0.29, 0.25) : rgb(0.78, 0.13, 0.12) }

    /// Green below 70%, amber below 90%, red from there.
    static func level(_ fraction: Double, dark: Bool) -> NSColor {
        fraction < 0.7 ? green(dark) : fraction < 0.9 ? orange(dark) : red(dark)
    }

    /// The spectrum's five clean colours, one per step: green, lime, yellow, orange, red.
    static func spectrumStops(dark: Bool) -> [NSColor] { [green(dark), lime(dark), yellow(dark), orange(dark), red(dark)] }

    /// The spectrum's colour at `position` along a meter: the nearest clean stop.
    static func spectrum(_ position: Double, dark: Bool) -> NSColor {
        let stops = spectrumStops(dark: dark)
        let index = Int((min(1, max(0, position)) * Double(stops.count - 1)).rounded())
        return stops[index]
    }

    // MARK: Layouts

    private struct Layout {
        let width: CGFloat
        let draw: ([UsageMenuBarMeterRow], UsageMenuBarMeterFace, Ink) -> Void
    }

    private static func strength(_ row: UsageMenuBarMeterRow, _ face: UsageMenuBarMeterFace) -> Double {
        (face.dimmed ? 0.55 : 1) * (row.dimmed ? 0.5 : 1)
    }

    static let captionSize: CGFloat = 9
    private static var captionFont: NSFont { NSFont.systemFont(ofSize: captionSize, weight: .bold) }

    private static func numbersLayout(_ rows: [UsageMenuBarMeterRow]) -> Layout {
        guard rows.count <= 2 else { return sideBySideLayout(rows, style: .numbers) }
        let single = rows.count <= 1
        let labelFont = captionFont
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: single ? 12 : 10, weight: .semibold)
        let labelWidth = ceil(rows.map { width($0.label, labelFont) }.max() ?? 0)
        let valueWidth = ceil(max(width("100%", valueFont), rows.map { width($0.value, valueFont) }.max() ?? 0))
        let pitch: CGFloat = single ? 22 : 10.5
        let top = (height - pitch * CGFloat(max(1, rows.count))) / 2
        return Layout(width: labelWidth + 3 + valueWidth) { rows, face, ink in
            for (index, row) in rows.enumerated() {
                let strength = strength(row, face)
                let middle = top + pitch * (CGFloat(index) + 0.5)
                draw(row.label, font: labelFont, color: ink.text(0.7 * strength), right: labelWidth, middle: middle)
                draw(row.value, font: valueFont, color: ink.value(row.fraction, strength: strength), right: labelWidth + 3 + valueWidth, middle: middle)
            }
        }
    }

    private static func stackedLayout(_ rows: [UsageMenuBarMeterRow], style: UsageMenuBarStyle) -> Layout {
        guard rows.count <= 2 else { return sideBySideLayout(rows, style: style) }
        let count = max(1, rows.count)
        let thickness: CGFloat = count == 1 ? 7 : 5.5
        let gap: CGFloat = count == 1 ? 0 : 4
        let labelFont = captionFont
        let labelWidth = ceil(rows.map { width($0.label, labelFont) }.max() ?? 0)
        let trackWidth: CGFloat = 36
        let start = labelWidth > 0 ? labelWidth + 3 : 0
        let top = (height - thickness * CGFloat(count) - gap * CGFloat(count - 1)) / 2
        return Layout(width: start + trackWidth) { rows, face, ink in
            for (index, row) in rows.enumerated() {
                let strength = strength(row, face)
                let y = top + CGFloat(index) * (thickness + gap)
                draw(row.label, font: labelFont, color: ink.text(0.75 * strength), right: labelWidth, middle: y + thickness / 2)
                let track = NSRect(x: start, y: y, width: trackWidth, height: thickness)
                if style == .segments { drawSteps(row.fraction, in: track, ink: ink, strength: strength, vertical: false) }
                else { drawBar(row.fraction, in: track, ink: ink, strength: strength, vertical: false) }
            }
        }
    }

    private static func sideBySideLayout(_ rows: [UsageMenuBarMeterRow], style: UsageMenuBarStyle) -> Layout {
        let labelFont = captionFont
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let meterWidth: CGFloat = 26, thickness: CGFloat = 5, spacing: CGFloat = 7
        let content = style == .numbers ? ceil(width("100%", valueFont)) : meterWidth
        let slots = rows.map { max(content, ceil(width($0.label, labelFont))) }
        let total = slots.reduce(0, +) + spacing * CGFloat(max(0, slots.count - 1))
        let labelMiddle: CGFloat = 6, readingMiddle: CGFloat = 15.5
        return Layout(width: total) { rows, face, ink in
            var x: CGFloat = 0
            for (index, row) in rows.enumerated() {
                let strength = strength(row, face)
                let slot = slots[index], centre = x + slot / 2
                draw(row.label, font: labelFont, color: ink.text(0.75 * strength), right: centre + width(row.label, labelFont) / 2, middle: labelMiddle)
                switch style {
                case .numbers:
                    draw(row.value, font: valueFont, color: ink.value(row.fraction, strength: strength),
                         right: centre + width(row.value, valueFont) / 2, middle: readingMiddle)
                default:
                    let track = NSRect(x: centre - meterWidth / 2, y: readingMiddle - thickness / 2, width: meterWidth, height: thickness)
                    if style == .segments { drawSteps(row.fraction, in: track, ink: ink, strength: strength, vertical: false) }
                    else { drawBar(row.fraction, in: track, ink: ink, strength: strength, vertical: false) }
                }
                x += slot + spacing
            }
        }
    }

    private static func columnsLayout(_ rows: [UsageMenuBarMeterRow]) -> Layout {
        let labelFont = captionFont
        let barWidth: CGFloat = 6, gap: CGFloat = 3, spacing: CGFloat = 7
        let labels = rows.map { ceil(width($0.label, labelFont)) }
        let slots = labels.map { ($0 > 0 ? $0 + gap : 0) + barWidth }
        let total = slots.reduce(0, +) + spacing * CGFloat(max(0, slots.count - 1))
        return Layout(width: total) { rows, face, ink in
            var x: CGFloat = 0
            for (index, row) in rows.enumerated() {
                let strength = strength(row, face)
                let track = NSRect(x: x + slots[index] - barWidth, y: 3, width: barWidth, height: 16)
                draw(row.label, font: labelFont, color: ink.text(0.75 * strength), right: x + labels[index], middle: height / 2)
                drawBar(row.fraction, in: track, ink: ink, strength: strength, vertical: true)
                x += slots[index] + spacing
            }
        }
    }

    // MARK: Drawing

    /// Five steps, each either lit in its clean colour or empty.
    static func litSteps(_ fraction: Double?) -> Int {
        guard let fraction, fraction > 0 else { return 0 }
        return min(steps, max(1, Int((fraction * Double(steps)).rounded())))
    }

    private static func drawSteps(_ fraction: Double?, in track: NSRect, ink: Ink, strength: Double, vertical: Bool) {
        let gap: CGFloat = 1.5
        let length = ((vertical ? track.height : track.width) - gap * CGFloat(steps - 1)) / CGFloat(steps)
        let radius = min(2, (vertical ? track.width : track.height) / 2.5)
        let lit = litSteps(fraction)
        for step in 0..<steps {
            let offset = CGFloat(step) * (length + gap)
            let rect = vertical
                ? NSRect(x: track.minX, y: track.maxY - offset - length, width: track.width, height: length)
                : NSRect(x: track.minX + offset, y: track.minY, width: length, height: track.height)
            (step < lit ? ink.fill(fraction: fraction ?? 0, position: Double(step) / Double(steps - 1), strength: strength)
                        : ink.track(strength)).setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
    }

    private static func drawBar(_ fraction: Double?, in track: NSRect, ink: Ink, strength: Double, vertical: Bool) {
        let radius = min(vertical ? track.width : track.height, 6) / 2
        ink.track(strength).setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()
        guard let fraction, fraction > 0 else { return }
        let minimum = vertical ? track.width : track.height
        let rect = vertical
            ? NSRect(x: track.minX, y: track.maxY - max(minimum, track.height * fraction), width: track.width, height: max(minimum, track.height * fraction))
            : NSRect(x: track.minX, y: track.minY, width: max(minimum, track.width * fraction), height: track.height)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        if ink.palette == .spectrum, strength >= 1, let gradient = NSGradient(colors: UsageMenuBarMeter.spectrumStops(dark: ink.dark)) {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            gradient.draw(in: track, angle: vertical ? -90 : 0)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            ink.fill(fraction: fraction, position: fraction, strength: strength).setFill()
            path.fill()
        }
    }

    static func width(_ text: String, _ font: NSFont) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }

    private static func draw(_ text: String, font: NSFont, color: NSColor, right: CGFloat, middle: CGFloat) {
        guard !text.isEmpty else { return }
        let baseline = middle + font.capHeight / 2
        (text as NSString).draw(at: NSPoint(x: right - width(text, font), y: baseline - font.ascender),
                                withAttributes: [.font: font, .foregroundColor: color])
    }
}

// MARK: Style gallery

/// One card per look, each drawn as the menu bar will show it with its name under it.
struct UsageMenuBarStyleGallery: View {
    let style: UsageMenuBarStyle
    let palette: UsageMenuBarPalette
    let render: (UsageMenuBarStyle, UsageMenuBarPalette, Bool) -> NSImage
    let chooseStyle: (UsageMenuBarStyle) -> Void
    let choosePalette: (UsageMenuBarPalette) -> Void

    @MainActor private static var cache: [String: NSImage] = [:]
    static let columns = max(UsageMenuBarStyle.allCases.count, UsageMenuBarPalette.allCases.count)

    var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space12) {
            group("Style") {
                UsageDesignTiles(choices: UsageMenuBarStyle.allCases, selected: style, title: \.title,
                                 image: { cached($0, palette, $1) }, columns: Self.columns, choose: chooseStyle)
            }
            group("Colors") {
                UsageDesignTiles(choices: UsageMenuBarPalette.allCases, selected: palette, title: \.title,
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

    private func cached(_ style: UsageMenuBarStyle, _ palette: UsageMenuBarPalette, _ dark: Bool) -> NSImage {
        let key = "usage|\(style.rawValue)|\(palette.rawValue)|\(dark)"
        if let image = Self.cache[key] { return image }
        let image = render(style, palette, dark)
        Self.cache[key] = image
        return image
    }
}

private struct UsageDesignTiles<Choice: Hashable>: View {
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
                UsageDesignTile(title: title(choice), image: image(choice, scheme == .dark), chosen: choice == selected) { choose(choice) }
            }
        }
    }
}

private struct UsageDesignTile: View {
    let title: String
    let image: NSImage
    let chosen: Bool
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: choose) {
            VStack(spacing: FrogStyle.space6) {
                UsageMenuBarPreviewStrip(image: image, radius: FrogStyle.controlRadius)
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

private struct UsageMenuBarPreviewStrip: View {
    let image: NSImage
    var radius: CGFloat = FrogStyle.smallRadius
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
