// The menu bar item's popup: a header with the provider, refresh and the way to the page; the limits card; the
// activity card; what needs doing; and a footer that says when the limits were read.
import FrogKit
import SwiftUI

struct UsagePopup: View {
    static let width: CGFloat = 292
    let model: LLMUsageModel
    let openPage: () -> Void
    let close: () -> Void

    var body: some View {
        let provider = model.preferences.provider
        let accounts = model.shownAccounts()
        let setup = accounts.first(where: \.needsLiveSetup)
        let signInAccount = setup == nil ? accounts.first(where: \.needsSignIn) : nil
        let claudeSignIn = setup == nil && signInAccount == nil && provider == Provider.claude.rawValue && accounts.isEmpty && model.needsClaudeSignIn
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: FrogStyle.space8) {
                    FrogIconTile(symbol: LLMUsageFeature.info.symbol, tint: .pink, size: .sidebar)
                    Text(LLMUsageFeature.info.name).font(FrogType.section).lineLimit(1).fixedSize()
                    Spacer(minLength: FrogStyle.space6)
                    HStack(spacing: FrogStyle.space6) {
                        UsageProviderDropdown(model: model, fitToContent: true)
                        IconAction("Refresh", symbol: "arrow.clockwise", bordered: true) { model.refresh() }
                        IconAction("Open LLM usage", symbol: "arrow.up.forward.app", bordered: true, action: openPage)
                    }
                }
                .padding(.horizontal, FrogStyle.cardPadding).frame(height: 40)
                VStack(alignment: .leading, spacing: FrogStyle.panelCardGap) {
                    UsagePopupLimits(model: model)
                        .padding(FrogStyle.cardPadding).frame(maxWidth: .infinity, alignment: .leading).frogCardSurface()
                    UsagePopupActivity(model: model)
                        .padding(FrogStyle.cardPadding).frame(maxWidth: .infinity, alignment: .leading).frogCardSurface()
                    // Only what needs doing: at most one account is offered live readings or a sign-in.
                    if setup != nil || signInAccount != nil || claudeSignIn {
                        VStack(alignment: .leading, spacing: FrogStyle.space2) {
                            if let account = setup {
                                UsageActionRow(title: "Set up live readings for \(account.label)…", symbol: "person.crop.circle.badge.plus") {
                                    close()
                                    ClaudeSignIn.confirmLiveSetup(model, account: account)
                                }.help(account.status ?? "")
                            } else if let account = signInAccount {
                                UsageActionRow(title: ClaudeSignIn.accountSignInTitle(account), symbol: "person.crop.circle.badge.checkmark") {
                                    close()
                                    ClaudeSignIn.start(model, account: account.id)
                                }.disabled(account.checkingSignIn).help(account.warning ?? account.status ?? "")
                            } else if claudeSignIn {
                                UsageActionRow(title: model.checkingClaudeSignIn ? "Checking Claude Code’s login…" : "Sign in to Claude Code…",
                                               symbol: "person.crop.circle.badge.checkmark") {
                                    close()
                                    ClaudeSignIn.start(model)
                                }.disabled(model.checkingClaudeSignIn).help(model.status(provider: provider))
                            }
                        }.padding(FrogStyle.listInset).frame(maxWidth: .infinity, alignment: .leading).frogCardSurface()
                    }
                }.padding(.bottom, FrogStyle.space8)
            }
            .padding([.horizontal, .top], FrogStyle.panelCardInset)
            FrogFooter {
                UsagePopupStatus(model: model)
            } actions: {
                FrogFooterHint("Close", keys: "esc", action: close)
            }
        }
        .frame(width: Self.width).fixedSize(horizontal: false, vertical: true)
        .font(FrogType.body).foregroundStyle(FrogStyle.ink).tint(FrogStyle.accent).controlSize(.small)
        .frogPanel()
        .background(UsagePopupSizing())
        // The panel is reused, so appearing says nothing; its window says whether it is on screen.
        .background(UsageWindowVisibility { model.setPresented($0, for: .popup) })
    }
}

