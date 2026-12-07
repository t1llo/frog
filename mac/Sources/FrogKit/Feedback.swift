public import FrogCore
public import SwiftUI

/// A feature's colour: the same in light and dark, so a feature is recognised by it everywhere.
public enum FrogTint: String, CaseIterable, Sendable {
    case green, teal, blue, indigo, purple, pink, red, orange, yellow, gray

    public var rgb: RGB {
        switch self {
        case .green: RGB(red: 0.20, green: 0.70, blue: 0.40)
        case .teal: RGB(red: 0.16, green: 0.64, blue: 0.70)
        case .blue: RGB(red: 0.20, green: 0.48, blue: 0.95)
        case .indigo: RGB(red: 0.36, green: 0.38, blue: 0.90)
        case .purple: RGB(red: 0.62, green: 0.38, blue: 0.90)
        case .pink: RGB(red: 0.92, green: 0.32, blue: 0.56)
        case .red: RGB(red: 0.92, green: 0.30, blue: 0.28)
        case .orange: RGB(red: 0.96, green: 0.56, blue: 0.18)
        case .yellow: RGB(red: 0.92, green: 0.70, blue: 0.10)
        case .gray: RGB(red: 0.50, green: 0.52, blue: 0.56)
        }
    }

    public var color: Color { Color(rgb) }
}

/// Canonical feature-to-tint mapping shared by Settings sidebar, General, status menus, Models and the command bar.
public enum FrogFeatureTint {
    public static func optionalTint(for id: FeatureID) -> FrogTint? {
        switch id.rawValue {
        case "writing": .green
        case "explain": .teal
        case "dictation": .red
        case "command-bar": .indigo
        case "shortcuts": .blue
        case "clipboard": .orange
        case "window-switcher": .indigo
        case "windows": .purple
        case "system-monitor": .teal
        case "llm-usage": .pink
        case "stay-awake": .orange
        case "hidden-bar": .blue
        case "screenshots": .teal
        case "app-cleaner": .red
        case "phone": .green
        default: nil
        }
    }

    public static func tint(for id: FeatureID) -> FrogTint {
        optionalTint(for: id) ?? .gray
    }
}

/// A feature's icon, as System Settings draws them: a white SF Symbol on a rounded square filled with its tint.
/// Without a tint (or `dimmed`, for a feature that is off) it is the neutral tile: a muted symbol on the control fill.
public struct FrogIconTile: View {
    public enum Size: CGFloat, Sendable {
        /// Sidebar rows.
        case sidebar = 20
        /// List and table rows.
        case list = 28
        case hero = 32
        /// Page and card headers, empty states.
        case header = 40

        var radius: CGFloat {
            switch self {
            case .sidebar: 5
            case .list, .hero: 8
            case .header: 10
            }
        }
    }

    let symbol: String
    var tint: FrogTint?
    var size: Size
    var dimmed: Bool

