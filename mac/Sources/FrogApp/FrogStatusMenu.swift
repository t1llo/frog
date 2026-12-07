import AppKit
import ClipboardFeature
import CommandBarFeature
import FrogCore
import FrogKit
import LLMUsageFeature
import PhoneFeature
import StayAwakeFeature
import SwiftUI
import SystemMonitorFeature

/// Frog's main menu bar popover: a 320 pt floating hub with `[Frog | System | Usage]` pill tabs, quick-access
/// feature rows aligned on two edges, embedded live telemetry and usage tabs, and a shared `FrogFooter`.
struct FrogStatusMenu: View {
    static let width: CGFloat = 320

    enum Tab: String, Hashable, CaseIterable, Sendable {
        case frog, system, usage

        var title: String {
            switch self {
            case .frog: "Frog"
            case .system: "System"
            case .usage: "Usage"
            }
        }
    }

    struct QuickAction {
        let shortcut: KeyCombo?
        let open: () -> Void
    }

    struct PhoneRowState {
        let caption: String
        let detail: String?
        let paired: Bool
        let connected: Bool
        let help: String
        let open: () -> Void
    }

    struct TabContribution {
        let content: @MainActor () -> AnyView
        let status: @MainActor () -> AnyView
    }

    struct Content {
        var stayAwakeRow: (@MainActor () -> AnyView)?
        var commandBar: QuickAction?
        var clipboard: QuickAction?
        var phone: PhoneRowState?
        var systemTab: TabContribution?
        var usageTab: TabContribution?
        var readyUpdateVersion: String?
    }

    let content: Content
    let openSettings: (SettingsRoute?) -> Void
    let installUpdate: () -> Void
    let close: () -> Void
    let quit: () -> Void
    @State private var selectedTab: Tab

    init(
        content: Content,
        initialTab: Tab = .frog,
        openSettings: @escaping (SettingsRoute?) -> Void = { _ in },
        installUpdate: @escaping () -> Void = {},
        close: @escaping () -> Void = {},
        quit: @escaping () -> Void = { NSApplication.shared.terminate(nil) }
    ) {
        self.content = content
        self.openSettings = openSettings
        self.installUpdate = installUpdate
        self.close = close
        self.quit = quit
        _selectedTab = State(initialValue: initialTab)
    }

    private var availableTabs: [Tab] {
        var tabs: [Tab] = [.frog]
        if content.systemTab != nil { tabs.append(.system) }
        if content.usageTab != nil { tabs.append(.usage) }
        return tabs
    }

    private var activeTab: Tab {
        availableTabs.contains(selectedTab) ? selectedTab : .frog
    }

