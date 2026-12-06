import AppKit
import FrogCore
import FrogKit
import FrogWindows
import Observation
import SwiftUI

// MARK: Layout picker

/// What the layout picker shows: the tiles, the app whose window it arranges, and a problem to show.
@MainActor
@Observable
final class LayoutPickerState {
    var picker = LayoutPickerModel()
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            picker.setQuery(query)
            selectionChanged()
        }
    }
    var appName: String?
    var status: String?

    @ObservationIgnored var onSelect: ((WindowAction?) -> Void)?
    @ObservationIgnored var onApply: ((WindowAction) -> Void)?
    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored private var lastSelection: WindowAction?

    /// Starts afresh for one opening.
    func reset(combos: [WindowAction: KeyCombo], appName: String?, status: String?) {
        lastSelection = nil
        picker = LayoutPickerModel(combos: combos)
        query = ""
        self.appName = appName
        self.status = status
        selectionChanged()
    }

    func select(_ action: WindowAction) {
        picker.select(action)
        selectionChanged()
    }

    func move(_ direction: LayoutPickerModel.Direction) {
        picker.move(direction)
        selectionChanged()
    }

    func apply(_ action: WindowAction? = nil) {
        if let action { picker.select(action) }
        guard let selection = picker.selection else { return }
        onApply?(selection)
    }

    private func selectionChanged() {
        guard picker.selection != lastSelection else { return }
        lastSelection = picker.selection
        onSelect?(picker.selection)
    }
}

struct LayoutPickerView: View {
    static let size = CGSize(width: 480, height: 560)

    let state: LayoutPickerState
    @Environment(PanelPresentation.self) private var presentation
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: FrogStyle.space8) {
                HStack(spacing: FrogStyle.space8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(FrogStyle.muted)
                    TextField("", text: $state.query, prompt: Text("Filter layouts").foregroundStyle(FrogStyle.placeholder))
                        .textFieldStyle(.plain).font(FrogType.query).focused($focused)
                        .accessibilityLabel("Filter layouts")
                        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return]) { press in
                            Self.handleKey(press, composing: Self.isComposing(), state: state)
                        }
                    if let name = state.appName {
                        Text(name).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1).fixedSize()
                    }
                }
                .frame(height: FrogStyle.controlHeight + FrogStyle.space4)
                if let status = state.status {
                    Text(status).font(FrogType.caption).foregroundStyle(FrogStyle.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding([.horizontal, .top], FrogStyle.sheetPadding).padding(.bottom, FrogStyle.space16)
            ScrollViewReader { proxy in
                ScrollView { grid }
                    .scrollIndicators(.never)
                    .onChange(of: state.picker.selection) { _, selection in
                        if let selection { proxy.scrollTo(selection.rawValue) }
                    }
            }
            PanelFooter(symbol: WindowCommand.layoutPicker.symbol, name: "Arrange window", primaryTitle: "Apply",
                        showsActions: false, closeTitle: "Close")
        }
        .frogPanel()
        .foregroundStyle(FrogStyle.ink)
        .environment(\.frogKeyboardSurface, true)
        .onAppear { focused = true }
        .onChange(of: presentation.count) { focused = true }
    }

    static func isComposing() -> Bool {
        (NSApp?.keyWindow?.firstResponder as? (any NSTextInputClient))?.hasMarkedText() == true
    }

    static func handleKey(_ press: KeyPress, composing: Bool, state: LayoutPickerState) -> KeyPress.Result {
        guard !composing, press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
        return handleKey(press.key, composing: composing, state: state)
    }

    static func handleKey(_ key: KeyEquivalent, composing: Bool, state: LayoutPickerState) -> KeyPress.Result {
        guard !composing else { return .ignored }
        switch key {
        case .upArrow: state.move(.up)
        case .downArrow: state.move(.down)
        case .leftArrow: state.move(.left)
        case .rightArrow: state.move(.right)
        case .return: state.apply()
        default: return .ignored
        }
        return .handled
    }

    private var grid: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space16) {
            if state.picker.sections.isEmpty {
                Text("No matching layout").font(FrogType.row).foregroundStyle(FrogStyle.muted)
                    .frame(maxWidth: .infinity).padding(.vertical, 18)
            }
            ForEach(state.picker.sections) { section in
                VStack(alignment: .leading, spacing: FrogStyle.space8) {
                    Text(section.title).font(FrogType.section).accessibilityAddTraits(.isHeader)
                    // Each row fills the width, so the three thirds and the two two-thirds are whole rows. A row keeps
                    // a slot for caps on every tile once any of its tiles has a shortcut, so its tiles are one height.
                    ForEach(Array(section.rows.enumerated()), id: \.offset) { _, row in
                        let badges = row.contains { $0.combo != nil }
                        HStack(spacing: FrogStyle.space6) {
                            ForEach(row) { tile in
                                LayoutPickerTile(tile: tile, selected: state.picker.selection == tile.action, showsBadge: badges,
                                                 apply: { state.apply(tile.action) })
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, FrogStyle.sheetPadding).padding(.bottom, FrogStyle.space16)
    }
}

private struct LayoutPickerTile: View {
    let tile: LayoutPickerModel.Tile
    let selected: Bool
    let showsBadge: Bool
    let apply: () -> Void

    var body: some View {
        VStack(spacing: FrogStyle.space4) {
            WindowLayoutGlyph(action: tile.action, size: CGSize(width: 44, height: 28))
            Text(tile.title).font(FrogType.small).foregroundStyle(FrogStyle.ink).lineLimit(1).minimumScaleFactor(0.8)
                .frame(height: 14)
            if showsBadge {
                // One cap tall with or without a shortcut, so a row's tiles match.
                Group {
                    if let combo = tile.combo {
                        ViewThatFits(in: .horizontal) { KeyCaps(combo); KeyCaps(combo, compact: true) }
                            .accessibilityLabel("Shortcut: \(KeyNames.text(combo))")
                    } else { Color.clear }
                }
                .frame(minWidth: 0, maxWidth: .infinity).frame(height: KeyCap.size)
            }
        }
        .padding(FrogStyle.space10)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous)
            .fill(selected ? FrogStyle.selection : FrogStyle.card))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous).strokeBorder(FrogStyle.accent, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: apply)
        .id(tile.action.rawValue)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tile.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { apply() }
        .help(tile.title)
    }
}

