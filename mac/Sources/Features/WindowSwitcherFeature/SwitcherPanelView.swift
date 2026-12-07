import AppKit
import FrogKit
import FrogWindows
import SwiftUI

/// The panel family's frame, as the old switcher had it: the command bar's width, a search line, up to eight rows
/// of 44 points, and the footer.
enum SwitcherLayout {
    static let width: CGFloat = 680
    static let height: CGFloat = 460
    static let rowHeight: CGFloat = 44
    static let iconSize: CGFloat = 28
    static let searchLineHeight: CGFloat = 40
    static let footerHeight: CGFloat = 32
    static let headerHeight: CGFloat = FrogStyle.panelInset + searchLineHeight + FrogStyle.space4
    static let chromeHeight: CGFloat = headerHeight + FrogStyle.space2 + FrogStyle.panelInset + footerHeight
    static let visibleRows = Int((height - chromeHeight) / rowHeight)
    static var size: CGSize { CGSize(width: width, height: height) }
    /// The search line, up to `visibleRows` rows (at least one, for the empty or loading state), and the footer.
    static func size(rowCount: Int) -> CGSize {
        CGSize(width: width, height: chromeHeight + CGFloat(max(1, min(visibleRows, rowCount))) * rowHeight)
    }
    /// The icon a window shows while its app's own is not read yet: macOS's generic application icon, never a
    /// blank square.
    @MainActor static let genericIcon = NSWorkspace.shared.icon(for: .applicationBundle)
}

/// The window switcher: a search line, the windows, and the footer. Held, it never takes the keyboard (the held
/// shortcut keeps the app in front), so what is typed is drawn in the search line as text; opened as a list it
/// has a real field.
struct SwitcherPanelView: View {
    let model: SwitcherModel
    var interactive = true
    var width = SwitcherLayout.width

    var body: some View {
        VStack(spacing: 0) {
            SwitcherSearchLine(model: model, interactive: interactive)
            SwitcherRows(model: model, interactive: interactive)
                .frame(maxHeight: .infinity, alignment: .top)
                .overlay(alignment: .bottomTrailing) {
                    if model.actionsShown {
                        SwitcherActionsList(model: model).padding(FrogStyle.panelInset)
                    }
                }
            SwitcherFooter(model: model)
        }
        .frame(width: width)
        .frogPanel()
        .foregroundStyle(FrogStyle.ink)
    }
}

private struct SwitcherSearchLine: View {
    let model: SwitcherModel
    let interactive: Bool
    @FocusState private var focused: Bool
    @Environment(PanelPresentation.self) private var presentation: PanelPresentation?

    var body: some View {
        HStack(spacing: FrogStyle.space10) {
            Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(FrogStyle.muted)
                .frame(width: 22, height: 36)
                .accessibilityHidden(true)
            if model.mode == .list && interactive {
                field
            } else {
                Text(model.query.isEmpty ? "Type to search windows" : model.query)
                    .font(FrogType.query)
                    .foregroundStyle(model.query.isEmpty ? FrogStyle.muted.opacity(0.92) : FrogStyle.ink)
                    .lineLimit(1).truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Search")
                    .accessibilityValue(model.query)
                if !model.query.isEmpty { KeyCap("⌫") }
            }
        }
        .padding(.horizontal, FrogStyle.rowPadding).frame(height: SwitcherLayout.searchLineHeight)
        .padding(.horizontal, FrogStyle.panelInset).padding(.top, FrogStyle.panelInset).padding(.bottom, FrogStyle.space4)
    }

