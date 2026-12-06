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
            HStack(spacing: FrogStyle.space8) {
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
                Button("Turn On") { model.setEnabled(true, id) }.buttonStyle(.frog(.primary))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            FrogEmptyState(symbol: "questionmark", title: "Not in this build", message: "This feature is not part of this version of Frog.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: Sidebar

/// A panel floating inside the window: the window's buttons, a search field, Frog's own pages, then every feature
/// under its group's name.
struct SettingsSidebar: View {
    @Bindable var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The window's buttons sit in this strip.
            Color.clear.frame(height: 2 * (SettingsRootView.windowButtonsMidline - FrogStyle.sidebarInset) - 4)
            FrogSearchField("Search", text: $model.query)
                .padding(.horizontal, FrogStyle.sidebarRowInset)
                .onSubmit { model.openFirstMatch() }
                .padding(.bottom, FrogStyle.space4)
            ScrollView {
                list.padding(.horizontal, FrogStyle.sidebarRowInset).padding(.bottom, FrogStyle.sidebarRowInset)
            }
            .scrollIndicators(.never)
            .topScrollFade(height: FrogStyle.sidebarGroupGap)
            .bottomScrollFade(height: FrogStyle.sidebarGroupGap)
        }
        .background(FrogStyle.sidebar, in: RoundedRectangle(cornerRadius: FrogStyle.sidebarRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: FrogStyle.sidebarRadius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: FrogStyle.sidebarRadius, style: .continuous).strokeBorder(FrogStyle.hairline) }
    }

    private var list: some View {
        let query = model.query
        let groups = model.groups(matching: query)
        let pages: [(SettingsRoute, String, String, FrogTint)] = [
            (.general, "General", "gearshape.fill", .gray),
            (.appearance, "Appearance", "paintpalette.fill", .blue),
            (.models, "Models", "cpu", .purple),
        ].filter { SettingsModel.matches($0.1, query) }
        return VStack(alignment: .leading, spacing: FrogStyle.sidebarGroupGap) {
            if !pages.isEmpty {
                SidebarGroup(title: "Frog") {
                    ForEach(pages, id: \.0) { route, title, symbol, tint in
                        SidebarRow(title: title, symbol: symbol, tint: tint, dimmed: false, selected: model.route == route) {
                            model.route = route
                        }
                    }
                }
            }
            ForEach(groups, id: \.group) { group, features in
                SidebarGroup(title: group.title) {
                    ForEach(features, id: \.id) { info in
                        let route = SettingsRoute.feature(info.id)
                        SidebarRow(title: info.name, symbol: info.symbol, tint: FeatureTints.tint(for: info.id),
                                   dimmed: !model.isEnabled(info.id), selected: model.route == route) {
                            model.route = route
                            model.query = ""
                        }
                    }
                }
            }
            if pages.isEmpty && groups.isEmpty {
                Text("No matches").font(FrogType.small).foregroundStyle(FrogStyle.muted).padding(.horizontal, FrogStyle.space6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                .padding(.bottom, FrogStyle.space2)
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
