import AppKit
import FrogKit
import SwiftUI

/// The command bar in Raycast's arrangement, as the old app drew it: a borderless search line, the rows in captioned
/// groups, and a footer that names what Return does and opens the selected row's actions with ⌘K.
struct CommandBarView: View {
    static let size = CGSize(width: 680, height: 460)
    static let rowHeight: CGFloat = 40
    static let headerHeight: CGFloat = 28
    static let searchLineHeight: CGFloat = 40

    let model: CommandBarModel
    let icons: CommandIconCache
    let field: CommandFieldHandle

    /// A group caption's scroll target, apart from its first row's.
    private struct CaptionID: Hashable { let row: String }

    var body: some View {
        VStack(spacing: 0) {
            searchLine
            list
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .frogPanel()
        .environment(\.frogKeyboardSurface, true)
        // Opening, typing and the arrow keys are instant: nothing inside the bar animates.
        .transaction { $0.animation = nil }
    }

    /// The magnifier in the rows' icon column and the query, a step larger than the rows, starting where their
    /// titles do. Space, not a box, sets it apart from the list.
    private var searchLine: some View {
        HStack(spacing: FrogStyle.space10) {
            Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(FrogStyle.muted)
                .frame(width: 22, height: 36)
            CommandSearchField(model: model, handle: field, ink: FrogStyle.ink, placeholder: FrogStyle.placeholder)
        }
        .padding(.horizontal, FrogStyle.rowPadding).frame(height: Self.searchLineHeight)
        .padding(.horizontal, FrogStyle.panelInset).padding(.top, FrogStyle.panelInset).padding(.bottom, FrogStyle.space4)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.results.enumerated()), id: \.element.id) { index, result in
                        if let header = model.headers[result.id] {
                            SectionCaption(header).padding(.horizontal, FrogStyle.rowPadding)
                                .frame(height: Self.headerHeight, alignment: .bottomLeading).padding(.bottom, FrogStyle.space2)
                                .id(CaptionID(row: result.id))
                        }
                        CommandResultRow(result: result, query: model.query, selected: index == model.selection, icons: icons) {
                            model.choose(id: result.id, secondary: NSEvent.modifierFlags.contains(.command))
                        }
                        .equatable()
                        .id(result.id)
                    }
                    if model.results.isEmpty, model.isOpen {
                        Text("No results").font(FrogType.row).foregroundStyle(FrogStyle.muted)
                            .frame(maxWidth: .infinity).padding(FrogStyle.sectionSpacing)
                    }
                }
                .padding(.horizontal, FrogStyle.panelInset).padding(.top, FrogStyle.space2)
                .environment(\.frogDenseContainer, true)
            }
            // `.never`, not `.hidden`: with "Show scroll bars: Always" macOS shows a hidden indicator anyway.
            .scrollIndicators(.never)
            // A row cut by the bottom edge fades out over a row's height, so it reads as more below.
            .bottomScrollFade(height: Self.rowHeight)
            .onChange(of: model.selection) { previous, value in
                guard model.results.indices.contains(value) else { return }
                let id = model.results[value].id
                // The first row brings its group's caption with it, and so does a row that starts a group on the way up.
                if value == 0 {
                    if model.headers[id] != nil { proxy.scrollTo(CaptionID(row: id), anchor: .top) } else { proxy.scrollTo(id, anchor: .top) }
                } else if value < previous, model.headers[id] != nil { proxy.scrollTo(CaptionID(row: id)) }
                else { proxy.scrollTo(id) }
            }
            // New results start at the top, with the first group's caption.
            .onChange(of: model.results.first?.id) {
                guard let first = model.results.first?.id else { return }
                if model.headers[first] != nil { proxy.scrollTo(CaptionID(row: first), anchor: .top) } else { proxy.scrollTo(first, anchor: .top) }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if model.actionsShown { CommandActionsList(model: model).padding(FrogStyle.panelInset) }
        }
    }

    private var footer: some View {
        PanelFooter(symbol: "magnifyingglass", name: "Command bar", detail: resultCountDetail,
                    primaryTitle: model.primaryTitle, showsActions: !model.selectedActions.isEmpty, closeTitle: "Close",
                    onActions: { model.toggleActions() })
    }

    private var resultCountDetail: String? {
        guard !model.results.isEmpty else { return nil }
        return model.results.count == 1 ? "1 item" : "\(model.results.count.formatted()) items"
    }
}

