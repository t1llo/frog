public import SwiftUI
import Synchronization

/// A page of the settings window: a scroll view with the standard padding, sections `sectionSpacing` apart, and a
/// column no wider than `FrogStyle.pageWidth` (dashboards pass `FrogStyle.wideWidth`). The column starts
/// `pagePadding` from the leading edge on every page, so switching pages never moves it.
public struct FrogPage<Content: View>: View {
    var width: CGFloat
    let content: Content
    @Environment(\.frogToolbarTitle) private var titleInToolbar

    public init(width: CGFloat = FrogStyle.pageWidth, @ViewBuilder content: () -> Content) {
        self.width = width
        self.content = content()
    }

    public var body: some View {
        ScrollView {
            FrogPageStack(spacing: FrogStyle.sectionSpacing) { content }
                .frame(maxWidth: width, alignment: .leading)
                .padding(.horizontal, FrogStyle.pagePadding)
                .padding(.top, titleInToolbar ? FrogStyle.toolbarFade : FrogStyle.pagePadding)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollIndicators(.automatic)
        .bottomScrollFade(height: FrogStyle.pageBottomFade)
        .preference(key: FrogPageWidthKey.self, value: width)
    }
}

/// A leading-aligned column like `VStack`, except that a subview with no height takes no spacing either, so a page
/// header that hands everything to the toolbar leaves no gap. Each subview is measured once per pass.
public struct FrogPageStack: Layout {
    var spacing: CGFloat
    public init(spacing: CGFloat) { self.spacing = spacing }

    public struct Cache {
        var width: CGFloat?
        var sizes: [CGSize]?
    }

    public func makeCache(subviews: Subviews) -> Cache { Cache() }

    private func sizes(width: CGFloat?, subviews: Subviews, cache: inout Cache) -> [CGSize] {
        if let sizes = cache.sizes, cache.width == width, sizes.count == subviews.count { return sizes }
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
        cache = Cache(width: width, sizes: sizes)
        return sizes
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        var height: CGFloat = 0, width: CGFloat = 0, placed = 0
        for size in sizes(width: proposal.width, subviews: subviews, cache: &cache) where size.height > 0 {
            height += size.height + (placed > 0 ? spacing : 0)
            width = max(width, size.width)
            placed += 1
        }
        return CGSize(width: proposal.width ?? width, height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var y = bounds.minY, placed = 0
        let sizes = sizes(width: bounds.width, subviews: subviews, cache: &cache)
        cache = Cache()
        for (subview, size) in zip(subviews, sizes) {
            if size.height <= 0 {
                subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: 0))
                continue
            }
            if placed > 0 { y += spacing }
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: size.height))
            y += size.height
            placed += 1
        }
    }
}

/// How wide the open page's column grows, so the toolbar's actions end where its cards do.
public struct FrogPageWidthKey: PreferenceKey {
    public static let defaultValue: CGFloat? = nil
    public static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = value ?? nextValue() }
}

/// The open page's title, which `FrogPageHeader` hands up to the settings window's toolbar.
public struct FrogPageTitleKey: PreferenceKey {
    public static let defaultValue: String? = nil
    public static func reduce(value: inout String?, nextValue: () -> String?) { value = value ?? nextValue() }
}

/// The open page's one-line subtitle.
public struct FrogPageSubtitleKey: PreferenceKey {
    public static let defaultValue: String? = nil
    public static func reduce(value: inout String?, nextValue: () -> String?) { value = value ?? nextValue() }
}

/// The open page's header actions, which `FrogPageHeader` hands up to the toolbar's trailing side.
public struct FrogPageActions: Equatable {
    private static let nextToken = Atomic<UInt64>(0)

    public let id: Int
    public let token: UInt64
    public let view: AnyView

    public init(id: Int, view: AnyView) {
        self.id = id
        self.token = Self.nextToken.wrappingAdd(1, ordering: .relaxed).newValue
        self.view = view
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.token == rhs.token
    }
}