/// Embedded body for Frog's main menu bar `Usage` tab: provider picker, refresh and open-page actions, followed by
/// the limits and activity cards.
struct UsageMenuTabView: View {
    let model: LLMUsageModel
    let openPage: () -> Void
    let close: () -> Void

    var body: some View {
        let provider = model.preferences.provider
        let accounts = model.shownAccounts()
        let setup = accounts.first(where: \.needsLiveSetup)
        let signInAccount = setup == nil ? accounts.first(where: \.needsSignIn) : nil
        let claudeSignIn = setup == nil && signInAccount == nil && provider == Provider.claude.rawValue && accounts.isEmpty && model.needsClaudeSignIn
        VStack(alignment: .leading, spacing: FrogStyle.panelCardGap) {
            HStack(spacing: FrogStyle.space6) {
                UsageProviderDropdown(model: model, fitToContent: true)
                    .padding(.leading, -7)
                Spacer(minLength: FrogStyle.space6)
                IconAction("Refresh", symbol: "arrow.clockwise", bordered: true) { model.refresh() }
                IconAction("Open LLM usage", symbol: "arrow.up.forward.app", bordered: true) {
                    close()
                    openPage()
                }
            }
            .padding(.horizontal, FrogStyle.cardPadding)
            .padding(.bottom, FrogStyle.space2)
            UsagePopupLimits(model: model)
                .padding(FrogStyle.cardPadding).frame(maxWidth: .infinity, alignment: .leading).frogCardSurface()
            UsagePopupActivity(model: model)
                .padding(FrogStyle.cardPadding).frame(maxWidth: .infinity, alignment: .leading).frogCardSurface()
            if setup != nil || signInAccount != nil || claudeSignIn {
                VStack(alignment: .leading, spacing: FrogStyle.space2) {
                    if let account = setup {
                        UsageActionRow(title: "Set up live readings for \(account.label)…", symbol: "person.crop.circle.badge.plus") {
                            close()
                            ClaudeSignIn.confirmLiveSetup(model, account: account)
                        }.help(account.status ?? "")
                    } else if let account = signInAccount {
                        UsageActionRow(title: ClaudeSignIn.accountSignInTitle(account), symbol: "person.crop.circle.badge.checkmark") {
                            close()
                            ClaudeSignIn.start(model, account: account.id)
                        }.disabled(account.checkingSignIn).help(account.warning ?? account.status ?? "")
                    } else if claudeSignIn {
                        UsageActionRow(title: model.checkingClaudeSignIn ? "Checking Claude Code’s login…" : "Sign in to Claude Code…",
                                       symbol: "person.crop.circle.badge.checkmark") {
                            close()
                            ClaudeSignIn.start(model)
                        }.disabled(model.checkingClaudeSignIn).help(model.status(provider: provider))
                    }
                }.padding(FrogStyle.listInset).frame(maxWidth: .infinity, alignment: .leading).frogCardSurface()
            }
        }
        .background(UsageWindowVisibility { model.setPresented($0, for: .menuTab) })
    }
}

struct UsageProviderDropdown: View {
    let model: LLMUsageModel
    var width: CGFloat = 92
    var fitToContent = false
    var body: some View {
        let dropdown = FrogDropdown(selected: model.preferences.provider, sections: [FrogDropdownSection(values: model.providers)],
                                    width: width, compact: true, item: { FrogDropdownItem($0) }) { model.selectProvider($0) }
        Group {
            if fitToContent { dropdown.fitToContent() } else { dropdown }
        }
        .accessibilityLabel("Provider")
    }
}

/// A row that does something, in the warning colour: a sign-in, live readings.
private struct UsageActionRow: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            HStack(spacing: FrogStyle.space8) {
                Image(systemName: symbol).foregroundStyle(FrogStyle.warning).frame(width: 16)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, FrogStyle.space8).frame(height: FrogStyle.menuRowHeight)
            .contentShape(Rectangle())
            .frogRowHighlight(hovering: hovering && enabled, selected: false)
            .opacity(enabled ? 1 : FrogStyle.disabledOpacity)
        }.buttonStyle(.plain).onHover { hovering = $0 }
    }
}

