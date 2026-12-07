public import SwiftUI

/// The one footer of every popup and floating panel: on the footer band, a muted status on the leading side and the
/// actions on the trailing side, each a word followed by its keys as caps ("Paste ↩", "Close esc").
public struct FrogFooter<Status: View, Actions: View>: View {
    let status: Status
    let actions: Actions

    public init(@ViewBuilder status: () -> Status, @ViewBuilder actions: () -> Actions) {
        self.status = status(); self.actions = actions()
    }

    public var body: some View {
        HStack(spacing: FrogStyle.space8) {
            HStack(spacing: FrogStyle.space6) { status }
                .font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1).layoutPriority(2)
            Spacer(minLength: FrogStyle.space8)
            HStack(spacing: FrogStyle.space4) { actions }
                .padding(.trailing, -FrogStyle.space6).layoutPriority(1)
        }
        .frogFooterBand()
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// The bottom bar of a popup or floating panel: 32 tall, content `cardPadding` in, on `FrogStyle.footerBand`.
    public func frogFooterBand() -> some View {
        padding(.horizontal, FrogStyle.cardPadding)
            .frame(height: 32).frame(maxWidth: .infinity)
            .background(FrogStyle.footerBand.allowsHitTesting(false))
    }
}

/// The one status form on a footer: a dot in the state's colour and a short word or time.
public struct FrogFooterStatus: View {
    let text: String
    var tone: FrogStatusLabel.Tone
    public init(_ text: String, tone: FrogStatusLabel.Tone = .good) { self.text = text; self.tone = tone }

    public var body: some View {
        HStack(spacing: FrogStyle.space6) {
            FrogStatusDot(tone: tone, size: 6)
            Text(text).monospacedDigit().lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}

/// One action in a `FrogFooter`: its word and its keys as caps. With `action` it is a button.
public struct FrogFooterHint: View {
    let title: String
    let keys: String
    var action: (() -> Void)?
    @State private var hovering = false

    public init(_ title: String, keys: String, action: (() -> Void)? = nil) {
        self.title = title; self.keys = keys; self.action = action
    }

    public var body: some View {
        if let action {
            Button(action: action) {
                label.frame(height: FrogStyle.compactHeight).contentShape(Rectangle())
                    .frogRowHighlight(hovering: hovering)
            }
            .buttonStyle(.plain).onHover { hovering = $0 }
            .accessibilityLabel(title).accessibilityHint(keys)
        } else {
            label.accessibilityElement(children: .ignore).accessibilityLabel("\(title), \(keys)")
        }
    }

    private var label: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: FrogStyle.space6) {
                Text(title).font(FrogType.caption.weight(.medium)).foregroundStyle(FrogStyle.ink.opacity(0.86)).lineLimit(1)
                if !keys.isEmpty { KeyCaps(keys) }
            }
            .padding(.horizontal, FrogStyle.space6).fixedSize()
            if !keys.isEmpty { KeyCaps(keys).padding(.horizontal, FrogStyle.space6).fixedSize().help(title) }
        }
    }
}

/// The footer of a keyboard panel (command bar, window switcher, clipboard history): which panel this is, with its
/// icon and an optional count, then what Return, ⌘K and Escape do.
public struct PanelFooter: View {
    let symbol: String
    let name: String
    var detail: String?
    var primaryTitle: String?
    var showsActions: Bool
    var closeTitle: String?

    public init(symbol: String, name: String, detail: String? = nil, primaryTitle: String? = nil,
                showsActions: Bool = true, closeTitle: String? = "Close", onActions: (() -> Void)? = nil) {
        self.symbol = symbol; self.name = name; self.detail = detail; self.primaryTitle = primaryTitle
        self.showsActions = showsActions; self.closeTitle = closeTitle; self.onActions = onActions
    }

    var onActions: (() -> Void)?

    public var body: some View {
        FrogFooter {
            Image(systemName: symbol).font(FrogType.label)
            Text(verbatim: [name, detail].compactMap { $0 }.joined(separator: " · ")).monospacedDigit()
        } actions: {
            if let primaryTitle { FrogFooterHint(primaryTitle, keys: "↩") }
            if showsActions { FrogFooterHint("Actions", keys: "⌘K", action: onActions) }
            if let closeTitle { FrogFooterHint(closeTitle, keys: "esc") }
        }
    }
}
