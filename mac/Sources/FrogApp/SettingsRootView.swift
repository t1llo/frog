import AppKit
import FrogCore
import FrogIntelligence
import FrogKit
import SwiftUI

/// The settings window's content: a sidebar panel floating inside the window, and the open page under a toolbar
/// that holds its title, subtitle and actions, as the old Frog drew it.
struct SettingsRootView: View {
    static let defaultSize = CGSize(width: 1_000, height: 720)
    static let minimumSize = CGSize(width: 800, height: 520)
    /// How far down the window macOS centres its buttons under a unified title bar.
    static let windowButtonsMidline: CGFloat = 26
    static let titleLineHeight: CGFloat = 24

    @Bindable var model: SettingsModel
    @State private var pageTitle: String?
    @State private var pageSubtitle: String?
    @State private var pageWidth: CGFloat = FrogStyle.pageWidth

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(model: model)
                .frame(width: FrogStyle.sidebarWidth)
                .padding([.top, .leading, .bottom], FrogStyle.sidebarInset)
            VStack(spacing: 0) {
                Color.clear.frame(height: FrogStyle.toolbarHeight)
                SettingsPage(model: model, route: model.route)
                    .id(model.route)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(\.frogToolbarTitle, true)
                    .onPreferenceChange(FrogPageTitleKey.self) { pageTitle = $0 }
                    .onPreferenceChange(FrogPageSubtitleKey.self) { pageSubtitle = $0 }
                    .onPreferenceChange(FrogPageWidthKey.self) { pageWidth = $0 ?? FrogStyle.pageWidth }
            }
            .overlayPreferenceValue(FrogPageActionsKey.self, alignment: .top) { toolbar(actions: $0?.view) }
            .clipped()
        }
        .font(FrogType.lead)
        .foregroundStyle(FrogStyle.ink)
        .tint(FrogStyle.accent)
        .buttonStyle(.frog())
        .toggleStyle(.frogSwitch)
        .background(FrogStyle.canvas)
        .frogSurface(.window)
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
    }

    /// The open page's header: title and subtitle on the page's content edge, level with the window's buttons, and
    /// the actions (with a feature's on/off switch last) on the trailing side.
    private func toolbar(actions: AnyView?) -> some View {
        let route = model.route
        return HStack(alignment: .top, spacing: FrogStyle.space16) {
            VStack(alignment: .leading, spacing: 1) {
                Text(pageTitle ?? model.title(route)).font(FrogType.pageTitle).tracking(-0.3).foregroundStyle(FrogStyle.ink)
                    .lineLimit(1).accessibilityAddTraits(.isHeader)
                if let subtitle = pageSubtitle ?? model.subtitle(route) {
                    Text(subtitle).font(FrogType.small).foregroundStyle(FrogStyle.muted)
                        .lineLimit(1).truncationMode(.tail).help(subtitle)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: FrogStyle.space12) {
                if let actions { actions }
                if case .feature(let id) = route, let info = model.info(id) {
                    FeatureSwitch(model: model, info: info)
                }
            }
            .fixedSize()
            .frame(height: Self.titleLineHeight)
        }
        .frame(maxWidth: pageWidth, alignment: .leading)
        .padding(.top, Self.windowButtonsMidline - Self.titleLineHeight / 2)
        .padding(.horizontal, FrogStyle.pagePadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .frame(height: FrogStyle.toolbarHeight)
        .background(alignment: .top) { toolbarScrim }
    }

    /// The window's own colour behind the toolbar, fading out a little below it, so a page scrolled up beneath
    /// dissolves instead of running through the title.
    private var toolbarScrim: some View {
        Rectangle().fill(FrogStyle.canvas)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                         .init(color: .black, location: FrogStyle.toolbarHeight / (FrogStyle.toolbarHeight + FrogStyle.toolbarFade)),
                                         .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .frame(height: FrogStyle.toolbarHeight + FrogStyle.toolbarFade)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// A feature's on/off switch, wired to the feature host.
struct FeatureSwitch: View {
    let model: SettingsModel
    let info: FeatureInfo

    var body: some View {
        Toggle(isOn: Binding(get: { model.isEnabled(info.id) }, set: { model.setEnabled($0, info.id) })) {
            Text(info.name)
        }
        .toggleStyle(.frogSwitch)
        .labelsHidden()
        .help(model.isEnabled(info.id) ? "Turn \(info.name) off" : "Turn \(info.name) on")
    }
}

/// The page for a route. Built only for the open page, so a feature's settings view exists only while it is shown.
struct SettingsPage: View {
    let model: SettingsModel
    let route: SettingsRoute

    var body: some View {
        switch route {
        case .general: GeneralPage(model: model)
        case .appearance: AppearancePage()
        case .models:
            if let manager = model.modelManager {
                ModelsPage(manager: manager)
            } else {
                FrogEmptyState(symbol: "cpu", title: "Models unavailable",
                               message: "Model management is not configured in this build.", tint: .purple)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .feature(let id): FeaturePage(model: model, id: id)
        }
    }
}

/// A feature's page: its own settings view while it runs, otherwise a note that it is off with a way to turn it on.
struct FeaturePage: View {
    let model: SettingsModel
    let id: FeatureID

    var body: some View {
        if let feature = model.host.running[id] {
            feature.settingsView()
        } else if let info = model.info(id), model.isEnabled(id) {
            // Switched on, and starting.
            FrogLoadingNote("Starting \(info.name)…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let info = model.info(id) {
            FrogEmptyState(symbol: info.symbol, title: "\(info.name) is off",
                           message: "Turn it on to use it and change its settings.", tint: FeatureTints.tint(for: id)) {
                Button("Turn on") { model.setEnabled(true, id) }.buttonStyle(.frog(.primary))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            FrogEmptyState(symbol: "questionmark", title: "Not in this build", message: "This feature is not part of this version of Frog.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: Sidebar

/// A panel floating inside the window: the window's buttons with back/forward chevrons, a search field, Frog's
/// compact identity row, scrolling feature groups, and the pinned Frog section (General, Appearance, Models) at the
/// bottom so core destinations never scroll away.
struct SettingsSidebar: View {
    @Bindable var model: SettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrollPosition: ScrollPosition

    init(model: SettingsModel) {
        self.model = model
        let flat = model.groups(matching: "").flatMap(\.features)
        let isLower = Self.isBelowDefaultFold(route: model.route, features: flat)
        _scrollPosition = State(initialValue: isLower ? ScrollPosition(edge: .bottom) : ScrollPosition(edge: .top))
    }

    private static func isBelowDefaultFold(route: SettingsRoute, features: [FeatureInfo]) -> Bool {
        guard features.count > 3,
              case .feature(let id) = route,
              let index = features.firstIndex(where: { $0.id == id }) else { return false }
        return index >= features.count - 3
    }

    private var topStripHeight: CGFloat {
        2 * (SettingsRootView.windowButtonsMidline - FrogStyle.sidebarInset) - 4
    }

    var body: some View {
        let query = model.query
        let groups = model.groups(matching: query)
        let pinnedPages: [(SettingsRoute, String, String, FrogTint)] = [
            (.general, "General", "gearshape.fill", .gray),
            (.appearance, "Appearance", "paintpalette.fill", .blue),
            (.models, "Models", "cpu", .purple),
        ].filter { SettingsModel.matches($0.1, query) }

        VStack(alignment: .leading, spacing: 0) {
            // Window traffic lights on the leading side; back & forward chevrons in a compact capsule on the trailing side.
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    SidebarNavButton(symbol: "chevron.left", title: "Back", shortcutHint: "\u{2318}[", enabled: model.canGoBack) {
                        model.goBack()
                    }
                    .keyboardShortcut("[", modifiers: .command)
                    SidebarNavButton(symbol: "chevron.right", title: "Forward", shortcutHint: "\u{2318}]", enabled: model.canGoForward) {
                        model.goForward()
                    }
                    .keyboardShortcut("]", modifiers: .command)
                }
                .padding(1)
                .background(FrogStyle.control.opacity(0.6), in: Capsule(style: .continuous))
                .overlay { Capsule(style: .continuous).strokeBorder(FrogStyle.hairline.opacity(0.75)) }
            }
            .padding(.horizontal, FrogStyle.sidebarRowInset)
            .frame(height: topStripHeight)

            FrogSearchField("Search", text: $model.query)
                .padding(.horizontal, FrogStyle.sidebarRowInset)
                .onSubmit { model.openFirstMatch() }
                .padding(.bottom, FrogStyle.space4)

            SidebarIdentityRow(readyVersion: UpdateService.shared.readyVersion) {
                model.navigate(to: .general)
            }
            .padding(.horizontal, FrogStyle.sidebarRowInset)
            .padding(.bottom, FrogStyle.space4)

            let flatFeatures = groups.flatMap(\.features)
            let isLowerRoute = Self.isBelowDefaultFold(route: model.route, features: flatFeatures)

            GeometryReader { viewportGeo in
                let viewportHeight = viewportGeo.size.height
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: FrogStyle.space2) {
                            ForEach(Array(groups.enumerated()), id: \.element.group) { groupIndex, item in
                                Text(item.group.title).font(FrogType.label.weight(.semibold)).foregroundStyle(FrogStyle.muted).lineLimit(1)
                                    .padding(.horizontal, FrogStyle.space6)
                                    .frame(maxWidth: .infinity, minHeight: FrogStyle.sidebarHeaderHeight, alignment: .bottomLeading)
                                    .accessibilityAddTraits(.isHeader)
                                    .visualEffect { content, proxy in
                                        let frame = proxy.frame(in: .named("sidebar-scroll"))
                                        let hidden = frame.minY < -0.5
                                            || frame.maxY + FrogStyle.sidebarRowHeight + FrogStyle.space2 > viewportHeight + 0.5
                                        return content.opacity(hidden ? 0 : 1)
                                    }
                                    .padding(.top, groupIndex == 0 ? 0 : FrogStyle.space8)
                                ForEach(item.features, id: \.id) { info in
                                    let route = SettingsRoute.feature(info.id)
                                    SidebarRow(title: info.name, symbol: info.symbol, tint: FeatureTints.tint(for: info.id),
                                               dimmed: !model.isEnabled(info.id), selected: model.route == route) {
                                        model.navigate(to: route)
                                        model.query = ""
                                    }
                                    .id(route)
                                    .visualEffect { content, proxy in
                                        let frame = proxy.frame(in: .named("sidebar-scroll"))
                                        let topClip = max(0, -frame.minY)
                                        let bottomClip = max(0, frame.maxY - viewportHeight)
                                        let clipped = max(topClip, bottomClip)
                                        let opacity: Double = clipped <= 0.5 ? 1 : max(0, 1 - Double(clipped) / 8.0)
                                        return content.opacity(opacity)
                                    }
                                }
                            }
                            if pinnedPages.isEmpty && groups.isEmpty {
                                Text("No matches").font(FrogType.small).foregroundStyle(FrogStyle.muted)
                                    .padding(.horizontal, FrogStyle.space6)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, FrogStyle.sidebarRowInset)
                        .scrollTargetLayout()
                    }
                    .scrollPosition($scrollPosition)
                    .defaultScrollAnchor(isLowerRoute ? .bottom : .top)
                    .scrollIndicators(.never)
                    .contentMargins(.top, FrogStyle.space4, for: .scrollContent)
                    .contentMargins(.bottom, 18, for: .scrollContent)
                    .coordinateSpace(name: "sidebar-scroll")
                    .onAppear {
                        if case .feature = model.route {
                            proxy.scrollTo(model.route)
                        }
                    }
                    .onChange(of: model.route) { _, newRoute in
                        if case .feature = newRoute {
                            withAnimation(reduceMotion ? nil : FrogMotion.slide) {
                                proxy.scrollTo(newRoute)
                            }
                        }
                    }
                }
            }

            if !pinnedPages.isEmpty {
                SidebarGroup(title: "Frog") {
                    ForEach(pinnedPages, id: \.0) { route, title, symbol, tint in
                        SidebarRow(title: title, symbol: symbol, tint: tint, dimmed: false, selected: model.route == route) {
                            model.navigate(to: route)
                            model.query = ""
                        }
                    }
                }
                .padding(.horizontal, FrogStyle.sidebarRowInset)
                .padding(.top, FrogStyle.space4)
                .padding(.bottom, FrogStyle.space4)
            }
        }
        .background(FrogStyle.sidebar, in: RoundedRectangle(cornerRadius: FrogStyle.sidebarRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: FrogStyle.sidebarRadius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: FrogStyle.sidebarRadius, style: .continuous).strokeBorder(FrogStyle.hairline) }
    }
}

/// Compact plain back/forward chevron in the sidebar's top strip, level with the window's traffic-light buttons.
private struct SidebarNavButton: View {
    let symbol: String
    let title: String
    let shortcutHint: String
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(enabled ? (hovering ? FrogStyle.ink : FrogStyle.muted) : FrogStyle.muted.opacity(0.65))
                .frame(width: 22, height: 20)
                .background(hovering && enabled ? FrogStyle.hover : .clear, in: Capsule(style: .continuous))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .help("\(title) (\(shortcutHint))")
    }
}

/// Frog's own compact identity and status row under the sidebar search field.
private struct SidebarIdentityRow: View {
    let readyVersion: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: FrogStyle.space10) {
                FrogMark(size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Frog").font(FrogType.rowMedium).foregroundStyle(FrogStyle.ink).lineLimit(1)
                    HStack(spacing: FrogStyle.space4) {
                        FrogStatusDot(tone: readyVersion != nil ? .warning : .good, size: 6)
                        Text(readyVersion != nil ? "Update ready" : "Ready")
                            .font(FrogType.caption)
                            .foregroundStyle(readyVersion != nil ? FrogStyle.warning : FrogStyle.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, FrogStyle.space6)
            .frame(height: 32)
            .frogRowHighlight(hovering: hovering)
            .contentShape(RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(readyVersion != nil ? "Frog, update ready" : "Frog, ready")
    }
}

/// A group's name over its rows: small, muted and semibold, as Finder heads its sidebar groups.
private struct SidebarGroup<Rows: View>: View {
    let title: String
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.space2) {
            Text(title).font(FrogType.label.weight(.semibold)).foregroundStyle(FrogStyle.muted).lineLimit(1)
                .padding(.horizontal, FrogStyle.space6)
                .frame(maxWidth: .infinity, minHeight: FrogStyle.sidebarHeaderHeight, alignment: .bottomLeading)
                .accessibilityAddTraits(.isHeader)
            rows
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// A sidebar page: its coloured tile and name, highlighted on hover and filled when open. A feature that is off
/// shows a neutral tile and its name muted.
private struct SidebarRow: View {
    let title: String
    let symbol: String
    let tint: FrogTint
    let dimmed: Bool
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: FrogStyle.space10) {
                FrogIconTile(symbol: symbol, tint: tint, size: .sidebar, dimmed: dimmed)
                Text(title).font(FrogType.row).lineLimit(1)
                    .foregroundStyle(dimmed && !selected ? FrogStyle.muted : FrogStyle.ink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, FrogStyle.space6)
            .frame(height: FrogStyle.sidebarRowHeight)
            .background(selected ? FrogStyle.sidebarSelection : hovering ? FrogStyle.hover : .clear,
                        in: RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: FrogStyle.controlRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(dimmed ? "\(title), off" : title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
