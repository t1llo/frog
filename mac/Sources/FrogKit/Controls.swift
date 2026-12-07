public import SwiftUI

// MARK: Switch

/// The on/off switch: a 36 by 20 capsule with a round knob 2 points in. On fills the track with the accent; off is
/// the neutral `switchTrack`. In a window that is not in front, and while disabled, an on switch is a darker grey
/// than off. Every on/off setting uses it; in a `FrogRow` the row's title names it.
public struct FrogSwitchStyle: ToggleStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { FrogSwitch(configuration: configuration) }
}

extension ToggleStyle where Self == FrogSwitchStyle {
    public static var frogSwitch: FrogSwitchStyle { FrogSwitchStyle() }
}

struct FrogSwitch: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.frogRowTitle) private var rowTitle
    @Environment(\.labelsVisibility) private var labelsVisibility

    /// 36 by 20, or 28 by 16 for `.mini`.
    static func size(mini: Bool) -> CGSize { mini ? CGSize(width: 28, height: 16) : CGSize(width: 36, height: 20) }

    var body: some View {
        let on = configuration.isOn
        let size = Self.size(mini: controlSize == .mini)
        let knob = size.height - 4
        let active = activeState == .key || activeState == .active
        HStack(spacing: FrogStyle.space8) {
            if rowTitle == nil && labelsVisibility != .hidden { configuration.label }
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(on ? (active && enabled ? FrogStyle.switchOn : FrogStyle.switchOnInactive) : FrogStyle.switchTrack)
                Circle().fill(Color.white)
                    .overlay(Circle().strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                    .frame(width: knob, height: knob).padding(2)
            }
            .frame(width: size.width, height: size.height)
            .overlay { if contrast == .increased { Capsule(style: .continuous).strokeBorder(FrogStyle.ink.opacity(0.6)) } }
            .animation(reduceMotion ? nil : FrogMotion.slide, value: on)
            .contentShape(Capsule())
            .onTapGesture { if enabled { configuration.isOn.toggle() } }
        }
        .opacity(enabled ? 1 : FrogStyle.disabledOpacity)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

// MARK: Checkbox

/// Choosing items in a list, such as files to remove. Settings that turn something on or off use a switch.
public struct FrogCheckboxStyle: ToggleStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { FrogCheckbox(configuration: configuration) }
}

extension ToggleStyle where Self == FrogCheckboxStyle {
    public static var frogCheckbox: FrogCheckboxStyle { FrogCheckboxStyle() }
}

struct FrogCheckbox: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: FrogStyle.space8) {
                ZStack {
                    RoundedRectangle(cornerRadius: FrogStyle.smallRadius, style: .continuous)
                        .fill(configuration.isOn ? FrogStyle.accent : FrogStyle.inset)
                    RoundedRectangle(cornerRadius: FrogStyle.smallRadius, style: .continuous)
                        .strokeBorder(configuration.isOn ? Color.clear : FrogStyle.border)
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(FrogStyle.onAccent)
                        .scaleEffect(configuration.isOn || reduceMotion ? 1 : 0.8).opacity(configuration.isOn ? 1 : 0)
                        .accessibilityHidden(true)
                }
                .frame(width: 14, height: 14)
                .animation(FrogMotion.check, value: configuration.isOn)
                .opacity(enabled ? 1 : FrogStyle.disabledOpacity)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(configuration.isOn ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: Button

/// Frog's one button, in three looks: the filled primary, the grey secondary pill, and the destructive pill (red on
/// grey). Every button is `compactHeight` tall. `ghost` is plain text until hovered, for way-finding links only.
public struct FrogButtonStyle: ButtonStyle {
    public enum Kind: Sendable {
        /// The one main action of a page, sheet or card: filled with the accent.
        case primary
        /// Every other action.
        case secondary
        /// Text with no fill until hovered.
        case ghost
        /// Removes or deletes something.
        case destructive
    }

    public var kind: Kind
    /// Inside a 36-point notice pill: 20 tall with `label` text.
    public var small: Bool

    public init(_ kind: Kind = .secondary, small: Bool = false) {
        self.kind = kind
        self.small = small
    }

    public static let horizontalPadding: CGFloat = 12
    public static let height: CGFloat = FrogStyle.compactHeight
    public static let smallHeight: CGFloat = 20

    public func makeBody(configuration: Configuration) -> some View {
        FrogButtonBody(configuration: configuration, kind: kind, small: small)
    }
}

extension ButtonStyle where Self == FrogButtonStyle {
    public static func frog(_ kind: FrogButtonStyle.Kind = .secondary, small: Bool = false) -> FrogButtonStyle {
        FrogButtonStyle(kind, small: small)
    }
}

private struct FrogButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: FrogButtonStyle.Kind
    let small: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.frogKeyboardSurface) private var keyboardSurface
    @Environment(\.frogTrailingGhost) private var trailingGhost
    @State private var hovering = false

