import AppKit
import FrogKit
import FrogStorage
import SwiftUI

/// The panel family's frame (command bar, clipboard history, window switcher): one width and height, the list on
/// the leading two fifths and the selected item's preview beside it, as Raycast sets its clipboard.
enum ClipboardPanelLayout {
    static let width: CGFloat = 680
    static let height: CGFloat = 460
    static let size = CGSize(width: width, height: height)
    static let rowHeight: CGFloat = 40
    static let inset: CGFloat = FrogStyle.panelInset
    /// The list column, its leading inset included.
    static let listWidth: CGFloat = 300
    static let searchLineHeight: CGFloat = 40
    static let footerHeight: CGFloat = 32
    static let headerHeight: CGFloat = FrogStyle.panelInset + searchLineHeight + FrogStyle.space4
    static let listHeight: CGFloat = height - headerHeight - FrogStyle.space2 - FrogStyle.panelInset - footerHeight
    static let iconColumn: CGFloat = 22
    /// The longest text the preview card lays out; the rest is pasted all the same.
    static let previewCharacters = 20_000

    /// Where the panel opens on a display: centred across, with two fifths of the free height above it.
    static func placement(visibleHeight: CGFloat) -> PanelPlacement {
        guard visibleHeight > height else { return .center }
        return PanelPlacement(fromTop: Double((visibleHeight - height) * 0.4 / visibleHeight), centered: false)
    }
}

/// Whether the pointer moved on purpose since the panel opened or a key moved the selection. The panel opens
/// wherever the pointer is, and rows move under a resting pointer as copies arrive; neither selects a row.
@MainActor
final class PointerGate {
    private var rest: CGPoint?

    func rest(at point: CGPoint = NSEvent.mouseLocation) { rest = point }

    /// True once the pointer has left the place it rested at.
    func moved(to point: CGPoint = NSEvent.mouseLocation) -> Bool {
        guard let rest else { return true }
        guard abs(point.x - rest.x) > 1 || abs(point.y - rest.y) > 1 else { return false }
        self.rest = nil
        return true
    }
}