/// The limits card: the accounts notice, the plan windows and, when enabled, extra usage.
private struct UsagePopupLimits: View {
    let model: LLMUsageModel
    var body: some View {
        let provider = model.preferences.provider
        VStack(alignment: .leading, spacing: FrogStyle.space16) {
            if provider == Provider.claude.rawValue, model.accountsNoticeVisible { UsageAccountsNotice(model: model, compact: true) }
            if model.shownAccounts().isEmpty {
                UsageCompactLimits(model: model)
            } else {
                UsageAccountsLimits(model: model, compact: true)
            }
            UsageExtraUsageBlock(model: model)
        }
    }
}

/// The plan windows, at most four, one per line.
private struct UsageCompactLimits: View {
    let model: LLMUsageModel
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let provider = model.preferences.provider
            let now = UsageClock.now
            let windows = model.windows(provider: provider, now: now)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionCaption("Plan limits")
                    Spacer()
                    if let plan = model.planName(provider: provider) { UsagePlanBadge(plan: plan) }
                }
                if windows.isEmpty {
                    Text("No current reading").font(FrogType.bodyMedium).help(model.status(provider: provider))
                } else {
                    ForEach(Array(windows.prefix(4))) { UsageLimitView(window: $0, now: now, compact: true) }
                }
            }
        }
    }
}

/// The period's total, its range and the chart.
private struct UsagePopupActivity: View {
    let model: LLMUsageModel
    var body: some View {
        let settings = model.preferences
        let chart = model.chart(provider: settings.provider, range: settings.range, metric: settings.metric)
        VStack(alignment: .leading, spacing: FrogStyle.space12) {
            HStack(alignment: .top) {
                UsageActivityTotal(model: model, chart: chart)
                Spacer(minLength: FrogStyle.space8)
                FrogSegments(model.ranges, selected: settings.range, compact: true, title: { $0 }) { range in
                    model.update { $0.range = range }
                }.fixedSize().offset(y: -FrogStyle.space4).accessibilityLabel("Activity period")
            }
            UsageActivityChart(model: model, chart: chart, compact: true)
            if model.loaded, chart.hasActivity {
                HStack {
                    Text("Total tokens").font(FrogType.small).foregroundStyle(FrogStyle.muted)
                    Spacer()
                    Text(model.format(chart.totalTokens, metric: TokenMetric.input.rawValue)).font(FrogType.body).monospacedDigit()
                }
            }
            UsageActivityNotes(model: model, chart: chart, compact: true)
        }
    }
}

/// When the limits were read, in the footer's one form: a dot and a short time. The source and any warning are on
/// hover; while each account is shown, the oldest of their readings.
struct UsagePopupStatus: View {
    let model: LLMUsageModel
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let now = UsageClock.now
            let provider = model.preferences.provider
            let accounts = model.shownAccounts(now: now).filter(\.included)
            let oldest = accounts.isEmpty ? model.planUpdatedAt(provider: provider) : accounts.compactMap(\.age).min()
            let age = oldest.map { usageAge($0, now: now) }
            let stale = accounts.filter(\.stale)
            let warning = accounts.isEmpty ? model.planWarning(provider: provider)
                : stale.isEmpty ? nil : stale.map { "\($0.label): \($0.status ?? "no current reading")" }.joined(separator: "\n")
            let details = accounts.isEmpty
                ? [age.map { "Updated \($0)" }, model.planSource(provider: provider), model.status(provider: provider)].compactMap { $0 }
                : accounts.map { "\($0.label): \($0.sources.joined(separator: ", "))" }
            FrogFooterStatus(age ?? "No reading yet", tone: Self.tone(age: oldest, warning: warning))
                .accessibilityLabel(age.map { "Updated \($0)" } ?? "No reading yet")
                .help(([warning].compactMap { $0 } + details).joined(separator: "\n"))
        }
    }

    /// Green while the readings are current, the warning colour when one is old or missing, a ring before the first.
    static func tone(age: Date?, warning: String?) -> FrogStatusLabel.Tone {
        age == nil ? .off : warning == nil ? .good : .warning
    }
}
