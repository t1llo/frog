public import SwiftUI

/// How a dropdown draws one value: its row in the list and, when chosen, the button.
public struct FrogDropdownItem: Sendable {
    public var title: String
    /// One short line under the title in the list. Search matches it too.
    public var detail: String?
    public var symbol: String?
    /// A small badge after the title, such as "Recommended".
    public var badge: String?
    /// Shown but not choosable.
    public var disabled: Bool

    public init(_ title: String, detail: String? = nil, symbol: String? = nil, badge: String? = nil, disabled: Bool = false) {
        self.title = title; self.detail = detail; self.symbol = symbol; self.badge = badge; self.disabled = disabled
    }
}

/// A group of values under an optional caption.
public struct FrogDropdownSection<Value: Hashable>: Identifiable {
    public var title: String?
    public var values: [Value]
    public var id: String { title ?? "" }
    public init(_ title: String? = nil, values: [Value]) { self.title = title; self.values = values }
}

/// Frog's one control for a single choice: the current value and a chevron, opening one list with a checkmark on
/// the chosen row. Arrow keys move, Return chooses, Escape closes. With `searchPrompt` the list gets a search field,
/// for long lists such as models, apps and microphones. For an optional choice make `Value` optional and offer
/// `nil` as a value ("System default").
public struct FrogDropdown<Value: Hashable>: View {
    let sections: [FrogDropdownSection<Value>]
    let selected: Value
    let choose: (Value) -> Void
    let item: (Value) -> FrogDropdownItem
    var width: CGFloat
    var compact: Bool
    var searchPrompt: String?
    var placeholder: String?
    var warning: String?
    private var fitsContent = false

    @State private var showing = false
    @Environment(\.frogRowTitle) private var rowTitle
    @Environment(\.isEnabled) private var enabled

    /// Values in sections, each drawn by `item`, saved through `choose`.
    public init(selected: Value, sections: [FrogDropdownSection<Value>], width: CGFloat = 220, compact: Bool = false,
                searchPrompt: String? = nil, placeholder: String? = nil, warning: String? = nil,
                item: @escaping (Value) -> FrogDropdownItem, choose: @escaping (Value) -> Void) {
        self.sections = sections; self.selected = selected; self.choose = choose; self.item = item; self.width = width
        self.compact = compact; self.searchPrompt = searchPrompt; self.placeholder = placeholder; self.warning = warning
    }

    /// One list of values bound to `selection`, each named by `title` and optionally a symbol.
    public init(selection: Binding<Value>, options: [Value], width: CGFloat = 220, compact: Bool = false,
                searchPrompt: String? = nil, placeholder: String? = nil,
                title: @escaping (Value) -> String, symbol: ((Value) -> String?)? = nil) {
        self.init(selected: selection.wrappedValue, sections: [FrogDropdownSection(values: options)], width: width,
                  compact: compact, searchPrompt: searchPrompt, placeholder: placeholder,
                  item: { FrogDropdownItem(title($0), symbol: symbol?($0)) }, choose: { selection.wrappedValue = $0 })
    }

    /// Sections bound to `selection`.
    public init(selection: Binding<Value>, sections: [FrogDropdownSection<Value>], width: CGFloat = 220,
                compact: Bool = false, searchPrompt: String? = nil, item: @escaping (Value) -> FrogDropdownItem) {
        self.init(selected: selection.wrappedValue, sections: sections, width: width, compact: compact,
                  searchPrompt: searchPrompt, item: item, choose: { selection.wrappedValue = $0 })
    }

    public var body: some View {
        let listed = sections.contains { $0.values.contains(selected) }
        let current = listed || placeholder == nil ? item(selected) : nil
        let value = current?.title ?? placeholder ?? ""
        Button { showing.toggle() } label: {
            FrogDropdownLabel(value: value, symbol: current?.symbol, width: fitsContent ? nil : width,
                              height: compact ? FrogStyle.compactHeight : FrogStyle.controlHeight,
                              pressed: showing, warning: warning != nil)
                .opacity(enabled ? 1 : FrogStyle.disabledOpacity)
        }
        .buttonStyle(.plain)
        .help(warning ?? value)
        .accessibilityLabel(rowTitle ?? value)
        .accessibilityValue(value)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            FrogDropdownList(sections: sections, selected: selected, item: item, searchPrompt: searchPrompt,
                             width: max(width, searchPrompt == nil ? 240 : 320)) { value in
                showing = false
                choose(value)
            } dismiss: { showing = false }
                .environment(\.frogRowTitle, nil)
        }
        .onChange(of: enabled) { _, on in if !on { showing = false } }
    }

    /// Hugs the current value rather than filling `width`, for inline rows such as Stay awake's menu row.
    public func fitToContent() -> Self {
        var copy = self
        copy.fitsContent = true
        return copy
    }
}