    var body: some View {
        let shape = Capsule(style: .continuous)
        let height = small ? FrogButtonStyle.smallHeight : FrogButtonStyle.height
        let pressed = configuration.isPressed && enabled
        let hovered = hovering && enabled
        let fade = FrogMotion.hover(hovered || pressed, keyboardSurface: keyboardSurface)
        let label = configuration.label
            .font(small ? FrogType.label : FrogType.bodyMedium).lineLimit(1)
            .padding(.horizontal, small ? FrogStyle.space10 : FrogButtonStyle.horizontalPadding)
            .foregroundStyle(foreground)
            .frame(height: height)
        Group {
            // One disabled look for every kind: the secondary pill, faded, with its label in `muted`.
            switch enabled || kind == .ghost ? kind : .secondary {
            case .secondary, .destructive:
                label.frogControlSurface(hovering: hovered, pressed: pressed, height: height, capsule: true, faded: !enabled)
            case .primary:
                label.background {
                    shape.fill(FrogStyle.accent.opacity(pressed ? 0.76 : hovered ? 0.88 : 1)).animation(fade, value: hovered || pressed)
                }
                .contentShape(shape)
            case .ghost:
                label.background {
                    shape.fill(pressed ? FrogStyle.pressed : hovered ? FrogStyle.hover : .clear).animation(fade, value: hovered || pressed)
                }
                .contentShape(shape)
            }
        }
        .scaleEffect(pressed && !reduceMotion && !keyboardSurface ? 0.97 : 1)
        .animation(keyboardSurface ? nil : FrogMotion.press, value: pressed)
        .onHover { hovering = $0 }
        .padding(.trailing, kind == .ghost && trailingGhost ? -FrogButtonStyle.horizontalPadding : 0)
    }

    private var foreground: Color {
        guard enabled else { return FrogStyle.muted }
        return switch kind {
        case .primary: FrogStyle.onAccent
        case .secondary, .ghost: FrogStyle.ink
        case .destructive: FrogStyle.critical
        }
    }
}

extension View {
    /// Disables a control and says why in its tooltip and VoiceOver hint; `reason` nil enables it.
    public func frogDisabled(_ reason: String?) -> some View {
        disabled(reason != nil).help(reason ?? "").accessibilityHint(reason ?? "")
    }

    /// Disables an action and shows why beside it, as a muted fragment on its leading side.
    public func frogDisabledShowingReason(_ reason: String?) -> some View {
        HStack(spacing: FrogStyle.space8) {
            if let reason {
                Text(reason).font(FrogType.small).foregroundStyle(FrogStyle.muted)
                    .lineLimit(1).truncationMode(.tail).accessibilityHidden(true)
            }
            frogDisabled(reason)
        }
    }
}

/// The one way a page or section offers to add something: a secondary pill with a plus.
public struct FrogAddButton: View {
    let title: String
    let action: () -> Void
    public init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: FrogStyle.space4) {
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
                Text(title).lineLimit(1)
            }
        }
        .buttonStyle(.frog())
        .accessibilityLabel(title)
    }
}

// MARK: Icon actions

/// An icon-only action. Borderless shows only its symbol until hovered; bordered matches a compact button.
public struct IconAction: View {
    let title: String
    let symbol: String
    var destructive: Bool
    var bordered: Bool
    let action: () -> Void
    @State private var hovering = false

    public init(_ title: String, symbol: String, destructive: Bool = false, bordered: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.destructive = destructive; self.bordered = bordered; self.action = action
    }