/// The selected row's actions over the footer's corner, opened and closed with ⌘K: arrows move, Return runs.
private struct CommandActionsList: View {
    let model: CommandBarModel

    var body: some View {
        let actions = model.selectedActions
        VStack(alignment: .leading, spacing: FrogStyle.space2) {
            SectionCaption("Actions").padding(.horizontal, FrogStyle.rowPadding)
                .frame(height: FrogStyle.compactHeight, alignment: .leading)
            ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                Button { model.runAction(index) } label: {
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

/// One line: the icon, the title with the typed words in bold, a dim subtitle, and the kind on the right. The
/// keyboard's row is the raised selection layer, the pointer's the faint hover layer.
private struct CommandResultRow: View, Equatable {
    let result: CommandResult
    let query: String
    let selected: Bool
    let icons: CommandIconCache
    let choose: () -> Void
    @State private var hovering = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.result == rhs.result && lhs.query == rhs.query && lhs.selected == rhs.selected
    }

    var body: some View {
        Button(action: choose) {
            HStack(spacing: FrogStyle.space10) {
                CommandRowIcon(icon: result.icon, icons: icons)
                HStack(alignment: .firstTextBaseline, spacing: FrogStyle.space8) {
                    Text(CommandMatch.highlighted(result.record.title, query: query)).font(FrogType.row).foregroundStyle(FrogStyle.ink)
                        .lineLimit(1).layoutPriority(1)
                    if let subtitle = Self.subtitle(result) {
                        Text(subtitle).font(FrogType.row).foregroundStyle(FrogStyle.muted).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: FrogStyle.space10)
                HStack(spacing: FrogStyle.space8) {
                    if let shortcut = result.shortcut {
                        KeyCaps(shortcut, compact: true)
                    }
                    // Every row says what it is, so a page, a command and an app never look alike.
                    Text(result.kind.label).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1).fixedSize()
                }
            }
            .padding(.horizontal, FrogStyle.rowPadding).frame(height: CommandBarView.rowHeight)
            .contentShape(Rectangle())
            .frogRowHighlight(hovering: hovering, selected: selected)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel([result.record.title, Self.subtitle(result), result.kind.label].compactMap { $0 }.joined(separator: ", "))
    }

    /// The subtitle, unless it only repeats the kind on the right ("Application", "System Settings").
    private static func subtitle(_ result: CommandResult) -> String? {
        let text = result.record.shownSubtitle.trimmingCharacters(in: .whitespaces)
        let repeats = [result.kind.label, result.kind.group, "App", "Frog"].contains { $0.caseInsensitiveCompare(text) == .orderedSame }
        return text.isEmpty || repeats ? nil : text
    }
}

private struct CommandRowIcon: View {
    let icon: CommandIcon
    let icons: CommandIconCache
    @State private var image: NSImage?

    var body: some View {
        Group {
            switch icon {
            case .emoji(let symbol):
                Text(symbol).font(.system(size: 16))
            case .symbol(let symbol, let tint):
                FrogIconTile(symbol: symbol, tint: tint, size: .sidebar)
            case .file(let key, let fallback):
                // A cached icon is drawn at once, never after a frame with the placeholder.
                if let shown = image ?? icons.cached(key) {
                    Image(nsImage: shown).resizable().interpolation(.high)
                } else {
                    FrogIconTile(symbol: fallback, tint: nil, size: .sidebar)
                }
            }
        }
        .frame(width: 22, height: 22)
        .task(id: icon.cacheKey) {
            guard let key = icon.cacheKey else { image = nil; return }
            if let cached = icons.cached(key) { image = cached; return }
            // The icon shown stays until its replacement is read, so a changing key never flashes the symbol.
            if let loaded = await icons.image(key), !Task.isCancelled { image = loaded }
        }
    }
}

/// The text field the view creates, so the feature can give it the keyboard each time the bar opens.
@MainActor
final class CommandFieldHandle {
    weak var field: NSTextField?

    func focus(text: String = "") {
        guard let field, let window = field.window else { return }
        if field.stringValue != text {
            (field.currentEditor() as? NSTextView)?.unmarkText()
            field.stringValue = text
        }
        if window.firstResponder !== field.currentEditor() { window.makeFirstResponder(field) }
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }

    func clear() {
        guard let field else { return }
        (field.currentEditor() as? NSTextView)?.unmarkText()
        if !field.stringValue.isEmpty { field.stringValue = "" }
    }
}

/// The search field: a borderless AppKit field, because its delegate hears the arrow keys, Return and Escape only
/// when an input method is not composing (so Japanese or Chinese input still picks its candidates), and its key
/// equivalents catch ⌘Return, ⌘K and ⌘1 to ⌘9 before the menu does.
struct CommandSearchField: NSViewRepresentable {
    let model: CommandBarModel
    let handle: CommandFieldHandle
    let ink: Color
    let placeholder: Color

    private static let placeholderText = "Search apps, commands and files"

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> CommandTextField {
        let field = CommandTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.textColor = NSColor(ink)
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.placeholderAttributedString = NSAttributedString(string: Self.placeholderText, attributes: [
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor(placeholder),
        ])
        field.setAccessibilityLabel(Self.placeholderText)
        field.delegate = context.coordinator
        field.keyEquivalents = context.coordinator
        field.stringValue = model.query
        handle.field = field
        return field
    }

    func updateNSView(_ field: CommandTextField, context: Context) {
        context.coordinator.model = model
        field.textColor = NSColor(ink)
        field.placeholderAttributedString = NSAttributedString(string: Self.placeholderText, attributes: [
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor(placeholder),
        ])
        if field.stringValue != model.query, field.currentEditor().map({ !($0 as? NSTextView).hasMarkedTextOrFalse }) ?? true {
            field.stringValue = model.query
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate, CommandKeyEquivalents {
        var model: CommandBarModel

        init(model: CommandBarModel) { self.model = model }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            model.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)): model.move(by: 1)
            case #selector(NSResponder.moveUp(_:)): model.move(by: -1)
            case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): model.move(by: 8)
            case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): model.move(by: -8)
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)): model.submit()
            case #selector(NSResponder.cancelOperation(_:)): model.cancel()
            default: return false
            }
            return true
        }

        func handleKeyEquivalent(_ event: NSEvent, composing: Bool) -> Bool {
            guard !composing else { return false }
            // Ignore Caps Lock, Function and Numeric Pad flags so ⌘K, ⌘Return and ⌘1–⌘9 work regardless.
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard flags == .command else { return false }
            if [36, 76].contains(event.keyCode) { model.submit(secondary: true); return true }
            // ⌘K by the character it types, so it follows the keyboard layout.
            if event.charactersIgnoringModifiers?.lowercased() == "k" { model.toggleActions(); return true }
            if let number = Self.digit(keyCode: event.keyCode) { model.quickPick(number); return true }
            return false
        }

        /// ⌘1 to ⌘9 by key position (top row or numpad), so they work on every layout (AZERTY's digits need Shift).
        static func digit(keyCode: UInt16) -> Int? {
            [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
             83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9][keyCode]
        }
    }
}

@MainActor
protocol CommandKeyEquivalents: AnyObject {
    func handleKeyEquivalent(_ event: NSEvent, composing: Bool) -> Bool
}

final class CommandTextField: NSTextField {
    weak var keyEquivalents: (any CommandKeyEquivalents)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, let editor = currentEditor(), window?.firstResponder === editor else {
            return super.performKeyEquivalent(with: event)
        }
        if keyEquivalents?.handleKeyEquivalent(event, composing: (editor as? NSTextView).hasMarkedTextOrFalse) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

private extension Optional where Wrapped == NSTextView {
    @MainActor var hasMarkedTextOrFalse: Bool { self?.hasMarkedText() ?? false }
}