/// The dropdown's button: the value in plain text and a small round knob with an up-and-down chevron. It hugs its
/// value up to `width` and sits on the trailing side.
public struct FrogDropdownLabel: View {
    let value: String
    var symbol: String?
    var width: CGFloat?
    var height: CGFloat
    var pressed: Bool
    var warning: Bool
    @State private var hovering = false
    @Environment(\.frogRowAccessory) private var inRow

    public init(value: String, symbol: String? = nil, width: CGFloat? = 220, height: CGFloat = FrogStyle.controlHeight,
                pressed: Bool = false, warning: Bool = false) {
        self.value = value; self.symbol = symbol; self.width = width; self.height = height
        self.pressed = pressed; self.warning = warning
    }

    public var body: some View {
        let compact = height < FrogStyle.controlHeight
        let knob: CGFloat = compact ? 16 : 20
        HStack(spacing: compact ? 5 : 7) {
            if warning {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(FrogStyle.warning).accessibilityHidden(true)
            } else if let symbol {
                Image(systemName: symbol).foregroundStyle(FrogStyle.muted)
            }
            Text(value).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: compact ? 7 : 9, weight: .bold))
                .foregroundStyle(FrogStyle.ink.opacity(0.85))
                .frame(width: knob, height: knob)
                .background(Circle().fill(pressed || hovering ? FrogStyle.pressed : FrogStyle.control))
        }
        .font(compact ? FrogType.small : FrogType.body).foregroundStyle(FrogStyle.ink)
        .padding(.leading, compact ? 7 : 9).padding(.trailing, (height - knob) / 2)
        .frame(height: height)
        .background(Capsule(style: .continuous).fill(hovering || pressed ? FrogStyle.hover : .clear))
        .frame(maxWidth: width ?? .infinity, alignment: .trailing)
        .fixedSize(horizontal: width == nil, vertical: false)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // In a row the knob ends on the content edge, level with a switch or button.
        .padding(.trailing, inRow ? -(height - knob) / 2 : 0)
    }
}

/// Moving through a dropdown's rows with the keyboard: up and down step over disabled rows and wrap around.
public struct FrogListNavigation<Value: Hashable> {
    public let values: [Value]
    public init(values: [Value]) { self.values = values }

    public func next(after current: Value?, by step: Int) -> Value? {
        guard !values.isEmpty else { return nil }
        guard let current, let index = values.firstIndex(of: current) else { return step > 0 ? values.first : values.last }
        return values[((index + step) % values.count + values.count) % values.count]
    }
}

/// The list in a dropdown's popover.
public struct FrogDropdownList<Value: Hashable>: View {
    let sections: [FrogDropdownSection<Value>]
    let selected: Value
    let item: (Value) -> FrogDropdownItem
    var searchPrompt: String?
    var width: CGFloat
    let choose: (Value) -> Void
    var dismiss: () -> Void

    @State private var query = ""
    @State private var highlighted: Value?
    @FocusState private var listFocused: Bool
    @FocusState private var fieldFocused: Bool

    public init(sections: [FrogDropdownSection<Value>], selected: Value, item: @escaping (Value) -> FrogDropdownItem,
                searchPrompt: String? = nil, width: CGFloat = 240, choose: @escaping (Value) -> Void,
                dismiss: @escaping () -> Void = {}) {
        self.sections = sections; self.selected = selected; self.item = item; self.searchPrompt = searchPrompt
        self.width = width; self.choose = choose; self.dismiss = dismiss
    }