    public var body: some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            IconLabel(symbol: symbol, destructive: destructive, bordered: bordered, hovering: hovering)
        }
        .buttonStyle(.plain).onHover { hovering = $0 }.accessibilityLabel(title).help(title)
    }
}

/// A menu behind an icon, "…" unless `symbol` says otherwise, drawn like the `IconAction` beside it.
public struct IconMenu<Items: View>: View {
    let title: String
    var symbol: String
    var bordered: Bool
    let items: Items
    @State private var hovering = false

    public init(_ title: String, symbol: String = "ellipsis", bordered: Bool = true, @ViewBuilder items: () -> Items) {
        self.title = title; self.symbol = symbol; self.bordered = bordered; self.items = items()
    }

    public var body: some View {
        Menu { items } label: { IconLabel(symbol: symbol, destructive: false, bordered: bordered, hovering: hovering) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .onHover { hovering = $0 }.accessibilityLabel(title).help(title)
    }
}

private struct IconLabel: View {
    static let glyphSize: CGFloat = 13
    let symbol: String
    let destructive: Bool
    let bordered: Bool
    let hovering: Bool

    var body: some View {
        if bordered {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                .foregroundStyle(destructive ? FrogStyle.critical : FrogStyle.ink)
                .frame(width: FrogStyle.compactHeight)
                .frogControlSurface(hovering: hovering, height: FrogStyle.compactHeight, capsule: true)
        } else {
            Image(systemName: symbol).font(.system(size: Self.glyphSize, weight: .medium))
                .foregroundStyle(destructive ? FrogStyle.critical : hovering ? FrogStyle.ink : FrogStyle.muted)
                .frame(width: FrogButtonStyle.height, height: FrogButtonStyle.height)
                .frogRowHighlight(hovering: hovering)
        }
    }
}

// MARK: Badges and states

/// A word or two beside a title ("Recommended", "New"), in a capsule.
public struct FrogBadge: View {
    public enum Tone: Sendable { case neutral, accent, warning }
    let text: String
    var tone: Tone
    var symbol: String?
    public static let height: CGFloat = 18

    public init(_ text: String, tone: Tone = .neutral, symbol: String? = nil) {
        self.text = text; self.tone = tone; self.symbol = symbol
    }

    public var body: some View {
        HStack(spacing: FrogStyle.space2) {
            if let symbol { Image(systemName: symbol).font(.system(size: 8, weight: .bold)) }
            Text(text)
        }
        .font(FrogType.caption.weight(.semibold)).lineLimit(1).fixedSize()
        .foregroundStyle(foreground)
        .padding(.horizontal, symbol == nil ? FrogStyle.space8 : FrogStyle.space6).frame(height: Self.height)
        .background(fill, in: Capsule(style: .continuous))
    }

    private var foreground: Color {
        switch tone {
        case .neutral: FrogStyle.muted
        case .accent: FrogStyle.accentText
        case .warning: FrogStyle.warning
        }
    }

    private var fill: Color {
        switch tone {
        case .neutral: FrogStyle.control
        case .accent: FrogStyle.accentSoft
        case .warning: FrogStyle.warning.opacity(0.14)
        }
    }
}

/// A state, never an action: a dot and a word or two in muted text, with no fill ("Running", "Off").
public struct FrogStatusLabel: View {
    public enum Tone: Sendable { case good, active, warning, critical, off }
    let text: String
    var tone: Tone

    public init(_ text: String, tone: Tone = .good) { self.text = text; self.tone = tone }

    public var body: some View {
        HStack(spacing: FrogStyle.space6) {
            FrogStatusDot(tone: tone, size: 7)
            Text(text).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1)
        }
        .frame(height: FrogStyle.compactHeight)
        .accessibilityElement(children: .combine)
    }
}

/// The dot of a status: filled in the tone's colour, or a hollow ring for `.off`.
public struct FrogStatusDot: View {
    let tone: FrogStatusLabel.Tone
    var size: CGFloat
    public init(tone: FrogStatusLabel.Tone, size: CGFloat = 6) { self.tone = tone; self.size = size }

    public var body: some View {
        Group {
            if tone == .off { Circle().strokeBorder(FrogStyle.muted, lineWidth: 1.5) } else { Circle().fill(color) }
        }
        .frame(width: size, height: size)
    }