// MARK: Cheat sheet

@MainActor
@Observable
final class CheatSheetState {
    var sections: [WindowCheatSheet.Section] = []
}

struct CheatSheetView: View {
    static let width: CGFloat = 460
    static let rowHeight: CGFloat = 30
    static let captionHeight: CGFloat = 28

    /// The panel's height for these sections, before the display's limit.
    static func height(for sections: [WindowCheatSheet.Section]) -> CGFloat {
        guard !sections.isEmpty else { return 240 }
        let rows = sections.reduce(0) { $0 + $1.items.count }
        return 64 + CGFloat(sections.count) * captionHeight + CGFloat(rows) * rowHeight + 2 * FrogStyle.cardPadding
    }

    let state: CheatSheetState

    var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space12) {
            Text("Window shortcuts").font(FrogType.title).foregroundStyle(FrogStyle.ink)
            if state.sections.isEmpty {
                // Shown only while its key is held, so it cannot offer a button: it says where shortcuts are set.
                FrogEmptyState(symbol: "rectangle.split.2x1", title: "No window shortcuts yet",
                               message: "Give layouts a key in Frog › Windows, then hold this shortcut to see them here")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(state.sections) { section in
                            Text(section.title).font(FrogType.label).foregroundStyle(FrogStyle.muted)
                                .frame(height: Self.captionHeight, alignment: .bottomLeading)
                            ForEach(section.items) { item in
                                HStack(spacing: FrogStyle.space10) {
                                    Group {
                                        if let action = item.action { WindowLayoutGlyph(action: action) }
                                        else { Image(systemName: item.command?.symbol ?? "keyboard").foregroundStyle(FrogStyle.accent) }
                                    }
                                    .frame(width: 22)
                                    Text(item.title).font(FrogType.body).foregroundStyle(FrogStyle.ink).lineLimit(1)
                                    Spacer(minLength: FrogStyle.space8)
                                    KeyCaps(item.combo)
                                }
                                .frame(height: Self.rowHeight)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(item.title), \(KeyNames.text(item.combo))")
                            }
                        }
                    }
                    .padding(.horizontal, FrogStyle.cardPadding).padding(.bottom, FrogStyle.cardPadding)
                    .frogCardSurface()
                }
                .scrollIndicators(.never)
            }
        }
        .padding(FrogStyle.sheetPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .frogPanel()
    }
}

// MARK: Panel presenters

@MainActor
protocol WindowPanelPresenting: AnyObject {
    var isShown: Bool { get }
    var onHide: (() -> Void)? { get set }
    var nativePanel: NSPanel? { get }
    func show()
    func hide()
    func tearDown()
}

@MainActor
final class LivePickerPanel: WindowPanelPresenting {
    private let panel: PrebuiltPanel<LayoutPickerView>

    init(state: LayoutPickerState) {
        panel = PrebuiltPanel(size: LayoutPickerView.size, placement: .center, perfName: "shortcut to layout picker") {
            LayoutPickerView(state: state)
        }
    }

    var isShown: Bool { panel.isShown }
    var onHide: (() -> Void)? {
        get { panel.onHide }
        set { panel.onHide = newValue }
    }
    var nativePanel: NSPanel? { panel.panel }

    func show() { panel.show() }
    func hide() { panel.hide() }
    func tearDown() {
        panel.hide()
        panel.panel.close()
        panel.panel.contentView = nil
    }
}

@MainActor
protocol CheatSheetPanelPresenting: AnyObject {
    var isShown: Bool { get }
    func show(sections: [WindowCheatSheet.Section])
    func hide()
    func tearDown()
}

@MainActor
final class LiveCheatSheetPanel: CheatSheetPanelPresenting {
    private let panel: PrebuiltPanel<CheatSheetView>
    private let state: CheatSheetState

    init(state: CheatSheetState) {
        self.state = state
        panel = PrebuiltPanel(size: CGSize(width: CheatSheetView.width, height: 400), placement: .center, allowsKey: false,
                              perfName: "shortcut to window cheat sheet") { CheatSheetView(state: state) }
    }

    var isShown: Bool { panel.isShown }

    func show(sections: [WindowCheatSheet.Section]) {
        if state.sections != sections { state.sections = sections }
        // As tall as the display allows, so a long list is seen whole while the key is held.
        let screen = PanelPlacement.activeScreen()
        let limit = max(320, (screen?.visibleFrame.height ?? 720) - 80)
        panel.resize(to: CGSize(width: CheatSheetView.width, height: min(limit, CheatSheetView.height(for: sections)).rounded()))
        panel.show(on: screen)
    }

    func hide() { panel.hide() }
    func tearDown() {
        panel.hide()
        panel.panel.close()
        panel.panel.contentView = nil
    }
}