    private var visible: [FrogDropdownSection<Value>] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return sections.filter { !$0.values.isEmpty } }
        return sections.map { section in
            FrogDropdownSection(section.title, values: section.values.filter { value in
                let item = item(value)
                return (item.title + " " + (item.detail ?? "")).localizedStandardContains(query)
            })
        }.filter { !$0.values.isEmpty }
    }

    public var body: some View {
        let sections = visible
        let navigation = FrogListNavigation(values: sections.flatMap(\.values).filter { !item($0).disabled })
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if let searchPrompt {
                    FrogSearchField(searchPrompt, text: $query, focus: $fieldFocused)
                        .padding([.horizontal, .top], FrogStyle.space6).padding(.bottom, FrogStyle.space2)
                        .onSubmit { if let highlighted { choose(highlighted) } }
                        .onChange(of: query) { _, _ in highlighted = visible.flatMap(\.values).first { !item($0).disabled } }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                            if let title = section.title {
                                Text(title).font(FrogType.label).foregroundStyle(FrogStyle.muted)
                                    .padding(.horizontal, FrogStyle.space8).padding(.top, index == 0 ? 2 : 8).padding(.bottom, 2)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            ForEach(section.values, id: \.self) { value in
                                FrogDropdownRow(item: item(value), chosen: value == selected, highlighted: value == highlighted) {
                                    choose(value)
                                }
                                .id(value)
                                .onHover { inside in if inside, !item(value).disabled { highlighted = value } }
                            }
                        }
                        if sections.isEmpty {
                            Text(self.sections.allSatisfy(\.values.isEmpty) ? "Nothing to choose from." : "No matches.")
                                .font(FrogType.small).foregroundStyle(FrogStyle.muted)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(FrogStyle.space10)
                        }
                    }
                    .padding(FrogStyle.space6)
                }
                .frame(maxHeight: 300).fixedSize(horizontal: false, vertical: true)
            }
            .focusable(searchPrompt == nil)
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { move(navigation, by: 1, proxy); return .handled }
            .onKeyPress(.upArrow) { move(navigation, by: -1, proxy); return .handled }
            .onKeyPress(.return) {
                guard searchPrompt == nil, let highlighted else { return .ignored }
                choose(highlighted); return .handled
            }
            .onKeyPress(.escape) { dismiss(); return .handled }
            .onAppear {
                if navigation.values.contains(selected) {
                    highlighted = selected
                    if navigation.values.count > 8 { proxy.scrollTo(selected, anchor: .center) }
                }
                if searchPrompt == nil { listFocused = true } else { fieldFocused = true }
            }
            .frame(width: width)
            .foregroundStyle(FrogStyle.ink)
        }
        .frogSurface(.popover)
        .environment(\.frogKeyboardSurface, true)
    }

    private func move(_ navigation: FrogListNavigation<Value>, by step: Int, _ proxy: ScrollViewProxy) {
        highlighted = navigation.next(after: highlighted, by: step)
        if let highlighted { proxy.scrollTo(highlighted) }
    }
}

struct FrogDropdownRow: View {
    let item: FrogDropdownItem
    let chosen: Bool
    let highlighted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: FrogStyle.space8) {
                if let symbol = item.symbol {
                    Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(FrogStyle.muted).frame(width: 16)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: FrogStyle.space6) {
                        Text(item.title).font(chosen ? FrogType.bodyMedium : FrogType.body).lineLimit(1)
                        if let badge = item.badge { FrogBadge(badge, tone: .accent) }
                    }
                    if let detail = item.detail {
                        Text(detail).font(FrogType.caption).foregroundStyle(FrogStyle.muted).lineLimit(2)
                    }
                }
                Spacer(minLength: FrogStyle.space8)
                Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(FrogStyle.accentText)
                    .opacity(chosen ? 1 : 0).accessibilityHidden(true)
            }
            .padding(.horizontal, FrogStyle.space8).padding(.vertical, item.detail == nil ? 0 : 5)
            .frame(minHeight: FrogStyle.controlHeight)
            .frogRowHighlight(hovering: highlighted && !item.disabled)
            .opacity(item.disabled ? 0.45 : 1)
        }
        .buttonStyle(.plain).disabled(item.disabled)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
