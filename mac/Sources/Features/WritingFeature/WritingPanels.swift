import AppKit
import FrogCore
import FrogKit
import Observation
import SwiftUI

// MARK: Rule icon tile

/// A rule's tile: its symbol on its colour tint, or a two-letter language badge ("EN", "DE") on blue for translations.
struct RuleIconTile: View {
    let symbol: String
    let tint: FrogTint
    let languageCode: String?
    var size: FrogIconTile.Size = .list
    var dimmed: Bool = false

    init(rule: WritingRule, size: FrogIconTile.Size = .list) {
        symbol = rule.resolvedSymbol
        tint = rule.resolvedTint
        languageCode = rule.languageBadgeCode
        self.size = size
        dimmed = !rule.enabled
    }

    init(item: BubbleItem, size: FrogIconTile.Size = .sidebar) {
        symbol = item.symbol
        tint = item.tint
        languageCode = item.languageCode
        self.size = size
        dimmed = false
    }

    init(symbol: String, tint: FrogTint, languageCode: String? = nil, size: FrogIconTile.Size = .list, dimmed: Bool = false) {
        self.symbol = symbol
        self.tint = tint
        self.languageCode = languageCode
        self.size = size
        self.dimmed = dimmed
    }

    var body: some View {
        if let code = languageCode, !dimmed {
            let corner: CGFloat = size == .sidebar ? 5 : (size == .header ? 10 : 8)
            let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
            Text(code)
                .font(.system(size: size.rawValue * 0.38, weight: .bold, design: .rounded))
                .tracking(0.2)
                .foregroundStyle(.white)
                .frame(width: size.rawValue, height: size.rawValue)
                .background(shape.fill(tint.color.gradient))
                .overlay(shape.strokeBorder(.black.opacity(0.06), lineWidth: 0.5))
                .accessibilityHidden(true)
        } else {
            FrogIconTile(symbol: symbol, tint: tint, size: size, dimmed: dimmed)
        }
    }
}

// MARK: Selection bubble protocol & live prebuilt panel

@MainActor
protocol WritingBubblePresenting: AnyObject {
    var isVisible: Bool { get }
    var onSelect: ((UUID) -> Void)? { get set }
    var onDismiss: (() -> Void)? { get set }
    var onEditRules: (() -> Void)? { get set }
    func show(visible: [BubbleItem], more: [BubbleItem], anchor: CGRect?)
    func hide()
    func prewarm()
    func tearDown()
}

@MainActor
@Observable
final class WritingBubbleState {
    var visible: [BubbleItem] = []
    var more: [BubbleItem] = []
    var expanded = false
    var hoveredID: UUID?
    var hoveredMore = false
    var hoveringPanel = false
}

/// Non-activating prebuilt floating selection bubble placed beside `selection.bubbleAnchor`.
@MainActor
final class LiveWritingBubblePanel: WritingBubblePresenting {
    private static let idleDismiss: Duration = .seconds(6)

    var onSelect: ((UUID) -> Void)?
    var onDismiss: (() -> Void)?
    var onEditRules: (() -> Void)?

    private let state = WritingBubbleState()
    private var prebuilt: PrebuiltPanel<WritingBubbleView>?
    private var currentAnchor: CGRect?
    private var currentPointer: CGPoint = .zero
    private var idleTask: Task<Void, Never>?

    init() {
        let state = state
        let panel = PrebuiltPanel(
            size: CGSize(width: 240, height: 36),
            placement: .upperCenter,
            allowsKey: false,
            perfName: "selection to writing bubble"
        ) {
            WritingBubbleView(
                state: state,
                select: { [weak self] id in self?.handleSelect(id) },
                expand: { [weak self] in self?.expand() },
                editRules: { [weak self] in self?.handleEditRules() },
                hoverChanged: { [weak self] inside in self?.handleHoverChanged(inside) }
            )
        }
        panel.hidesOnResignKey = false
        panel.panel.title = "Selection bubble"
        prebuilt = panel
    }

    var isVisible: Bool { prebuilt?.isShown ?? false }