public struct FrogPageActionsKey: PreferenceKey {
    public static var defaultValue: FrogPageActions? { nil }
    public static func reduce(value: inout FrogPageActions?, nextValue: () -> FrogPageActions?) { value = value ?? nextValue() }
}

/// The top of a page: its title, at most one line of subtitle, and the page's actions on the trailing side. In the
/// settings window all three go up to the toolbar and the header takes no room in the page; a sheet draws them.
public struct FrogPageHeader<Actions: View>: View {
    let title: String
    var subtitle: String?
    let actions: Actions
    @Environment(\.frogToolbarTitle) private var titleInToolbar

    public init(_ title: String, subtitle: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title; self.subtitle = subtitle; self.actions = actions()
    }

    public var body: some View {
        let hasSubtitle = !(subtitle ?? "").isEmpty
        let hasActions = Actions.self != EmptyView.self
        if titleInToolbar {
            Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                .preference(key: FrogPageTitleKey.self, value: title)
                .preference(key: FrogPageSubtitleKey.self, value: hasSubtitle ? subtitle : nil)
                .preference(key: FrogPageActionsKey.self,
                            value: hasActions ? FrogPageActions(id: title.hashValue, view: AnyView(actions.environment(\.frogRowAccessory, false))) : nil)
        } else {
            HStack(alignment: .center, spacing: FrogStyle.space16) {
                VStack(alignment: .leading, spacing: FrogStyle.space2) {
                    Text(title).font(FrogType.title).tracking(-0.4).foregroundStyle(FrogStyle.ink)
                        .accessibilityAddTraits(.isHeader)
                        .frame(minHeight: FrogStyle.controlHeight)
                    if let subtitle, hasSubtitle {
                        Text(subtitle).font(FrogType.lead).foregroundStyle(FrogStyle.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: FrogStyle.controlHeight, alignment: .leading)
                if hasActions { HStack(spacing: FrogStyle.space8) { actions }.environment(\.frogRowAccessory, false) }
            }
        }
    }
}

extension FrogPageHeader where Actions == EmptyView {
    public init(_ title: String, subtitle: String? = nil) {
        self.init(title, subtitle: subtitle) { EmptyView() }
    }
}

/// A group of rows: an optional heading above one rounded card, and an optional one-sentence footer. Rows are set
/// apart by their height and a little space, never by lines.
public struct FrogSection<Content: View, Accessory: View>: View {
    var title: String?
    var count: Int?
    var footer: String?
    let accessory: Accessory
    let content: Content

    public init(_ title: String? = nil, count: Int? = nil, footer: String? = nil,
                @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title; self.count = count; self.footer = footer; self.accessory = accessory(); self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space8) {
            if title != nil || Accessory.self != EmptyView.self {
                FrogSectionHeader(title ?? "", count: count) { accessory }
            }
            VStack(alignment: .leading, spacing: FrogStyle.space2) { content }
                .padding(.horizontal, FrogStyle.rowInset).padding(.vertical, FrogStyle.space2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frogCardSurface()
            if let footer {
                Text(footer).font(FrogType.small).foregroundStyle(FrogStyle.muted)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, FrogStyle.rowInset)
            }
        }
    }
}

extension FrogSection where Accessory == EmptyView {
    public init(_ title: String? = nil, count: Int? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, count: count, footer: footer, accessory: { EmptyView() }, content: content)
    }
}

/// The one heading of a group on a page: `section` type, `rowInset` in, optional count and trailing actions.
public struct FrogSectionHeader<Accessory: View>: View {
    let title: String
    var count: Int?
    let accessory: Accessory

    public init(_ title: String, count: Int? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.title = title; self.count = count; self.accessory = accessory()
    }