    var body: some View {
        let tabs = availableTabs
        let shown = activeTab
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header(tabs: tabs, shown: shown)
                VStack(alignment: .leading, spacing: FrogStyle.panelCardGap) {
                    switch shown {
                    case .frog:
                        frogTab
                    case .system:
                        if let systemTab = content.systemTab {
                            systemTab.content()
                        }
                    case .usage:
                        if let usageTab = content.usageTab {
                            usageTab.content()
                        }
                    }
                }
            }
            .padding([.horizontal, .top], FrogStyle.panelCardInset)
            .padding(.bottom, FrogStyle.space8)
            footer(shown: shown)
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .font(FrogType.body)
        .foregroundStyle(FrogStyle.ink)
        .tint(FrogStyle.accent)
        .controlSize(.small)
        .frogPanel()
    }

    private func header(tabs: [Tab], shown: Tab) -> some View {
        HStack(spacing: FrogStyle.space8) {
            Image(nsImage: FrogMenuIcon.image)
                .renderingMode(.template)
                .foregroundStyle(FrogStyle.ink)
                .accessibilityLabel("Frog")
            if tabs.count <= 1 {
                Text("Frog").font(FrogType.section)
            }
            Spacer(minLength: FrogStyle.space6)
            if tabs.count > 1 {
                FrogSegments(
                    tabs,
                    selected: shown,
                    width: min(232, CGFloat(66 * tabs.count)),
                    compact: true,
                    title: \.title
                ) { selectedTab = $0 }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Menu view")
            }
        }
        .padding(.leading, FrogStyle.cardPadding)
        .padding(.trailing, FrogStyle.space6)
        .frame(height: 40)
    }

    @ViewBuilder
    private var frogTab: some View {
        let hasQuickRows = content.stayAwakeRow != nil
            || content.commandBar != nil
            || content.clipboard != nil
            || content.phone != nil
        VStack(alignment: .leading, spacing: FrogStyle.space2) {
            if let stayAwakeRow = content.stayAwakeRow {
                stayAwakeRow()
            }
            if let commandBar = content.commandBar {
                FrogMenuActionRow(
                    title: CommandBarFeature.info.name,
                    symbol: CommandBarFeature.info.symbol,
                    tint: FeatureTints.tint(for: CommandBarFeature.info.id),
                    shortcut: commandBar.shortcut
                ) {
                    close()
                    commandBar.open()
                }
            }
            if let clipboard = content.clipboard {
                FrogMenuActionRow(
                    title: ClipboardFeature.info.name,
                    symbol: ClipboardFeature.info.symbol,
                    tint: FeatureTints.tint(for: ClipboardFeature.info.id),
                    shortcut: clipboard.shortcut
                ) {
                    close()
                    clipboard.open()
                }
            }
            if let phone = content.phone {
                FrogMenuActionRow(
                    title: PhoneFeature.info.name,
                    symbol: PhoneFeature.info.symbol,
                    tint: FeatureTints.tint(for: PhoneFeature.info.id),
                    caption: phone.caption,
                    captionDetail: phone.detail,
                    statusTone: phone.paired ? (phone.connected ? .good : .off) : nil,
                    opensPage: true
                ) {
                    close()
                    phone.open()
                }
                .help(phone.help)
            }
            if !hasQuickRows {
                FrogMenuActionRow(
                    title: "Open Settings to enable features",
                    symbol: "gearshape.fill",
                    tint: .gray,
                    opensPage: true
                ) {
                    close()
                    openSettings(.general)
                }
            }
        }
        .padding(FrogStyle.listInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frogCardSurface()

        if let version = content.readyUpdateVersion, !version.isEmpty {
            VStack(alignment: .leading, spacing: FrogStyle.space2) {
                FrogMenuActionRow(
                    title: "Update to \(version) is ready",
                    symbol: "arrow.down.circle.fill",
                    tint: .blue
                ) {
                    close()
                    installUpdate()
                }
            }
            .padding(FrogStyle.listInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frogCardSurface()
        }
    }

    private func footer(shown: Tab) -> some View {
        FrogFooter {
            switch shown {
            case .frog:
                FrogFooterStatus("Ready", tone: .good)
            case .system:
                if let systemTab = content.systemTab {
                    systemTab.status()
                } else {
                    FrogFooterStatus("Ready", tone: .good)
                }
            case .usage:
                if let usageTab = content.usageTab {
                    usageTab.status()
                } else {
                    FrogFooterStatus("Ready", tone: .good)
                }
            }
        } actions: {
            FrogFooterHint("Settings", keys: "\u{2318},") {
                close()
                openSettings(nil)
            }
            .keyboardShortcut(",")
            .fixedSize()
            FrogFooterHint("Quit", keys: "\u{2318}Q") {
                quit()
            }
            .keyboardShortcut("q")
            .fixedSize()
            .help("Quit Frog (\u{2318}Q)")
        }
    }
}

/// Live bridge between `AppEnvironment` and `FrogStatusMenu`, observing running features, Phone status, and updates
/// lazily only while the popover exists.
struct LiveFrogStatusMenu: View {
    let environment: AppEnvironment?
    let openSettings: (SettingsRoute?) -> Void
    let installUpdate: () -> Void
    let close: () -> Void

    var body: some View {
        FrogStatusMenu(
            content: makeContent(),
            openSettings: openSettings,
            installUpdate: installUpdate,
            close: close
        )
    }

    private func makeContent() -> FrogStatusMenu.Content {
        guard let host = environment?.features else {
            return FrogStatusMenu.Content(readyUpdateVersion: UpdateService.shared.readyVersion)
        }
        var content = FrogStatusMenu.Content(readyUpdateVersion: UpdateService.shared.readyVersion)

        if let stayAwake = host.running[StayAwakeFeature.info.id] as? StayAwakeFeature {
            content.stayAwakeRow = { stayAwake.menuRow() }
        }
        if let commandBar = host.running[CommandBarFeature.info.id] as? CommandBarFeature {
            content.commandBar = .init(shortcut: commandBar.activeShortcut) {
                commandBar.toggle()
            }
        }
        if let clipboard = host.running[ClipboardFeature.info.id] as? ClipboardFeature {
            content.clipboard = .init(shortcut: clipboard.activeShortcut) {
                clipboard.openPanel()
            }
        }
        if let phone = host.running[PhoneFeature.info.id] as? PhoneFeature {
            content.phone = Self.phoneRowState(controller: phone.controller) {
                openSettings(.feature(PhoneFeature.info.id))
            }
        }
        if let monitor = host.running[SystemMonitorFeature.info.id] as? SystemMonitorFeature,
           monitor.menuTabStatus() != nil {
            content.systemTab = .init(
                content: {
                    monitor.menuTabContent(
                        openPage: { openSettings(.feature(SystemMonitorFeature.info.id)) },
                        close: close
                    ) ?? AnyView(EmptyView())
                },
                status: { monitor.menuTabStatus() ?? AnyView(FrogFooterStatus("Measuring…", tone: .off)) }
            )
        }
        if let usage = host.running[LLMUsageFeature.info.id] as? LLMUsageFeature,
           usage.menuTabStatus() != nil {
            content.usageTab = .init(
                content: {
                    usage.menuTabContent(
                        openPage: { openSettings(.feature(LLMUsageFeature.info.id)) },
                        close: close
                    ) ?? AnyView(EmptyView())
                },
                status: { usage.menuTabStatus() ?? AnyView(FrogFooterStatus("No reading yet", tone: .off)) }
            )
        }
        return content
    }

    static func phoneRowState(controller: PhoneController, open: @escaping () -> Void) -> FrogStatusMenu.PhoneRowState {
        let connected = controller.overall != .offline
        let singleName: String? = controller.phones.count == 1 ? controller.phones[0].name : nil
        let state = controller.phones.isEmpty
            ? "No phone paired"
            : connected
                ? "Connected"
                : (singleName == nil ? "No phone connected" : "Offline")
        return .init(
            caption: singleName ?? state,
            detail: singleName == nil ? nil : state,
            paired: !controller.phones.isEmpty,
            connected: connected,
            help: controller.statusText,
            open: open
        )
    }
}

/// A full-width interactive row inside Frog's main menu bar card, aligned to `listInset` + `rowPadding` = 14 pt.
struct FrogMenuActionRow: View {
    let title: String
    let symbol: String
    let tint: FrogTint
    var caption: String? = nil
    var captionDetail: String? = nil
    var shortcut: KeyCombo? = nil
    var statusTone: FrogStatusLabel.Tone? = nil
    var opensPage = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: FrogStyle.space10) {
                FrogIconTile(symbol: symbol, tint: tint, size: .sidebar)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(FrogType.row).foregroundStyle(FrogStyle.ink).lineLimit(1)
                    if let caption {
                        HStack(spacing: FrogStyle.space4) {
                            if let statusTone { FrogStatusDot(tone: statusTone, size: 6) }
                            Text(caption).lineLimit(1).truncationMode(.middle)
                            if let captionDetail {
                                Text("· \(captionDetail)").lineLimit(1).fixedSize()
                            }
                        }
                        .font(FrogType.small)
                        .foregroundStyle(FrogStyle.muted)
                        .frame(height: FrogStyle.compactHeight - FrogStyle.space4, alignment: .leading)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: FrogStyle.space8)
                if caption == nil, let statusTone {
                    FrogStatusDot(tone: statusTone, size: 6)
                }
                if let shortcut {
                    KeyCaps(shortcut)
                }
                if opensPage {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(FrogStyle.muted)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, FrogStyle.rowPadding)
            .padding(.vertical, caption == nil ? 0 : FrogStyle.space6)
            .frame(height: caption == nil ? FrogStyle.menuRowHeight : nil)
            .contentShape(Rectangle())
        }
        .buttonStyle(FrogMenuRowStyle())
    }
}

private struct FrogMenuRowStyle: ButtonStyle {
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .frogRowHighlight(hovering: hovering || configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}