    func show(visible: [BubbleItem], more: [BubbleItem], anchor: CGRect?) {
        guard !visible.isEmpty, prebuilt != nil else { hide(); return }
        state.visible = visible
        state.more = more
        state.expanded = false
        state.hoveredID = nil
        state.hoveredMore = false
        currentAnchor = anchor
        currentPointer = NSEvent.mouseLocation
        layoutAndPresent()
        scheduleIdleDismiss()
    }

    func hide() {
        idleTask?.cancel()
        idleTask = nil
        state.expanded = false
        state.hoveredID = nil
        state.hoveredMore = false
        state.hoveringPanel = false
        prebuilt?.hide()
    }

    func prewarm() {
        prebuilt?.prewarm()
    }

    func tearDown() {
        hide()
        onSelect = nil
        onDismiss = nil
        onEditRules = nil
        prebuilt = nil
    }

    private func expand() {
        guard !state.more.isEmpty else { return }
        state.expanded = true
        layoutAndPresent()
        scheduleIdleDismiss()
    }

    private func handleSelect(_ id: UUID) {
        hide()
        onSelect?(id)
    }

    private func handleEditRules() {
        hide()
        onDismiss?()
        onEditRules?()
    }

    private func handleHoverChanged(_ inside: Bool) {
        state.hoveringPanel = inside
        if inside {
            idleTask?.cancel()
            idleTask = nil
        } else if isVisible {
            scheduleIdleDismiss()
        }
    }

    private func scheduleIdleDismiss() {
        idleTask?.cancel()
        guard !state.hoveringPanel else { return }
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.idleDismiss)
            guard !Task.isCancelled, let self, self.isVisible, !self.state.hoveringPanel else { return }
            self.hide()
            self.onDismiss?()
        }
    }

    private func layoutAndPresent() {
        guard let prebuilt else { return }
        let targetSize = estimatedSize()
        let screens = NSScreen.screens.map(\.visibleFrame)
        let frame = BubblePlacement.frame(
            size: targetSize,
            anchor: currentAnchor,
            pointer: currentPointer,
            screens: screens
        )
        prebuilt.resize(to: frame.size)
        prebuilt.panel.setFrame(frame, display: true)
        prebuilt.panel.orderFrontRegardless()
        prebuilt.panel.invalidateShadow()
    }

    private func estimatedSize() -> CGSize {
        if state.expanded {
            let count = state.visible.count + state.more.count
            let rowsHeight = CGFloat(count) * FrogStyle.controlHeight + CGFloat(max(count - 1, 0))
            let headerHeight: CGFloat = 24
            let padding: CGFloat = FrogStyle.panelInset * 2
            let footerHeight: CGFloat = 32
            let totalHeight = min(max(rowsHeight + headerHeight + padding + footerHeight, 110), 360)
            return CGSize(width: 280, height: totalHeight)
        } else {
            let itemWidths: CGFloat = state.visible.reduce(0) { sum, item in
                let textWidth = min(CGFloat(item.title.count) * 6.8, 140)
                return sum + 36 + textWidth
            }
            let spacing = CGFloat(max(state.visible.count - 1, 0)) * 2
            let moreWidth: CGFloat = state.more.isEmpty ? 0 : 28
            let width = min(max(itemWidths + spacing + moreWidth + 10, 96), 560)
            return CGSize(width: width, height: 36)
        }
    }
}

struct WritingBubbleView: View {
    let state: WritingBubbleState
    let select: (UUID) -> Void
    let expand: () -> Void
    let editRules: () -> Void
    let hoverChanged: (Bool) -> Void

    private static let barItemHeight: CGFloat = 26
    private static let barInset: CGFloat = 5
    private static let barItemRadius: CGFloat = FrogStyle.pillRadius - barInset

    var body: some View {
        Group {
            if state.expanded {
                expandedList
            } else {
                collapsedBar
            }
        }
        .onHover { hoverChanged($0) }
    }