    public var body: some View {
        HStack(spacing: FrogStyle.space8) {
            if !title.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: FrogStyle.space6) {
                    Text(title).font(FrogType.section).foregroundStyle(FrogStyle.ink)
                    if let count {
                        Text(count.formatted()).font(FrogType.row.monospacedDigit()).foregroundStyle(FrogStyle.muted)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
                .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: FrogStyle.space8)
            accessory.font(FrogType.small).foregroundStyle(FrogStyle.muted)
                .environment(\.frogRowAccessory, true)
                .environment(\.frogTrailingGhost, true)
        }
        .frame(minHeight: FrogStyle.compactHeight)
        .padding(.horizontal, FrogStyle.rowInset)
    }
}

extension FrogSectionHeader where Accessory == EmptyView {
    public init(_ title: String, count: Int? = nil) { self.init(title, count: count) { EmptyView() } }
}

/// One setting: a title, at most one short caption, and its control on the trailing side. At least `rowHeight`
/// tall, so a section's rows line up whatever their control. Every toggle in it is a `FrogSwitch`.
public struct FrogRow<Control: View, Icon: View>: View {
    let title: String
    var caption: String?
    let icon: Icon
    let control: Control

    public init(_ title: String, caption: String? = nil, @ViewBuilder icon: () -> Icon, @ViewBuilder control: () -> Control) {
        self.title = title; self.caption = caption; self.icon = icon(); self.control = control()
    }

    public var body: some View {
        HStack(spacing: FrogStyle.space12) {
            icon
            VStack(alignment: .leading, spacing: FrogStyle.space2) {
                Text(title).font(FrogType.row).foregroundStyle(FrogStyle.ink)
                if let caption {
                    Text(caption).font(FrogType.small).foregroundStyle(FrogStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: FrogStyle.space12)
            control.fixedSize(horizontal: true, vertical: false)
                .environment(\.frogRowTitle, title)
                .environment(\.frogRowAccessory, true)
                .toggleStyle(.frogSwitch)
        }
        .padding(.vertical, FrogStyle.space6)
        .frame(minHeight: FrogStyle.rowHeight)
    }
}

extension FrogRow where Icon == EmptyView {
    public init(_ title: String, caption: String? = nil, @ViewBuilder control: () -> Control) {
        self.init(title, caption: caption, icon: { EmptyView() }, control: control)
    }
}

extension FrogRow where Icon == EmptyView, Control == EmptyView {
    public init(_ title: String, caption: String? = nil) {
        self.init(title, caption: caption, icon: { EmptyView() }, control: { EmptyView() })
    }
}

/// A sentence inside a section card that belongs to no row: a status, a warning, a hint.
public struct FrogRowNote: View {
    let text: String
    var tone: Color?
    public init(_ text: String, tone: Color? = nil) { self.text = text; self.tone = tone }

    public var body: some View {
        Text(text).font(FrogType.small).foregroundStyle(tone ?? FrogStyle.muted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, FrogStyle.space8)
    }
}

/// A padded card. Lists that draw their own rows use `frogCardSurface()`.
public struct FrogCard<Content: View>: View {
    var padding: CGFloat
    let content: Content
    public init(padding: CGFloat = FrogStyle.cardPadding, @ViewBuilder content: () -> Content) {
        self.padding = padding; self.content = content()
    }

    public var body: some View {
        content.padding(padding).frame(maxWidth: .infinity, alignment: .leading).frogCardSurface()
    }
}

/// A label above a group of content: inside a card or popup a small muted caption; on a page a section heading.
public struct SectionCaption: View {
    let text: String
    @Environment(\.frogDenseContainer) private var dense
    public init(_ text: String) { self.text = text }

    public var body: some View {
        if dense {
            Text(text).font(FrogType.label).foregroundStyle(FrogStyle.muted).accessibilityAddTraits(.isHeader)
        } else {
            Text(text).font(FrogType.section).foregroundStyle(FrogStyle.ink).accessibilityAddTraits(.isHeader)
                .padding(.horizontal, FrogStyle.rowInset)
        }
    }
}