    private var field: some View {
        TextField("", text: Binding(get: { model.query }, set: { model.onQuery($0) }))
            .textFieldStyle(.plain)
            .font(FrogType.query)
            .background(alignment: .leading) {
                if model.query.isEmpty {
                    Text("Type to search windows")
                        .font(FrogType.query)
                        .foregroundStyle(FrogStyle.muted.opacity(0.92))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .focused($focused)
            .onSubmit {
                if model.actionsShown {
                    let actions = model.selectedActions
                    if actions.indices.contains(model.actionSelection) {
                        model.onRunAction(actions[model.actionSelection].kind)
                    } else {
                        model.actionsShown = false
                    }
                } else {
                    model.onCommit()
                }
            }
            .onKeyPress(.downArrow) {
                SwitcherSearchKeyHandler.handle(.downArrow, composing: SwitcherSearchKeyHandler.isComposing(), model: model)
            }
            .onKeyPress(.upArrow) {
                SwitcherSearchKeyHandler.handle(.upArrow, composing: SwitcherSearchKeyHandler.isComposing(), model: model)
            }
            .onKeyPress(.tab, phases: .down) { press in
                SwitcherSearchKeyHandler.handle(.tab, shift: press.modifiers.contains(.shift),
                                                composing: SwitcherSearchKeyHandler.isComposing(), model: model)
            }
            .onKeyPress(.escape) {
                SwitcherSearchKeyHandler.handle(.escape, composing: SwitcherSearchKeyHandler.isComposing(), model: model)
            }
            .onKeyPress(KeyEquivalent("k"), phases: .down) { press in
                guard press.modifiers == .command else { return .ignored }
                return SwitcherSearchKeyHandler.handleCommand("k", composing: SwitcherSearchKeyHandler.isComposing(), model: model)
            }
            .onKeyPress(KeyEquivalent("c"), phases: .down) { press in
                guard press.modifiers == .command, model.actionsShown else { return .ignored }
                return SwitcherSearchKeyHandler.handleCommand("c", composing: SwitcherSearchKeyHandler.isComposing(), model: model)
            }
            .onKeyPress(KeyEquivalent("h"), phases: .down) { press in
                guard press.modifiers == .command else { return .ignored }
                return SwitcherSearchKeyHandler.handleCommand("h", composing: SwitcherSearchKeyHandler.isComposing(), model: model)
            }
            .onAppear { focused = true }
            .onChange(of: presentation?.count) { _, _ in focused = true }
            .accessibilityLabel("Search windows")
    }
}

/// Guards navigation and cancel keys in the window list search field while an input method is composing marked text.
@MainActor
enum SwitcherSearchKeyHandler {
    static func isComposing() -> Bool {
        (NSApp?.keyWindow?.firstResponder as? (any NSTextInputClient))?.hasMarkedText() == true
    }

    static func handle(_ key: KeyEquivalent, shift: Bool = false, composing: Bool, model: SwitcherModel) -> KeyPress.Result {
        guard !composing else { return .ignored }
        if model.actionsShown {
            switch key {
            case .downArrow:
                model.onMoveAction(1)
                return .handled
            case .upArrow:
                model.onMoveAction(-1)
                return .handled
            case .tab:
                model.onMoveAction(shift ? -1 : 1)
                return .handled
            case .escape:
                model.actionsShown = false
                model.actionSelection = 0
                return .handled
            default:
                return .ignored
            }
        }
        switch key {
        case .downArrow:
            model.onStep(false)
            return .handled
        case .upArrow:
            model.onStep(true)
            return .handled
        case .tab:
            model.onStep(shift)
            return .handled
        case .escape:
            model.onCancel()
            return .handled
        default:
            return .ignored
        }
    }

    static func handleCommand(_ key: Character, composing: Bool, model: SwitcherModel) -> KeyPress.Result {
        guard !composing else { return .ignored }
        switch key.lowercased() {
        case "k":
            model.onToggleActions()
            return .handled
        case "c":
            guard model.selectedRow != nil else { return .ignored }
            model.onRunAction(.copyTitle)
            return .handled
        case "h":
            guard model.selectedRow != nil else { return .ignored }
            model.onRunAction(.hideApp)
            return .handled
        default:
            return .ignored
        }
    }
}

private struct SwitcherRows: View {
    let model: SwitcherModel
    let interactive: Bool

    var body: some View {
        if model.rows.isEmpty {
            VStack {
                Spacer()
                Text(emptyText).font(FrogType.row).foregroundStyle(FrogStyle.muted)
                    .lineLimit(1).truncationMode(.middle).padding(.horizontal, FrogStyle.space16)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.rows) { row in
                            SwitcherRowView(row: row, icon: model.icons[row.pid], selected: model.selected == row.id)
                                .contentShape(Rectangle())
                                .onTapGesture { if interactive { model.onChoose(row.id) } }
                                .onContinuousHover { phase in
                                    if interactive, case .active = phase { model.onHover(row.id) }
                                }
                                .id(row.id)
                        }
                    }
                    .padding(.horizontal, FrogStyle.panelInset).padding(.top, FrogStyle.space2)
                    .padding(.bottom, FrogStyle.panelInset)
                }
                // `.never`, not `.hidden`: with "Show scroll bars: Always" macOS shows a hidden indicator anyway.
                .scrollIndicators(.never)
                .onChange(of: model.selected) { _, id in
                    if let id, !model.selectionFromPointer { proxy.scrollTo(id) }
                }
                .onAppear { if let id = model.selected { proxy.scrollTo(id) } }
            }
        }
    }

    private var emptyText: String {
        if model.needsAccessibility { return "Allow Accessibility in Settings → Permissions to switch windows" }
        if model.isLoading { return "Reading windows…" }
        return model.query.isEmpty ? "No accessible windows" : "No windows match \u{201C}\(model.query)\u{201D}"
    }
}