/// The clipboard history panel: a search that has the cursor, the items it matches, the selected item in full beside
/// them, and the keys. Nothing in it animates; it is opened by keyboard many times a day.
struct ClipboardPanelView: View {
    let model: ClipboardModel
    let icons: AppIconCache
    let pointer: PointerGate
    let field: ClipboardFieldHandle
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            searchLine
            content
                .overlay(alignment: .bottomTrailing) {
                    if model.actionsShown {
                        ClipboardActionsList(model: model).padding(FrogStyle.panelInset)
                    }
                }
            footer
        }
        .frame(width: ClipboardPanelLayout.width, height: ClipboardPanelLayout.height)
        .frogPanel()
        .environment(\.frogKeyboardSurface, true)
        .onAppear { field.focus(text: model.query) }
        .onChange(of: model.focusRequest) { _, _ in
            field.focus(text: model.query)
            pointer.rest()
        }
    }

    // MARK: Search line

    private var searchLine: some View {
        HStack(spacing: FrogStyle.space10) {
            Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(FrogStyle.muted)
                .frame(width: ClipboardPanelLayout.iconColumn, height: 36)
                .accessibilityHidden(true)
            ClipboardSearchField(model: model, pointer: pointer, handle: field, close: close,
                                 ink: FrogStyle.ink, placeholder: FrogStyle.placeholder)
            if !model.query.isEmpty {
                IconAction("Clear search", symbol: "xmark.circle.fill") {
                    model.query = ""
                    field.focus(text: "")
                }
            }
        }
        .padding(.horizontal, FrogStyle.rowPadding)
        .frame(height: ClipboardPanelLayout.searchLineHeight)
        .padding(.horizontal, FrogStyle.panelInset).padding(.top, FrogStyle.panelInset).padding(.bottom, FrogStyle.space4)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if model.visible.isEmpty {
            Text(emptyMessage).font(FrogType.row).foregroundStyle(FrogStyle.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(alignment: .top, spacing: ClipboardPanelLayout.inset) {
                list
                if let selected = model.selected {
                    ClipboardPreviewCard(item: selected, entry: model.details[selected.id],
                                         thumbnail: model.thumbnails[selected.id], shownAt: model.openedAt, now: model.now)
                }
            }
            .padding(.horizontal, ClipboardPanelLayout.inset)
            .padding(.top, FrogStyle.space2).padding(.bottom, ClipboardPanelLayout.inset)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var emptyMessage: String {
        if model.unavailable { return "Clipboard history could not be opened" }
        if !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "No matches" }
        return model.isLoaded ? "Copied text shows here" : ""
    }

    private var list: some View {
        let items = model.visible
        let pinned = model.pinnedLeading
        let searching = !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if pinned > 0, index == 0 { groupCaption("Pinned") }
                        if pinned > 0, index == pinned { groupCaption(searching ? "Other matches" : "Recent") }
                        ClipboardRowView(item: item, number: index < 9 ? index + 1 : nil, selected: index == model.selectedIndex,
                                         shownAt: model.openedAt, now: model.now, icons: icons)
                            .id(item.id)
                            .onContinuousHover { phase in
                                if case .active = phase, pointer.moved() { model.select(id: item.id, byPointer: true) }
                            }
                            // By the item, not by its place, which a copy arriving meanwhile changes.
                            .onTapGesture { model.select(id: item.id) }
                            // Alongside the single click, so selecting never waits for a possible second one.
                            .simultaneousGesture(TapGesture(count: 2).onEnded { model.choose(item, mode: .original) })
                            .contextMenu { menu(for: item) }
                            .accessibilityAction { model.choose(item, mode: .original) }
                            .accessibilityAction(named: "Paste as plain text") { model.choose(item, mode: .plainText) }
                            .accessibilityAction(named: "Copy") { model.copy(item.id) }
                            .accessibilityAction(named: item.row.pinned ? "Unpin" : "Pin") {
                                model.setPinned(!item.row.pinned, id: item.id)
                            }
                            .accessibilityAction(named: "Delete") { model.delete(item.id) }
                    }
                }
            }
            // `.never`, not `.hidden`: with "Show scroll bars: Always" macOS shows a hidden indicator anyway.
            .scrollIndicators(.never)
            .bottomScrollFade(height: ClipboardPanelLayout.rowHeight)
            .frame(width: ClipboardPanelLayout.listWidth - ClipboardPanelLayout.inset, height: ClipboardPanelLayout.listHeight)
            .onChange(of: model.selectedIndex) { _, index in
                // A row the pointer chose is already where the pointer is.
                if !model.selectionFromPointer, items.indices.contains(index) { proxy.scrollTo(items[index].id) }
            }
            .onChange(of: model.focusRequest) { _, _ in
                if let first = items.first { proxy.scrollTo(first.id, anchor: .top) }
            }
        }
    }

    private func groupCaption(_ title: String) -> some View {
        Text(title).font(FrogType.label).foregroundStyle(FrogStyle.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.top, FrogStyle.space6).padding(.bottom, FrogStyle.space2)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func menu(for item: ClipboardListItem) -> some View {
        Button("Paste", systemImage: "doc.on.clipboard") { model.choose(item, mode: .original) }
        Button("Paste as plain text", systemImage: "doc.plaintext") { model.choose(item, mode: .plainText) }
        Button("Copy", systemImage: "doc.on.doc") { model.copy(item.id); close() }
        Divider()
        Button(item.row.pinned ? "Unpin" : "Pin", systemImage: item.row.pinned ? "pin.slash" : "pin") {
            model.setPinned(!item.row.pinned, id: item.id)
        }
        Button("Delete", systemImage: "trash", role: .destructive) { model.delete(item.id) }
    }

    // MARK: Footer

    /// What Return and Shift-Return do, each beside its keys, and Close for the pointer and VoiceOver. ⌘C copies,
    /// ⌘P pins, ⌘⌫ deletes and ⌘1 to ⌘9 paste a row, as each row's menu says.
    private var footer: some View {
        let count = model.total
        return FrogFooter {
            Image(systemName: ClipboardFeature.info.symbol).font(FrogType.label)
            Text(verbatim: "Clipboard · " + (count == 1 ? "1 item" : "\(count.formatted()) items")).monospacedDigit()
        } actions: {
            FrogFooterHint("Paste", keys: "↩")
            FrogFooterHint("Plain text", keys: "⇧↩")
            FrogFooterHint("Actions", keys: "⌘K") { model.toggleActions() }
            FrogFooterHint("Close", keys: "esc", action: close)
        }
    }
}