    private var collapsedBar: some View {
        HStack(spacing: 2) {
            ForEach(state.visible) { item in
                Button { select(item.id) } label: {
                    HStack(spacing: FrogStyle.space6) {
                        RuleIconTile(item: item, size: .sidebar)
                        Text(item.title)
                            .font(FrogType.label)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 140, alignment: .leading)
                    }
                    .padding(.leading, 3)
                    .padding(.trailing, 9)
                    .frame(height: Self.barItemHeight)
                    .background(
                        RoundedRectangle(cornerRadius: Self.barItemRadius, style: .continuous)
                            .fill(state.hoveredID == item.id ? FrogStyle.hover : .clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { state.hoveredID = item.id }
                    else if state.hoveredID == item.id { state.hoveredID = nil }
                }
                .help(itemHelp(item))
                .accessibilityLabel(item.title)
            }
            if !state.more.isEmpty {
                Button(action: expand) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(FrogStyle.muted)
                        .frame(width: 26, height: Self.barItemHeight)
                        .background(
                            RoundedRectangle(cornerRadius: Self.barItemRadius, style: .continuous)
                                .fill(state.hoveredMore ? FrogStyle.hover : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { state.hoveredMore = $0 }
                .help("More rules")
                .accessibilityLabel("More rules")
            }
        }
        .padding(Self.barInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frogPanel(pill: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selection bubble")
    }

    private var expandedList: some View {
        let all = state.visible + state.more
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    SectionCaption("Writing")
                        .padding(.horizontal, 8)
                        .padding(.top, 4)
                        .padding(.bottom, 4)
                    ForEach(all) { item in
                        Button { select(item.id) } label: {
                            HStack(spacing: FrogStyle.space8) {
                                RuleIconTile(item: item, size: .sidebar)
                                Text(item.title)
                                    .font(FrogType.row)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 12)
                                if let shortcut = item.shortcut {
                                    KeyCaps(shortcut, compact: true)
                                } else {
                                    Text(verbatim: "–")
                                        .font(FrogType.body)
                                        .foregroundStyle(FrogStyle.placeholder)
                                        .accessibilityHidden(true)
                                }
                            }
                            .padding(.horizontal, 8)
                            .frame(height: FrogStyle.controlHeight)
                            .frogRowHighlight(hovering: state.hoveredID == item.id)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            if inside { state.hoveredID = item.id }
                            else if state.hoveredID == item.id { state.hoveredID = nil }
                        }
                        .help(itemHelp(item))
                        .accessibilityLabel(item.title)
                    }
                }
                .padding(FrogStyle.panelInset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            FrogFooter {
                let count = all.count
                Text(verbatim: "Selection bubble · \(count == 1 ? "1 rule" : "\(count) rules")")
                    .monospacedDigit()
            } actions: {
                FrogFooterHint("Edit rules", keys: "", action: editRules)
            }
        }
        .frogPanel()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selection bubble")
    }

    private func itemHelp(_ item: BubbleItem) -> String {
        if let shortcut = item.shortcut {
            return "\(item.title) (\(KeyNames.text(shortcut)))"
        }
        return item.title
    }
}

// MARK: Processing indicator protocol & live prebuilt pill

@MainActor
protocol WritingIndicatorPresenting: AnyObject {
    var onShowDetails: (() -> Void)? { get set }
    func showWorking(rule: String)
    func showDone(rule: String, summary: String?)
    func showCancelled(rule: String)
    func showFailed(rule: String?, message: String)
    func hide()
    func prewarm()
    func tearDown()
}

@MainActor
@Observable
final class WritingIndicatorState {
    enum Mode: Equatable {
        case working(text: String)
        case done(rule: String, summary: String?)
        case cancelled(text: String)
        case failed(text: String, showDetails: Bool)
    }

    var mode: Mode = .working(text: "Working…")
}

/// Prebuilt floating status pill along the bottom edge of the active display.
/// Click-through while working/done/cancelled; accepts clicks on failure so the user can open Writing settings.
@MainActor
final class LiveWritingIndicatorPanel: WritingIndicatorPresenting {
    private static let height: CGFloat = 36
    private static let minWidth: CGFloat = 140
    private static let maxWidth: CGFloat = 420

    var onShowDetails: (() -> Void)?

    private let state = WritingIndicatorState()
    private var prebuilt: PrebuiltPanel<WritingIndicatorView>?
    private var dismissal: Task<Void, Never>?

    init() {
        let state = state
        let panel = PrebuiltPanel(
            size: CGSize(width: 200, height: Self.height),
            placement: .upperCenter,
            allowsKey: false,
            perfName: "writing indicator"
        ) {
            WritingIndicatorView(state: state) { [weak self] in
                self?.hide()
                self?.onShowDetails?()
            }
        }
        panel.hidesOnResignKey = false
        panel.panel.ignoresMouseEvents = true
        prebuilt = panel
    }

    func showWorking(rule: String) {
        dismissal?.cancel()
        dismissal = nil
        let text = WritingIndicatorText.workingText(rule: rule)
        state.mode = .working(text: text)
        present(estimatedText: text, detail: "esc to cancel", interactive: false, dismissAfter: nil)
    }

    func showDone(rule: String, summary: String?) {
        let detail = summary ?? "Done"
        state.mode = .done(rule: rule, summary: detail)
        present(estimatedText: rule, detail: detail, interactive: false, dismissAfter: .milliseconds(1500))
    }

    func showCancelled(rule: String) {
        let text = "\(rule) cancelled"
        state.mode = .cancelled(text: text)
        present(estimatedText: text, detail: nil, interactive: false, dismissAfter: .milliseconds(1200))
    }

    func showFailed(rule: String?, message: String) {
        let text = WritingIndicatorText.failureText(message, rule: rule)
        let hasDetails = onShowDetails != nil
        state.mode = .failed(text: text, showDetails: hasDetails)
        present(estimatedText: text, detail: hasDetails ? "Details" : nil, interactive: hasDetails, dismissAfter: .seconds(hasDetails ? 5 : 3.5))
    }

    func hide() {
        dismissal?.cancel()
        dismissal = nil
        prebuilt?.hide()
    }

    func prewarm() {
        prebuilt?.prewarm()
    }

    func tearDown() {
        hide()
        onShowDetails = nil
        prebuilt = nil
    }

    private func present(estimatedText: String, detail: String?, interactive: Bool, dismissAfter: Duration?) {
        dismissal?.cancel()
        dismissal = nil
        guard let prebuilt else { return }
        prebuilt.panel.ignoresMouseEvents = !interactive
        let charCount = estimatedText.count + (detail.map { $0.count + 4 } ?? 0)
        let width = min(max(CGFloat(charCount) * 7.2 + 64, Self.minWidth), Self.maxWidth)
        let size = CGSize(width: width.rounded(), height: Self.height)
        prebuilt.resize(to: size)
        if let screen = PanelPlacement.activeScreen() {
            let visible = screen.visibleFrame
            let frame = CGRect(
                x: (visible.midX - size.width / 2).rounded(),
                y: (visible.minY + 24).rounded(),
                width: size.width,
                height: size.height
            )
            prebuilt.panel.setFrame(frame, display: true)
        }
        prebuilt.panel.orderFrontRegardless()
        prebuilt.panel.invalidateShadow()

        if let dismissAfter {
            dismissal = Task { [weak self] in
                try? await Task.sleep(for: dismissAfter)
                guard !Task.isCancelled else { return }
                self?.hide()
            }
        }
    }
}

struct WritingIndicatorView: View {
    let state: WritingIndicatorState
    let openDetails: () -> Void

    var body: some View {
        HStack(spacing: FrogStyle.space8) {
            switch state.mode {
            case .working(let text):
                FrogSpinner(size: .small, label: text)
                Text(text)
                    .font(FrogType.label)
                    .foregroundStyle(FrogStyle.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: "·  esc")
                    .font(FrogType.small)
                    .foregroundStyle(FrogStyle.muted)
                    .lineLimit(1)
            case .done(let rule, let summary):
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FrogStyle.good)
                Text(rule)
                    .font(FrogType.label)
                    .foregroundStyle(FrogStyle.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let summary {
                    Text(verbatim: "·  \(summary)")
                        .font(FrogType.small)
                        .foregroundStyle(FrogStyle.muted)
                        .lineLimit(1)
                }
            case .cancelled(let text):
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FrogStyle.muted)
                Text(text)
                    .font(FrogType.label)
                    .foregroundStyle(FrogStyle.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
            case .failed(let text, let showDetails):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FrogStyle.warning)
                Text(text)
                    .font(FrogType.label)
                    .foregroundStyle(FrogStyle.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if showDetails {
                    Button("Details", action: openDetails)
                        .buttonStyle(.frog(.secondary, small: true))
                        .fixedSize()
                }
            }
        }
        .padding(.horizontal, FrogStyle.space16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frogPanel(pill: true)
        .accessibilityElement(children: .combine)
    }
}