    public init(symbol: String, tint: FrogTint?, size: Size = .list, dimmed: Bool = false) {
        self.symbol = symbol; self.tint = tint; self.size = size; self.dimmed = dimmed
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size.radius, style: .continuous)
        let filled = tint != nil && !dimmed
        Image(systemName: symbol)
            .font(.system(size: size.rawValue * 0.5, weight: .medium))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(filled ? Color.white : FrogStyle.muted)
            .frame(width: size.rawValue, height: size.rawValue)
            .background {
                if let tint, filled { shape.fill(tint.color.gradient) } else { shape.fill(FrogStyle.control) }
            }
            .overlay(shape.strokeBorder(.black.opacity(filled ? 0.06 : 0), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// A horizontal meter: a rounded track and a fill in its level colour, with an optional tick. One thickness
/// everywhere. The fill glides to a new value unless Reduce Motion is on.
public struct FrogMeter: View {
    public static let height: CGFloat = 6
    let fraction: Double
    let tint: Color?
    var tick: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `tint` nil colours the fill by level: accent, then warning, then critical.
    public init(_ fraction: Double, tint: Color? = nil, tick: Double? = nil) {
        self.fraction = fraction; self.tint = tint; self.tick = tick
    }

    nonisolated public static func clamp(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }

    public var body: some View {
        let value = Self.clamp(fraction)
        let height = Self.height
        let tint = tint ?? FrogStyle.level(value)
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(FrogStyle.track)
                if value > 0 {
                    Capsule().fill(LinearGradient(colors: [tint.opacity(0.65), tint], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(height, geometry.size.width * value))
                }
            }
            .frame(height: height)
            .overlay(alignment: .leading) {
                if let tick, tick.isFinite {
                    Capsule().fill(FrogStyle.ink.opacity(0.6)).frame(width: 2, height: height + 4)
                        .offset(x: max(0, min(geometry.size.width - 2, (geometry.size.width * tick - 1).rounded())))
                }
            }
            .animation(reduceMotion ? nil : FrogMotion.reveal, value: value)
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityValue(Text(value, format: .percent.precision(.fractionLength(0))))
    }
}

/// An empty list or page: a 40-point tile, a title, one sentence and, when there is one, the action that fills it.
public struct FrogEmptyState<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String
    var tint: FrogTint?
    let actions: Actions

    public init(symbol: String, title: String, message: String, tint: FrogTint? = nil, @ViewBuilder actions: () -> Actions) {
        self.symbol = symbol; self.title = title; self.message = message; self.tint = tint; self.actions = actions()
    }

    public var body: some View {
        VStack(spacing: FrogStyle.space10) {
            FrogIconTile(symbol: symbol, tint: tint, size: .header).padding(.bottom, FrogStyle.space2)
            Text(title).font(FrogType.section).foregroundStyle(FrogStyle.ink)
            Text(message).font(FrogType.lead).foregroundStyle(FrogStyle.muted)
                .multilineTextAlignment(.center).lineSpacing(4).frame(maxWidth: 340)
            if Actions.self != EmptyView.self { actions.padding(.top, FrogStyle.space4) }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32).padding(.horizontal, 24)
    }
}

extension FrogEmptyState where Actions == EmptyView {
    public init(symbol: String, title: String, message: String, tint: FrogTint? = nil) {
        self.init(symbol: symbol, title: title, message: message, tint: tint) { EmptyView() }
    }
}

/// Frog's one spinner: eight spokes in the text colour, the newest strongest, stepping round as macOS's does.
public struct FrogSpinner: View {
    var size: ControlSize
    var label: String
    @Environment(PanelPresentation.self) private var presentation: PanelPresentation?
    private static let rate = 10.0
    private static let spokes = 8

    public init(size: ControlSize = .small, label: String = "Loading") { self.size = size; self.label = label }

    private var diameter: CGFloat {
        switch size {
        case .mini: 10
        case .small: 16
        case .large, .extraLarge: 32
        default: 20
        }
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1 / Self.rate, paused: !(presentation?.isPresented ?? true))) { context in
            let step = Int(context.date.timeIntervalSinceReferenceDate * Self.rate) % Self.spokes
            ZStack {
                ForEach(0..<Self.spokes, id: \.self) { index in
                    let age = (step - index + Self.spokes) % Self.spokes
                    Capsule(style: .continuous).fill(FrogStyle.ink)
                        .frame(width: max(1.5, diameter * 0.13), height: diameter * 0.3)
                        .offset(y: -diameter * 0.35)
                        .rotationEffect(.degrees(Double(index) * 360 / Double(Self.spokes)))
                        .opacity(0.75 - Double(age) * 0.08)
                }
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityElement().accessibilityLabel(label).accessibilityAddTraits(.updatesFrequently)
    }
}

/// A value still being measured: a soft bar the width of the number it stands for. It does not shimmer.
public struct FrogSkeleton: View {
    var width: CGFloat
    var height: CGFloat
    public init(width: CGFloat = 40, height: CGFloat = 12) { self.width = width; self.height = height }

    public var body: some View {
        Capsule(style: .continuous).fill(FrogStyle.skeleton)
            .frame(width: width, height: height * 0.75)
            .frame(height: height)
            .accessibilityHidden(true)
    }
}

/// A short wait inside a card or list: the spinner and one muted line.
public struct FrogLoadingNote: View {
    let text: String
    public init(_ text: String) { self.text = text }

    public var body: some View {
        HStack(spacing: FrogStyle.space8) {
            FrogSpinner(label: text)
            Text(text).font(FrogType.small).foregroundStyle(FrogStyle.muted)
        }
        .padding(.vertical, FrogStyle.space8)
        .accessibilityElement(children: .combine)
    }
}