    private var color: Color {
        switch tone {
        case .good: FrogStyle.good
        case .active: FrogStyle.accent
        case .warning: FrogStyle.warning
        case .critical: FrogStyle.critical
        case .off: FrogStyle.muted
        }
    }
}

// MARK: Fields

/// A plain text field whose placeholder is drawn in `FrogStyle.placeholder`, a step lighter than muted text.
public struct FrogTextField: View {
    let placeholder: String
    @Binding var text: String
    public init(_ placeholder: String, text: Binding<String>) { self.placeholder = placeholder; _text = text }

    public var body: some View {
        TextField("", text: $text).textFieldStyle(.plain)
            .accessibilityLabel(placeholder)
            .background(alignment: .leading) {
                if text.isEmpty {
                    Text(placeholder).foregroundStyle(FrogStyle.placeholder).lineLimit(1)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

/// A search field: a magnifier, the field and a clear button, on a capsule.
public struct FrogSearchField: View {
    let placeholder: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding?
    var compact: Bool

    public init(_ placeholder: String = "Search", text: Binding<String>, focus: FocusState<Bool>.Binding? = nil, compact: Bool = false) {
        self.placeholder = placeholder; _text = text; self.focus = focus; self.compact = compact
    }

    public var body: some View {
        HStack(spacing: FrogStyle.space6) {
            Image(systemName: "magnifyingglass").foregroundStyle(FrogStyle.muted).accessibilityHidden(true)
            field
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(FrogStyle.muted) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .font(compact ? FrogType.small : FrogType.body)
        .padding(.horizontal, FrogStyle.space10)
        .frogControlSurface(height: compact ? FrogStyle.compactHeight : FrogStyle.controlHeight, capsule: true)
    }

    @ViewBuilder private var field: some View {
        let field = FrogTextField(placeholder, text: $text)
        if let focus { field.focused(focus) } else { field }
    }
}

/// A titled field in a sheet or form.
public struct LabeledField<Content: View>: View {
    let title: String
    let content: Content
    public init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    public var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space6) {
            Text(title).font(FrogType.bodyMedium).foregroundStyle(FrogStyle.ink)
            content.textFieldStyle(.plain).font(FrogType.body)
                .padding(.horizontal, FrogStyle.space8).padding(.vertical, FrogStyle.space6)
                .frogControlSurface()
        }
    }
}

// MARK: Segments

/// A choice of two to four: a capsule whose chosen segment is filled with the accent (grey while the window is not
/// in front). Segments are as wide as their labels unless a `width` is given.
public struct FrogSegments<Value: Hashable>: View {
    let values: [Value]
    let selected: Value
    var width: CGFloat?
    var compact: Bool
    let title: (Value) -> String
    let choose: (Value) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @Namespace private var thumb

    public init(_ values: [Value], selected: Value, width: CGFloat? = nil, compact: Bool = false,
                title: @escaping (Value) -> String, choose: @escaping (Value) -> Void) {
        self.values = values; self.selected = selected; self.width = width; self.compact = compact
        self.title = title; self.choose = choose
    }

    public init(_ values: [Value], selection: Binding<Value>, width: CGFloat? = nil, compact: Bool = false,
                title: @escaping (Value) -> String) {
        self.init(values, selected: selection.wrappedValue, width: width, compact: compact, title: title) { selection.wrappedValue = $0 }
    }

    public var body: some View {
        let active = activeState == .key || activeState == .active
        HStack(spacing: 0) {
            ForEach(values, id: \.self) { value in
                let chosen = value == selected
                Button { choose(value) } label: {
                    Text(title(value))
                        .font(compact ? FrogType.small : FrogType.body).lineLimit(1)
                        .padding(.horizontal, compact ? 9 : 12)
                        .frame(maxWidth: width == nil ? nil : .infinity, maxHeight: .infinity)
                        .foregroundStyle(chosen && active ? FrogStyle.onAccent : FrogStyle.ink)
                        .background {
                            if chosen {
                                Capsule(style: .continuous).fill(active ? FrogStyle.accent : FrogStyle.pressed)
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? FrogMotion.reveal : FrogMotion.slide, value: selected)
        .frame(width: width, height: compact ? FrogStyle.compactHeight : FrogStyle.controlHeight)
        .background(Capsule(style: .continuous).fill(FrogStyle.control))
    }
}