/// The selected clipboard item's actions over the footer's corner, opened and closed with ⌘K: arrows move, Return runs.
private struct ClipboardActionsList: View {
    let model: ClipboardModel

    var body: some View {
        let actions = model.selectedActions
        VStack(alignment: .leading, spacing: FrogStyle.space2) {
            SectionCaption("Actions").padding(.horizontal, FrogStyle.rowPadding)
                .frame(height: FrogStyle.compactHeight, alignment: .leading)
            ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                Button { model.runAction(index) } label: {
                    HStack(spacing: FrogStyle.space8) {
                        Text(action.title)
                            .font(FrogType.body)
                            .foregroundStyle(action.kind == .delete ? FrogStyle.critical : FrogStyle.ink)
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

/// One row: the kind's tile, the first line, and under it the app it came from and when; pinned rows a pin, the
/// first nine their ⌘ number.
struct ClipboardRowView: View {
    let item: ClipboardListItem
    let number: Int?
    let selected: Bool
    let shownAt: Date
    var now: @Sendable () -> Date = Date.init
    let icons: AppIconCache

    var body: some View {
        HStack(spacing: FrogStyle.space8) {
            FrogIconTile(symbol: item.kind.symbol, tint: item.kind.tint, size: .sidebar).help(item.kind.title)
            VStack(alignment: .leading, spacing: 1) {
                // One type voice down the list: the tile says what kind of item it is, so code is not set in mono.
                Text(verbatim: item.title).font(FrogType.row).foregroundStyle(FrogStyle.ink).lineLimit(1)
                HStack(spacing: FrogStyle.space4) {
                    if let source = item.row.source {
                        if let bundleID = source.bundleID, let icon = icons.icons[bundleID] {
                            Image(nsImage: icon).resizable().interpolation(.high)
                                .frame(width: 12, height: 12)
                                .accessibilityHidden(true)
                        }
                        if let name = source.name ?? source.bundleID {
                            Text(verbatim: name + " ·").lineLimit(1).layoutPriority(-1)
                        }
                    }
                    TimestampText(date: item.row.copiedAt, shownAt: shownAt, now: now).fixedSize()
                }
                .font(FrogType.caption).foregroundStyle(FrogStyle.muted)
                .task(id: item.row.source?.bundleID) {
                    if let bundleID = item.row.source?.bundleID { icons.load(bundleID) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.row.pinned || number != nil {
                HStack(spacing: FrogStyle.space6) {
                    if item.row.pinned {
                        Image(systemName: "pin.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(FrogStyle.muted)
                            .accessibilityLabel("Pinned")
                    }
                    if let number {
                        KeyCaps("⌘\(number)", compact: true)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .padding(.horizontal, 10).frame(height: ClipboardPanelLayout.rowHeight)
        // The pointer moves the selection, so the selection is the only highlight.
        .frogRowHighlight(hovering: false, selected: selected)
        .help("Double-click to paste")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(item.title)
    }
}

/// A recent time that stays true while the panel is open: worked out again every minute, and whenever the panel
/// opens again.
struct TimestampText: View {
    let date: Date
    var shownAt: Date = .distantPast
    var now: @Sendable () -> Date = Date.init

    var body: some View {
        TimelineView(.everyMinute) { _ in Text(verbatim: RecentTimestamp.text(date, now: max(now(), shownAt))) }
            .monospacedDigit().lineLimit(1).help(RecentTimestamp.full(date))
    }
}

/// The selected item in full, so a long text, a link or code can be checked before it is pasted: on a card beside the
/// list, as tall as its content, or filling the height and scrolling when it is long; under it what it is, where
/// and when it was copied.
struct ClipboardPreviewCard: View {
    let item: ClipboardListItem
    let entry: ClipboardEntry?
    let thumbnail: NSImage?
    var shownAt: Date = .distantPast
    var now: @Sendable () -> Date = Date.init

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { geo in
                let centered = isShortPreview
                ScrollView {
                    content
                        .frame(maxWidth: .infinity, minHeight: centered ? geo.size.height : nil,
                               alignment: centered ? .center : .topLeading)
                }
                .scrollIndicators(.never)
                .bottomScrollFade(height: centered ? 0 : ClipboardPanelLayout.rowHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            details
                .padding(FrogStyle.space10)
                .background(FrogStyle.inset, in: RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous))
                .padding(.horizontal, FrogStyle.listInset)
                .padding(.bottom, FrogStyle.listInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .frogCardSurface()
    }

    /// The full text once loaded; the row's first line until then.
    private var text: String {
        let full = entry?.text ?? item.row.preview
        guard full.count > ClipboardPanelLayout.previewCharacters else { return full }
        return String(full.prefix(ClipboardPanelLayout.previewCharacters)) + "…"
    }

    private var parsedURL: URL? {
        guard item.kind == .link else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.host != nil else { return nil }
        return url
    }

    private var isShortPreview: Bool {
        switch item.kind {
        case .image, .files:
            return false
        case .link:
            return parsedURL != nil || (Self.lines(text) <= 3 && text.count < 160)
        default:
            return Self.lines(text) <= 3 && text.count < 160
        }
    }

    private static func linkPath(for url: URL) -> String {
        var result = url.path == "/" ? "" : url.path
        if let query = url.query, !query.isEmpty { result += "?\(query)" }
        if let fragment = url.fragment, !fragment.isEmpty { result += "#\(fragment)" }
        return result
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space10) {
            switch item.kind {
            case .image:
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 260)
                        .clipShape(RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous))
                        .accessibilityLabel(item.title)
                } else {
                    FrogIconTile(symbol: item.kind.symbol, tint: item.kind.tint, size: .header)
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
            case .files:
                VStack(alignment: .leading, spacing: FrogStyle.space6) {
                    ForEach(Array(filePaths.prefix(50).enumerated()), id: \.offset) { _, path in
                        HStack(spacing: FrogStyle.space6) {
                            Image(systemName: "doc").foregroundStyle(FrogStyle.muted).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(verbatim: (path as NSString).lastPathComponent).foregroundStyle(FrogStyle.ink)
                                Text(verbatim: (path as NSString).deletingLastPathComponent).font(FrogType.caption)
                                    .foregroundStyle(FrogStyle.muted).truncationMode(.middle)
                            }
                            .lineLimit(1)
                        }
                    }
                }
                .font(FrogType.row)
            case .link where parsedURL != nil:
                if let url = parsedURL, let host = url.host {
                    let path = Self.linkPath(for: url)
                    VStack(alignment: .leading, spacing: FrogStyle.space12) {
                        HStack(spacing: FrogStyle.space12) {
                            FrogIconTile(symbol: "link", tint: .blue, size: .header)
                            VStack(alignment: .leading, spacing: FrogStyle.space2) {
                                Text(verbatim: host)
                                    .font(FrogType.title)
                                    .foregroundStyle(FrogStyle.ink)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if !path.isEmpty {
                                    Text(verbatim: path)
                                        .font(FrogType.small)
                                        .foregroundStyle(FrogStyle.muted)
                                        .lineLimit(2)
                                        .truncationMode(.middle)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Text(verbatim: text.trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(FrogType.small)
                            .foregroundStyle(FrogStyle.ink)
                            .textSelection(.enabled)
                            .lineSpacing(FrogStyle.space2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, FrogStyle.space10)
                            .padding(.vertical, FrogStyle.space8)
                            .background(FrogStyle.control, in: RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            default:
                if item.kind == .color, let color = Self.color(text) {
                    RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous).fill(color)
                        .frame(height: 56)
                }
                Text(verbatim: text).font(FrogType.row).foregroundStyle(FrogStyle.ink)
                    .lineSpacing(FrogStyle.space2).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(FrogStyle.cardPadding)
    }

    private var filePaths: [String] {
        (entry?.text ?? item.row.preview).split(separator: "\n").map(String.init)
    }

    private var details: some View {
        VStack(spacing: FrogStyle.space4) {
            info("Type", item.kind.title)
            if let host = parsedURL?.host { info("Host", host) }
            if let source = item.row.source, let name = source.name ?? source.bundleID { info("From", name) }
            switch item.kind {
            case .image:
                if item.title != item.kind.title { info("Dimensions", item.title.replacingOccurrences(of: "Image ", with: "")) }
                info("Size", item.row.byteSize.formatted(.byteCount(style: .file)))
            case .files:
                info("Files", filePaths.count.formatted())
            default:
                if let entry {
                    let lines = Self.lines(entry.text)
                    info("Characters", entry.text.count.formatted())
                    info(lines > 1 ? "Lines" : "Words", (lines > 1 ? lines : Self.words(entry.text)).formatted())
                }
            }
            if item.row.copyCount > 1 { info("Copied", "\(item.row.copyCount.formatted()) times") }
            HStack {
                Text("Last copied").foregroundStyle(FrogStyle.muted)
                Spacer(minLength: FrogStyle.space8)
                TimestampText(date: item.row.copiedAt, shownAt: shownAt, now: now).foregroundStyle(FrogStyle.ink)
            }
        }
        .font(FrogType.small)
        .accessibilityElement(children: .combine)
    }

    private func info(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(FrogStyle.muted)
            Spacer(minLength: FrogStyle.space8)
            Text(verbatim: value).foregroundStyle(FrogStyle.ink).monospacedDigit().lineLimit(1)
        }
    }

    static func lines(_ text: String) -> Int {
        text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false).count
    }

    static func words(_ text: String) -> Int { text.split { $0.isWhitespace || $0.isNewline }.count }

    /// A copied `#rgb`, `#rrggbb` or `#rrggbbaa`, as a swatch.
    static func color(_ text: String) -> Color? {
        var hex = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hex.hasPrefix("#") else { return nil }
        hex.removeFirst()
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else { return nil }
        let alpha = hex.count == 8 ? Double(value & 0xFF) / 255 : 1
        let rgb = hex.count == 8 ? value >> 8 : value
        return Color(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255,
                     blue: Double(rgb & 0xFF) / 255, opacity: alpha)
    }
}

// MARK: App icons

/// Apps' icons by bundle ID, looked up off the main actor once each and kept small.
@MainActor
@Observable
final class AppIconCache {
    private(set) var icons: [String: NSImage] = [:]
    @ObservationIgnored private var requested: Set<String> = []

    func load(_ bundleID: String) {
        guard requested.insert(bundleID).inserted else { return }
        Task { [weak self] in
            guard let image = await Self.icon(bundleID) else { return }
            self?.icons[bundleID] = image
        }
    }

    func preload(_ bundleIDs: [String]) async {
        for bundleID in bundleIDs where icons[bundleID] == nil {
            requested.insert(bundleID)
            if let image = await Self.icon(bundleID) {
                icons[bundleID] = image
            }
        }
    }

    @concurrent private static func icon(_ bundleID: String) async -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 32, height: 32)
        return icon
    }

    func clear() {
        icons = [:]
        requested = []
    }
}

struct AppIconView: View {
    let bundleID: String
    let icons: AppIconCache
    var size: CGFloat = 12

    var body: some View {
        if let icon = icons.icons[bundleID] {
            Image(nsImage: icon).resizable().interpolation(.high)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .task(id: bundleID) { icons.load(bundleID) }
        }
    }
}

// MARK: Search field and key equivalents

/// The text field the panel creates, so the panel can give it the keyboard each time it opens.
@MainActor
final class ClipboardFieldHandle {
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

/// The search field: a borderless AppKit field, so its delegate hears arrows, Return and Escape only when an input
/// method is not composing, and its key equivalents catch ⌘1–⌘9 (by key code), ⌘C (only without a text selection),
/// ⌘P, ⌘⌫ and ⇧↩ cleanly across keyboard layouts.
struct ClipboardSearchField: NSViewRepresentable {
    let model: ClipboardModel
    let pointer: PointerGate
    let handle: ClipboardFieldHandle
    let close: () -> Void
    let ink: Color
    let placeholder: Color

    private static let placeholderText = "Search clipboard"

    func makeCoordinator() -> Coordinator { Coordinator(model: model, pointer: pointer, close: close) }

    func makeNSView(context: Context) -> ClipboardTextField {
        let field = ClipboardTextField()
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

    func updateNSView(_ field: ClipboardTextField, context: Context) {
        context.coordinator.model = model
        context.coordinator.pointer = pointer
        context.coordinator.close = close
        field.textColor = NSColor(ink)
        field.placeholderAttributedString = NSAttributedString(string: Self.placeholderText, attributes: [
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor(placeholder),
        ])
        if field.stringValue != model.query, field.currentEditor().map({ !($0 as? NSTextView).hasMarkedTextOrFalse }) ?? true {
            field.stringValue = model.query
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate, ClipboardKeyEquivalents {
        var model: ClipboardModel
        var pointer: PointerGate
        var close: () -> Void

        init(model: ClipboardModel, pointer: PointerGate, close: @escaping () -> Void) {
            self.model = model
            self.pointer = pointer
            self.close = close
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            model.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)):
                if model.actionsShown {
                    model.moveActionSelection(by: 1)
                } else {
                    model.moveSelection(by: 1)
                    pointer.rest()
                }
            case #selector(NSResponder.moveUp(_:)):
                if model.actionsShown {
                    model.moveActionSelection(by: -1)
                } else {
                    model.moveSelection(by: -1)
                    pointer.rest()
                }
            case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)):
                if !model.actionsShown {
                    model.moveSelection(by: 8)
                    pointer.rest()
                }
            case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)):
                if !model.actionsShown {
                    model.moveSelection(by: -8)
                    pointer.rest()
                }
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)):
                if model.actionsShown {
                    model.runAction(model.actionSelection)
                } else {
                    let plain = NSApp?.currentEvent?.modifierFlags.contains(.shift) == true
                    model.chooseSelected(plain ? .plainText : .original)
                }
            case #selector(NSResponder.cancelOperation(_:)):
                if model.actionsShown {
                    model.dismissActions()
                } else {
                    close()
                }
            default:
                return false
            }
            return true
        }

        func handleKeyEquivalent(_ event: NSEvent, composing: Bool, hasSelection: Bool) -> Bool {
            guard !composing else { return false }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if flags == .shift, [36, 76].contains(event.keyCode) {
                model.chooseSelected(.plainText)
                return true
            }
            guard flags == .command else { return false }
            if let number = Self.digit(keyCode: event.keyCode) {
                model.choose(number: number)
                return true
            }
            if [51, 117].contains(event.keyCode) {
                guard model.query.isEmpty else { return false }
                model.deleteSelected()
                return true
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                guard !hasSelection else { return false }
                model.copySelected()
                return true
            case "k":
                model.toggleActions()
                return true
            case "p":
                model.togglePinSelected()
                return true
            default:
                return false
            }
        }

        /// ⌘1 to ⌘9 by physical key position (top row or numpad), so they work on every keyboard layout.
        static func digit(keyCode: UInt16) -> Int? {
            [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
             83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9][keyCode]
        }
    }
}

@MainActor
protocol ClipboardKeyEquivalents: AnyObject {
    func handleKeyEquivalent(_ event: NSEvent, composing: Bool, hasSelection: Bool) -> Bool
}

final class ClipboardTextField: NSTextField {
    weak var keyEquivalents: (any ClipboardKeyEquivalents)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, let window, window.isKeyWindow else {
            return super.performKeyEquivalent(with: event)
        }
        let responder = window.firstResponder
        let composing = (responder as? (any NSTextInputClient))?.hasMarkedText() == true
        let hasSelection = Self.hasTextSelection(in: responder)
        if keyEquivalents?.handleKeyEquivalent(event, composing: composing, hasSelection: hasSelection) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    static func hasTextSelection(in responder: NSResponder?) -> Bool {
        if let textView = responder as? NSTextView {
            return textView.selectedRanges.contains { $0.rangeValue.length > 0 }
        }
        if let client = responder as? (any NSTextInputClient) {
            let range = client.selectedRange()
            return range.location != NSNotFound && range.length > 0
        }
        return false
    }
}

private extension Optional where Wrapped == NSTextView {
    @MainActor var hasMarkedTextOrFalse: Bool { self?.hasMarkedText() ?? false }
}