private struct SwitcherRowView: View {
    let row: SwitcherRow
    let icon: NSImage?
    let selected: Bool

    var body: some View {
        HStack(spacing: FrogStyle.space12) {
            Image(nsImage: icon ?? SwitcherLayout.genericIcon).resizable().interpolation(.high)
                .frame(width: SwitcherLayout.iconSize, height: SwitcherLayout.iconSize)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(FrogType.row).lineLimit(1)
                Text(row.appName).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let badge = row.badge {
                StateBadge(title: badge.title, symbol: badge.symbol)
            }
        }
        .padding(.horizontal, FrogStyle.rowPadding).frame(height: SwitcherLayout.rowHeight)
        // The pointer moves the selection here, so the selection is the only highlight.
        .frogRowHighlight(hovering: false, selected: selected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// A window's state in words, so minimized, hidden and elsewhere need no legend.
private struct StateBadge: View {
    let title: String
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol).font(FrogType.caption).foregroundStyle(FrogStyle.muted)
            .labelStyle(.titleAndIcon).padding(.horizontal, FrogStyle.space6).frame(height: 18)
            .background(FrogStyle.control, in: Capsule())
    }
}

/// The selected window's actions over the footer's corner, opened and closed with ⌘K: arrows move, Return runs.
private struct SwitcherActionsList: View {
    let model: SwitcherModel

    var body: some View {
        let actions = model.selectedActions
        VStack(alignment: .leading, spacing: FrogStyle.space2) {
            SectionCaption("Actions").padding(.horizontal, FrogStyle.rowPadding)
                .frame(height: FrogStyle.compactHeight, alignment: .leading)
            ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                Button { model.onRunAction(action.kind) } label: {
                    HStack(spacing: FrogStyle.space8) {
                        Text(action.title).font(FrogType.body).foregroundStyle(FrogStyle.ink)
                        Spacer(minLength: FrogStyle.space16)
                        KeyCaps(action.keys)
                    }
                    .padding(.horizontal, FrogStyle.rowPadding).frame(height: FrogStyle.controlHeight).contentShape(Rectangle())
                    .frogRowHighlight(hovering: false, selected: index == model.actionSelection)
                }
                .buttonStyle(.plain)
            }
        }
        .environment(\.frogDenseContainer, true)
        .padding(FrogStyle.listInset).frame(width: 240).frogPanel()
    }
}

private struct SwitcherFooter: View {
    let model: SwitcherModel

    var body: some View {
        PanelFooter(symbol: WindowSwitcherFeature.info.symbol, name: WindowSwitcherFeature.info.name,
                    detail: detail, primaryTitle: model.rows.isEmpty ? nil : "Switch", showsActions: !model.rows.isEmpty,
                    closeTitle: "Close", onActions: model.onToggleActions)
    }

    private var detail: String? {
        if model.isLoading || model.needsAccessibility { return nil }
        let count = model.rows.count == 1 ? "1 window" : "\(model.rows.count) windows"
        return model.isComplete ? count : "\(count) · some apps are not responding"
    }
}
